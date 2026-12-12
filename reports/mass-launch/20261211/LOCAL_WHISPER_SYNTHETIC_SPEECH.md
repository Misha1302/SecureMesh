# Positive local ASR scenario (2026-12-11)

`voice_transcription_speech_test.dart` adds a positive result check that an empty-string recognizer cannot satisfy. No production source changes.

The fixture is generated locally by `/usr/bin/espeak-ng`, English US voice, rate 145: “Hello world. This is a private message. Please send the message tomorrow.” `/usr/bin/ffmpeg` converts it to 16-kHz mono signed 16-bit PCM, then the application's VoiceSamples serializer creates its supported canonical WAV. Fixture audio and production inference scratch live only on private tmpfs. There is no personal voice recording or remote ASR.

Execution uses the same extra outer private PID/network namespace, private `/dev/shm` tmpfs, and read-only model mount documented in LOCAL_WHISPER_OPT_IN.md. The actual production service still executes its own bwrap sandbox, cached verified OpenAI base model, CPU one-thread inference, and unchanged two-minute/resource limits. Only the test watchdog adds a one-minute teardown/preflight margin.

Command: the exact outer bwrap/Flutter command in LOCAL_WHISPER_OPT_IN.md with target `test/voice_transcription_speech_test.dart`, `SECUREMESH_LOCAL_WHISPER_TEST=1`, `--no-pub --concurrency=1`.

GREEN: exit 0, one test passed. The returned transcript exactly matched the synthetic sentence; the test asserts word membership for `private`, `message`, and `tomorrow` and absence of newly leaked `securemesh-voice-*` scratch directories. Service-call elapsed time was 64656 ms; total test log time approximately 67 seconds. Raw: local-whisper-synthetic-speech.log. This is slow local host evidence, not an interactive latency claim.

Mutation control: temporarily insert an unconditional `return '';` at the start of LocalVoiceTranscription.transcribe. Actual RED: exit 1, the identical speech test failed its key-word assertion with an empty word set (raw: local-whisper-synthetic-speech-red.log). The mutation was restored and every recorded input hash matched GREEN before commit; source/input hashes are retained in local-whisper-speech-inputs.sha256.

Scope remains one synthetic English phrase on this Linux host. Russian recognition quality, broad speech accuracy, adversarial audio, physical device microphone capture, four-platform support, performance SLOs and independent privacy/security audit are not established by this scenario.

PRODUCTION_APPROVED=false
