#!/usr/bin/env bash
# One-time preparation: fetch the pinned engine + server sources, build the image, download
# the model. Safe to re-run: every step is skipped when its result already exists
# (FORCE=1 rebuilds the image). Needs docker, curl and tar — no git.
#
#   ./scripts/prepare.sh              # everything
#   ./scripts/prepare.sh image        # only sources + build the image (10-30 min)
#   ./scripts/prepare.sh model        # only download the model (~56 GB)
set -euo pipefail
cd "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")/.."
source scripts/config.sh

STEP="${1:-all}"
ENGINE_REPO="turboderp-org/exllamav3"
ENGINE_SHA="a36906ac13aca17accf596bdb91c90f9a456d945"
SERVER_REPO="theroyallab/tabbyAPI"
SERVER_SHA="5a9afb1620734c22aeb46af86cdd6642ea7fa970"

command -v docker >/dev/null 2>&1 || die "docker is not installed or not on PATH"
docker info >/dev/null 2>&1 || die "the docker daemon is not reachable (is Docker Desktop running?)"
command -v curl >/dev/null 2>&1 || die "curl is required to fetch the pinned sources"
command -v tar  >/dev/null 2>&1 || die "tar is required to unpack the pinned sources"

# Fetch a GitHub commit tarball into DIR, and record the revision so a re-run is a no-op.
fetch_pinned() { # repo, sha, dir
  local repo="$1" sha="$2" dir="$3" tmp
  if [ "${FORCE:-0}" != "1" ] && [ -f "$dir/.pinned-sha" ] && [ "$(cat "$dir/.pinned-sha")" = "$sha" ]; then
    printf '  %s already at %s\n' "$dir" "$(printf '%.8s' "$sha")"
    return 0
  fi
  tmpdir="$(mktemp -d)"
  tmp="$tmpdir/src.tar.gz"
  echo "  fetching $repo @ $(printf '%.8s' "$sha")"
  curl -fsSL "https://github.com/$repo/archive/$sha.tar.gz" -o "$tmp"
  rm -rf "$dir"
  mkdir -p "$dir"
  tar -xzf "$tmp" -C "$dir" --strip-components=1
  rm -rf "$tmpdir"
  printf '%s\n' "$sha" > "$dir/.pinned-sha"
}

build_image() {
  if [ "${FORCE:-0}" != "1" ] && docker image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "image $IMAGE already exists (FORCE=1 to rebuild)"
    return 0
  fi
  fetch_pinned "$ENGINE_REPO" "$ENGINE_SHA" "$ROOT/exllamav3"
  fetch_pinned "$SERVER_REPO" "$SERVER_SHA" "$ROOT/tabbyAPI"
  echo "building $IMAGE for $TORCH_CUDA_ARCH_LIST (first build compiles the CUDA extension: 10-30 min)"
  docker build \
    -f "$ROOT/docker/Dockerfile" \
    -t "$IMAGE" \
    --build-arg "TORCH_CUDA_ARCH_LIST=$TORCH_CUDA_ARCH_LIST" \
    --build-arg "MAX_JOBS=$MAX_JOBS" \
    "$ROOT"
}

download_model() {
  if model_ready; then
    echo "model already present at $MODELS_DIR/$MODEL_DIR_NAME"
    return 0
  fi
  mkdir -p "$MODELS_DIR"
  echo "downloading $MODEL_ID @ $MODEL_REV (~56 GB, 25 files) into $MODELS_DIR"
  docker run --rm \
    -v "$MODELS_DIR:/models" \
    -v "$HOME/.cache/huggingface:/hf" \
    -e HF_HOME=/hf \
    python:3.12-slim \
    bash -lc "pip install -q --no-cache-dir huggingface_hub && hf download $MODEL_ID --revision $MODEL_REV --local-dir /models/$MODEL_DIR_NAME"
  model_ready || die "download finished but $MODEL_DIR_NAME/model-00013-of-00013.safetensors is missing"
}

verify_model() {
  local dir="$MODELS_DIR/$MODEL_DIR_NAME" n
  n=$(ls "$dir"/model-*-of-00013.safetensors 2>/dev/null | wc -l | tr -d ' ')
  [ "$n" = "13" ] || die "expected 13 weight shards in $dir, found $n"
  du -sh "$dir" | awk '{ printf "model on disk: %s\n", $1 }'
}

case "$STEP" in
  image) build_image ;;
  model) download_model; verify_model ;;
  all)   build_image; download_model; verify_model ;;
  *)     die "usage: $0 [all|image|model]" ;;
esac

echo
echo "next: ./start.sh     (serves http://127.0.0.1:$PORT/v1, model id $MODEL_DIR_NAME)"
