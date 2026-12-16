import os
import base64
import sys
import tempfile
import types
import unittest
from unittest.mock import patch

from bodydouble_inference.runtime import (
    OpenAICompatibleChatClient,
    OpenAICompatibleVisionClassifier,
    MLXTextCoach,
    MLXVisionClassifier,
    TransformersVisionClassifier,
    build_classification_prompt,
    load_runtime,
    mlx_available,
    normalize_metadata,
)


class FakeHTTPResponse:
    def __init__(self, body):
        self.body = body

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False

    def read(self):
        return self.body


class MLXRuntimeTests(unittest.TestCase):
    def test_runtime_loads_with_mock_fallback_when_models_missing(self):
        old = {
            "BODYDOUBLE_MLX_VISION_MODEL": os.environ.pop("BODYDOUBLE_MLX_VISION_MODEL", None),
            "BODYDOUBLE_MLX_TEXT_MODEL": os.environ.pop("BODYDOUBLE_MLX_TEXT_MODEL", None),
            "BODYDOUBLE_ALLOW_MOCK_MODELS": os.environ.get("BODYDOUBLE_ALLOW_MOCK_MODELS"),
        }
        os.environ["BODYDOUBLE_ALLOW_MOCK_MODELS"] = "1"
        try:
            vision, text, status = load_runtime()
            self.assertIn(status.health, {"model_missing", "degraded"})
            self.assertIsNotNone(vision)
            self.assertIsNotNone(text)
        finally:
            for key, value in old.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value

    def test_mlx_available_returns_boolean(self):
        self.assertIsInstance(mlx_available(), bool)

    def test_mlx_text_coach_invokes_local_mlx_lm_and_validates_schema(self):
        calls = {}

        class FakeTokenizer:
            def apply_chat_template(self, messages, tokenize, add_generation_prompt):
                calls["messages"] = messages
                return "formatted local prompt"

        fake_module = types.ModuleType("mlx_lm")
        fake_module.load = lambda path: ("local-model", FakeTokenizer())

        def fake_generate(model, tokenizer, prompt, max_tokens, verbose):
            calls["prompt"] = prompt
            calls["max_tokens"] = max_tokens
            return '{"title":"Refocus","message":"Return to the draft.","suggested_next_action":"Open the document."}'

        fake_module.generate = fake_generate
        with tempfile.TemporaryDirectory() as model_path, patch.dict(sys.modules, {"mlx_lm": fake_module}):
            import asyncio

            coach = MLXTextCoach(model_path)
            result = asyncio.run(coach.generate_intervention({"primary_goal": "Finish draft"}))

        self.assertEqual(result.title, "Refocus")
        self.assertEqual(result.suggested_next_action, "Open the document.")
        self.assertEqual(calls["prompt"], "formatted local prompt")
        self.assertEqual(calls["max_tokens"], 220)

    def test_mlx_vision_classifier_uses_in_memory_image_and_official_template(self):
        calls = {}

        class FakeModel:
            config = {"model_type": "fake"}

        fake_module = types.ModuleType("mlx_vlm")
        fake_module.load = lambda path: (FakeModel(), object())

        def fake_template(processor, config, prompt, num_images):
            calls["num_images"] = num_images
            return "formatted vision prompt"

        def fake_generate(model, processor, prompt, image, max_tokens, verbose):
            calls["prompt"] = prompt
            calls["images"] = image
            return types.SimpleNamespace(text='{"state":"on_task","category":"work","confidence":0.9,"goal_relevance":0.8,"reason":"Document visible.","visible_activity_summary":"Document.","sensitive_content_detected":false}')

        fake_module.apply_chat_template = fake_template
        fake_module.generate = fake_generate
        fake_pil = types.ModuleType("PIL")

        class FakeImage:
            def convert(self, mode):
                return self

        fake_pil.Image = types.SimpleNamespace(open=lambda source: FakeImage())
        one_pixel_png = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )
        with tempfile.TemporaryDirectory() as model_path, patch.dict(sys.modules, {"mlx_vlm": fake_module, "PIL": fake_pil}):
            import asyncio

            classifier = MLXVisionClassifier(model_path)
            result = asyncio.run(classifier.classify_screenshot(one_pixel_png, {"appName": "Editor"}, {"primaryGoal": "Write"}))

        self.assertEqual(result.state, "on_task")
        self.assertEqual(calls["num_images"], 1)
        self.assertEqual(calls["prompt"], "formatted vision prompt")
        self.assertEqual(len(calls["images"]), 1)

    def test_transformers_vision_classifier_trims_prompt_tokens_and_validates_schema(self):
        calls = {}

        class FakeTensor(list):
            def to(self, device):
                calls["device"] = device
                return self

        class FakeProcessor:
            @classmethod
            def from_pretrained(cls, path, **kwargs):
                calls["processor_path"] = path
                return cls()

            def apply_chat_template(self, messages, tokenize, add_generation_prompt, enable_thinking):
                calls["messages"] = messages
                calls["enable_thinking"] = enable_thinking
                return "formatted local vision prompt"

            def __call__(self, text, images, return_tensors):
                calls["image_count"] = len(images)
                return {"input_ids": FakeTensor([FakeTensor([1, 2, 3])])}

            def batch_decode(self, tokens, skip_special_tokens):
                calls["decoded_tokens"] = tokens
                return ['{"state":"on_task","category":"work","confidence":0.92,"goal_relevance":0.88,"reason":"Draft visible.","visible_activity_summary":"Draft.","sensitive_content_detected":false}']

        class FakeModel:
            device = "cpu"
            config = types.SimpleNamespace(is_encoder_decoder=False)

            @classmethod
            def from_pretrained(cls, path, **kwargs):
                calls["model_path"] = path
                return cls()

            def eval(self):
                calls["eval"] = True

            def to(self, device):
                self.device = device
                calls["model_device"] = device
                return self

            def generate(self, **kwargs):
                calls["max_new_tokens"] = kwargs["max_new_tokens"]
                return [FakeTensor([1, 2, 3, 9, 10])]

        class FakeInferenceMode:
            def __enter__(self):
                return self

            def __exit__(self, exc_type, exc, traceback):
                return False

        fake_transformers = types.ModuleType("transformers")
        fake_transformers.AutoProcessor = FakeProcessor
        fake_transformers.AutoModelForVision2Seq = FakeModel
        fake_transformers.AutoModelForImageTextToText = FakeModel
        fake_torch = types.ModuleType("torch")
        fake_torch.inference_mode = FakeInferenceMode
        fake_torch.backends = types.SimpleNamespace(mps=types.SimpleNamespace(is_available=lambda: False))
        fake_torch.cuda = types.SimpleNamespace(is_available=lambda: False)
        fake_pil = types.ModuleType("PIL")

        class FakeImage:
            def convert(self, mode):
                return self

        fake_pil.Image = types.SimpleNamespace(open=lambda source: FakeImage())
        one_pixel_png = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        )
        with tempfile.TemporaryDirectory() as model_path, patch.dict(
            sys.modules,
            {"transformers": fake_transformers, "torch": fake_torch, "PIL": fake_pil},
        ):
            import asyncio

            classifier = TransformersVisionClassifier(model_path)
            result = asyncio.run(
                classifier.classify_screenshot(one_pixel_png, {"appName": "Editor"}, {"primaryGoal": "Write"})
            )

        self.assertEqual(result.state, "on_task")
        self.assertEqual(calls["decoded_tokens"], [[9, 10]])
        self.assertEqual(calls["image_count"], 1)
        self.assertEqual(calls["max_new_tokens"], 256)
        self.assertEqual(calls["model_device"], "cpu")
        self.assertFalse(calls["enable_thinking"])
        self.assertTrue(calls["eval"])

    def test_transformers_cpu_runtime_requires_explicit_opt_in(self):
        with tempfile.TemporaryDirectory() as model_path, patch.dict(
            os.environ,
            {
                "BODYDOUBLE_INFERENCE_BACKEND": "transformers",
                "BODYDOUBLE_VISION_MODEL": model_path,
                "BODYDOUBLE_ALLOW_MOCK_MODELS": "1",
            },
            clear=True,
        ), patch("bodydouble_inference.runtime.transformers_vlm_available", return_value=True), patch(
            "bodydouble_inference.runtime.preferred_torch_device", return_value="cpu"
        ):
            vision, text, status = load_runtime()

        self.assertEqual(status.health, "degraded")
        self.assertIn("disabled", status.reason)
        self.assertNotIsInstance(vision, TransformersVisionClassifier)
        self.assertIsNotNone(text)

    def test_metadata_normalization_accepts_swift_keys(self):
        normalized = normalize_metadata({"appName": "Game", "windowTitle": "Play"})
        self.assertEqual(normalized["app_name"], "Game")
        self.assertEqual(normalized["window_title"], "Play")

    def test_prompt_contains_schema_and_metadata(self):
        prompt = build_classification_prompt({"appName": "Game"}, {"primaryGoal": "Write"})
        self.assertIn("Return only this JSON schema", prompt)
        self.assertIn("app_name", prompt)

    def test_openai_compatible_backend_uses_single_vlm_for_text_and_vision(self):
        old = {
            "BODYDOUBLE_INFERENCE_BACKEND": os.environ.get("BODYDOUBLE_INFERENCE_BACKEND"),
            "BODYDOUBLE_OPENAI_BASE_URL": os.environ.get("BODYDOUBLE_OPENAI_BASE_URL"),
            "BODYDOUBLE_OPENAI_MODEL": os.environ.get("BODYDOUBLE_OPENAI_MODEL"),
            "BODYDOUBLE_OPENAI_TEXT_MODEL": os.environ.get("BODYDOUBLE_OPENAI_TEXT_MODEL"),
            "BODYDOUBLE_OPENAI_VISION_MODEL": os.environ.get("BODYDOUBLE_OPENAI_VISION_MODEL"),
        }
        os.environ["BODYDOUBLE_INFERENCE_BACKEND"] = "openai-compatible"
        os.environ["BODYDOUBLE_OPENAI_BASE_URL"] = "http://localhost:8080/v1"
        os.environ["BODYDOUBLE_OPENAI_MODEL"] = "Qwen/Qwen3.5-4B"
        os.environ.pop("BODYDOUBLE_OPENAI_TEXT_MODEL", None)
        os.environ.pop("BODYDOUBLE_OPENAI_VISION_MODEL", None)
        try:
            vision, text, status = load_runtime()
            self.assertIsInstance(vision, OpenAICompatibleVisionClassifier)
            self.assertEqual(status.health, "healthy")
            self.assertEqual(status.backend, "openai-compatible")
            self.assertEqual(status.vision_model_path, "Qwen/Qwen3.5-4B")
            self.assertEqual(status.text_model_path, "Qwen/Qwen3.5-4B")
            self.assertIsNotNone(text)
        finally:
            for key, value in old.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value

    def test_openai_compatible_client_rejects_remote_url_by_default(self):
        with self.assertRaises(ValueError):
            OpenAICompatibleChatClient("https://example.com/v1", "model")

    def test_openai_compatible_vision_classifier_sends_image_data_url(self):
        seen = {}

        def fake_urlopen(request, timeout):
            seen["url"] = request.full_url
            seen["timeout"] = timeout
            seen["payload"] = request.data.decode("utf-8")
            return FakeHTTPResponse(
                b'{"choices":[{"message":{"content":"{\\"state\\":\\"distracted\\",\\"category\\":\\"game\\",\\"confidence\\":0.9,\\"goal_relevance\\":0.0,\\"reason\\":\\"Game visible.\\",\\"visible_activity_summary\\":\\"Game.\\",\\"sensitive_content_detected\\":false}"}}]}'
            )

        client = OpenAICompatibleChatClient("http://localhost:8080/v1", "Qwen/Qwen3.5-4B", timeout_seconds=7)
        classifier = OpenAICompatibleVisionClassifier(client)
        with patch("urllib.request.urlopen", fake_urlopen):
            import asyncio

            result = asyncio.run(
                classifier.classify_screenshot(
                    b"png bytes",
                    {"appName": "Game"},
                    {"primaryGoal": "Write"},
                )
            )

        self.assertEqual(result.state, "distracted")
        self.assertEqual(seen["url"], "http://localhost:8080/v1/chat/completions")
        self.assertEqual(seen["timeout"], 7)
        self.assertIn("data:image/png;base64,", seen["payload"])
        self.assertIn("Qwen/Qwen3.5-4B", seen["payload"])


if __name__ == "__main__":
    unittest.main()
