#!/bin/sh
# Entrypoint for the Alpine MariaDB armv7 image (QNAP, 32 KB pages).
#
# Env (official-image compatible names):
#   MARIADB_ROOT_PASSWORD   root password set on first run (optional)
#   MARIADB_DATABASE        database created on first run
#   MARIADB_USER            user created on first run
#   MARIADB_PASSWORD        password for that user
#
# First run initializes the data directory, bootstraps root password and
# database/user via a temporary socket-only server, then starts the real
# server. Extra CMD args are ignored; flags are fixed here.
set -e

DATADIR="${MARIADB_DATADIR:-/var/lib/mysql}"
SOCK=/run/mysqld/mysqld.sock

mkdir -p "$DATADIR" /run/mysqld
chown -R mysql:mysql "$DATADIR" /run/mysqld 2>/dev/null || true

if [ ! -d "$DATADIR/mysql" ]; then
    echo "Initializing MariaDB data directory at $DATADIR ..."
    mariadb-install-db --user=mysql --datadir="$DATADIR" >/dev/null

    echo "Bootstrapping root password / database / user ..."
    mysqld --user=mysql --skip-networking --socket="$SOCK" &
    TEMP_PID=$!

    i=0
    until mariadb-admin --socket="$SOCK" ping --silent 2>/dev/null; do
        i=$((i + 1))
        if [ "$i" -ge 60 ]; then
            echo "ERROR: temporary server did not start within 60s." >&2
            exit 1
        fi
        sleep 1
    done

    SQL="FLUSH PRIVILEGES;"
    if [ -n "${MARIADB_ROOT_PASSWORD:-}" ]; then
        SQL="ALTER USER 'root'@'localhost' IDENTIFIED BY '${MARIADB_ROOT_PASSWORD}'; ${SQL}"
    fi
    if [ -n "${MARIADB_DATABASE:-}" ] && [ -n "${MARIADB_USER:-}" ] && [ -n "${MARIADB_PASSWORD:-}" ]; then
        SQL="CREATE DATABASE IF NOT EXISTS \`${MARIADB_DATABASE}\`;
             CREATE USER IF NOT EXISTS '${MARIADB_USER}'@'%' IDENTIFIED BY '${MARIADB_PASSWORD}';
             GRANT ALL PRIVILEGES ON \`${MARIADB_DATABASE}\`.* TO '${MARIADB_USER}'@'%';
             ${SQL}"
    fi
    mariadb --socket="$SOCK" -uroot ${MARIADB_ROOT_PASSWORD:+-p"${MARIADB_ROOT_PASSWORD}"} -e "$SQL"

    mariadb-admin --socket="$SOCK" -uroot ${MARIADB_ROOT_PASSWORD:+-p"${MARIADB_ROOT_PASSWORD}"} shutdown
    wait "$TEMP_PID" 2>/dev/null || true
    rm -f "$SOCK"
fi

exec mysqld --user=mysql --datadir="$DATADIR" --socket="$SOCK" --bind-address=0.0.0.0