#!/usr/bin/env bash
# Build the MariaDB armv7 image with buildx and push it to a registry.
#
# Usage:
#   ./build-and-push.sh [IMAGE_NAME] [TAG]
#   e.g.
#   REG=etzion ./build-and-push.sh mariadb-armv7 latest
#
# Prerequisites: same as ../nextcloud/build-and-push.sh (docker + buildx).
set -euo pipefail

IMAGE="${1:-mariadb-armv7}"
TAG="${2:-latest}"
REG="${REG:-}"                      # set to your Docker Hub user/org, e.g. etzion
if [ -z "${REG}" ]; then
  echo "REG is not set. Set it to your Docker Hub user, e.g."
  echo "  REG=etzion ./build-and-push.sh"
  echo "Without REG the image is only built locally (no push)."
fi
FULL="${REG:+${REG}/}${IMAGE}:${TAG}"

echo ">> Building ${FULL} (MariaDB, Alpine armv7) for linux/arm/v7"

docker buildx inspect qnap-armv7 >/dev/null 2>&1 \
  || docker buildx create --name qnap-armv7 --driver docker-container
docker buildx use qnap-armv7
docker buildx inspect --bootstrap >/dev/null

BUILD_ARGS=(
  --platform linux/arm/v7
)
[ -n "${REG}" ] && BUILD_ARGS+=( --push )

docker buildx build "${BUILD_ARGS[@]}" -t "${FULL}" .

echo ">> Done."
if [ -n "${REG}" ]; then
  echo ">> Pushed to ${FULL}"
  echo ">> Pull on the QNAP with:"
  echo "      system-docker pull ${REG}/${IMAGE}:${TAG}"
else
  echo ">> Built locally only. Push manually with:"
  echo "      docker buildx build --push --platform linux/arm/v7 -t ${FULL} ."
fi