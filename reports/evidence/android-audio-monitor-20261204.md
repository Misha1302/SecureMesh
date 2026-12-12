# Android 35 audio calibration

Revision `510f5f410f5f21eafce0d3f65c5f17de573c3531` adds an independent host-to-monitor measurement when the Android system-player control fails. The application and guest reference captures have already finished by the time the host plays the synthetic 997 Hz WAV. The diagnostic only publishes sample counts, levels and detected windows. The original guest and application playback gates still decide the result.

## Hosted observations

All three jobs used emulator 37.3.10.0 (16970787). The test source for video capture was identical in the passing and latest failing runs. Each row is from `video-api35/interop.json` inside the linked CI artifact.

| Hosted run and artifact | Linux decoded microphone windows | System control peak (s16) | System control windows | App tone | SHA-256 of JSON |
|---|---:|---:|---|---|---|
| [47377791647](https://github.com/Misha1302/SecureMesh/actions/runs/47377791647/artifacts/15865121415) | 8 | 1 | 0 in all 5 bins, 44,479 samples | Insufficient reference, 100,694 samples | `7f83e114fd4a57eb8d0fd8b7b1722cecadb8995ca83c23ddbcfb22dd2871495c` |
| [47365413266](https://github.com/Misha1302/SecureMesh/actions/runs/47365413266/artifacts/15858912673) | 53 | 21,811 | 25 at 1002 Hz, 1 at 997 Hz | 39 windows | `96e72a9a3c7e0345945d0a6c764d531ebac1a182e8ed5784f2e5f7678ea01371` |
| [47353449705](https://github.com/Misha1302/SecureMesh/actions/runs/47353449705/artifacts/15852248952) | 5 | 12,031 | 24 at 1002 Hz, 1 at 997 Hz | 0 windows, including replay of the same MP4 through the system player | `e447a2569b37c1ff4c2ec74cd880fffef4205eafa053edafa98b1d5227c3112b` |

In the latest failed run the independent reference was effectively silent. The host sink, monitor and QEMU stream reported unmuted at unity gain, and the guest reported media volume 15 of 15. The artifact has no direct host-to-monitor calibration and no per-playback guest routing trace. This leaves the historical source of silence unresolved. Its failed verdict stands.

## Isolated local measurements

An API 35 x86_64 Google APIs AVD used KVM, emulator 37.1.11.0 (15917651), Xvfb, a private PulseAudio daemon, separate `mesh_mic` and `mesh_speaker` null sinks, and a container with `--network none`. The probe ran `configure_emulator_speaker`, `speaker_reference` with Android `stagefright`, `assess_speaker` and the new `diagnose_speaker_monitor`. Each host capture used a separate `parec` invocation on `mesh_speaker.monitor`. After recording the normal baseline, the probe muted only the QEMU sink input and repeated. It then muted the monitor and repeated the host control.

| Condition | Guest control | Direct host control |
|---|---|---|
| Normal | 49,505 samples, peak 710, 18 matched windows, PASS | 40,051 samples, peak 12,078, 25 windows, PASS |
| QEMU output muted | 52,113 samples, peak 0, 0 windows, INSUFFICIENT_EVIDENCE | 40,034 samples, peak 11,752, 25 windows, PASS |
| Monitor muted | No guest sample requested | 40,046 samples, peak 0, 0 windows, INSUFFICIENT_EVIDENCE |

`python3 -m unittest discover -s tests/android -p 'test_*.py'` passed 20 tests. A regression asserts that even a successful host probe cannot promote an uncalibrated guest or application sample. The local run exercised the audio observation path on a disposable emulator. Full APK recording/playback with server-backed delivery on the new revision and physical speaker playback require separate evidence.
