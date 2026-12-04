"""Synthetic controls for the protected Android video observation."""
import array
import json
import math
import random
import sys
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
                        speakerObserver='PASS',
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

    def test_system_player_success_cannot_qualify_failed_app_playback(self):
        evidence = self.evaluate(self.black, self.control, speaker='FAIL')
        evidence['sameClipSystemPlayer'] = {'speakerTone': 'PASS'}
        with self.assertRaises(RuntimeError):
            verify_playback(evidence)

    def test_working_host_cannot_qualify_inaudible_guest_control(self):
        e = self.evaluate(self.black, self.control)
        video.assess_speaker(b'\x01\x00' * 6400, bytes(12800), e, duration=.8)
        self.assertEqual(e['speakerPeakS16'], 1)
        self.assertEqual(e['speakerObserver'], 'INSUFFICIENT_EVIDENCE')
        e['hostSpeakerMonitor'] = {'status': 'PASS', 'windows997Hz': 25}
        with self.assertRaises(RuntimeError):
            verify_playback(e)

    def test_blind_observer_unreadable_or_nonblack_capture_cannot_pass(self):
        for screen, control in [(self.black, self.black), (self.black, b''), (b'', self.control),
                                (self.control, self.control)]:
            evidence = self.evaluate(screen, control)
            self.assertEqual(evidence['screenPrivacy'], 'INSUFFICIENT_EVIDENCE')
            with self.assertRaises(RuntimeError):
                verify_playback(evidence)

    def test_missing_speaker_or_linux_decode_cannot_pass(self):
        self.assertFalse(contains_tone(b''))
        for key in ('linuxDecode', 'speakerTone', 'speakerObserver'):
            evidence = self.evaluate(self.black, self.control)
            evidence[key] = 'FAIL'
            with self.assertRaises(RuntimeError):
                verify_playback(evidence)

    def test_speaker_setup_rejects_emulator_output_on_another_sink(self):
        def read_route(*args):
            self.assertEqual(args[:4], ('pactl', '-f', 'json', 'list'))
            return json.dumps({
                'sinks': [{'index': 7, 'name': 'mesh_speaker', 'driver': 'module-null-sink.c'}],
                'sources': [{'name': 'mesh_speaker.monitor'}],
                'sink-inputs': [{'sink': 1, 'properties': {
                    'application.process.binary': 'qemu-system-x86_64'}}],
            }[args[-1]])

        with patch.object(video, 'run', side_effect=read_route), patch.object(video.ui, 'adb') as adb:
            with self.assertRaisesRegex(RuntimeError, 'Expected one QEMU output'):
                video.configure_emulator_speaker({})
            adb.assert_not_called()

    def test_speaker_requires_calibrated_repeated_private_tone(self):
        def pcm(values):
            raw = array.array('h', values)
            if sys.byteorder != 'little':
                raw.byteswap()
            return raw.tobytes()

        def tone(hz, size=6400):
            return pcm(int(6000 * math.sin(2 * math.pi * hz * i / 8000)) for i in range(size))

        def assess(sample, reference):
            evidence = {}
            video.assess_speaker(sample, reference, evidence, duration=.8)
            return evidence['speakerObserver'], evidence['speakerTone']

        # One bin of virtual output clock drift cancels a point measurement.
        shifted = tone(738)
        self.assertFalse(contains_tone(shifted))
        self.assertEqual(assess(shifted, tone(1002)), ('PASS', 'PASS'))
        self.assertEqual(assess(shifted, tone(997)), ('PASS', 'FAIL'))
        self.assertEqual(assess(tone(733), bytes(12800)),
                         ('INSUFFICIENT_EVIDENCE', 'INSUFFICIENT_EVIDENCE'))
        self.assertEqual(assess(tone(733, 1600), tone(997)), ('PASS', 'INSUFFICIENT_EVIDENCE'))
        rng = random.Random(37)
        for invalid in (bytes(12800), tone(997), tone(760), tone(733, 1600) + bytes(9600),
                        pcm(rng.randrange(-6000, 6000) for _ in range(6400))):
            self.assertEqual(assess(invalid, tone(997)), ('PASS', 'FAIL'))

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
