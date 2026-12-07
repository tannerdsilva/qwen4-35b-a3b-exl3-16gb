#!/usr/bin/env bash
# Serve Qwen4-35B-A3B-EXL3-16GB (Mia-AiLab's EXL3 quant) with ExLlamaV3 + TabbyAPI in Docker.
#
# Usage: ./start.sh [restart] [-- extra args]
#   ./start.sh                     start with the profile in $PROFILE (default rtx5060-16gb)
#   ./start.sh restart             stop the container and start it again (after changing settings)
#   DRY_RUN=1 ./start.sh           print the docker command and every resolved path, change nothing
#   CONTEXT=16384 ./start.sh restart
#   PROFILE=dgx-spark ./start.sh   the DGX Spark profile (1M window, vision on, ngram in RAM)
#   VISION=1 ./start.sh restart    turn the vision tower on (needs the VRAM headroom: see docs/tuning-16gb.md)
#
# Settings come from the environment, ./.env, or the defaults in scripts/config.sh.
# Prepare a new machine with scripts/prepare.sh (it clones the pinned engine and server,
# builds the image, and downloads the model).
set -euo pipefail
cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")"
source scripts/config.sh
validate

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
case "${1:-start}" in
  help|-h|--help) usage; exit 0 ;;
  restart) shift ;;
  start|"") : ;;
  *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
esac

command -v docker >/dev/null 2>&1 || die "docker is not installed or not on PATH"
docker info >/dev/null 2>&1 || die "the docker daemon is not reachable (is Docker Desktop running?)"

CFG="$(effective_config)"
MODEL_PATH="$MODELS_DIR/$MODEL_DIR_NAME"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  die "image $IMAGE not built yet — run scripts/prepare.sh (or: docker build -f docker/Dockerfile -t $IMAGE .)"
fi
if ! model_ready; then
  die "model not found at $MODEL_PATH — run scripts/prepare.sh to download it (~56 GB)"
fi
if ! docker run --rm --gpus all --entrypoint nvidia-smi "$IMAGE" -L >/dev/null 2>&1; then
  die "the container cannot see a GPU. Check that the NVIDIA driver works and Docker has GPU support (--gpus all)."
fi

DOCKER_ARGS=(
  --name "$CONTAINER"
  --gpus all
  --shm-size 8g
  -p "$PORT:$API_PORT"
  -v "$MODELS_DIR:/models:ro"
  -v "$CFG:/opt/tabbyAPI/config.yml:ro"
  -v "$ROOT/profiles/sampler_overrides:/opt/tabbyAPI/sampler_overrides:ro"
  -e HF_HUB_OFFLINE=1
  -e TRANSFORMERS_OFFLINE=1
  -e PYTHONHASHSEED=0
)

printf 'image      %s\n' "$IMAGE"
printf 'container  %s\n' "$CONTAINER"
printf 'profile    %s\n' "$(resolve_profile)"
printf 'config     %s\n' "$CFG"
printf 'model      %s\n' "$MODEL_PATH"
printf 'api        http://127.0.0.1:%s/v1  (model id: %s)\n' "$PORT" "$MODEL_DIR_NAME"
printf 'command    docker run -d %s %s --host %s --port %s\n' \
  "${DOCKER_ARGS[*]}" "$IMAGE" "$API_HOST" "$API_PORT"

if [ "${DRY_RUN:-0}" = "1" ]; then
  echo "DRY_RUN=1: nothing started"
  exit 0
fi

docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
docker run -d "${DOCKER_ARGS[@]}" "$IMAGE" --host "$API_HOST" --port "$API_PORT" >/dev/null
echo "container started; waiting for the model to load (first load reads ~56 GB from disk)..."

ready=0
deadline=$(( $(date +%s) + WAIT_TIMEOUT ))
while [ "$(date +%s)" -lt "$deadline" ]; do
  if ! docker ps --format '{{.Names}}' | grep -qx "$CONTAINER"; then
    echo "container exited during load — last log lines:" >&2
    docker logs --tail 40 "$CONTAINER" >&2 || true
    exit 1
  fi
  if curl -s -m 3 "http://127.0.0.1:$PORT/v1/models" 2>/dev/null | grep -q '"data"'; then
    ready=1
    break
  fi
  sleep 3
done
[ "$ready" = 1 ] || { echo "timed out after ${WAIT_TIMEOUT}s waiting for the API" >&2; docker logs --tail 40 "$CONTAINER" >&2; exit 1; }

echo "API is up. Smoke test (thinking off, 24-token answer):"
curl -s -m 600 "http://127.0.0.1:$PORT/v1/chat/completions" \
  -H 'Content-Type: application/json' \
  -d "{\"model\":\"$MODEL_DIR_NAME\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with exactly: qwen4 ready\"}],\"max_tokens\":24,\"temperature\":0,\"reasoning_effort\":\"off\"}" \
  | sed -e 's/.*"content":"\([^"]*\)".*/  reply: \1/' -e 't' -e 'd'
echo
echo "ready: http://127.0.0.1:$PORT/v1   (stop with ./stop.sh, logs with docker logs -f $CONTAINER)"
