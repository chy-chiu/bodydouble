#!/usr/bin/env bash
set -euo pipefail

command_name="${1:-status}"

show_status() {
  PYTHONPATH=inference python3 -m bodydouble_inference.model_setup status
  PYTHONPATH=inference python3 - <<'PY'
from bodydouble_inference.runtime import load_runtime, mlx_available, mlx_vlm_available, transformers_vlm_available

_, _, status = load_runtime()
print("Runtime:", status.to_dict())
print("mlx-lm available:", mlx_available())
print("mlx-vlm available:", mlx_vlm_available())
print("Transformers VLM available:", transformers_vlm_available())
PY
}

case "$command_name" in
  candidates)
    shift
    PYTHONPATH=inference python3 -m bodydouble_inference.model_setup list "$@"
    ;;
  status)
    show_status
    ;;
  benchmark)
    shift
    PYTHONPATH=inference python3 -m bodydouble_inference.benchmark "$@"
    ;;
  download)
    if [[ $# -ne 3 ]]; then
      echo "usage: $0 download HUGGINGFACE_MODEL_ID LOCAL_DIRECTORY" >&2
      exit 2
    fi
    model_id="$2"
    local_directory="$3"
    if ! command -v huggingface-cli >/dev/null 2>&1; then
      echo "huggingface-cli is required; install huggingface_hub first" >&2
      exit 1
    fi
    echo "This will download $model_id from Hugging Face into $local_directory."
    read -r -p "Continue with this network download? [y/N] " answer
    if [[ "$answer" != "y" && "$answer" != "Y" ]]; then
      echo "Cancelled."
      exit 0
    fi
    huggingface-cli download "$model_id" --local-dir "$local_directory"
    echo "Downloaded. After both roles are present, run: $0 record BACKEND VISION_PATH TEXT_PATH"
    ;;
  record)
    shift
    PYTHONPATH=inference python3 -m bodydouble_inference.model_setup record "$@"
    ;;
  verify)
    PYTHONPATH=inference python3 -m bodydouble_inference.model_setup verify
    ;;
  offline)
    PYTHONPATH=inference python3 -m bodydouble_inference.model_setup offline
    ;;
  *)
    echo "usage: $0 {candidates|status|download MODEL_ID LOCAL_DIRECTORY|record BACKEND VISION_PATH TEXT_PATH|verify|benchmark [--image PATH|--synthetic-image]|offline}" >&2
    exit 2
    ;;
esac
