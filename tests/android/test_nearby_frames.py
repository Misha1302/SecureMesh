"""Run the minimum-MTU Android framing regressions on the host JDK."""
import subprocess
import tempfile
import unittest
from pathlib import Path


class NearbyFrameTests(unittest.TestCase):
    def test_bounded_ordered_frames(self):
        tests = Path(__file__).resolve().parent
        root = tests.parents[1]
        sources = (root / "apps/client_flutter/android/app/src/main/java"
                   / "com/example/securemesh_client")
        with tempfile.TemporaryDirectory() as classes:
            for name in ("NearbyFrames", "NearbySealedFrames"):
                subprocess.run(["javac", "-d", classes, sources / f"{name}.java",
                                tests / f"{name}Test.java"], check=True)
                subprocess.run(["java", "-cp", classes, f"com.example.securemesh_client.{name}Test"],
                               check=True)
