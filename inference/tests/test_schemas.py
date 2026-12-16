import unittest

from bodydouble_inference.schemas import ClassificationResult, InterventionMessage


class SchemaTests(unittest.TestCase):
    def test_classification_validation_accepts_valid_result(self):
        result = ClassificationResult.from_dict(
            {
                "state": "on_task",
                "category": "work",
                "confidence": 0.9,
                "goal_relevance": 0.8,
                "reason": "Editing the Methods section.",
                "visible_activity_summary": "Document editing.",
                "sensitive_content_detected": False,
            }
        )
        self.assertEqual(result.state, "on_task")

    def test_intervention_fallback_limits_lengths(self):
        message = InterventionMessage.fallback("x" * 200, "y" * 200)
        self.assertLessEqual(len(message.title), 60)
        self.assertLessEqual(len(message.message), 300)
        self.assertLessEqual(len(message.suggested_next_action or ""), 160)


if __name__ == "__main__":
    unittest.main()
