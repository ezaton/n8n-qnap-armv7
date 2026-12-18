#!/bin/sh
# Entrypoint for the Ubuntu 22.04 jammy MariaDB armv7 image (QNAP, 32 KB pages).
#
# Env (official-image compatible names):
#   MARIADB_ROOT_PASSWORD   root password set on first run (optional)
#   MARIADB_DATABASE        database created on first run
#   MARIADB_USER            user created on first run
#   MARIADB_PASSWORD        password for that user
#
# First run initializes the data directory, bootstraps the database/user via
# a temporary socket-only server, then optionally sets the root password,
# then starts the real server. Extra CMD args are ignored; flags are fixed.
#
# Uses the modern MariaDB binary names (mariadbd / mariadb-install-db /
# mariadb-admin / mariadb). The mysqld/mysql/mysqladmin names exist as
# compatibility symlinks, but we call the mariadb* ones explicitly.
set -e

DATADIR="${MARIADB_DATADIR:-/var/lib/mysql}"
SOCK=/run/mysqld/mysqld.sock

mkdir -p "$DATADIR" /run/mysqld
chown -R mysql:mysql "$DATADIR" /run/mysqld 2>/dev/null || true

# Escape single quotes for safe embedding inside SQL string literals.
sql_escape() { printf '%s' "$1" | sed "s/'/''/g"; }

if [ ! -d "$DATADIR/mysql" ]; then
    echo "Initializing MariaDB data directory at $DATADIR ..."
    mariadb-install-db --user=mysql --datadir="$DATADIR" >/dev/null

    echo "Bootstrapping database / user ..."
    mariadbd --user=mysql --skip-networking --socket="$SOCK" &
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

    # CRITICAL step: database + user creation. Fresh install, so socket
    # root auth needs no password. A failure here aborts first-run init.
    if [ -n "${MARIADB_DATABASE:-}" ] && [ -n "${MARIADB_USER:-}" ] && [ -n "${MARIADB_PASSWORD:-}" ]; then
        safe_pw=$(sql_escape "$MARIADB_PASSWORD")
        mariadb --socket="$SOCK" -uroot -e "
            CREATE DATABASE IF NOT EXISTS \`${MARIADB_DATABASE}\`;
            CREATE USER IF NOT EXISTS '${MARIADB_USER}'@'%' IDENTIFIED BY '${safe_pw}';
            GRANT ALL PRIVILEGES ON \`${MARIADB_DATABASE}\`.* TO '${MARIADB_USER}'@'%';
            FLUSH PRIVILEGES;"
        echo "Database '${MARIADB_DATABASE}' and user '${MARIADB_USER}' ready."
    fi

    # OPTIONAL step: root password. Best-effort and multi-auth: root keeps
    # unix_socket authentication, so local socket logins (including the
    # compose healthcheck 'mariadb-admin ping') keep working passwordless.
    # A failure here is logged but never aborts first-run initialization.
    if [ -n "${MARIADB_ROOT_PASSWORD:-}" ]; then
        safe_root_pw=$(sql_escape "$MARIADB_ROOT_PASSWORD")
        if mariadb --socket="$SOCK" -uroot -e "
            ALTER USER 'root'@'localhost'
              IDENTIFIED VIA unix_socket OR mysql_native_password USING PASSWORD('${safe_root_pw}');
            FLUSH PRIVILEGES;"; then
            echo "Root password set (unix_socket OR password auth)."
        else
            echo "WARNING: failed to set root password; continuing with socket auth." >&2
        fi
    fi

    mariadb-admin --socket="$SOCK" shutdown
    wait "$TEMP_PID" 2>/dev/null || true
    rm -f "$SOCK"
fi

exec mariadbd --user=mysql --datadir="$DATADIR" --socket="$SOCK" --bind-address=0.0.0.0