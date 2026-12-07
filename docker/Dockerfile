# Qwen4-35B-A3B-EXL3-16GB — serving recipe (Docker) for 16 GB NVIDIA cards and DGX Spark
#
# Runs Mia-AiLab's EXL3 quant of Qwen4-35B-A3B through ExLlamaV3 + TabbyAPI. The pack is
# EXL3-encoded everywhere, including the GatedResidual hyper-connection projections, so the
# engine must be exllamav3 at a revision that can load them; upstream publishes no aarch64
# wheels and the release wheels predate that support, so the extension is built here from
# source for the target architecture.
#
# Build (both Blackwell targets, one image):
#   docker build -f docker/Dockerfile -t qwen4-exl3:cu13 . \
#     --build-arg TORCH_CUDA_ARCH_LIST="12.0;12.1"
#   # 12.0 = RTX 50-series / RTX PRO 6000 Blackwell (sm_120)
#   # 12.1 = DGX Spark GB10 (sm_121)
#
# Base: NGC PyTorch 26.07 — torch 2.13.0a0+cu13.3, CUDA 13.3 nvcc (compute_121 listed),
# triton 3.7.1, Python 3.12. Using it avoids a multi-GB torch install and gives the exact
# toolchain the recipe was validated with.
FROM nvcr.io/nvidia/pytorch:26.07-py3

ARG TORCH_CUDA_ARCH_LIST="12.0;12.1"
ARG MAX_JOBS=8

ENV DEBIAN_FRONTEND=noninteractive \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONUNBUFFERED=1

RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*

# 1) Engine — exllamav3 dev @ a36906ac (2026-12-07).
#    dev, not master: this checkpoint EXL3-quantizes the hyper-connection projections
#    (input_mix_weight_{down,up}.{mcg,suh,svh,trellis}, with no .weight), and the loader
#    fallback for that landed in e7a1cc16 on dev. master reads only .weight and fails the load.
COPY exllamav3 /opt/exllamav3
RUN cd /opt/exllamav3 \
 && TORCH_CUDA_ARCH_LIST="${TORCH_CUDA_ARCH_LIST}" MAX_JOBS="${MAX_JOBS}" \
    pip install --no-build-isolation .

# 2) Server — TabbyAPI @ 5a9afb16 (2026-12-04), the official ExLlama OpenAI-compatible API.
#    torch stays the base image's build. uvloop is installed explicitly: main.py imports it
#    unconditionally on Linux while pyproject declares it for x86_64 only, so an arm64 image
#    would otherwise die at startup with ModuleNotFoundError: No module named 'uvloop'.
COPY tabbyAPI /opt/tabbyAPI
RUN cd /opt/tabbyAPI && pip install . && pip install uvloop

WORKDIR /opt/tabbyAPI
EXPOSE 5000

# Defaults suit a container with published ports ("-p 5000:5000"). On a host where you pass
# --network host and reach the API over IPv6, override with --host "::".
ENTRYPOINT ["python3", "main.py"]
CMD ["--host", "0.0.0.0", "--port", "5000"]
