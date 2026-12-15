"""Regression checks for the exact artifact served by Pages, no network required."""

import base64
import hashlib
import html
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from install import release_files

ROOT = Path(__file__).resolve().parent


class SiteTest(unittest.TestCase):
    def setUp(self):
        self.data = json.loads((ROOT / "product-status.json").read_text())

    def test_build_and_verify_generated_pages(self):
        with tempfile.TemporaryDirectory() as output:
            subprocess.run([sys.executable, ROOT / "render.py", output], check=True)
            out = Path(output)
            pages = list(out.glob("*.html"))
            self.assertEqual(len(pages), 6)
            self.assertFalse(any(out.glob("*.py")))
            for page in pages:
                markup = page.read_text()
                self.assertIn('id="theme"', markup)
                self.assertFalse(re.search(r"{{\w+}}", markup))
                (script,) = re.findall(r"<script>(.*?)</script>", markup, re.S)
                digest = base64.b64encode(
                    hashlib.sha256(script.encode()).digest()
                ).decode()
                self.assertIn(f"script-src 'sha256-{digest}'", markup)
                self.assertEqual(script, (ROOT / "site.js").read_text())
                for src in re.findall(r'\bsrc="([^"]+)"', markup):
                    self.assertIn(src, {file.name for file in out.iterdir()})
                if page.name != "index.html":
                    self.assertIn(f'href="{page.name}" aria-current="page"', markup)
                    self.assertEqual(markup.count('aria-current="page"'), 1)
                    outline = re.search(r'<nav id="outline".*?</nav>', markup, re.S)
                    self.assertIsNotNone(outline)
                    self.assertEqual(
                        re.findall(r'href="#([^"]+)"', outline[0]),
                        re.findall(r'<section id="([^"]+)">', markup),
                        page.name,
                    )
            files = release_files(self.data)
            home = (out / "index.html").read_text()
            status = (out / "status.html").read_text()
            guide = (out / "guide.html").read_text()
            self.assertIn(f'href="{self.data["releaseUrl"]}"', home)
            self.assertIn(f'href="{self.data["checksums"]}"', guide)
            for url, _ in files.values():
                for doc in (home, status, guide):
                    self.assertIn(f'href="{url}"', doc)
            for ext, method in [(".deb", "deb"), (".AppImage", "portable")]:
                match = re.search(
                    rf'<textarea id="{method}Code"[^>]*>(.*?)</textarea>', home, re.S
                )
                guide_match = re.search(
                    rf'<textarea id="{method}Code"[^>]*>(.*?)</textarea>', guide, re.S
                )
                self.assertEqual(guide_match[1], match[1])
                self.assertIn(f'data-method="{method}"', guide)
                cmd = html.unescape(match[1])
                url, digest = files[ext]
                self.assertIn(url, cmd)
                self.assertIn(digest, cmd)
                self.assertLess(
                    cmd.index("sha256sum -c -", cmd.index('url="')),
                    cmd.index("sudo apt install" if method == "deb" else "ln -T"),
                )
                self.assertTrue(cmd.startswith("sh -eu -c '") and cmd.endswith("'"))
                subprocess.run(
                    ["sh", "-n"], input=cmd.split("'", 2)[1], text=True, check=True
                )
                if method == "portable":
                    self.assertIn('TMPDIR="$HOME/.cache/securemesh-tmp"', cmd)
                    self.assertIn("--appimage-extract ", cmd)
                    self.assertNotIn("--appimage-extract-and-run", cmd)
                    self.assertNotIn("sudo ", cmd)

    def test_reject_unreviewed_urls_or_shell_text(self):
        for key in ["url", "sha256"]:
            for addon in ["\n", '"', "$(date)", "'"]:
                with self.subTest(key=key, addon=addon):
                    data = json.loads(json.dumps(self.data))
                    linux = next(p for p in data["platforms"] if p["name"] == "Linux")
                    linux["links"][1][key] += addon
                    with self.assertRaises(ValueError):
                        release_files(data)

    def test_reject_stale_qr_release(self):
        self.data["releaseUrl"] += ".2"
        with self.assertRaises(ValueError):
            release_files(self.data)


if __name__ == "__main__":
    unittest.main()
