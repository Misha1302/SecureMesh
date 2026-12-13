"""Public pages must reflect the product registry, including a withheld release."""
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

SITE = Path(__file__).resolve().parents[2] / "site"
REGISTRY = json.loads((SITE / "product-status.json").read_text(encoding="utf-8"))
render = runpy.run_path(str(SITE / "render.py"))["render"]


class PublicGuide(unittest.TestCase):
    def test_build_static_guide_with_actual_registry(self):
        with tempfile.TemporaryDirectory() as output:
            subprocess.run([sys.executable, SITE / "render.py", output], check=True)
            page = (Path(output) / "status.html").read_text(encoding="utf-8")
            self.assertIn(f"PRODUCTION_APPROVED={json.dumps(REGISTRY['productionApproved'])}.", page)
            self.assertFalse((Path(output) / "app").exists())

    def test_pending_decision_is_visible_and_note_escaped(self):
        page = render(dict(REGISTRY, productionApproved=False, productionApprovalNote="<pending>"))
        self.assertIn("PRODUCTION_APPROVED=false. &lt;pending&gt;", page)

    def test_invalid_decisions_are_not_coerced(self):
        for value in (None, "false", 1, 0):
            with self.subTest(value=value), self.assertRaises(ValueError):
                render(dict(REGISTRY, productionApproved=value))
        with self.assertRaises(ValueError):
            render(dict(REGISTRY, productionApprovalNote=" "))


if __name__ == "__main__":
    unittest.main()
