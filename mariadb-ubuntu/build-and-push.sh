#!/usr/bin/env bash
# Build the Ubuntu 22.04 jammy MariaDB armv7 image and push it.
#
# Usage:
#   REG=etzion ./build-and-push.sh [IMAGE_NAME] [TAG]
#   e.g. REG=etzion ./build-and-push.sh mariadb-ubuntu-armv7 latest
#
# CACHEBUST forces the apt layer to re-run (fresh security updates) even with a
# warm build cache.
set -euo pipefail

IMAGE="${1:-mariadb-ubuntu-armv7}"
TAG="${2:-latest}"
REG="${REG:-}"                      # set to your Docker Hub user/org, e.g. etzion
CACHEBUST="${CACHEBUST:-$(date +%s)}"

if [ -z "${REG}" ]; then
  echo "REG is not set. Set it to your Docker Hub user, e.g."
  echo "  REG=etzion ./build-and-push.sh"
  echo "Without REG the image is only built locally (no push)."
fi
FULL="${REG:+${REG}/}${IMAGE}:${TAG}"

echo ">> Building ${FULL} (MariaDB, Ubuntu 22.04 jammy armv7) for linux/arm/v7"

docker buildx inspect qnap-armv7 >/dev/null 2>&1 \
  || docker buildx create --name qnap-armv7 --driver docker-container
docker buildx use qnap-armv7
docker buildx inspect --bootstrap >/dev/null

BUILD_ARGS=( --platform linux/arm/v7 )
[ -n "${REG}" ] && BUILD_ARGS+=( --push )

docker buildx build "${BUILD_ARGS[@]}" \
  --build-arg CACHEBUST="${CACHEBUST}" \
  -t "${FULL}" .

echo ">> Done."
if [ -n "${REG}" ]; then
  echo ">> Pushed to ${FULL}"
  echo ">> Pull on the QNAP with:"
  echo "      system-docker pull ${REG}/${IMAGE}:${TAG}"
else
  echo ">> Built locally only. Push manually with:"
  echo "      docker buildx build --push --platform linux/arm/v7 -t ${FULL} ."
fi