# =============================================================================
# MariaDB for QNAP armv7 NAS (32 KB kernel page size)
# -----------------------------------------------------------------------------
# The official library/mariadb image CANNOT run on TS-x31P3/AL314 NAS:
#   - it publishes no linux/arm/v7 manifest (only amd64/arm64/ppc64le/s390x)
#   - its -alpine variants no longer exist on Docker Hub
# On ARMv7 it fails to pull or crashes instantly (error 139, no logs).
#
# This image builds MariaDB from Alpine's armv7 packages (musl, which
# loads fine on these kernels) with buildx, mirroring the nextcloud/
# approach. Push as e.g. <hubuser>/mariadb-armv7:latest.
#
# ⚠️ PINNED TO alpine 3.17: on the tested QNAP, binaries from Alpine >= 3.18
# segfault instantly (error 139, no logs) while 3.16/3.17 run fine. Alpine
# 3.17 ships MariaDB 10.11 (supported by NextCloud).
# =============================================================================
FROM --platform=linux/arm/v7 alpine:3.17

RUN apk add --no-cache mariadb mariadb-client tzdata

# Ensure the mysql system user/group exists (Alpine packages don't create it)
RUN getent group mysql >/dev/null 2>&1 || addgroup -S mysql; \
    getent passwd mysql >/dev/null 2>&1 || \
        adduser -S -D -H -h /var/lib/mysql -s /sbin/nologin -G mysql mysql

RUN mkdir -p /var/lib/mysql /run/mysqld \
    && chown -R mysql:mysql /var/lib/mysql /run/mysqld

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENV MARIADB_DATADIR=/var/lib/mysql

EXPOSE 3306
VOLUME ["/var/lib/mysql"]

ENTRYPOINT ["/entrypoint.sh"]
CMD ["mysqld"]