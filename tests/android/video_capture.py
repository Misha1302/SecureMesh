"""Record the virtual camera and microphone in the installed, unmodified APK."""
import array
import contextlib
import base64
import hashlib
import json
import math
import re
import subprocess
import sys
import time
import urllib.request

import android_ui as ui


def run(*args):
    return subprocess.check_output(args, timeout=30)


def exact(*labels):
    def matches(node):
        text = [node.get(key, '').strip() for key in ('content-desc', 'text')]
        if any(value.startswith(('Video unavailable.', 'Видео недоступно.'))
               for value in text):
            raise RuntimeError(f'Android video became unavailable before {labels[0]}')
        return node.get('enabled') == 'true' and any(value in labels for value in text)

    return ui.wait_node(labels[0], matches)


def green_pixels(rgb):
    return sum(g > 130 and g > 2 * r and g > 2 * b for r, g, b in zip(
        rgb[::3], rgb[1::3], rgb[2::3]))


def mono_pcm(raw):
    pcm = array.array('h')
    if len(raw) % pcm.itemsize:
        return pcm
    pcm.frombytes(raw)
    if sys.byteorder != 'little':
        pcm.byteswap()
    return pcm


def tone_windows(raw, frequencies):
    # Mono s16le at 8 kHz. Count disjoint 200-ms windows whose strongest
    # candidate explains over 30% of total energy, above the silence floor.
    counts = dict.fromkeys(frequencies, 0)
    pcm = mono_pcm(raw)
    size = 1600
    references = {}
    for frequency in counts:
        angle = 2 * math.pi * frequency / 8000
        references[frequency] = ([math.sin(angle * i) for i in range(size)],
                                 [math.cos(angle * i) for i in range(size)])
    for offset in range(0, len(pcm) - size + 1, size):
        samples = pcm[offset:offset + size]
        power = sum(v*v for v in samples)
        if power < size * 25**2:
            continue
        energies = {}
        for frequency, (sine, cosine) in references.items():
            a = sum(v*w for v, w in zip(samples, sine))
            b = sum(v*w for v, w in zip(samples, cosine))
            energies[frequency] = 2 * (a*a + b*b)
        best = max(energies, key=energies.get)
        if energies[best] > 0.30 * size * power:
            counts[best] += 1
    return counts


def contains_tone(raw):
    return tone_windows(raw, [733])[733] > 0


@contextlib.contextmanager
def speaker_monitor(path):
    with path.open('wb') as output:
        listen = subprocess.Popen(['parec', '--device=mesh_speaker.monitor',
                                   '--rate=8000', '--channels=1', '--format=s16le',
                                   '--raw'], stdout=output)
        try:
            yield
        finally:
            listen.terminate()
            listen.wait(timeout=10)


def configure_emulator_speaker(evidence):
    # These are private null-sink fixtures. Never change a default host device.
    def rows(kind):
        return json.loads(run('pactl', '-f', 'json', 'list', kind))

    def levels(device):
        return {'mute': device['mute'],
                'volume': [v['value'] for v in device['volume'].values()]}

    def route():
        sink, = (r for r in rows('sinks') if r['name'] == 'mesh_speaker'
                 and r['driver'] == 'module-null-sink.c')
        monitor, = (r for r in rows('sources') if r['name'] == 'mesh_speaker.monitor')
        outputs = [r for r in rows('sink-inputs') if r['sink'] == sink['index']
                   and r['properties'].get('application.process.binary') == 'qemu-system-x86_64']
        if len(outputs) != 1:
            raise RuntimeError(f'Expected one QEMU output on the test speaker, found {len(outputs)}')
        stream, = outputs
        return stream['index'], {'sink': levels(sink), 'monitor': levels(monitor),
                                 'emulator': levels(stream)}

    stream, before = route()
    evidence['speakerHostBefore'] = before
    for target, device in [('sink', 'mesh_speaker'), ('source', 'mesh_speaker.monitor'),
                           ('sink-input', str(stream))]:
        run('pactl', f'set-{target}-mute', device, '0')
        run('pactl', f'set-{target}-volume', device, '100%')
    current, after = route()
    evidence['speakerHostAfter'] = after
    if current != stream:
        raise RuntimeError('Test speaker output switched during setup')

    # Query the guest's advertised range rather than assuming a particular AVD.
    def guest_volume():
        reply = ui.adb('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get')
        result = re.search(r'volume is (\d+) in range \[0\.\.(\d+)\]', reply)
        if result is None:
            raise RuntimeError('Could not read the emulator media volume')
        return tuple(map(int, result.groups()))

    old, maximum = guest_volume()
    evidence['speakerGuestBefore'] = old
    if maximum <= 0:
        raise RuntimeError('Emulator media volume is unavailable')
    ui.adb('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--set', str(maximum))
    actual, _ = guest_volume()
    evidence['speakerGuestAfter'] = actual
    evidence['speakerGuestMaximum'] = maximum
    # The independent reference and app tone decide the result, including when
    # the emulator's mixer caps the requested index. Preserve actual values.


def speaker_reference(root):
    # Exercise Android's system player and the same virtual output. A distinct
    # frequency played after the private sample cannot satisfy the private oracle.
    clip = root / 'speaker-control.wav'
    run('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i',
        'sine=frequency=997:duration=5:sample_rate=48000',
        # FFmpeg's sine source peaks at 1/8 scale. Drive the independent
        # calibration tone at half scale before stereo conversion.
        '-af', 'volume=4', '-ac', '2', str(clip))
    return system_playback_sample(clip, root / 'speaker-control.pcm')


def diagnose_speaker_monitor(root):
    # Run after both app and guest sampling. Only a synthetic host reference
    # enters this fresh capture; its verdict cannot qualify Android playback.
    output = root / 'host-speaker-control.pcm'
    with speaker_monitor(output):
        run('paplay', '--device=mesh_speaker', str(root / 'speaker-control.wav'))
    pcm = output.read_bytes()
    count = tone_windows(pcm, (997,))[997]
    return {'samples': len(pcm) // 2, 'peakS16': max(map(abs, mono_pcm(pcm)), default=0),
            'windows997Hz': count, 'status': 'PASS' if count >= 2 else 'INSUFFICIENT_EVIDENCE'}


def system_playback_sample(clip, sample):
    # Both files are synthetic fixtures on our disposable, calibrated emulator.
    remote = '/data/local/tmp/securemesh-observer-' + clip.name
    ui.adb('push', str(clip), remote)
    try:
        with speaker_monitor(sample):
            ui.adb('shell', 'stagefright', '-a', '-o', remote)
            time.sleep(.5)
        return sample.read_bytes()
    finally:
        ui.adb('shell', 'rm', '-f', remote)


def assess_speaker(sample, reference, evidence, duration):
    # A 200-ms window resolves 5 Hz. Learn the virtual output clock from the
    # independent 997-Hz reference, limited to two bins (about one percent).
    controls = tone_windows(reference, (987, 992, 997, 1002, 1007))
    observed = [hz for hz, windows in controls.items() if windows >= 2]
    evidence.update(speakerObserver='PASS' if observed else 'INSUFFICIENT_EVIDENCE',
                    speakerControlHz=997, speakerControlSamples=len(reference) // 2,
                    speakerControlObservedHz=observed,
                    speakerControlPeakS16=max(map(abs, mono_pcm(reference)), default=0),
                    speakerControlWindows=controls,
                    speakerSamples=len(sample) // 2,
                    speakerPeakS16=max(map(abs, mono_pcm(sample)), default=0))
    if not observed or len(sample) // 2 < int(duration * 8000):
        evidence['speakerTone'] = 'INSUFFICIENT_EVIDENCE'
        return
    candidates = {733, *(733 * hz / 997 for hz in observed)}
    matches = sum(tone_windows(sample, candidates).values())
    evidence.update(speakerMatchedWindows=matches, speakerTone='PASS' if matches >= 2 else 'FAIL')


def capture(root, report, peer, token, group, delivery, open_profile):
    if ui.adb('shell', 'getprop', 'ro.kernel.qemu').strip() != '1':
        raise RuntimeError('Virtual media test requires a disposable emulator')
    path = report / 'interop.json'
    data = json.loads(path.read_text())
    evidence = dict(syntheticLens='green', microphoneAndSpeakerHz=733,
                    linuxRecipientOpened=False, androidPlaybackVerified=False,
                    linuxDecode='NOT_RUN', speakerTone='NOT_RUN', screenPrivacy='NOT_RUN',
                    screenObserver='NOT_RUN', speakerObserver='NOT_RUN', physicalPlayback='BLOCKED',
                    automatedVideo='NOT_RUN')
    data['videoCapture'] = evidence

    def save():
        pending = path.with_suffix('.json.tmp')
        pending.write_text(json.dumps(data, indent=2) + '\n')
        pending.replace(path)

    save()
    try:
        # The media case requires an interactive display throughout recording.
        # Screen-off behavior has a separate fixture and this AVD is disposable.
        ui.adb('shell', 'svc', 'power', 'stayon', 'true')
        ui.adb('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP')
        open_profile()
        ui.adb('shell', 'pm', 'grant', ui.PACKAGE, 'android.permission.CAMERA')
        ui.adb('shell', 'pm', 'grant', ui.PACKAGE, 'android.permission.RECORD_AUDIO')
        if 'OK' not in ui.adb('emu', 'avd', 'hostmicon'):
            raise RuntimeError('Unable to enable the virtual microphone')
        exercise(root, report, peer, token, group, delivery, evidence, save)
    except Exception:
        evidence['automatedVideo'] = 'FAIL'
        with contextlib.suppress(RuntimeError, TimeoutError, OSError):
            (report / 'android-video-logcat.txt').write_text(ui.adb(
                'logcat', '-d', '-t', '2500', 'CameraX:V', 'Camera2CameraImpl:V',
                'Recorder:V', 'VideoCapture:V', 'MediaCodec:W', 'AndroidRuntime:E',
                '*:S', check=False))
        raise
    finally:
        save()


def foreground(package):
    state = ui.adb('shell', 'dumpsys', 'window')
    return any('mCurrentFocus=' in line and re.search(r'\s' + re.escape(package) + '/', line)
               for line in state.splitlines())


def read_screen(package):
    # Reject captures spanning an activity transition. Keep raw pixels in memory only.
    try:
        if not foreground(package):
            return b''
        png = run('adb', 'exec-out', 'screencap', '-p')
        pixels = subprocess.run(['convert', 'png:-', '-resize', '240x320!', '-depth', '8', 'rgb:-'],
                                input=png, capture_output=True, check=True, timeout=10).stdout
        return pixels if len(pixels) == 240 * 320 * 3 and foreground(package) else b''
    except (subprocess.SubprocessError, OSError, RuntimeError, TimeoutError):
        return b''


def observer_status(rgb):
    # Require contrast and multiple populated luminance bands in the content area.
    if len(rgb) != 240 * 320 * 3:
        return 'INSUFFICIENT_EVIDENCE'
    bands = [0] * 16
    for y in range(32, 288, 2):
        for x in range(24, 216, 2):
            i = 3 * (240 * y + x)
            r, g, b = rgb[i:i + 3]
            bands[((r + 2*g + b) // 4) // 16] += 1
    visible = [i for i, count in enumerate(bands) if count >= 16]
    if len(visible) >= 3 and visible[-1] - visible[0] >= 6:
        return 'PASS'
    return 'INSUFFICIENT_EVIDENCE'


def check_observer():
    if ui.adb('shell', 'getprop', 'ro.kernel.qemu').strip() != '1':
        raise RuntimeError('Screenshot control requires a disposable emulator')
    ui.adb('shell', 'am', 'start', '-W', '-a', 'android.settings.SETTINGS')
    # Cold start can briefly expose the launch splash before settings is drawn.
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        if observer_status(read_screen('com.android.settings')) == 'PASS':
            return 'PASS'
        time.sleep(.4)
    return 'INSUFFICIENT_EVIDENCE'


def assess_screen(pixels, evidence):
    if len(pixels) != 240 * 320 * 3:
        status, reason = 'INSUFFICIENT_EVIDENCE', 'unreadable-or-unfocused-window'
    else:
        count = green_pixels(pixels)
        evidence['screenGreenPixels'] = count
        if count >= 800:
            status, reason = 'FAIL', 'private-lens-visible'
        elif evidence['screenObserver'] != 'PASS':
            status, reason = 'INSUFFICIENT_EVIDENCE', 'positive-control-missing'
        elif any(pixels):
            status, reason = 'INSUFFICIENT_EVIDENCE', 'incomplete-blackout'
        else:
            status, reason = 'PASS', 'protected-window-black'
    evidence.update(screenPrivacy=status, screenPrivacyReason=reason)


def verify_playback(evidence):
    if any(evidence[k] != 'PASS' for k in ('linuxDecode', 'speakerTone', 'speakerObserver', 'screenObserver', 'screenPrivacy')):
        raise RuntimeError(f"Android video: Linux={evidence['linuxDecode']}, speaker={evidence['speakerTone']}, "
                           f"speaker control={evidence['speakerObserver']}, screen control={evidence['screenObserver']}, "
                           f"privacy={evidence['screenPrivacyReason']}")
    evidence['automatedVideo'] = 'PASS'


def exercise(root, report, peer, token, group, delivery, evidence, save):
    stim = subprocess.Popen([
        'ffmpeg', '-nostdin', '-loglevel', 'error', '-re', '-f', 'lavfi', '-i',
        'sine=frequency=733:sample_rate=48000', '-f', 'pulse', '-device',
        'mesh_mic', 'synthetic-camera-audio',
    ])
    try:
        ui.tap(ui.composer_button('video'))
        ui.tap(exact('Record', 'Записать'))
        # A busy UIAutomator can miss the transient recording button. The
        # preview and the subsequently decrypted clip prove capture completed.
        ui.tap(exact('Send', 'Отправить'))
        if stim.poll() is not None:
            raise RuntimeError('Synthetic microphone source stopped unexpectedly')
    finally:
        if stim.poll() is None:
            stim.terminate()
            stim.wait(timeout=10)

    # Reopen the current group on the real Linux recipient and authenticate the
    # delivered video through its MLS event, private blob and own local key.
    deadline = time.monotonic() + 100
    while time.monotonic() < deadline:
        delivery.sync(peer, token, group)
        timeline = peer.call('timeline', group=group)['messages']
        video = next((m for m in timeline if not m['own'] and
                      (m.get('attachment') or {}).get('media') == 'video'), None)
        if video:
            break
        time.sleep(2)
    else:
        raise RuntimeError('Linux recipient did not receive the video envelope')
    metadata = video['attachment']
    req = urllib.request.Request(
        delivery.BASE + f"/v1/conversations/{group}/blobs/{metadata['blobId']}",
        headers={'Authorization': 'Bearer ' + token})
    with urllib.request.urlopen(req, context=delivery.TLS, timeout=20) as response:
        cipher = response.read(4*1024*1024 + 17)
    if len(cipher) != metadata['size'] + 16 or metadata['size'] > 4*1024*1024:
        raise RuntimeError('Invalid attachment size')
    opened = peer.call('attachment_open', group=group, id=video['id'],
                       ciphertext=base64.b64encode(cipher).decode())
    clip = root / 'emulated-camera.mp4'
    clip.write_bytes(base64.b64decode(opened['data'], validate=True))
    evidence.update(linuxRecipientOpened=True, bytes=clip.stat().st_size,
                    sha256=hashlib.sha256(clip.read_bytes()).hexdigest(), linuxDecode='FAIL')
    save()
    probe = json.loads(run('ffprobe', '-v', 'error', '-show_streams', '-show_format',
                           '-of', 'json', str(clip)))
    duration = float(probe['format']['duration'])
    evidence['durationSeconds'] = duration
    evidence['audioCodec'] = next((t['codec_name'] for t in probe['streams'] if t['codec_type'] == 'audio'), None)
    kinds = {stream['codec_type'] for stream in probe['streams']}
    if kinds != {'audio', 'video'} or not 9 <= duration <= 14:
        raise RuntimeError('Recorded video missing its sound track or duration bound')
    rgb = run('ffmpeg', '-v', 'error', '-ss', '2', '-i', str(clip), '-frames:v', '1',
              '-vf', 'crop=iw/2:ih/2,scale=48:48', '-pix_fmt', 'rgb24', '-f', 'rawvideo', '-')
    pcm = run('ffmpeg', '-v', 'error', '-i', str(clip), '-vn', '-ac', '1',
              '-ar', '8000', '-f', 's16le', '-')
    input_windows = tone_windows(pcm, (733,))[733]
    evidence.update(linuxGreenPixels=green_pixels(rgb), linuxMicrophoneTone=input_windows > 0,
                    linuxMicrophoneWindows=input_windows)
    if evidence['linuxGreenPixels'] < 1000 or not evidence['linuxMicrophoneTone']:
        raise RuntimeError('Decoded media does not reproduce the synthetic lens and microphone')

    evidence['linuxDecode'] = 'PASS'
    save()

    configure_emulator_speaker(evidence)
    save()
    ui.tap(ui.text_node('Play video', 'Смотреть видео'))
    play = exact('Play', 'Смотреть')
    # Monitor ONLY the Android speaker sink: input and output are isolated.
    speaker = root / 'speaker.pcm'
    with speaker_monitor(speaker):
        ui.tap(play)
        deadline = time.monotonic() + duration + 1
        time.sleep(4)
        pixels = read_screen(ui.PACKAGE)
        time.sleep(max(0, deadline - time.monotonic()))
    sample = speaker.read_bytes()
    evidence['speakerSamples'] = len(sample) // 2
    # Public controls run after sampling, with the private player backgrounded.
    # This releases its audio focus before Android's independent reference player.
    evidence['screenObserver'] = check_observer()
    assess_screen(pixels, evidence)
    save()
    evidence.update(speakerObserver='INSUFFICIENT_EVIDENCE', speakerTone='INSUFFICIENT_EVIDENCE')
    reference = speaker_reference(root)
    assess_speaker(sample, reference, evidence, duration)
    if evidence['speakerObserver'] != 'PASS':
        save()
        try:
            evidence['hostSpeakerMonitor'] = diagnose_speaker_monitor(root)
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            evidence['hostSpeakerMonitor'] = {'status': 'INSUFFICIENT_EVIDENCE', 'error': type(error).__name__}
    if evidence['speakerTone'] == 'FAIL':
        # Compare exactly the freshly captured, recipient-decrypted MP4 before
        # fixture teardown. A reference-player result never changes the app verdict.
        save()
        reference_playback = {'speakerTone': 'INSUFFICIENT_EVIDENCE'}
        evidence['sameClipSystemPlayer'] = reference_playback
        try:
            system_sample = system_playback_sample(clip, root / 'same-clip-speaker.pcm')
            assess_speaker(system_sample, reference, reference_playback, duration)
        except (OSError, RuntimeError, subprocess.SubprocessError) as error:
            reference_playback['error'] = type(error).__name__
    verify_playback(evidence)
    print('PASS: Linux decoded the recorded tracks, Android played the test tone, '
          'and its protected window was black in a calibrated screenshot.')
