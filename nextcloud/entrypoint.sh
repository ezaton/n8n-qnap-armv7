#!/bin/sh
# Entrypoint for the Alpine NextCloud image (run under /bin/sh = busybox ash).
# Starts php-fpm (as a daemon) then execs nginx in the foreground.
#
# Optional unattended setup (skipped if NextCloud config already exists):
#   NEXTCLOUD_ADMIN_USER      admin username
#   NEXTCLOUD_ADMIN_PASSWORD  admin password
#   NEXTCLOUD_TRUSTED_DOMAINS comma-separated hostnames/IPs
#   Uses SQLite (default) unless you wire up a DB in docker-compose.
set -e

NC_ROOT=/var/www/nextcloud
DATA_DIR="${NC_ROOT}/data"

# Ensure data dir is writable by www-data
if [ -d "${DATA_DIR}" ]; then
    chown -R www-data:www-data "${DATA_DIR}" 2>/dev/null || true
fi

# Optional unattended first-run install
if [ ! -f "${NC_ROOT}/config/config.php" ]; then
    if [ -n "${NEXTCLOUD_ADMIN_USER:-}" ] && [ -n "${NEXTCLOUD_ADMIN_PASSWORD:-}" ]; then
        echo "Running unattended NextCloud install as '${NEXTCLOUD_ADMIN_USER}'..."
        su-exec www-data php occ maintenance:install \
            --database sqlite \
            --database-name nextcloud \
            --admin-user "${NEXTCLOUD_ADMIN_USER}" \
            --admin-pass "${NEXTCLOUD_ADMIN_PASSWORD}" \
            --data-dir "${DATA_DIR}" 2>&1 || true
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

# Start php-fpm as a daemon, then run nginx in the foreground
php-fpm || /usr/local/sbin/php-fpm
exec nginx -g 'daemon off;'
