#!/usr/bin/env sh
# Builds the Atrium image here and loads it on a server over SSH, for
# docker-compose.prebuilt.yml. No registry involved.
#
#   tool/ship_image.sh <ssh-host>
#
# Then redeploy in Coolify (or `docker compose -f docker-compose.prebuilt.yml
# up -d` on the server). The server must have the same CPU architecture,
# or pass PLATFORM=linux/arm64 (needs docker buildx).
set -eu
host="${1:?usage: tool/ship_image.sh <ssh-host>}"
cd "$(dirname "$0")/.."
if [ -n "${PLATFORM:-}" ]; then
  docker buildx build --platform "$PLATFORM" --load -t atrium:local .
else
  docker build -t atrium:local .
fi
docker save atrium:local | gzip -1 | ssh "$host" 'gunzip | docker load'
echo "Loaded atrium:local on $host. Redeploy to use it."
