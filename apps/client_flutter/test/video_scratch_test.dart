import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:securemesh_client/video_message.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

// The real cache and fixture file are used. Only the unavailable platform
// decoder is substituted, to force a deterministic failure after it sees bytes.
class RejectingDecoder extends VideoPlayerPlatform {
  Uint8List? openedBytes;
  File? openedFile;
  Completer<void>? release;
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource source) async {
    openedFile = File.fromUri(Uri.parse(source.uri!));
    openedBytes = await openedFile!.readAsBytes();
    if (release != null) await release!.future;
    throw PlatformException(code: 'fixture-decoder-unavailable');
  }
}

void main() {
  testWidgets(
    'a failed cache lookup retries cleanup; rejected plaintext is removed while the error is visible',
    (tester) async {
      final cache = Directory.systemTemp.createTempSync(
        'securemesh-video-residue-',
      );
      final stale =
          File('${cache.path}/securemesh-video-v1/clip-interrupted/clip.mp4')
            ..createSync(recursive: true)
            ..writeAsStringSync('synthetic interrupted recording');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      var available = false;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async {
        if (!available) throw PlatformException(code: 'cache-unavailable');
        return cache.path;
      });
      final previous = VideoPlayerPlatform.instance;
      final decoder = RejectingDecoder();
      VideoPlayerPlatform.instance = decoder;
      addTearDown(() {
        VideoPlayerPlatform.instance = previous;
        messenger.setMockMethodCallHandler(channel, null);
        cache.deleteSync(recursive: true);
      });
      await tester.runAsync(() async {
        await expectLater(
          VideoScratch.root(),
          throwsA(isA<PlatformException>()),
        );
        expect(stale.existsSync(), isTrue);
      });
      available = true;
      final bytes = File('test/fixtures/camera-clip.mp4').readAsBytesSync();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoMessageDialog(
              tr: (_, en) => en,
              inline: true,
              received: bytes,
              onClose: () {},
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 100 && find.textContaining('Video unavailable.').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(find.textContaining('Video unavailable.'), findsOneWidget);
      expect(stale.existsSync(), isFalse);
      expect(decoder.openedBytes, orderedEquals(bytes));
      expect(decoder.openedFile!.existsSync(), isFalse);
      expect(decoder.openedFile!.parent.existsSync(), isFalse);

      // Remove a second preview during native player creation, as happens
      // when the parent replaces the unlocked screen. Cleanup must finish
      // before the delayed decoder response.
      decoder.openedFile!.parent.parent.deleteSync(); // OS cache eviction.
      decoder.release = Completer<void>();
      decoder.openedBytes = null;
      await tester.pumpWidget(
        MaterialApp(
          home: VideoMessageDialog(
            key: const ValueKey('pending-preview'),
            tr: (_, en) => en,
            inline: true,
            received: bytes,
            onClose: () {},
          ),
        ),
      );
      for (var i = 0; i < 100 && decoder.openedBytes == null; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(decoder.openedBytes, orderedEquals(bytes));
      final pending = decoder.openedFile!;
      expect(pending.existsSync(), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 100 && pending.parent.existsSync(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(pending.parent.existsSync(), isFalse);
      decoder.release!.complete();
      await tester.pump();
    },
  );
}
