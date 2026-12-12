# Local Whisper opt-in execution, 2026-12-11

Scope: the three previously skipped scenarios in `voice_transcription_test.dart`, plus the existing unavailable-model/sandbox negative test. Linux host only; no platform-wide qualification or ASR accuracy claim. Both inference fixtures contain one second of synthetic silence, not recorded speech.

Before executing inference, SHA-256 of the existing 145262807-byte `~/.cache/whisper/base.pt` was compared with the official OpenAI Whisper model manifest, retrieved on 2026-12-11:

https://raw.githubusercontent.com/openai/whisper/main/whisper/__init__.py

The `base` URL embeds expected hash `ed3a0b6b1c0edf879ad9b11b1af5a0e6ab5db9205f891f668f8b0e6c6326e34e`; the local file matched. No model download or unverified checkpoint execution was performed. The model directory was additionally mounted read-only for the test. `HOME` was not changed.

Installed tools: openai-whisper 20250625, torch 2.14.0, bubblewrap 0.12.0. Inference uses the unchanged production implementation: CPU, one thread, network/PID/IPC isolation, tmpfs plaintext scratch, read-only model, 120-second CPU and two-minute wall-time limits, 8-GiB address-space and 1-MiB file-size bounds. These existing limits were not relaxed.

The test process itself runs in an additional private PID namespace and private `/dev/shm` tmpfs, with networking disabled. Thus its sweeper cannot delete another host application's scratch directories, even if names match. Inner production sandbox isolation remains enabled. No real user audio was supplied.

Actual command from apps/client_flutter (SDK/cache paths are existing local development tools):

```sh
SECUREMESH_LOCAL_WHISPER_TEST=1 \
PUB_CACHE=/home/micodiy/SecureMesh/.local/mass-launch/.local/pub-cache \
/usr/bin/bwrap --bind / / --unshare-pid --unshare-net --die-with-parent \
  --proc /proc --dev /dev --tmpfs /dev/shm \
  --ro-bind /home/micodiy/.cache/whisper /home/micodiy/.cache/whisper \
  -- /home/micodiy/SecureMesh/.local/mass-launch/.local/flutter/bin/flutter \
  test --no-pub --concurrency=1 test/voice_transcription_test.dart
```

Initial wrapper failed before Flutter because `/dev/null` was inaccessible without an explicit `--dev /dev`; exit 1. Adding the private device mount fixed the wrapper.

First actual test execution: exit 1, two pass and two fail on Flutter's default 30-second test timeout. Raw: `local-whisper-initial-timeout.log`. The sweep test then resumed after teardown had removed its fixtures, producing a late existence assertion. This is not evidence that the production sweeper deletes live-owner directories. Its simulated live owner also slept only 30 seconds, too short to span the allowed two-minute inference.

Test-only fixes: derive inference test watchdog from `LocalVoiceTranscription.maxRuntime + 1 minute`, keep the active-owner process alive for `maxRuntime + 2 minutes`, register cancellation on teardown, and print measured service-call durations. Production resource/sandbox/time bounds remain unchanged. The cancellation-preflight test retains its default timeout.

Intermediate run with fixed three-minute watchdog: exit 0, all four tests pass, zero skipped, about 58 seconds total. Raw: `local-whisper-intermediate-green.log`. Final source run and durations are recorded below and in `local-whisper-opt-in.log`.

The measured durations include preflight, process/model startup and inference. On this shared host even one second of silence takes tens of seconds, so this is not evidence of fast or interactive ASR. Speech accuracy, language quality, cancellation after capture/model load, memory benchmarking, OS crash recovery and non-Linux platforms remain separately unqualified.

PRODUCTION_APPROVED=false

Final run: exit 0, all four tests pass, zero skipped; total approximately 83 seconds. Measured service-call durations: sweep fixture 40647 ms; silence fixture 40470 ms. Source and installed-input SHA-256 values are in `local-whisper-inputs.sha256`. These timings reflect this shared host/run only.
