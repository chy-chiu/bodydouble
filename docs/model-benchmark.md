# Model Benchmark

The benchmark records:

- cold-load latency;
- warm screenshot latency;
- text generation latency;
- peak memory;
- schema validity;
- basic screenshot-reading quality.

Run the configured local runtime benchmark with:

```sh
scripts/setup-models.sh benchmark
scripts/setup-models.sh benchmark --synthetic-image
scripts/setup-models.sh benchmark --image fixtures/synthetic-observations/your-test-image.png
```

The benchmark uses the paths recorded by `scripts/setup-models.sh record` when explicit environment variables are absent. Run `verify`, benchmark, and then `offline` to complete the setup gate; offline-ready mode is never inferred merely from files existing on disk.

Without an image option, the benchmark measures runtime loading and intervention text generation. `--synthetic-image` creates a simple writing-workspace graphic entirely in memory; `--image` reads an explicitly supplied synthetic/test image. Both vision paths measure inference latency and schema validity, and neither writes an image. Output is machine-readable JSON and identifies whether MLX, Transformers, or the mock fallback ran.

For a usable Transformers result on Apple Silicon, `status.health` should be `healthy` and PyTorch should report MPS availability. CPU-only execution is disabled by default because a 4B multimodal model can take tens of minutes for one classification. Set `BODYDOUBLE_ALLOW_CPU_TRANSFORMERS=1` only for an explicit compatibility diagnostic; the runtime remains degraded in that mode.

## Local compatibility check (2026-08-01)

The cached, full-weight `Qwen/Qwen3.5-4B` snapshot was checked offline with Transformers 5.14.1, Torch 2.11.0, and Torchvision 0.26.0. The real Qwen3-VL processor loaded, rendered the image chat template, and the 8.7 GB model loaded on CPU in 5.54 seconds. The concrete generation entry point then ran without a model/weight compatibility error. This runner reports `torch.backends.mps.is_available() == false`, and CPU token generation was not accepted as a performance/schema benchmark. The adapter now disables Qwen reasoning for strict JSON calls, trims decoder prompt tokens, and requires explicit opt-in before CPU inference. A completed MPS latency/schema result remains required.
