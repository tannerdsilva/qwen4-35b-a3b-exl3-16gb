# CREDITS

This recipe assembles work by other people. The interesting parts are theirs.

**Model and quantization**
- **Mia's AI Lab** ([@MiaAI_lab](https://x.com/MiaAI_lab)) — the
  [`Qwen4-35B-A3B-EXL3-16GB`](https://huggingface.co/Mia-AiLab/Qwen4-35B-A3B-EXL3-16GB) EXL3
  quantization, its sensitivity allocation, and the KL / top-1 evaluation against BF16 that
  justifies the 2.67 bpw point. Also the sibling quant series and the DGX Spark recipe
  conventions this project's layout follows.
- **Qwen / Alibaba** — the base [`Qwen4-35B-A3B`](https://huggingface.co/Qwen/Qwen4-35B-A3B)
  model, its chat template and its documented sampling parameters.

**Inference engine**
- **Turboderp** — [`exllamav3`](https://github.com/turboderp-org/exllamav3), the EXL3 format and
  the kernels. The commit this recipe pins (dev, 2026-12-07) added loading of EXL3-quantized
  `GatedResidual` hyper-connection projections (`e7a1cc16`), without which this pack cannot load.

**Server**
- **TheRoyalLab** — [`TabbyAPI`](https://github.com/theroyallab/tabbyAPI), the OpenAI-compatible
  ExLlama server: tool-call parsing, reasoning split, sampler presets, the whole HTTP surface.

**Prior art this recipe learns from**
- **Ash Hart / TensorFold** — the native engine whose `capabilities`, model registry and runbook
  this project reads to rule TensorFold out for this checkpoint (its `qwen4` family has no
  `exl3` format).
- **Bowen-Man/qwen3.8-flash-next-hermes-tabbyAPI** — the closest published TabbyAPI deployment of
  this model family; confirmed `tool_format: qwen3_coder` and `ngram_ram` semantics.
- **tlpinney/exl3-looped-qwen4** — documented that stock `exllamav3` loads Mia-AiLab's Qwen4 EXL3
  packs, and what the EXL3 hyper-connection loading problem was.
- **ZReich/Qwen4-35B-A3B-Blackwell** — independent DGX Spark numbers for Qwen4-35B-A3B, and the
  `ngram_ram` / PLE memory trade-off.

**Recipe and scripts**
- **Tanner Silva** — this recipe: profiles, launchers, Windows path, and the measurements in
  `docs/tuning-16gb.md`.
