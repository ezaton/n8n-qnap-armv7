# syntax=docker/dockerfile:1
# =============================================================================
# MariaDB on Ubuntu 22.04 "jammy" (armv7 / armhf).
# -----------------------------------------------------------------------------
# The official library/mariadb image publishes NO linux/arm/v7 manifest, so we
# build our own. ubuntu:22.04 was measured exhaustively for the QNAP 32 KB-page
# kernel constraint: 732 ELFs in the base image and 98/98 packages in the
# MariaDB 10.6 closure are 64 KB-aligned (0 broken). Debian trixie, by
# contrast, ships broken carryover binaries (libaio1t64 -> mariadbd,
# libreadline8t64 -> client, libacl1 -> sed/...) and is rejected.
#
# jammy ships MariaDB 10.6 (1:10.6.7-2ubuntu1, universe component) with the
# modern binary names (mariadbd / mariadb-install-db / mariadb-admin / mariadb),
# so the shared entrypoint works unchanged. NextCloud 35 supports MariaDB 10.6.
#
# SECURITY UPDATES: rebuilt periodically (weekly CI) via apt, pulling the newest
# security-patched MariaDB packages from jammy / jammy-security / jammy-updates.
# No version pins.
#
# Build (context = mariadb-ubuntu/):
#   docker buildx build --platform linux/arm/v7 \
#     -t etzion/mariadb-ubuntu-armv7:latest .
# =============================================================================
FROM --platform=linux/arm/v7 ubuntu:22.04

ENV DEBIAN_FRONTEND=noninteractive

# Bump / pass --build-arg CACHEBUST=$(date +%s) to force the apt layer to rerun
# and pick up fresh security updates on rebuild.
ARG CACHEBUST=0

# mariadb-server-10.6 / mariadb-client-10.6 live in 'universe' on jammy;
# ubuntu:22.04's sources.list enables main+universe by default.
RUN echo "cachebust=${CACHEBUST}" \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        mariadb-server-10.6 \
        mariadb-client-10.6 \
        tzdata \
    && rm -rf /var/lib/apt/lists/*

# The mariadb-server package normally creates the `mysql` system user; guard
# anyway (id/useradd/groupadd are present in the ubuntu base image).
RUN id mysql >/dev/null 2>&1 \
    || ( groupadd -r mysql \
         && useradd -r -g mysql -s /usr/sbin/nologin -d /var/lib/mysql mysql )

RUN mkdir -p /var/lib/mysql /run/mysqld \
    && chown -R mysql:mysql /var/lib/mysql /run/mysqld

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENV MARIADB_DATADIR=/var/lib/mysql

EXPOSE 3306
VOLUME ["/var/lib/mysql"]

ENTRYPOINT ["/entrypoint.sh"]
CMD ["mariadbd"]