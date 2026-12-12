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

    def test_private_input_waits_for_matching_edit_text_focus(self):
        target = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "true", "focused": "false",
        })
        focused = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "true", "focused": "true",
        })
        observations = iter([[target], [target], [focused]])
        state = {"ready": False}
        def snapshot(*args, **kwargs):
            nodes = next(observations)
            state["ready"] = focused in nodes
            return nodes
        def adb(*args, **kwargs):
            if args[:3] == ("shell", "input", "text"):
                self.assertTrue(state["ready"], "Input injection preceded target focus")
            return ""
        with patch.object(ui, "tap"), patch.object(ui, "snapshot", side_effect=snapshot) as read, \
                patch.object(ui, "adb", side_effect=adb), patch.object(ui.time, "sleep"):
            ui.type_field(target, "synthetic-focus-password")
        self.assertEqual(read.call_count, 3)

    def test_no_private_input_when_focus_cannot_be_observed(self):
        target = Element("node", package=ui.PACKAGE, **{"class": "android.widget.EditText", "password": "true"})
        with patch.object(ui, "tap"), patch.object(ui, "snapshot", return_value=[target]), \
                patch.object(ui, "wait_field_focus", side_effect=RuntimeError("Input focus unavailable")), \
                patch.object(ui, "adb") as adb:
            with self.assertRaises(RuntimeError):
                ui.type_field(target, "synthetic-focus-password")
        self.assertFalse(any(call.args[:3] == ("shell", "input", "text") for call in adb.call_args_list))

    def test_another_focused_same_kind_editor_cannot_receive_input(self):
        target = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "false", "focused": "false",
            "bounds": "[0,100][200,150]", "text": "",
        })
        other = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "false", "focused": "true",
            "bounds": "[0,0][200,50]", "text": "",
        })
        ready = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "false", "focused": "true",
            "bounds": "[0,80][200,130]", "text": "",
        })
        observations = iter([[other, target], [other, target], [other, ready]])
        state = {"ready": False}
        def snapshot(*args, **kwargs):
            nodes = next(observations)
            state["ready"] = ready in nodes
            return nodes
        def adb(*args, **kwargs):
            if args[:3] == ("shell", "input", "text"):
                self.assertTrue(state["ready"], "Input targeted the previously focused editor")
            return ""
        with patch.object(ui, "tap"), patch.object(ui, "snapshot", side_effect=snapshot), \
                patch.object(ui, "adb", side_effect=adb), patch.object(ui.time, "sleep"):
            ui.type_field(target, "synthetic-focus-input")

    def test_changed_editor_count_blocks_private_input(self):
        target = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "true", "bounds": "[0,100][200,150]",
        })
        other = Element("node", package=ui.PACKAGE, **{
            "class": "android.widget.EditText", "password": "false", "bounds": "[0,0][200,50]",
        })
        with patch.object(ui, "tap"), patch.object(ui, "snapshot", side_effect=[[other, target], [target]]), \
                patch.object(ui, "adb") as adb:
            with self.assertRaises(RuntimeError):
                ui.type_field(target, "synthetic-focus-password")
        self.assertFalse(any(call.args[:3] == ("shell", "input", "text") for call in adb.call_args_list))

    def test_missing_expected_text_is_not_written_to_the_failure(self):
        marker = "synthetic-private-message"
        with self.assertRaises(RuntimeError) as caught:
            ui.text_node(marker, timeout=0)
        self.assertNotIn(marker, str(caught.exception))


if __name__ == "__main__":
    unittest.main()
