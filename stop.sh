#!/usr/bin/env bash
# Stop and remove the Qwen4 serving container. The model and image are left alone.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")"
source scripts/config.sh

if docker ps -a --format '{{.Names}}' | grep -qx "$CONTAINER"; then
  docker stop "$CONTAINER" >/dev/null
  docker rm "$CONTAINER" >/dev/null
  echo "stopped and removed $CONTAINER"
else
  echo "$CONTAINER is not running"
fi
