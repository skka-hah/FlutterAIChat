import importlib.util
from pathlib import Path
import tempfile
import unittest


SPEC = importlib.util.spec_from_file_location(
    "dsh_stage", Path(__file__).resolve().parents[1] / "dsh_android" / "stage.py"
)
stage = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(stage)


class DshStageTest(unittest.TestCase):
    def test_presets_only_expose_reviewed_tools(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "preset.yml"
            for name in ("standard", "ptc", "minimal", "cordis"):
                source.write_text(f"- id: preset-{name}\n  id: {name}\n")
                result = stage.restricted_preset(source, name).decode()
                self.assertIn("dsh-tool-ask-user", result)
                self.assertIn("dsh-tool-todo", result)
                self.assertIn("allowParallelInProgress: false", result)
                for tool in ("tool-bash", "tool-fs", "tool-pwsh", "plugin-manager", "tool-workflow"):
                    self.assertNotIn(tool, result)
            source.write_text("unexpected upstream preset")
            with self.assertRaises(ValueError):
                stage.restricted_preset(source, "standard")


if __name__ == "__main__":
    unittest.main()
