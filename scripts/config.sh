#!/usr/bin/env bash
# Settings for the Qwen4-35B-A3B-EXL3-16GB recipe. Sourced by start.sh, stop.sh and the
# scripts/ helpers. Precedence: environment variable > ./.env > the default below.
#
# Keep this file bash 3.2 compatible (macOS default): indexed arrays and case only.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -f "$ROOT/.env" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$ROOT/.env"
  set +a
fi

# Image and container names
IMAGE="${IMAGE:-qwen4-exl3:cu13}"
CONTAINER="${CONTAINER:-qwen4-exl3-16gb}"

# Host port the OpenAI API is published on
PORT="${PORT:-5000}"

# Serving profile: rtx5060-16gb (16 GB cards) | dgx-spark (GB10, 1M window) | a path to a .yml
PROFILE="${PROFILE:-rtx5060-16gb}"

# Model location and identity
MODELS_DIR="${MODELS_DIR:-$ROOT/models}"
MODEL_ID="Mia-AiLab/Qwen4-35B-A3B-EXL3-16GB"
MODEL_REV="550992c508ec102309bb4e80b0c2bc3053c1a780"
MODEL_DIR_NAME="Qwen4-35B-A3B-EXL3-16GB"

# Engine build targets: 12.0 = RTX 50-series / RTX PRO 6000 Blackwell, 12.1 = DGX Spark GB10
TORCH_CUDA_ARCH_LIST="${TORCH_CUDA_ARCH_LIST:-12.0;12.1}"
MAX_JOBS="${MAX_JOBS:-8}"

# Bind inside the container. Keep 0.0.0.0: the launcher publishes the port with -p, and Docker
# forwards to the container over IPv4. ("::" binds IPv6-only here, which refuses Docker's
# forwarder and 127.0.0.1; use it only if you switch the container to --network host and reach
# it over an IPv6 address directly.)
API_HOST="${API_HOST:-0.0.0.0}"
API_PORT="${API_PORT:-5000}"

# Optional overrides applied on top of the profile at launch (empty = ship the profile as-is)
CONTEXT="${CONTEXT:-}"   # e.g. 16384 | 32768 | 65536 — sets max_seq_len and cache_size
VISION="${VISION:-}"     # 1 | 0 — sets model.vision

# Seconds to wait for the model to load before giving up
WAIT_TIMEOUT="${WAIT_TIMEOUT:-1800}"

die() { echo "error: $*" >&2; exit 1; }

resolve_profile() {
  case "$PROFILE" in
    */*|*.yml) printf '%s\n' "$PROFILE" ;;
    *)         printf '%s\n' "$ROOT/profiles/$PROFILE.yml" ;;
  esac
}

validate() {
  case "$PORT" in ''|*[!0-9]*) die "PORT must be a number, not '$PORT'" ;; esac
  case "$API_PORT" in ''|*[!0-9]*) die "API_PORT must be a number, not '$API_PORT'" ;; esac
  if [ -n "$CONTEXT" ]; then
    case "$CONTEXT" in ''|*[!0-9]*) die "CONTEXT must be a number, not '$CONTEXT'" ;; esac
    [ $((CONTEXT % 256)) -eq 0 ] || die "CONTEXT must be a multiple of 256, not $CONTEXT"
    [ "$CONTEXT" -le 1048576 ] || die "CONTEXT is at most 1048576 (the model's native window), not $CONTEXT"
  fi
  if [ -n "$VISION" ]; then
    case "$VISION" in 0|1|true|false) : ;; *) die "VISION must be 0 or 1, not '$VISION'" ;; esac
  fi
}

# Echo the config file to mount: the profile itself, or a copy with CONTEXT/VISION applied.
effective_config() {
  local base out
  base="$(resolve_profile)"
  [ -f "$base" ] || die "profile not found: $base (looked for profiles/$PROFILE.yml)"
  if [ -z "$CONTEXT" ] && [ -z "$VISION" ]; then
    printf '%s\n' "$base"
    return 0
  fi
  mkdir -p "$ROOT/.state"
  out="$ROOT/.state/config.effective.yml"
  cp "$base" "$out"
  if [ -n "$CONTEXT" ]; then
    awk -v c="$CONTEXT" '
      /^[[:space:]]*max_seq_len:/ { print "  max_seq_len: " c; next }
      /^[[:space:]]*cache_size:/  { print "  cache_size: " c;  next }
      { print }' "$out" > "$out.tmp" && mv "$out.tmp" "$out"
  fi
  if [ -n "$VISION" ]; then
    case "$VISION" in
      1|true)  v=true  ;;
      *)       v=false ;;
    esac
    awk -v v="$v" '/^[[:space:]]*vision:/ { print "  vision: " v; next } { print }' \
      "$out" > "$out.tmp" && mv "$out.tmp" "$out"
  fi
  printf '%s\n' "$out"
}

model_ready() {
  [ -f "$MODELS_DIR/$MODEL_DIR_NAME/model-00013-of-00013.safetensors" ]
}
