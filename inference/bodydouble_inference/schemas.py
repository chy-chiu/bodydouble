from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Dict, Optional


VALID_STATES = {
    "on_task",
    "productive_off_task",
    "distracted",
    "break_time",
    "idle",
    "uncertain",
    "protected",
}

VALID_CATEGORIES = {
    "work",
    "administration",
    "communication",
    "game",
    "porn",
    "social_media",
    "video",
    "manga",
    "general_browsing",
    "system",
    "other",
}


@dataclass(frozen=True)
class ClassificationResult:
    state: str
    category: str
    confidence: float
    goal_relevance: float
    reason: str
    visible_activity_summary: Optional[str]
    sensitive_content_detected: bool

    @classmethod
    def uncertain(cls, reason: str) -> "ClassificationResult":
        return cls(
            state="uncertain",
            category="other",
            confidence=0.0,
            goal_relevance=0.0,
            reason=reason[:300],
            visible_activity_summary=None,
            sensitive_content_detected=False,
        )

    @classmethod
    def from_dict(cls, value: Dict[str, Any]) -> "ClassificationResult":
        state = value.get("state")
        category = value.get("category")
        confidence = float(value.get("confidence", -1))
        goal_relevance = float(value.get("goal_relevance", -1))
        reason = str(value.get("reason", ""))
        if state not in VALID_STATES:
            raise ValueError("invalid state")
        if category not in VALID_CATEGORIES:
            raise ValueError("invalid category")
        if not 0 <= confidence <= 1:
            raise ValueError("invalid confidence")
        if not 0 <= goal_relevance <= 1:
            raise ValueError("invalid goal_relevance")
        if len(reason) > 300:
            raise ValueError("reason too long")
        return cls(
            state=state,
            category=category,
            confidence=confidence,
            goal_relevance=goal_relevance,
            reason=reason,
            visible_activity_summary=value.get("visible_activity_summary"),
            sensitive_content_detected=bool(value.get("sensitive_content_detected", False)),
        )

    def to_dict(self) -> Dict[str, Any]:
        return {
            "state": self.state,
            "category": self.category,
            "confidence": self.confidence,
            "goal_relevance": self.goal_relevance,
            "reason": self.reason,
            "visible_activity_summary": self.visible_activity_summary,
            "sensitive_content_detected": self.sensitive_content_detected,
        }


@dataclass(frozen=True)
class InterventionMessage:
    title: str
    message: str
    suggested_next_action: Optional[str]

    @classmethod
    def fallback(cls, activity: str, goal: str) -> "InterventionMessage":
        return cls(
            title="Return to the goal",
            message=f"{activity[:80]} is not moving today's goal forward. Close it and take the smallest next step."[:300],
            suggested_next_action=f"Open the work for: {goal[:120]}"[:160],
        )

    def to_dict(self) -> Dict[str, Any]:
        return {
            "title": self.title[:60],
            "message": self.message[:300],
            "suggested_next_action": self.suggested_next_action[:160] if self.suggested_next_action else None,
        }
