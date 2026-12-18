# syntax=docker/dockerfile:1
# =============================================================================
# MariaDB on Debian trixie (armv7 / armhf).
# -----------------------------------------------------------------------------
# The official library/mariadb image publishes NO linux/arm/v7 manifest (and no
# alpine variants), so we build our own. Debian trixie binaries are 64 KB-aligned
# (measured SAFE on the QNAP 32 KB-page kernel) and supported until 2028
# (+ LTS 2030). trixie ships MariaDB 11.8, which NextCloud supports.
#
# No existing trixie-based MariaDB armv7 image was found on Docker Hub, so this
# is built fresh here.
#
# SECURITY UPDATES: rebuilt periodically (weekly CI) via apt, pulling the newest
# security-patched MariaDB packages. No version pins.
#
# Build (context = mariadb-debian/):
#   docker buildx build --platform linux/arm/v7 \
#     -t etzion/mariadb-debian-armv7:latest .
# =============================================================================
FROM --platform=linux/arm/v7 debian:trixie

ENV DEBIAN_FRONTEND=noninteractive

# Bump / pass --build-arg CACHEBUST=$(date +%s) to force the apt layer to rerun
# and pick up fresh security updates on rebuild.
ARG CACHEBUST=0

RUN echo "cachebust=${CACHEBUST}" \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        mariadb-server \
        mariadb-client \
        tzdata \
    && rm -rf /var/lib/apt/lists/*

# The mariadb-server package normally creates the `mysql` system user; guard
# anyway (useradd/groupadd are present in the trixie base image).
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