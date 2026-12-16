from __future__ import annotations

import argparse
import asyncio
import json
import os
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict


def package_root() -> Path:
    return Path(__file__).resolve().parent.parent


def candidate_registry_path() -> Path:
    configured = os.environ.get("BODYDOUBLE_MODEL_CANDIDATES")
    return Path(configured).expanduser() if configured else package_root() / "model-candidates.json"


def model_config_path() -> Path:
    configured = os.environ.get("BODYDOUBLE_MODEL_CONFIG")
    if configured:
        return Path(configured).expanduser()
    return Path.home() / "Library" / "Application Support" / "BodyDouble" / "models.json"


def load_candidates() -> Dict[str, Any]:
    with candidate_registry_path().open("r", encoding="utf-8") as handle:
        value = json.load(handle)
    if value.get("schema_version") != 1 or not isinstance(value.get("candidates"), list):
        raise ValueError("unsupported model candidate registry")
    return value


def load_configuration() -> Dict[str, Any]:
    path = model_config_path()
    if not path.exists():
        return {}
    with path.open("r", encoding="utf-8") as handle:
        value = json.load(handle)
    if not isinstance(value, dict):
        raise ValueError("model configuration must be a JSON object")
    return value


def save_configuration(value: Dict[str, Any]) -> Path:
    path = model_config_path()
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(path.parent, 0o700)
    temporary = path.with_suffix(path.suffix + ".tmp")
    with temporary.open("w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, sort_keys=True)
        handle.write("\n")
    os.chmod(temporary, 0o600)
    temporary.replace(path)
    os.chmod(path, 0o600)
    return path


def require_local_directory(value: str, label: str) -> str:
    path = Path(value).expanduser().resolve()
    if not path.is_dir():
        raise ValueError(f"{label} model path is not a local directory: {path}")
    return str(path)


def record_configuration(backend: str, vision: str, text: str) -> Path:
    value = {
        "schema_version": 1,
        "backend": backend,
        "vision_model_path": require_local_directory(vision, "vision"),
        "text_model_path": require_local_directory(text, "text"),
        "verified": False,
        "offline_ready": False,
        "updated_at": datetime.now(timezone.utc).isoformat(),
    }
    return save_configuration(value)


def apply_configuration_to_environment(value: Dict[str, Any]) -> None:
    if value.get("backend"):
        os.environ["BODYDOUBLE_INFERENCE_BACKEND"] = str(value["backend"])
    if value.get("vision_model_path"):
        os.environ["BODYDOUBLE_VISION_MODEL"] = str(value["vision_model_path"])
    if value.get("text_model_path"):
        os.environ["BODYDOUBLE_TEXT_MODEL"] = str(value["text_model_path"])
    if value.get("offline_ready"):
        os.environ["HF_HUB_OFFLINE"] = "1"
        os.environ["TRANSFORMERS_OFFLINE"] = "1"


async def verify_configuration() -> Dict[str, Any]:
    value = load_configuration()
    if not value:
        raise ValueError("record local model paths before verification")
    apply_configuration_to_environment(value)
    from .runtime import load_runtime
    from .text import MockTextCoach
    from .vision import MockVisionClassifier

    vision, text, status = load_runtime()
    if isinstance(vision, MockVisionClassifier) or isinstance(text, MockTextCoach):
        raise RuntimeError(status.reason or "configured model components fell back to mocks")
    for component in (vision, text):
        loader = getattr(component, "_load", None)
        if loader is not None:
            await asyncio.to_thread(loader)
    if status.health not in {"healthy", "degraded"}:
        raise RuntimeError(status.reason or f"runtime health is {status.health}")
    value["verified"] = True
    value["offline_ready"] = False
    value["verified_at"] = datetime.now(timezone.utc).isoformat()
    save_configuration(value)
    return status.to_dict()


def mark_offline_ready() -> Path:
    value = load_configuration()
    if not value.get("verified"):
        raise ValueError("verify both local models before enabling offline-ready mode")
    for key in ("vision_model_path", "text_model_path"):
        require_local_directory(str(value.get(key) or ""), key)
    value["offline_ready"] = True
    value["updated_at"] = datetime.now(timezone.utc).isoformat()
    return save_configuration(value)


def print_candidates(model_id: str | None = None) -> None:
    candidates = load_candidates()["candidates"]
    if model_id:
        candidates = [candidate for candidate in candidates if candidate.get("model_id") == model_id]
        if not candidates:
            print("No registry entry; inspect the model card before downloading.")
            return
    for candidate in candidates:
        print(
            f"{candidate['id']} [{candidate['role']}/{candidate['backend']}]\n"
            f"  model: {candidate['model_id']}\n"
            f"  estimated disk: {candidate['estimated_disk_gb']} GB\n"
            f"  estimated memory: {candidate['estimated_memory_gb']} GB\n"
            f"  {candidate['notes']}"
        )


async def main() -> None:
    parser = argparse.ArgumentParser(description="Configure local-only BodyDouble model paths.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    list_parser = subparsers.add_parser("list")
    list_parser.add_argument("--model-id")
    subparsers.add_parser("status")
    record = subparsers.add_parser("record")
    record.add_argument("backend", choices=("mlx", "transformers"))
    record.add_argument("vision_path")
    record.add_argument("text_path")
    subparsers.add_parser("verify")
    subparsers.add_parser("offline")
    args = parser.parse_args()

    if args.command == "list":
        print_candidates(args.model_id)
    elif args.command == "status":
        print(json.dumps({"config_path": str(model_config_path()), "configuration": load_configuration()}, indent=2))
    elif args.command == "record":
        print(record_configuration(args.backend, args.vision_path, args.text_path))
    elif args.command == "verify":
        print(json.dumps(await verify_configuration(), indent=2, sort_keys=True))
    elif args.command == "offline":
        print(mark_offline_ready())


if __name__ == "__main__":
    asyncio.run(main())
