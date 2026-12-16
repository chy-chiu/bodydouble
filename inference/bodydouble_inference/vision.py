from __future__ import annotations

from typing import Any, Dict

from .schemas import ClassificationResult


class VisionClassifier:
    async def classify_screenshot(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        raise NotImplementedError


class MockVisionClassifier(VisionClassifier):
    async def classify_screenshot(
        self,
        image_bytes: bytes,
        metadata: Dict[str, Any],
        goals: Dict[str, Any],
    ) -> ClassificationResult:
        title = " ".join(
            str(metadata.get(key) or "")
            for key in ("app_name", "appName", "window_title", "windowTitle", "domain", "page_title", "pageTitle")
        ).lower()
        if "game" in title:
            return ClassificationResult(
                state="distracted",
                category="game",
                confidence=0.95,
                goal_relevance=0,
                reason="Mock classifier found game-like metadata.",
                visible_activity_summary="Game-like activity.",
                sensitive_content_detected=False,
            )
        return ClassificationResult.uncertain("Mock classifier has insufficient visual evidence.")
