#!/bin/sh
# Entrypoint for the Ubuntu 22.04 jammy NextCloud image (/bin/sh = dash).
# Starts php-fpm8.3 (daemonized, TCP :9000) then execs nginx in the foreground.
#
# Optional unattended setup (skipped if NextCloud config already exists):
#   NEXTCLOUD_ADMIN_USER      admin username
#   NEXTCLOUD_ADMIN_PASSWORD  admin password
#   NEXTCLOUD_TRUSTED_DOMAINS comma-separated hostnames/IPs (applied on
#                             every start, so compose changes take effect)
#   Uses SQLite (default). Set DB_TYPE=mysql (or mariadb) plus MYSQL_HOST /
#   MYSQL_DATABASE / MYSQL_USER / MYSQL_PASSWORD for an external MariaDB
#   backend (see docker-compose.yml).
#
# Privilege drop uses setpriv (util-linux, written in C). gosu was used before,
# but gosu is written in Go and the Go runtime PANICS on this NAS's 32 KB-page
# kernel ("panic: unaligned 64-bit atomic operation" during syscall.Setgroups).
# setpriv --reuid/--regid/--init-groups gives the same semantics: setgid,
# setgroups from the user database, setuid, then exec — no PAM/shell quirks.
set -e

# Phase logging: makes startup diagnosable even when the container dies.
echo "[nc-entrypoint] $(date -u '+%Y-%m-%d %H:%M:%S') starting (arch: $(uname -m), pid $$)"
trap 'rc=$?; if [ "$rc" -ne 0 ]; then echo "[nc-entrypoint] FAILED with exit code $rc at phase marker above" >&2; fi' EXIT

NC_ROOT=/var/www/nextcloud
DATA_DIR="${NC_ROOT}/data"
FPM_CONF=/etc/php/8.3/fpm/php-fpm-nc.conf

# Ensure data dir is writable by www-data
if [ -d "${DATA_DIR}" ]; then
    echo "[nc-entrypoint] fixing data dir ownership..."
    chown -R www-data:www-data "${DATA_DIR}" 2>/dev/null || true
fi

# Config dir: occ writes config.php here. When it comes from a host bind
# volume it is root-owned, so www-data could not write — fix ownership.
mkdir -p "${NC_ROOT}/config"
chown -R www-data:www-data "${NC_ROOT}/config" 2>/dev/null || true

# Run a PHP snippet / occ command as www-data.
nc_php() { setpriv --reuid=www-data --regid=www-data --init-groups -- php8.3 "$@"; }

# One-shot DB connectivity probe (runs as www-data). PHP 8's mysqli throws on
# connection failure by default, which hides the reason; MYSQLI_REPORT_OFF makes
# it set ->connect_error instead, so we can log WHY (DNS vs refused vs denied)
# instead of failing blind. The reason lands in $DB_ERR.
DB_ERR=""
db_probe() {
    if DB_ERR=$(nc_php -r '
        mysqli_report(MYSQLI_REPORT_OFF);
        # mysqli ctor positional args are (host, user, pass, DBNAME, port):
        # the 4th arg is the DATABASE, not the port. Select the real database
        # so the probe verifies connectivity + auth + db access in one shot.
        $db = getenv("MYSQL_DATABASE");
        if (!$db) { $db = "nextcloud"; }
        $c = @new mysqli(getenv("MYSQL_HOST"), getenv("MYSQL_USER"), getenv("MYSQL_PASSWORD"), $db, 3306);
        if ($c && !$c->connect_error) { exit(0); }
        fwrite(STDOUT, ($c ? $c->connect_error : "mysqli: connection object not created") . "\n");
        exit(1);
    ' 2>&1); then
        return 0
    fi
    return 1
}

# Wait until the configured MySQL/MariaDB accepts connections (60 x 2s = 120s).
wait_for_db() {
    i=0
    last=""
    until db_probe; do
        if [ "$DB_ERR" != "$last" ]; then
            echo "[nc-entrypoint] DB not ready: ${DB_ERR:-unknown error}" >&2
            last="$DB_ERR"
        fi
        i=$((i + 1))
        if [ "$i" -ge 60 ]; then return 1; fi
        sleep 2
    done
    return 0
}

# Detect whether the configured database already holds a NextCloud install.
# NextCloud's Setup::install() has NO "already installed" guard: it rewrites
# config.php with fresh passwordsalt/secret, runs migrations, then fails at
# admin creation — corrupting a live instance. The entrypoint must refuse.
# Exit codes: 0 = installed (oc_* tables exist), 1 = fresh, 2 = DB unreachable.
# NOTE: no single quotes inside the PHP block (sh single-quote context).
db_is_installed() {
    nc_php -r '
        mysqli_report(MYSQLI_REPORT_OFF);
        $db = getenv("MYSQL_DATABASE");
        if (!$db) { $db = "nextcloud"; }
        $c = @new mysqli(getenv("MYSQL_HOST"), getenv("MYSQL_USER"), getenv("MYSQL_PASSWORD"), $db, 3306);
        if (!$c || $c->connect_error) { exit(2); }
        $r = $c->query("SHOW TABLES");
        if (!$r) { exit(2); }
        while ($row = $r->fetch_row()) {
            if (strpos($row[0], "oc_") === 0) { exit(0); }
        }
        exit(1);
    ' >/dev/null 2>&1
}

# Optional unattended first-run install
if [ ! -f "${NC_ROOT}/config/config.php" ]; then
    if [ -n "${NEXTCLOUD_ADMIN_USER:-}" ] && [ -n "${NEXTCLOUD_ADMIN_PASSWORD:-}" ]; then
        DB_TYPE="${DB_TYPE:-sqlite}"
        if [ "$DB_TYPE" = "mysql" ] || [ "$DB_TYPE" = "mariadb" ]; then
            # Normalize connection settings (official-image compatible names)
            export MYSQL_HOST="${MYSQL_HOST:-mariadb}"
            export MYSQL_DATABASE="${MYSQL_DATABASE:-nextcloud}"
            export MYSQL_USER="${MYSQL_USER:-nextcloud}"
            if [ -z "${MYSQL_PASSWORD:-}" ]; then
                echo "ERROR: MYSQL_PASSWORD is required when DB_TYPE=mysql/mariadb." >&2
                exit 1
            fi
            export MYSQL_PASSWORD

            # First-run diagnostic: show DNS resolution + raw TCP before the
            # mysqli loop, so the log distinguishes DNS / network / auth issues.
            echo "[nc-entrypoint] probing ${MYSQL_HOST}:3306 ..."
            nc_php -r '
                $h = getenv("MYSQL_HOST");
                $ip = gethostbyname($h);
                echo "[nc-entrypoint] dns: $h -> " . ($ip === $h ? "FAILED (no resolution)" : $ip) . "\n";
                $s = @fsockopen($h, 3306, $ec, $em, 5);
                if ($s) { echo "[nc-entrypoint] tcp: OK\n"; fclose($s); }
                else { echo "[nc-entrypoint] tcp: FAILED ($em)\n"; }
            ' 2>&1 || true

            echo "Waiting for MySQL/MariaDB at ${MYSQL_HOST}..."
            if ! wait_for_db; then
                echo "ERROR: MySQL/MariaDB at ${MYSQL_HOST} not reachable after 120s (last reason: ${DB_ERR:-unknown})." >&2
                exit 1
            fi

            # Guard: refuse to re-install against a database that already holds
            # a NextCloud instance while config.php is missing (e.g. the config
            # volume was not mounted). Reinstalling would fail at admin
            # creation AND overwrite nothing useful — the DB stays installed
            # but the instance is unreachable, so fail loudly instead.
            rc=0
            db_is_installed || rc=$?
            if [ "$rc" -eq 0 ]; then
                echo "ERROR: database '${MYSQL_DATABASE}' already contains a NextCloud install," >&2
                echo "ERROR: but ${NC_ROOT}/config/config.php is missing in this container." >&2
                echo "ERROR: refusing to re-install (it would fail at admin creation)." >&2
                echo "[nc-entrypoint] FIX: restore config.php into the config volume," >&2
                echo "[nc-entrypoint] or wipe BOTH the mariadb data volume and the data volume." >&2
                exit 1
            elif [ "$rc" -eq 2 ]; then
                echo "[nc-entrypoint] WARN: could not check DB install state; assuming fresh install." >&2
            fi

            echo "Running unattended NextCloud install as '${NEXTCLOUD_ADMIN_USER}' (MariaDB backend)..."
            if ! nc_php occ maintenance:install \
                --database mysql \
                --database-name "${MYSQL_DATABASE}" \
                --database-user "${MYSQL_USER}" \
                --database-pass "${MYSQL_PASSWORD}" \
                --database-host "${MYSQL_HOST}" \
                --admin-user "${NEXTCLOUD_ADMIN_USER}" \
                --admin-pass "${NEXTCLOUD_ADMIN_PASSWORD}" \
                --data-dir "${DATA_DIR}" 2>&1; then
                echo "ERROR: unattended install failed (occ output above)." >&2
                exit 1
            fi
        else
            echo "Running unattended NextCloud install as '${NEXTCLOUD_ADMIN_USER}'..."
            if ! nc_php occ maintenance:install \
                --database sqlite \
                --database-name nextcloud \
                --admin-user "${NEXTCLOUD_ADMIN_USER}" \
                --admin-pass "${NEXTCLOUD_ADMIN_PASSWORD}" \
                --data-dir "${DATA_DIR}" 2>&1; then
                echo "ERROR: unattended install failed (occ output above)." >&2
                exit 1
            fi
        fi
    else
        echo "No NEXTCLOUD_ADMIN_* set -> NextCloud setup wizard runs on first browser load."
    fi
fi

# Trusted domains — applied on EVERY start (not just the first run), so editing
# NEXTCLOUD_TRUSTED_DOMAINS in compose + recreating the container updates the
# list. Comma-separated; each entry is a hostname or IP exactly as the browser
# sends it: NO scheme, NO path. Ports are stripped by NextCloud's matcher
# (lib/private/Security/TrustedDomainHelper.php), so store them WITHOUT a port.
# Wildcards (*) are allowed (e.g. *.example.com); localhost is always trusted.
# Note: entries beyond the current count are NOT removed — manage leftovers
# with: occ config:system:delete trusted_domains <index>.
if [ -n "${NEXTCLOUD_TRUSTED_DOMAINS:-}" ]; then
    echo "[nc-entrypoint] applying trusted_domains ..."
    n=0
    OLDIFS="$IFS"; IFS=','
    for d in ${NEXTCLOUD_TRUSTED_DOMAINS}; do
        nc_php occ config:system:set trusted_domains "${n}" \
            --value "${d}" \
            || echo "[nc-entrypoint] WARN: failed to set trusted_domains '${d}'" >&2
        n=$((n + 1))
    done
    IFS="$OLDIFS"
fi

# ---- Upgrade an existing install when the image ships newer code ------------
# (auto-bumped images land on the NAS; occ upgrade migrates the DB)
if [ -f "${NC_ROOT}/config/config.php" ]; then
    CODE_VER=$(sed -n "s/.*\\\$version *= *'\([0-9.]*\)'.*/\1/p" "${NC_ROOT}/version.php" | head -n1)
    INST_VER=$(nc_php occ status 2>/dev/null | awk -F': ' '/version:/ {print $2; exit}')
    if [ -n "${CODE_VER}" ] && [ -n "${INST_VER}" ] && [ "${CODE_VER}" != "${INST_VER}" ]; then
        echo "[nc-entrypoint] upgrading NextCloud ${INST_VER} -> ${CODE_VER}..."
        if [ "${DB_TYPE:-sqlite}" = "mysql" ] || [ "${DB_TYPE:-sqlite}" = "mariadb" ]; then
            i=0
            until db_probe; do
                i=$((i + 1))
                if [ "$i" -ge 60 ]; then
                    echo "ERROR: DB not reachable for upgrade (last reason: ${DB_ERR:-unknown})." >&2
                    break
                fi
                sleep 2
            done
        fi
        nc_php occ maintenance:mode --on 2>/dev/null || true
        nc_php occ upgrade --no-interaction 2>&1 \
            || echo "[nc-entrypoint] WARN: occ upgrade failed (continuing)" >&2
        nc_php occ maintenance:mode --off 2>/dev/null || true
        echo "[nc-entrypoint] upgrade step done."
    fi
fi

# Start php-fpm (daemonized, TCP :9000), then run nginx in the foreground.
echo "[nc-entrypoint] starting php-fpm8.3 + nginx..."
php-fpm8.3 --fpm-config "${FPM_CONF}" --daemonize \
    || { echo "[nc-entrypoint] FATAL: php-fpm8.3 failed to start" >&2; exit 1; }
exec nginx -g 'daemon off;'