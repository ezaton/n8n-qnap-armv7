#!/bin/sh
# Entrypoint for the Alpine NextCloud image (run under /bin/sh = busybox ash).
# Starts php-fpm (as a daemon) then execs nginx in the foreground.
#
# Optional unattended setup (skipped if NextCloud config already exists):
#   NEXTCLOUD_ADMIN_USER      admin username
#   NEXTCLOUD_ADMIN_PASSWORD  admin password
#   NEXTCLOUD_TRUSTED_DOMAINS comma-separated hostnames/IPs
#   Uses SQLite (default). Set DB_TYPE=mysql (or mariadb) plus MYSQL_HOST /
#   MYSQL_DATABASE / MYSQL_USER / MYSQL_PASSWORD for an external MariaDB
#   backend (see docker-compose.yml).
set -e

# Phase logging: makes startup diagnosable even when the container dies
# (an "error 139 with no logs" run will at least show how far it got).
echo "[nc-entrypoint] $(date -u '+%Y-%m-%d %H:%M:%S') starting (arch: $(uname -m), pid $$)"
trap 'rc=$?; if [ "$rc" -ne 0 ]; then echo "[nc-entrypoint] FAILED with exit code $rc at phase marker above" >&2; fi' EXIT

NC_ROOT=/var/www/nextcloud
DATA_DIR="${NC_ROOT}/data"

# Ensure data dir is writable by www-data
if [ -d "${DATA_DIR}" ]; then
    echo "[nc-entrypoint] fixing data dir ownership..."
    chown -R www-data:www-data "${DATA_DIR}" 2>/dev/null || true
fi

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

            echo "Waiting for MySQL/MariaDB at ${MYSQL_HOST}..."
            i=0
            until su-exec www-data php -r '
                $c = @new mysqli(getenv("MYSQL_HOST"), getenv("MYSQL_USER"), getenv("MYSQL_PASSWORD"));
                exit($c && !$c->connect_error ? 0 : 1);
            ' 2>/dev/null; do
                i=$((i + 1))
                if [ "$i" -ge 60 ]; then
                    echo "ERROR: MySQL/MariaDB at ${MYSQL_HOST} not reachable after 120s." >&2
                    exit 1
                fi
                sleep 2
            done

            echo "Running unattended NextCloud install as '${NEXTCLOUD_ADMIN_USER}' (MariaDB backend)..."
            su-exec www-data php occ maintenance:install \
                --database mysql \
                --database-name "${MYSQL_DATABASE}" \
                --database-user "${MYSQL_USER}" \
                --database-password "${MYSQL_PASSWORD}" \
                --database-host "${MYSQL_HOST}" \
                --admin-user "${NEXTCLOUD_ADMIN_USER}" \
                --admin-pass "${NEXTCLOUD_ADMIN_PASSWORD}" \
                --data-dir "${DATA_DIR}" 2>&1 || true
        else
            echo "Running unattended NextCloud install as '${NEXTCLOUD_ADMIN_USER}'..."
            su-exec www-data php occ maintenance:install \
                --database sqlite \
                --database-name nextcloud \
                --admin-user "${NEXTCLOUD_ADMIN_USER}" \
                --admin-pass "${NEXTCLOUD_ADMIN_PASSWORD}" \
                --data-dir "${DATA_DIR}" 2>&1 || true
        fi
        if [ -n "${NEXTCLOUD_TRUSTED_DOMAINS:-}" ]; then
            n=0
            OLDIFS="$IFS"; IFS=','
            for d in ${NEXTCLOUD_TRUSTED_DOMAINS}; do
                su-exec www-data php occ config:system:set trusted_domains "${n}" \
                    --value "${d}" 2>/dev/null || true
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
    INST_VER=$(su-exec www-data php occ status 2>/dev/null | awk -F': ' '/version:/ {print $2; exit}')
    if [ -n "${CODE_VER}" ] && [ -n "${INST_VER}" ] && [ "${CODE_VER}" != "${INST_VER}" ]; then
        echo "[nc-entrypoint] upgrading NextCloud ${INST_VER} -> ${CODE_VER}..."
        if [ "${DB_TYPE:-sqlite}" = "mysql" ] || [ "${DB_TYPE:-sqlite}" = "mariadb" ]; then
            i=0
            until su-exec www-data php -r '
                $c = @new mysqli(getenv("MYSQL_HOST"), getenv("MYSQL_USER"), getenv("MYSQL_PASSWORD"));
                exit($c && !$c->connect_error ? 0 : 1);
            ' 2>/dev/null; do
                i=$((i + 1)); [ "$i" -ge 60 ] && { echo "ERROR: DB not reachable for upgrade." >&2; break; }
                sleep 2
            done
        fi
        su-exec www-data php occ maintenance:mode --on 2>/dev/null || true
        su-exec www-data php occ upgrade --no-interaction 2>&1 \
            || echo "[nc-entrypoint] WARN: occ upgrade failed (continuing)" >&2
        su-exec www-data php occ maintenance:mode --off 2>/dev/null || true
        echo "[nc-entrypoint] upgrade step done."
    fi
fi

# Start php-fpm as a daemon, then run nginx in the foreground
echo "[nc-entrypoint] starting php-fpm + nginx..."
php-fpm || /usr/local/sbin/php-fpm
exec nginx -g 'daemon off;'
