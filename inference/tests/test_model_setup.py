import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from bodydouble_inference.model_setup import (
    load_configuration,
    mark_offline_ready,
    record_configuration,
    save_configuration,
)
from bodydouble_inference.runtime import load_model_configuration


class ModelSetupTests(unittest.TestCase):
    def test_configuration_round_trip_uses_user_only_permissions_and_offline_gate(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            vision = root / "vision"
            text = root / "text"
            vision.mkdir()
            text.mkdir()
            config = root / "models.json"
            with patch.dict(os.environ, {"BODYDOUBLE_MODEL_CONFIG": str(config)}):
                record_configuration("mlx", str(vision), str(text))
                value = load_configuration()
                self.assertFalse(value["offline_ready"])
                self.assertEqual(load_model_configuration()["backend"], "mlx")
                value["verified"] = True
                save_configuration(value)
                mark_offline_ready()
                self.assertTrue(load_configuration()["offline_ready"])

            self.assertEqual(config.stat().st_mode & 0o777, 0o600)

    def test_offline_gate_rejects_unverified_configuration(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            vision = root / "vision"
            text = root / "text"
            vision.mkdir()
            text.mkdir()
            with patch.dict(os.environ, {"BODYDOUBLE_MODEL_CONFIG": str(root / "models.json")}):
                record_configuration("mlx", str(vision), str(text))
                with self.assertRaises(ValueError):
                    mark_offline_ready()


if __name__ == "__main__":
    unittest.main()
