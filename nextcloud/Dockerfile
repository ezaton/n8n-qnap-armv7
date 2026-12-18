# =============================================================================
# NextCloud for QNAP armv7 NAS (32 KB kernel page size)
# -----------------------------------------------------------------------------
# QNAP Container Station (TS-231P3 / AL314, kernel 4.2.8, armv7) uses a 32 KB
# kernel page size. Debian/glibc armhf libraries are 4 KB aligned and the kernel
# refuses to load them:
#
#     sh: error while loading shared libraries: libc.so.6:
#         ELF load command address/offset not page-aligned
#
# Alpine / musl images DO load. This image is therefore built on Alpine/musl
# so it runs on the QNAP. Build for linux/arm/v7 with buildx (see
# build-and-push.sh).
#
# ⚠️ PINNED TO alpine 3.17: on the tested QNAP, binaries from Alpine >= 3.18
# segfault instantly (error 139, no logs) while 3.16/3.17 run fine. Do NOT
# bump to plain php:8.3-fpm-alpine (tracks the newest Alpine) without
# re-testing on the NAS.
# =============================================================================
FROM php:8.3-fpm-alpine3.17

# ---- build-time arguments ---------------------------------------------------
ARG NEXTCLOUD_VERSION=35.0.3
ARG NEXTCLOUD_URL="https://download.nextcloud.com/server/releases/nextcloud-${NEXTCLOUD_VERSION}.tar.bz2"
ARG TZ=UTC
ENV TZ=${TZ}

# ---- system packages --------------------------------------------------------
# nginx (web server), sqlite-libs (NextCloud default DB, no separate DB box),
# su-exec (drop privileges), shadow (adduser/addgroup).
RUN apk add --no-cache \
        nginx \
        sqlite-libs \
        curl \
        gzip \
        bzip2 \
        ca-certificates \
        su-exec \
        shadow

# ---- PHP extensions NextCloud requires --------------------------------------
# Install dev libs needed to COMPILE some extensions, remove them afterwards.
RUN apk add --no-cache --virtual .build-deps \
        php83-dev \
        g++ \
        make \
        freetype-dev \
        libpng-dev \
        libjpeg-turbo-dev \
        libwebp-dev \
        icu-dev \
        libzip-dev \
    && docker-php-ext-install \
        bz2 \
        gd \
        intl \
        zip \
        bcmath \
        mysqli \
        pdo_mysql \
    && apk del .build-deps

# ---- PHP runtime tuning -----------------------------------------------------
RUN { \
      echo 'memory_limit=512M'; \
      echo 'upload_max_filesize=16G'; \
      echo 'post_max_size=16G'; \
      echo 'max_execution_time=600'; \
      echo 'max_input_time=600'; \
      echo 'date.timezone=UTC'; \
      echo 'cgi.fix_pathinfo=0'; \
    } >> /usr/local/etc/php/php.ini-production && \
    cp /usr/local/etc/php/php.ini-production /usr/local/etc/php/php.ini

# php-fpm pool: listen on localhost:9000, run as www-data (matches nginx below)
RUN cat > /usr/local/etc/php-fpm.d/www.conf <<'EOF'
[www]
listen = 127.0.0.1:9000
user = www-data
group = www-data
pm = dynamic
pm.max_children = 50
pm.start_servers = 5
pm.min_spare_servers = 5
pm.max_spare_servers = 35
pm.max_requests = 500
EOF

# ---- nginx ------------------------------------------------------------------
COPY nginx.conf /etc/nginx/nginx.conf
RUN test -f /etc/nginx/fastcgi_params && true || \
    printf 'fastcgi_param  SCRIPT_FILENAME    $document_root$fastcgi_script_name;\nfastcgi_param  QUERY_STRING       $query_string;\nfastcgi_param  REQUEST_METHOD     $request_method;\nfastcgi_param  CONTENT_TYPE       $content_type;\nfastcgi_param  CONTENT_LENGTH     $content_length;\nfastcgi_param  SCRIPT_NAME        $fastcgi_script_name;\nfastcgi_param  REQUEST_URI        $request_uri;\nfastcgi_param  DOCUMENT_URI       $document_uri;\nfastcgi_param  DOCUMENT_ROOT      $document_root;\nfastcgi_param  SERVER_PROTOCOL    $server_protocol;\nfastcgi_param  REQUEST_SCHEME     $scheme;\nfastcgi_param  HTTPS              $https if_not_empty;\nfastcgi_param  GATEWAY_INTERFACE  CGI/1.1;\nfastcgi_param  REMOTE_ADDR        $remote_addr;\nfastcgi_param  REMOTE_PORT        $remote_port;\nfastcgi_param  SERVER_ADDR        $server_addr;\nfastcgi_param  SERVER_PORT        $server_port;\nfastcgi_param  SERVER_NAME        $server_name;\nfastcgi_param  REDIRECT_STATUS    200;\n' > /etc/nginx/fastcgi_params

# ---- NextCloud application --------------------------------------------------
RUN mkdir -p /var/www/nextcloud

# Download the latest release of the selected major series.
# To pin a specific release, override with:
#   --build-arg NEXTCLOUD_VERSION=35.0.3   (downloads nextcloud-35.0.3.tar.bz2)
RUN curl -fL "${NEXTCLOUD_URL}" -o /tmp/nc.tar.gz && \
    tar -xjf /tmp/nc.tar.gz -C /var/www/nextcloud --strip-components=1 && \
    rm -f /tmp/nc.tar.gz

# run as www-data with a persistent data volume
RUN mkdir -p /var/www/nextcloud/data ; \
    chown -R www-data:www-data /var/www/nextcloud
WORKDIR /var/www/nextcloud

# ---- entrypoint -------------------------------------------------------------
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 80

ENTRYPOINT ["/entrypoint.sh"]
CMD ["nginx", "-g", "daemon off;"]
