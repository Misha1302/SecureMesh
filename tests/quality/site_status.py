"""Public pages must reflect the product registry, including a withheld release."""
import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

SITE = Path(__file__).resolve().parents[2] / "site"
sys.path.insert(0, str(SITE))
REGISTRY = json.loads((SITE / "product-status.json").read_text(encoding="utf-8"))
render = runpy.run_path(str(SITE / "render.py"))["render"]


class PublicGuide(unittest.TestCase):
    def test_build_static_guide_with_actual_registry(self):
        with tempfile.TemporaryDirectory() as output:
            subprocess.run([sys.executable, SITE / "render.py", output], check=True)
            page = (Path(output) / "index.html").read_text(encoding="utf-8")
            self.assertIn(f"PRODUCTION_APPROVED={json.dumps(REGISTRY['productionApproved'])}.", page)
            self.assertFalse((Path(output) / "app").exists())

    def test_android_and_linux_downloads_match_current_release(self):
        prefix = REGISTRY["releaseUrl"].replace("/tag/", "/download/") + "/"
        urls = [
            entry["url"]
            for platform in REGISTRY["platforms"]
            if platform["name"] in ("Android", "Linux")
            for entry in platform["links"]
        ]
        self.assertCountEqual([Path(url).suffix for url in urls], [".apk", ".deb", ".AppImage"])
        self.assertEqual(REGISTRY["checksums"], prefix + "SHA256SUMS")
        with tempfile.TemporaryDirectory() as output:
            subprocess.run([sys.executable, SITE / "render.py", output], check=True)
            for name in ("index.html",):
                page = (Path(output) / name).read_text(encoding="utf-8")
                for url in [*urls, REGISTRY["checksums"]]:
                    self.assertTrue(url.startswith(prefix))
                    self.assertIn(f'href="{url}"', page)
                self.assertNotIn("sslip.io", page)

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
