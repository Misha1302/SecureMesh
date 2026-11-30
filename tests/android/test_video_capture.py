"""Synthetic controls for the protected Android video observation."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import video_capture as video

from video_capture import assess_screen, contains_tone, observer_status, verify_playback


class VideoObservationTests(unittest.TestCase):
    black = bytes(240 * 320 * 3)
    green = bytes((0, 255, 0)) * (240 * 320)
    control = b''.join(bytes([value]) * 3 * 240 * 80 for value in (0, 80, 160, 255))

    def evaluate(self, screen, control, speaker='PASS'):
        evidence = dict(screenObserver=observer_status(control), linuxDecode='PASS', speakerTone=speaker,
                        physicalPlayback='BLOCKED', androidPlaybackVerified=False)
        assess_screen(screen, evidence)
        return evidence

    def test_black_with_working_observer_passes_only_automation(self):
        evidence = self.evaluate(self.black, self.control)
        verify_playback(evidence)
        self.assertEqual(evidence['automatedVideo'], 'PASS')
        self.assertEqual(evidence['screenPrivacy'], 'PASS')
        self.assertEqual(evidence['physicalPlayback'], 'BLOCKED')
        self.assertFalse(evidence['androidPlaybackVerified'])

    def test_visible_private_lens_fails(self):
        evidence = self.evaluate(self.green, self.control)
        self.assertEqual(evidence['screenPrivacy'], 'FAIL')
        with self.assertRaises(RuntimeError):
            verify_playback(evidence)

    def test_blind_observer_unreadable_or_nonblack_capture_cannot_pass(self):
        for screen, control in [(self.black, self.black), (self.black, b''), (b'', self.control),
                                (self.control, self.control)]:
            evidence = self.evaluate(screen, control)
            self.assertEqual(evidence['screenPrivacy'], 'INSUFFICIENT_EVIDENCE')
            with self.assertRaises(RuntimeError):
                verify_playback(evidence)

    def test_missing_speaker_or_linux_decode_cannot_pass(self):
        self.assertFalse(contains_tone(b''))
        for key in ('linuxDecode', 'speakerTone'):
            evidence = self.evaluate(self.black, self.control)
            evidence[key] = 'FAIL'
            with self.assertRaises(RuntimeError):
                verify_playback(evidence)

    def test_partial_failure_persists_completed_stages_and_build_identity(self):
        def stop(*args):
            evidence = args[-2]
            evidence.update(linuxDecode='PASS', linuxRecipientOpened=True, bytes=500, speakerTone='FAIL')
            raise RuntimeError('fixture')

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'interop.json'
            path.write_text(json.dumps({'apkSha256': 'synthetic', 'androidApi': '35'}))
            def adb(*args, **kwargs):
                return '1' if 'ro.kernel.qemu' in args else 'OK'
            with patch.object(video.ui, 'adb', side_effect=adb), patch.object(video, 'check_observer') as observer, \
                 patch.object(video, 'exercise', side_effect=stop), self.assertRaisesRegex(RuntimeError, 'fixture'):
                video.capture(root, root, None, '', '', None, lambda: None)
            observer.assert_not_called()
            data = json.loads(path.read_text())
            self.assertEqual((data['apkSha256'], data['androidApi']), ('synthetic', '35'))
            e = data['videoCapture']
            self.assertEqual((e['linuxDecode'], e['speakerTone'], e['automatedVideo']), ('PASS', 'FAIL', 'FAIL'))
            self.assertEqual((e['screenPrivacy'], e['physicalPlayback']), ('NOT_RUN', 'BLOCKED'))


if __name__ == '__main__':
    unittest.main()
