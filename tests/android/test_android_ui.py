import subprocess
import traceback
import unittest
from unittest.mock import patch
from xml.etree.ElementTree import Element

import android_ui as ui


class AndroidUiTests(unittest.TestCase):
    def test_timed_out_input_never_repeats_or_discloses_its_arguments(self):
        marker = "synthetic-private-input"
        args = ["adb", "shell", "input", "text", marker]
        with patch.object(subprocess, "run", side_effect=subprocess.TimeoutExpired(args, 1)) as run:
            try:
                ui.adb(*args[1:])
            except TimeoutError:
                rendered = traceback.format_exc()
            else:
                self.fail("expected a timeout")
        self.assertEqual(run.call_count, 1)
        self.assertNotIn(marker, rendered)
        self.assertIn("ADB shell", rendered)

    def test_transient_timeout_retries_read_and_returns_a_fresh_node(self):
        button = Element("node", package=ui.PACKAGE, text="ok")
        with patch.object(ui, "snapshot", side_effect=[TimeoutError(), [button]]) as read:
            self.assertIs(ui.wait_node("button", lambda n: n.get("text") == "ok"), button)
        self.assertEqual(read.call_count, 2)

    def test_missing_expected_text_is_not_written_to_the_failure(self):
        marker = "synthetic-private-message"
        with self.assertRaises(RuntimeError) as caught:
            ui.text_node(marker, timeout=0)
        self.assertNotIn(marker, str(caught.exception))


if __name__ == "__main__":
    unittest.main()
