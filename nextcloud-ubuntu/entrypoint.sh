#!/bin/sh
# Entrypoint for the Ubuntu 22.04 jammy NextCloud image (/bin/sh = dash).
# Starts php-fpm8.3 (daemonized, TCP :9000) then execs nginx in the foreground.
#
# Optional unattended setup (skipped if NextCloud config already exists):
#   NEXTCLOUD_ADMIN_USER      admin username
#   NEXTCLOUD_ADMIN_PASSWORD  admin password
#   NEXTCLOUD_TRUSTED_DOMAINS comma-separated hostnames/IPs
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

            echo "Running unattended NextCloud install as '${NEXTCLOUD_ADMIN_USER}' (MariaDB backend)..."
            if ! nc_php occ maintenance:install \
                --database mysql \
                --database-name "${MYSQL_DATABASE}" \
                --database-user "${MYSQL_USER}" \
                --database-password "${MYSQL_PASSWORD}" \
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
        if [ -n "${NEXTCLOUD_TRUSTED_DOMAINS:-}" ]; then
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
    else
        echo "No NEXTCLOUD_ADMIN_* set -> NextCloud setup wizard runs on first browser load."
    fi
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