# =============================================================================
# nextcloud-base-armv7 — PHP 8.3 + extensions + nginx on Alpine 3.17 (armv7)
# -----------------------------------------------------------------------------
# This is the SLOW-to-build part: PHP extension compilation under QEMU
# emulation takes ~30 min. It changes only when the PHP/Alpine base changes,
# so we build it rarely and cache it. The app image (../Dockerfile) is just
# FROM this base + the NextCloud tarball download (minutes).
#
# Build (context is nextcloud/, so nginx.conf is available):
#   docker buildx build -f nextcloud/base/Dockerfile ./nextcloud \
#     --platform linux/arm/v7 --push -t etzion/nextcloud-base-armv7:latest
#
# ⚠️ PINNED TO alpine 3.17: on the tested QNAP, binaries from Alpine >= 3.18
# segfault instantly (error 139, no logs) while 3.16/3.17 run fine. Do NOT
# bump to plain php:8.3-fpm-alpine (tracks the newest Alpine) without
# re-testing on the NAS. See ../README.md "Alpine version ceiling".
# =============================================================================
FROM php:8.3-fpm-alpine3.17

# ---- system packages --------------------------------------------------------
# nginx (web server), sqlite-libs (NextCloud default DB, no separate DB box),
# curl (release download at container start / health checks),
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
# NOTE: no php83-dev here — Alpine 3.17 has no php83 packages (php83 arrived
# in Alpine 3.19). It is not needed: docker-php-ext-install compiles the
# extensions against the PHP source bundled in the official php image
# (/usr/src/php), which provides phpize + headers itself.
RUN apk add --no-cache --virtual .build-deps \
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
    printf 'fastcgi_param  SCRIPT_FILENAME    $document_root$fastcgi_script_name;\nfastcgi_param  QUERY_STRING       $query_string;\nfastcgi_param  REQUEST_METHOD     $request_method;\nfastcgi_param  CONTENT_TYPE     $content_type;\nfastcgi_param  CONTENT_LENGTH     $content_length;\nfastcgi_param  SCRIPT_NAME        $fastcgi_script_name;\nfastcgi_param  REQUEST_URI        $request_uri;\nfastcgi_param  DOCUMENT_URI       $document_uri;\nfastcgi_param  DOCUMENT_ROOT      $document_root;\nfastcgi_param  SERVER_PROTOCOL    $server_protocol;\nfastcgi_param  REQUEST_SCHEME     $scheme;\nfastcgi_param  HTTPS              $https if_not_empty;\nfastcgi_param  GATEWAY_INTERFACE  CGI/1.1;\nfastcgi_param  REMOTE_ADDR        $remote_addr;\nfastcgi_param  REMOTE_PORT        $remote_port;\nfastcgi_param  SERVER_ADDR        $server_addr;\nfastcgi_param  SERVER_PORT        $server_port;\nfastcgi_param  SERVER_NAME        $server_name;\nfastcgi_param  REDIRECT_STATUS    200;\n' > /etc/nginx/fastcgi_params