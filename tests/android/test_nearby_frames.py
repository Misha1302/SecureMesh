"""Run the minimum-MTU Android framing regressions on the host JDK."""
import subprocess
import tempfile
import unittest
from pathlib import Path


class NearbyFrameTests(unittest.TestCase):
    def test_bounded_ordered_frames(self):
        tests = Path(__file__).resolve().parent
        root = tests.parents[1]
        source = (root / "apps/client_flutter/android/app/src/main/java"
                  / "com/example/securemesh_client/NearbyFrames.java")
        with tempfile.TemporaryDirectory() as classes:
            subprocess.run(["javac", "-d", classes, source, tests / "NearbyFramesTest.java"],
                           check=True)
            subprocess.run(["java", "-cp", classes, "com.example.securemesh_client.NearbyFramesTest"],
                           check=True)
