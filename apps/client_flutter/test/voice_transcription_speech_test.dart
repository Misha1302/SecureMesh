import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/voice_transcription.dart';
import 'package:securemesh_client/voice_wave.dart';

void main() {
  test(
    'real isolated Whisper recognizes synthetic English and removes scratch',
    () async {
      final fixture = await Directory('/dev/shm')
          .createTemp('securemesh-asr-fixture-');
      addTearDown(() => fixture.delete(recursive: true));
      final service = LocalVoiceTranscription();
      addTearDown(service.cancel);
      final spoken = '${fixture.path}/spoken.wav';
      final input = '${fixture.path}/input.pcm';
      final speech = await Process.run('/usr/bin/espeak-ng', [
        '-v',
        'en-us',
        '-s',
        '145',
        '-w',
        spoken,
        'Hello world. This is a private message. Please send the message tomorrow.',
      ]);
      expect(speech.exitCode, 0, reason: speech.stderr.toString());
      final convert = await Process.run('/usr/bin/ffmpeg', [
        '-nostdin',
        '-v',
        'error',
        '-i',
        spoken,
        '-ac',
        '1',
        '-ar',
        '16000',
        '-c:a',
        'pcm_s16le',
        '-f',
        's16le',
        input,
      ]);
      expect(convert.exitCode, 0, reason: convert.stderr.toString());
      Set<String> scratch() => Directory('/dev/shm')
          .listSync()
          .where(
            (entry) =>
                entry.path.split('/').last.startsWith('securemesh-voice-'),
          )
          .map((entry) => entry.path)
          .toSet();
      final before = scratch();
      final elapsed = Stopwatch()..start();
      final transcript = await service.transcribe(
        (VoiceSamples()..add(await File(input).readAsBytes())).finish(),
      );
      stdout.writeln(
        'Synthetic English elapsed: ${elapsed.elapsedMilliseconds} ms; transcript: $transcript',
      );
      final words = RegExp(r'[a-z]+')
          .allMatches(transcript.toLowerCase())
          .map((word) => word.group(0)!)
          .toSet();
      expect(words, containsAll(['private', 'message', 'tomorrow']));
      expect(scratch().difference(before), isEmpty);
    },
    timeout: Timeout(
      LocalVoiceTranscription.maxRuntime + const Duration(minutes: 1),
    ),
    skip: Platform.environment['SECUREMESH_LOCAL_WHISPER_TEST'] != '1'
        ? 'Opt-in: requires verified cached Whisper base, sandbox, espeak-ng and ffmpeg.'
        : null,
  );
}
