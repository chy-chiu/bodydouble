import asyncio
import unittest

from bodydouble_inference.server import InferenceServer


class FailingVision:
    def __init__(self):
        self.calls = 0

    async def classify_screenshot(self, image_bytes, metadata, goals):
        self.calls += 1
        raise ValueError("invalid model JSON")


class RecoveringVision:
    def __init__(self):
        self.calls = 0
        self.retry_metadata = None

    async def classify_screenshot(self, image_bytes, metadata, goals):
        self.calls += 1
        if self.calls == 1:
            raise ValueError("invalid model JSON")
        self.retry_metadata = metadata
        from bodydouble_inference.schemas import ClassificationResult

        return ClassificationResult(
            state="on_task",
            category="work",
            confidence=0.9,
            goal_relevance=0.9,
            reason="Draft visible.",
            visible_activity_summary="Draft.",
            sensitive_content_detected=False,
        )


class FailingText:
    async def generate_intervention(self, context):
        raise RuntimeError("model unavailable")


class GroundedText:
    async def chat(self, messages, tools):
        return {"message": f"Grounded reply using {tools[0]['name']}", "tool_calls": []}


class ServerFallbackTests(unittest.TestCase):
    def test_invalid_model_result_becomes_uncertain(self):
        async def run():
            server = InferenceServer()
            vision = FailingVision()
            server.vision = vision
            response = await server.dispatch(
                {
                    "protocol_version": 1,
                    "request_id": "vision",
                    "operation": "classify_screenshot",
                    "recent_classifications": [{"state": "uncertain", "category": "game"}],
                },
                b"not persisted",
            )
            return response, vision.calls

        response, calls = asyncio.run(run())
        self.assertTrue(response["success"])
        self.assertEqual(response["classification"]["state"], "uncertain")
        self.assertEqual(calls, 2)

    def test_invalid_model_result_is_retried_once_with_correction_context(self):
        async def run():
            server = InferenceServer()
            vision = RecoveringVision()
            server.vision = vision
            response = await server.dispatch(
                {
                    "protocol_version": 1,
                    "request_id": "vision",
                    "operation": "classify_screenshot",
                    "recent_classifications": [{"state": "uncertain", "category": "game"}],
                },
                b"not persisted",
            )
            return response, vision

        response, vision = asyncio.run(run())
        self.assertEqual(response["classification"]["state"], "on_task")
        self.assertEqual(vision.calls, 2)
        self.assertIn("validation_error_correction", vision.retry_metadata)
        self.assertEqual(vision.retry_metadata["recent_classifications"][0]["category"], "game")

    def test_text_failure_uses_bounded_fallback(self):
        async def run():
            server = InferenceServer()
            server.text = FailingText()
            return await server.dispatch(
                {
                    "protocol_version": 1,
                    "request_id": "text",
                    "operation": "generate_intervention",
                    "context": {"detected_activity": "Game", "primary_goal": "Draft"},
                },
                None,
            )

        response = asyncio.run(run())
        self.assertTrue(response["success"])
        self.assertEqual(response["intervention"]["title"], "Return to the goal")

    def test_chat_passes_only_supplied_grounded_context(self):
        async def run():
            server = InferenceServer()
            server.text = GroundedText()
            return await server.dispatch(
                {
                    "protocol_version": 1,
                    "request_id": "chat",
                    "operation": "chat",
                    "messages": [{"role": "user", "content": "What happened?"}],
                    "context": {"tool": "get_today_summary", "tool_result": "focused=30"},
                },
                None,
            )

        response = asyncio.run(run())
        self.assertTrue(response["success"])
        self.assertEqual(response["chat"]["message"], "Grounded reply using grounded_context")


if __name__ == "__main__":
    unittest.main()
