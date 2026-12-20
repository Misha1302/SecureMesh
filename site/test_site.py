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
                    self.assertIn(f'data-bookmark="{page.stem}"', markup)
                    self.assertIn(f'href="index.html#{page.stem}"', markup)
                    self.assertNotIn("<main", markup)
            files = release_files(self.data)
            home = (out / "index.html").read_text()
            self.assertIn('id="theme"', home)
            self.assertEqual(home.count("<main>"), 1)
            self.assertNotIn("<dialog", home)
            self.assertNotRegex(home, r'href="[^"/]+\.html')
            menu = re.search(r'<nav id="menu".*?</nav>', home, re.S)
            chapters = re.findall(r'<section id="([^"]+)" class="chapter">', home)
            self.assertEqual(
                chapters,
                [
                    "install",
                    "guide",
                    "network",
                    "security",
                    "architecture",
                    "status",
                    "faq",
                ],
            )
            self.assertEqual(re.findall(r'href="#([^"]+)"', menu[0]), chapters)
            for tag in (
                "architecture-media",
                "security-media",
                "network-limits",
                "security-limits",
                "packages",
                "measurements",
                "mail",
                "demo",
                "passwordless",
            ):
                self.assertIn(f'id="{tag}"', home)
            self.assertIn(f'href="{self.data["releaseUrl"]}"', home)
            self.assertIn(f'href="{self.data["checksums"]}"', home)
            for url, _ in files.values():
                self.assertIn(f'href="{url}"', home)
            for ext, method in [(".deb", "deb"), (".AppImage", "portable")]:
                match = re.search(
                    rf'<textarea id="{method}Code"[^>]*>(.*?)</textarea>', home, re.S
                )
                self.assertEqual(home.count(f'id="{method}Code"'), 1)
                self.assertIn(f'data-method="{method}"', home)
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
