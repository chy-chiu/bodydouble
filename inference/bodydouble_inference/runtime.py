from __future__ import annotations

import base64
import importlib.util
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from io import BytesIO
from pathlib import Path
from typing import Any, Dict, Optional

from .prompts import INTERVENTION_SYSTEM, SCREENSHOT_CLASSIFICATION_SYSTEM
from .schemas import ClassificationResult, InterventionMessage
from .text import MockTextCoach, TextCoach
from .vision import MockVisionClassifier, VisionClassifier


def load_model_configuration() -> Dict[str, Any]:
    try:
        from .model_setup import load_configuration

        return load_configuration()
    except (OSError, ValueError, json.JSONDecodeError):
        return {}


@dataclass(frozen=True)
class RuntimeStatus:
    health: str
    backend: str
    vision_model_path: Optional[str]
    text_model_path: Optional[str]
    reason: Optional[str] = None
    endpoint: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "health": self.health,
            "backend": self.backend,
            "vision_model_path": self.vision_model_path,
            "text_model_path": self.text_model_path,
            "reason": self.reason,
            "endpoint": self.endpoint,
        }


def package_available(name: str) -> bool:
    return importlib.util.find_spec(name) is not None


def mlx_available() -> bool:
    return package_available("mlx") and package_available("mlx_lm")


def mlx_vlm_available() -> bool:
    return package_available("mlx") and package_available("mlx_vlm") and package_available("PIL")


def transformers_vlm_available() -> bool:
    return (
        package_available("torch")
        and package_available("torchvision")
        and package_available("transformers")
        and package_available("PIL")
    )


def preferred_torch_device() -> str:
    import torch  # type: ignore

    if hasattr(torch.backends, "mps") and torch.backends.mps.is_available():
        return "mps"
    if hasattr(torch, "cuda") and torch.cuda.is_available():
        return "cuda"
    return "cpu"


def is_local_base_url(base_url: str) -> bool:
    parsed = urllib.parse.urlparse(base_url)
    return parsed.scheme in {"http", "https"} and parsed.hostname in {"localhost", "127.0.0.1", "::1"}


class OpenAICompatibleChatClient:
    def __init__(self, base_url: str, model: str, timeout_seconds: float = 120.0) -> None:
        if not is_local_base_url(base_url):
            raise ValueError("OpenAI-compatible backend must use a localhost/loopback endpoint")
        self.base_url = base_url.rstrip("/")
        self.model = model
        self.timeout_seconds = timeout_seconds
        self.api_key = os.environ.get("BODYDOUBLE_OPENAI_API_KEY")

    async def chat(self, messages: list[Dict[str, Any]], max_tokens: int) -> str:
        return await asyncio_to_thread(self._chat_sync, messages, max_tokens)

    def _chat_sync(self, messages: list[Dict[str, Any]], max_tokens: int) -> str:
        payload = {
            "model": self.model,
            "messages": messages,
            "max_tokens": max_tokens,
            "temperature": 0,
        }
        body = json.dumps(payload).encode("utf-8")
        headers = {"Content-Type": "application/json"}
        if self.api_key:
            headers["Authorization"] = f"Bearer {self.api_key}"
        request = urllib.request.Request(
            f"{self.base_url}/chat/completions",
            data=body,
            headers=headers,
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=self.timeout_seconds) as response:
                value = json.loads(response.read().decode("utf-8"))
        except urllib.error.URLError as exc:
            raise RuntimeError(f"local OpenAI-compatible backend unavailable: {exc}") from exc

        choices = value.get("choices") or []
        if not choices:
            raise ValueError("OpenAI-compatible response did not include choices")
        message = choices[0].get("message") or {}
        content = message.get("content")
        if isinstance(content, list):
            content = "".join(str(part.get("text") or "") for part in content if isinstance(part, dict))
        if not isinstance(content, str) or not content.strip():
            raise ValueError("OpenAI-compatible response did not include text content")
        return content


async def asyncio_to_thread(func: Any, *args: Any) -> Any:
    import asyncio

    return await asyncio.to_thread(func, *args)


class TransformersVisionClassifier(VisionClassifier):
    def __init__(self, model_path: str, device: str = "auto") -> None:
        if not Path(model_path).exists():
            raise FileNotFoundError(model_path)
        self.model_path = model_path
        self.device = device
        self._model = None
        self._processor = None

    def _load(self) -> None:
        if self._model is not None and self._processor is not None:
            return
        import torch  # type: ignore
        import transformers  # type: ignore

        model_factory = getattr(transformers, "AutoModelForImageTextToText", None)
        if model_factory is None:
            model_factory = getattr(transformers, "AutoModelForVision2Seq")
        self._processor = transformers.AutoProcessor.from_pretrained(
            self.model_path,
            local_files_only=True,
            trust_remote_code=True,
        )
        self._model = model_factory.from_pretrained(
            self.model_path,
            local_files_only=True,
            trust_remote_code=True,
        )
        target_device = self.device
        if target_device == "auto":
            target_device = preferred_torch_device()
        if hasattr(self._model, "to"):
            self._model.to(target_device)
        if hasattr(self._model, "eval"):
            self._model.eval()

    async def classify_screenshot(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        return await asyncio_to_thread(self._classify_sync, image_bytes, metadata, goals)

    def _classify_sync(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        self._load()
        from PIL import Image  # type: ignore
        import torch  # type: ignore

        image = Image.open(BytesIO(image_bytes)).convert("RGB")
        prompt = build_classification_prompt(metadata, goals)
        messages = [
            {
                "role": "user",
                "content": [
                    {"type": "image"},
                    {"type": "text", "text": prompt},
                ],
            }
        ]

        processor = self._processor
        model = self._model
        text = processor.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
            enable_thinking=False,
        )
        inputs = processor(text=[text], images=[image], return_tensors="pt")
        inputs = {key: value.to(model.device) if hasattr(value, "to") else value for key, value in inputs.items()}
        with torch.inference_mode():
            generated = model.generate(**inputs, max_new_tokens=256, do_sample=False)
        input_ids = inputs.get("input_ids")
        is_encoder_decoder = bool(getattr(getattr(model, "config", None), "is_encoder_decoder", False))
        if input_ids is not None and not is_encoder_decoder:
            generated = [output_ids[len(source_ids):] for source_ids, output_ids in zip(input_ids, generated)]
        decoded = processor.batch_decode(generated, skip_special_tokens=True)[0]
        return ClassificationResult.from_dict(extract_json_object(decoded))


class TransformersTextCoach(TextCoach):
    def __init__(self, model_path: str, device: str = "auto") -> None:
        if not Path(model_path).exists():
            raise FileNotFoundError(model_path)
        self.model_path = model_path
        self.device = device
        self._pipeline = None

    def _load(self) -> None:
        if self._pipeline is not None:
            return
        from transformers import pipeline  # type: ignore

        target_device = preferred_torch_device() if self.device == "auto" else self.device
        self._pipeline = pipeline(
            "text-generation",
            model=self.model_path,
            device=target_device,
            local_files_only=True,
            trust_remote_code=True,
        )

    async def generate_intervention(self, context: Dict[str, Any]) -> InterventionMessage:
        self._load()
        prompt = json.dumps(context, ensure_ascii=False)
        output = self._pipeline(prompt, max_new_tokens=180, do_sample=False)[0]["generated_text"]
        value = extract_json_object(output)
        return InterventionMessage(
            title=str(value.get("title") or "Return to the goal"),
            message=str(value.get("message") or "Return to the current goal."),
            suggested_next_action=value.get("suggested_next_action"),
        )

    async def chat(self, messages: list[Dict[str, Any]], tools: list[Dict[str, Any]]) -> Dict[str, Any]:
        self._load()
        prompt = json.dumps({"messages": messages, "tools": tools}, ensure_ascii=False)
        output = self._pipeline(prompt, max_new_tokens=512, do_sample=False)[0]["generated_text"]
        return {"message": output[-2000:], "tool_calls": []}


class MLXVisionClassifier(VisionClassifier):
    def __init__(self, model_path: str) -> None:
        self.model_path = model_path
        if not Path(model_path).exists():
            raise FileNotFoundError(model_path)
        self._model = None
        self._processor = None

    def _load(self) -> None:
        if self._model is not None and self._processor is not None:
            return
        from mlx_vlm import load  # type: ignore

        self._model, self._processor = load(self.model_path)

    async def classify_screenshot(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        return await asyncio_to_thread(self._classify_sync, image_bytes, metadata, goals)

    def _classify_sync(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        self._load()
        from PIL import Image  # type: ignore
        from mlx_vlm import apply_chat_template, generate  # type: ignore

        image = Image.open(BytesIO(image_bytes)).convert("RGB")
        prompt = build_classification_prompt(metadata, goals)
        processor = self._processor
        prompt = apply_chat_template(processor, self._model.config, prompt, num_images=1)
        output = generate(self._model, processor, prompt, image=[image], max_tokens=300, verbose=False)
        text = output.text if hasattr(output, "text") else str(output)
        return ClassificationResult.from_dict(extract_json_object(text))


class MLXTextCoach(TextCoach):
    def __init__(self, model_path: str) -> None:
        self.model_path = model_path
        if not Path(model_path).exists():
            raise FileNotFoundError(model_path)
        self._model = None
        self._tokenizer = None

    def _load(self) -> None:
        if self._model is not None and self._tokenizer is not None:
            return
        from mlx_lm import load  # type: ignore

        self._model, self._tokenizer = load(self.model_path)

    def _generate_sync(self, messages: list[Dict[str, Any]], max_tokens: int) -> str:
        self._load()
        from mlx_lm import generate  # type: ignore

        tokenizer = self._tokenizer
        if hasattr(tokenizer, "apply_chat_template"):
            prompt = tokenizer.apply_chat_template(messages, tokenize=False, add_generation_prompt=True)
        else:
            prompt = "\n".join(f"{message.get('role', 'user')}: {message.get('content', '')}" for message in messages)
        output = generate(self._model, tokenizer, prompt=prompt, max_tokens=max_tokens, verbose=False)
        return output.text if hasattr(output, "text") else str(output)

    async def generate_intervention(self, context: Dict[str, Any]) -> InterventionMessage:
        schema = {
            "title": "string <= 60 chars",
            "message": "string <= 300 chars",
            "suggested_next_action": "string <= 160 chars or null",
        }
        output = await asyncio_to_thread(
            self._generate_sync,
            [
                {"role": "system", "content": INTERVENTION_SYSTEM},
                {
                    "role": "user",
                    "content": "Context JSON:\n"
                    + json.dumps(context, ensure_ascii=False)
                    + "\nReturn only this JSON schema:\n"
                    + json.dumps(schema),
                },
            ],
            220,
        )
        value = extract_json_object(output)
        return InterventionMessage(
            title=str(value.get("title") or "Return to the goal"),
            message=str(value.get("message") or "Return to the current goal."),
            suggested_next_action=value.get("suggested_next_action"),
        )

    async def chat(self, messages: list[Dict[str, Any]], tools: list[Dict[str, Any]]) -> Dict[str, Any]:
        grounded_messages = list(messages) + [
            {"role": "system", "content": "Available local tools JSON: " + json.dumps(tools, ensure_ascii=False)}
        ]
        output = await asyncio_to_thread(self._generate_sync, grounded_messages, 600)
        return {"message": output[-2000:], "tool_calls": []}


class OpenAICompatibleVisionClassifier(VisionClassifier):
    def __init__(self, client: OpenAICompatibleChatClient) -> None:
        self.client = client

    async def classify_screenshot(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        image_url = "data:image/png;base64," + base64.b64encode(image_bytes).decode("ascii")
        content = [
            {"type": "text", "text": build_classification_prompt(metadata, goals)},
            {"type": "image_url", "image_url": {"url": image_url}},
        ]
        output = await self.client.chat([{"role": "user", "content": content}], max_tokens=300)
        return ClassificationResult.from_dict(extract_json_object(output))


class OpenAICompatibleTextCoach(TextCoach):
    def __init__(self, client: OpenAICompatibleChatClient) -> None:
        self.client = client

    async def generate_intervention(self, context: Dict[str, Any]) -> InterventionMessage:
        schema = {
            "title": "string <= 60 chars",
            "message": "string <= 300 chars",
            "suggested_next_action": "string <= 160 chars or null",
        }
        prompt = "\n".join(
            [
                INTERVENTION_SYSTEM,
                "Context JSON:",
                json.dumps(context, ensure_ascii=False),
                "Return only this JSON schema:",
                json.dumps(schema, ensure_ascii=False),
            ]
        )
        output = await self.client.chat([{"role": "user", "content": prompt}], max_tokens=220)
        value = extract_json_object(output)
        return InterventionMessage(
            title=str(value.get("title") or "Return to the goal"),
            message=str(value.get("message") or "Return to the current goal."),
            suggested_next_action=value.get("suggested_next_action"),
        )

    async def chat(self, messages: list[Dict[str, Any]], tools: list[Dict[str, Any]]) -> Dict[str, Any]:
        output = await self.client.chat(
            [
                {
                    "role": "user",
                    "content": json.dumps({"messages": messages, "tools": tools}, ensure_ascii=False),
                }
            ],
            max_tokens=600,
        )
        return {"message": output[-2000:], "tool_calls": []}


def load_runtime() -> tuple[VisionClassifier, TextCoach, RuntimeStatus]:
    configuration = load_model_configuration()
    backend = os.environ.get("BODYDOUBLE_INFERENCE_BACKEND", str(configuration.get("backend") or "auto")).lower()
    vision_path = (
        os.environ.get("BODYDOUBLE_VISION_MODEL")
        or os.environ.get("BODYDOUBLE_MLX_VISION_MODEL")
        or configuration.get("vision_model_path")
    )
    text_path = (
        os.environ.get("BODYDOUBLE_TEXT_MODEL")
        or os.environ.get("BODYDOUBLE_MLX_TEXT_MODEL")
        or configuration.get("text_model_path")
    )
    if configuration.get("offline_ready"):
        os.environ.setdefault("HF_HUB_OFFLINE", "1")
        os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
    openai_base_url = os.environ.get("BODYDOUBLE_OPENAI_BASE_URL")
    openai_model = os.environ.get("BODYDOUBLE_OPENAI_MODEL")
    openai_text_model = os.environ.get("BODYDOUBLE_OPENAI_TEXT_MODEL") or openai_model
    openai_vision_model = os.environ.get("BODYDOUBLE_OPENAI_VISION_MODEL") or openai_model or openai_text_model
    openai_timeout = float(os.environ.get("BODYDOUBLE_OPENAI_TIMEOUT_SECONDS", "120"))
    allow_mock = os.environ.get("BODYDOUBLE_ALLOW_MOCK_MODELS", "1") != "0"

    try:
        if backend in {"auto", "openai", "openai-compatible", "mlx-server"} and openai_base_url and openai_text_model:
            text_client = OpenAICompatibleChatClient(openai_base_url, openai_text_model, openai_timeout)
            text = OpenAICompatibleTextCoach(text_client)
            vision_client = OpenAICompatibleChatClient(openai_base_url, openai_vision_model, openai_timeout)
            vision: VisionClassifier = OpenAICompatibleVisionClassifier(vision_client)
            return vision, text, RuntimeStatus(
                "healthy",
                "openai-compatible",
                openai_vision_model,
                openai_text_model,
                None,
                openai_base_url,
            )

        if backend in {"auto", "transformers"} and vision_path and transformers_vlm_available():
            device = preferred_torch_device()
            allow_cpu_transformers = os.environ.get("BODYDOUBLE_ALLOW_CPU_TRANSFORMERS", "0") == "1"
            if device == "cpu" and not allow_cpu_transformers:
                return MockVisionClassifier(), MockTextCoach(), RuntimeStatus(
                    "degraded",
                    "transformers",
                    vision_path,
                    text_path,
                    "No MPS/CUDA accelerator is available; CPU Transformers inference is disabled unless BODYDOUBLE_ALLOW_CPU_TRANSFORMERS=1.",
                )
            vision: VisionClassifier = TransformersVisionClassifier(vision_path, device=device)
            text: TextCoach = TransformersTextCoach(text_path, device=device) if text_path else MockTextCoach()
            reasons = []
            if not text_path:
                reasons.append("Text model path missing; using mock text fallback.")
            if device == "cpu":
                reasons.append("No MPS/CUDA accelerator is available; Transformers inference is diagnostic-only on CPU.")
            health = "healthy" if not reasons else "degraded"
            reason = " ".join(reasons) or None
            return vision, text, RuntimeStatus(health, "transformers", vision_path, text_path, reason)

        if backend in {"auto", "mlx"} and (mlx_available() or mlx_vlm_available()):
            vision = MLXVisionClassifier(vision_path) if vision_path and mlx_vlm_available() else MockVisionClassifier()
            text = MLXTextCoach(text_path) if text_path and mlx_available() else MockTextCoach()
            health = "healthy" if vision_path and mlx_vlm_available() and text_path and mlx_available() else "model_missing"
            reason = None if health == "healthy" else "Install mlx-vlm/mlx-lm and set both local model paths; unavailable components use deterministic mock fallbacks."
            return vision, text, RuntimeStatus(health, "mlx", vision_path, text_path, reason)

        if allow_mock:
            reason = "No configured local VLM backend is available; using mock fallback."
            return MockVisionClassifier(), MockTextCoach(), RuntimeStatus("model_missing", backend, vision_path, text_path, reason)
        raise RuntimeError("No configured local VLM backend is available.")
    except Exception as exc:
        if allow_mock:
            return MockVisionClassifier(), MockTextCoach(), RuntimeStatus("degraded", backend, vision_path, text_path, str(exc))
        raise


def build_classification_prompt(metadata: Dict[str, Any], goals: Dict[str, Any]) -> str:
    schema = {
        "state": "on_task|productive_off_task|distracted|break_time|idle|uncertain|protected",
        "category": "work|administration|communication|game|porn|social_media|video|manga|general_browsing|system|other",
        "confidence": "number 0..1",
        "goal_relevance": "number 0..1",
        "reason": "string <= 300 chars",
        "visible_activity_summary": "string or null",
        "sensitive_content_detected": "boolean",
    }
    parts = [
            SCREENSHOT_CLASSIFICATION_SYSTEM,
            "Metadata JSON:",
            json.dumps(normalize_metadata(metadata), ensure_ascii=False),
            "Goals JSON:",
            json.dumps(goals, ensure_ascii=False),
            "Return only this JSON schema:",
            json.dumps(schema, ensure_ascii=False),
        ]
    if metadata.get("validation_error_correction"):
        parts.extend(
            [
                "CORRECTION REQUIRED:",
                "The previous response failed validation. Return only one corrected JSON object with every required field.",
            ]
        )
    return "\n".join(parts)


def normalize_metadata(metadata: Dict[str, Any]) -> Dict[str, Any]:
    aliases = {
        "appName": "app_name",
        "appBundleID": "app_bundle_id",
        "processID": "process_id",
        "windowTitle": "window_title",
        "browserTabID": "browser_tab_id",
        "pageTitle": "page_title",
        "idleSeconds": "idle_seconds",
        "monitoringActive": "monitoring_active",
        "appOrTabChanged": "app_or_tab_changed",
    }
    normalized = dict(metadata)
    for source, target in aliases.items():
        if source in metadata and target not in normalized:
            normalized[target] = metadata[source]
    return normalized


def extract_json_object(text: str) -> Dict[str, Any]:
    text = text.strip()
    if text.startswith("{") and text.endswith("}"):
        return json.loads(text)
    match = re.search(r"\{.*\}", text, flags=re.DOTALL)
    if not match:
        raise ValueError("model output did not contain JSON")
    return json.loads(match.group(0))
