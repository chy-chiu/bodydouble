from __future__ import annotations

from typing import Any, Dict, List

from .schemas import InterventionMessage


class TextCoach:
    async def generate_intervention(self, context: Dict[str, Any]) -> InterventionMessage:
        raise NotImplementedError

    async def chat(self, messages: List[Dict[str, Any]], tools: List[Dict[str, Any]]) -> Dict[str, Any]:
        raise NotImplementedError


class MockTextCoach(TextCoach):
    async def generate_intervention(self, context: Dict[str, Any]) -> InterventionMessage:
        activity = str(context.get("detected_activity") or "This activity")
        goal = str(context.get("primary_goal") or "today's goal")
        return InterventionMessage.fallback(activity=activity, goal=goal)

    async def chat(self, messages: List[Dict[str, Any]], tools: List[Dict[str, Any]]) -> Dict[str, Any]:
        return {
            "message": "Local mock chat is available. Read-only tools may be used automatically; write tools require confirmation.",
            "tool_calls": [],
        }
