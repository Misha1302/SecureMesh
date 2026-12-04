import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/attachment_transfer.dart';
import 'package:securemesh_client/video_message.dart';
import 'package:video_player/video_player.dart' show VideoProgressIndicator;
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    as video_platform;

class _SlowCamera extends CameraPlatform {
  _SlowCamera(this.clip);
  final Uint8List clip;
  var startReply = Completer<void>();
  late File output;
  int starts = 0, stops = 0, opens = 0;

  FlashMode flash = FlashMode.off;
  bool rejectTorch = false;
  @override
  Future<void> setFlashMode(int id, FlashMode mode) async {
    if (rejectTorch) throw CameraException('UNSUPPORTED', 'Unsupported torch');
    flash = mode;
  }

  @override
  Future<int> createCameraWithSettings(
    CameraDescription camera,
    MediaSettings settings,
  ) async => ++opens;

  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      const Stream.empty();
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int id) => Stream.value(
    CameraInitializedEvent(
      id,
      320,
      240,
      ExposureMode.auto,
      false,
      FocusMode.auto,
      false,
    ),
  );
  @override
  Stream<CameraErrorEvent> onCameraError(int id) =>
      Stream<CameraErrorEvent>.multi((_) {});
  @override
  Future<void> initializeCamera(
    int id, {
    ImageFormatGroup imageFormatGroup = ImageFormatGroup.unknown,
  }) async {}
  @override
  Widget buildPreview(int id) => const SizedBox();
  @override
  Future<void> dispose(int id) async {}
  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) {
    starts++;
    output = File(options.videoOutputPath!);
    // Stand in for a camera that produces a rejected clip and acknowledges
    // startup after recording has already begun.
    output.writeAsBytesSync(
      starts == 1 ? clip : [...clip, 0, 0, 0, 8, ...ascii.encode('free')],
    );
    return startReply.future;
  }

  @override
  Future<XFile> stopVideoRecording(int id) async {
    stops++;
    return XFile(output.path);
  }
}

class _Preview extends video_platform.VideoPlayerPlatform {
  int opened = 0, disposed = 0;
  Duration? sought;
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    sought = position;
  }

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(video_platform.DataSource source) async => ++opened;
  @override
  Stream<video_platform.VideoEvent> videoEventsFor(int playerId) =>
      Stream.value(
        video_platform.VideoEvent(
          eventType: video_platform.VideoEventType.initialized,
          duration: playerId == 1
              ? const Duration(milliseconds: 14230)
              : const Duration(seconds: 11),
          size: const Size(320, 240),
        ),
      );
  @override
  Widget buildView(int playerId) => const SizedBox();
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {
    disposed++;
  }
}

void main() {
  late Uint8List clip;
  setUp(() => clip = File('test/fixtures/camera-clip.mp4').readAsBytesSync());

  test('plays a bounded self-contained H.264/AAC camera clip', () {
    expect(isLocalVideo(clip), isTrue);
    expect(videoRecordLimit, const Duration(seconds: 12));
  });
  test('refuses playlists, oversized files, truncated boxes and external track data', () {
    expect(
      isLocalVideo(
        Uint8List.fromList(utf8.encode('#EXTM3U\nhttps://example.com/track')),
      ),
      isFalse,
    );
    expect(isLocalVideo(Uint8List(attachmentLimit + 1)), isFalse);
    expect(
      isLocalVideo(Uint8List.sublistView(clip, 0, clip.length - 5)),
      isFalse,
    );
    final ref = latin1.decode(clip).indexOf('url ');
    expect(ref, greaterThan(0));
    clip[ref + 7] = 0;
    expect(isLocalVideo(clip), isFalse);
  });
  testWidgets(
    'a delayed camera reply spends the recording budget; rejected clip can be retaken',
    (tester) async {
      final cache = Directory.systemTemp.createTempSync('mesh-video-retry-');
      final original = CameraPlatform.instance;
      final camera = _SlowCamera(clip);
      final previousPlayer = video_platform.VideoPlayerPlatform.instance;
      final preview = _Preview();
      video_platform.VideoPlayerPlatform.instance = preview;
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => cache.path,
      );
      CameraPlatform.instance = camera;
      addTearDown(() {
        CameraPlatform.instance = original;
        video_platform.VideoPlayerPlatform.instance = previousPlayer;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        cache.deleteSync(recursive: true);
      });
      Future<void> waitFor(String label) async {
        for (var n = 0; n < 100; n++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
          final enabled = find.ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (w) => w is ButtonStyleButton && w.onPressed != null,
            ),
          );
          final icon = tester
              .widgetList<IconButton>(find.byType(IconButton))
              .any(
                (button) => button.tooltip == label && button.onPressed != null,
              );
          if (icon || enabled.evaluate().isNotEmpty) return;
        }
        fail('Did not reach $label');
      }

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Uint8List? sent;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  sent = await showDialog<Uint8List>(
                    context: context,
                    builder: (_) => VideoMessageDialog(
                      tr: (_, en) => en,
                      listCameras: () async => const [
                        CameraDescription(
                          name: 'rear',
                          lensDirection: CameraLensDirection.back,
                          sensorOrientation: 0,
                        ),
                      ],
                    ),
                  );
                },
                child: const Text('Chat'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await waitFor('Record');
      final lens = tester.getSize(find.byType(ClipOval));
      expect(lens.width, lens.height);
      expect(lens.width, greaterThanOrEqualTo(365));
      await tester.tap(find.byTooltip('Turn torch on'));
      await tester.pump();
      expect(camera.flash, FlashMode.torch);
      await tester.tap(find.byTooltip('Turn torch off'));
      await tester.pump();
      expect(camera.flash, FlashMode.off);
      expect(find.textContaining('full frame is sent'), findsOneWidget);
      expect(find.byTooltip('Send'), findsNothing);
      await tester.tap(find.byTooltip('Record'));
      await tester.pump(const Duration(seconds: 8));
      expect(camera.starts, 1);
      camera.startReply.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 3800));
      final pause = tester.getCenter(find.byTooltip('Pause recording'));
      final stop = tester.getCenter(find.byTooltip('Stop'));
      expect(pause.dx, greaterThan(300));
      expect(pause.dy, lessThan(stop.dy));
      expect(
        tester.getCenter(find.byTooltip('Turn torch on')).dx,
        lessThan(90),
      );
      expect(find.text('0:11.8'), findsOneWidget);
      expect(find.byTooltip('Pause recording'), findsOneWidget);
      expect(find.byTooltip('Send'), findsNothing);
      expect(camera.stops, 0);
      await tester.pump(const Duration(milliseconds: 200));
      expect(camera.stops, 1);
      final rejected = camera.output;
      await waitFor('Record again');
      expect(rejected.existsSync(), isFalse);
      expect(preview.opened, 1);
      expect(preview.disposed, 1);
      expect(find.byTooltip('Send'), findsNothing);
      await tester.tap(find.text('Record again'));
      await waitFor('Record');
      expect(camera.opens, 2);
      camera.rejectTorch = true;
      await tester.tap(find.byTooltip('Turn torch on'));
      await tester.pump();
      expect(find.byTooltip('Turn torch on'), findsNothing);
      expect(find.text('0:00'), findsOneWidget);
      camera.startReply = Completer<void>();
      await tester.tap(find.byTooltip('Record'));
      await tester.pump();
      expect(camera.starts, 2);
      expect(camera.output.path, isNot(rejected.path));
      await tester.pump(const Duration(seconds: 15));
      expect(camera.stops, 1);
      camera.startReply.complete();
      await tester.pump();
      expect(camera.stops, 2);
      await waitFor('Send');
      expect(find.byTooltip('Fullscreen'), findsOneWidget);
      expect(find.byTooltip('Cancel'), findsOneWidget);
      await tester.tap(find.byTooltip('Mute'));
      await tester.pump();
      expect(find.byTooltip('Unmute'), findsOneWidget);
      await tester.tap(find.byType(VideoProgressIndicator));
      await tester.pump();
      expect(preview.sought!.inSeconds, inInclusiveRange(4, 7));
      final accepted = camera.output.readAsBytesSync();
      expect(accepted, isNot(orderedEquals(clip)));
      await tester.tap(find.byTooltip('Send'));
      for (
        var n = 0;
        n < 100 && (sent == null || camera.output.existsSync());
        n++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(sent, orderedEquals(accepted));
      expect(camera.output.existsSync(), isFalse);
      expect(preview.disposed, 2);
      expect(find.text('Chat'), findsOneWidget);

      // File cleanup can finish before the closing modal's transition.
      await tester.pumpAndSettle();
      // Stopping produces a reviewable clip. Deleting it never submits bytes.
      sent = null;
      await tester.tap(find.text('Chat'));
      await tester.pump();
      await waitFor('Record');
      await tester.tap(find.byTooltip('Record'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(find.byTooltip('Stop'));
      await waitFor('Send');
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pumpAndSettle();
      for (var n = 0; n < 100 && camera.output.existsSync(); n++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(sent, isNull);
      expect(camera.output.existsSync(), isFalse);
      expect(preview.disposed, 3);

      // Cancel remains usable while the native recorder is starting.
      sent = null;
      await tester.tap(find.text('Chat'));
      await tester.pump();
      await waitFor('Record');
      camera.startReply = Completer<void>();
      await tester.tap(find.byTooltip('Record'));
      await tester.pump();
      expect(camera.output.existsSync(), isTrue);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(VideoMessageDialog), findsNothing);
      for (var n = 0; n < 100 && camera.output.parent.existsSync(); n++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(camera.output.parent.existsSync(), isFalse);
      camera.startReply.complete();
      for (var n = 0; n < 100 && camera.stops != 4; n++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(sent, isNull);
      expect(camera.stops, 4);
      expect(camera.output.existsSync(), isFalse);
    },
  );

  testWidgets(
    'inline video closes only the bubble and leaves its chat visible',
    (tester) async {
      bool open = true;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, update) => Column(
                children: [
                  const Text('Chat'),
                  if (open)
                    VideoMessageDialog(
                      tr: (_, en) => en,
                      received: Uint8List(1),
                      inline: true,
                      onClose: () => update(() => open = false),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Chat'), findsOneWidget);
      expect(find.byType(VideoMessageDialog), findsNothing);
    },
  );
  testWidgets('camera denial closes without sending or blocking the chat', (
    tester,
  ) async {
    Uint8List? result;
    var returned = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showDialog<Uint8List>(
                  context: context,
                  builder: (_) => VideoMessageDialog(
                    tr: (_, en) => en,
                    listCameras: () async =>
                        throw CameraException('CameraAccessDenied', 'denied'),
                  ),
                );
                returned = true;
              },
              child: const Text('Chat'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Chat'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Video unavailable.'), findsOneWidget);
    expect(find.byTooltip('Send'), findsNothing);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(returned, isTrue);
    expect(result, isNull);
    expect(find.text('Chat'), findsOneWidget);
  });
}
