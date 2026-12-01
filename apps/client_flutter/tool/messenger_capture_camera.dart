// The camera and player display frames decoded from the same silent test chart.
// The dialog, recorder limits, on-disk clip validation and review controls run normally.
import 'dart:io';

import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    as video;

class _ChartCamera extends CameraPlatform {
  _ChartCamera(this.frame, this.clip);
  final ImageProvider frame;
  final Uint8List clip;
  String? path;

  @override
  Future<List<CameraDescription>> availableCameras() async => const [
    CameraDescription(
      name: 'calibration',
      lensDirection: CameraLensDirection.back,
      sensorOrientation: 0,
    ),
  ];
  @override
  Future<int> createCameraWithSettings(
    CameraDescription camera,
    MediaSettings settings,
  ) async => 1;
  @override
  Stream<DeviceOrientationChangedEvent> onDeviceOrientationChanged() =>
      const Stream.empty();
  @override
  Stream<CameraInitializedEvent> onCameraInitialized(int id) => Stream.value(
    CameraInitializedEvent(
      id,
      320,
      320,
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
  Widget buildPreview(int id) => Image(image: frame, fit: BoxFit.cover);
  @override
  Future<void> startVideoCapturing(VideoCaptureOptions options) async {
    path = options.videoOutputPath!;
    await File(path!).writeAsBytes(clip);
  }

  @override
  Future<XFile> stopVideoRecording(int id) async => XFile(path!);
  @override
  Future<void> dispose(int id) async {}
}

class _ChartPlayer extends video.VideoPlayerPlatform {
  _ChartPlayer(this.frame);
  final ImageProvider frame;
  @override
  Future<void> init() async {}
  @override
  Future<int?> create(video.DataSource source) async => 1;
  @override
  Stream<video.VideoEvent> videoEventsFor(int playerId) => Stream.value(
    video.VideoEvent(
      eventType: video.VideoEventType.initialized,
      duration: const Duration(seconds: 4),
      size: const Size.square(320),
    ),
  );
  @override
  Widget buildView(int playerId) => Image(image: frame, fit: BoxFit.cover);
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {}
}

Future<void> captureVideoStates(
  WidgetTester tester,
  Future<void> Function(String) save,
) async {
  final scratch = await tester.runAsync(
    () => Directory.systemTemp.createTemp('securemesh-capture-'),
  );
  final temp = scratch!;
  final previousCamera = CameraPlatform.instance;
  final previousPlayer = video.VideoPlayerPlatform.instance;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = tester.binding.defaultBinaryMessenger;
  addTearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    CameraPlatform.instance = previousCamera;
    video.VideoPlayerPlatform.instance = previousPlayer;
    if (await temp.exists()) await temp.delete(recursive: true);
  });
  messenger.setMockMethodCallHandler(paths, (_) async => temp.path);
  await tester.runAsync(() async {
    Future<void> ffmpeg(List<String> args) async {
      final result = await Process.run('ffmpeg', [
        '-nostdin',
        '-loglevel',
        'error',
        ...args,
      ]);
      if (result.exitCode != 0) throw StateError('ffmpeg: ${result.stderr}');
    }

    final clip = File('${temp.path}/chart.mp4');
    await ffmpeg([
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x320:rate=10',
      '-t',
      '4',
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-pix_fmt',
      'yuv420p',
      clip.path,
    ]);
    Future<MemoryImage> frame(String offset) async {
      final still = File('${temp.path}/frame-$offset.png');
      await ffmpeg([
        '-ss',
        offset,
        '-i',
        clip.path,
        '-frames:v',
        '1',
        still.path,
      ]);
      final image = MemoryImage(await still.readAsBytes());
      await precacheImage(image, tester.element(find.byType(Navigator).first));
      return image;
    }

    CameraPlatform.instance = _ChartCamera(
      await frame('3.2'),
      await clip.readAsBytes(),
    );
    video.VideoPlayerPlatform.instance = _ChartPlayer(await frame('0'));
  });
  final videoButton = find.byTooltip('Записать видеосообщение');
  expect(videoButton.hitTestable(), findsOneWidget);
  await tester.tap(videoButton);
  Future<void> waitForAction(String tooltip) async {
    for (var n = 0; n < 100; n++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (tester
          .widgetList<IconButton>(find.byType(IconButton))
          .any(
            (button) => button.tooltip == tooltip && button.onPressed != null,
          )) {
        return;
      }
    }
    fail('Could not reach enabled action $tooltip');
  }

  await waitForAction('Записать');
  await tester.tap(find.byTooltip('Записать'));
  await waitForAction('Стоп');
  await tester.pump(const Duration(seconds: 3));
  expect(find.byTooltip('Пауза записи'), findsOneWidget);
  expect(find.byTooltip('Отправить'), findsNothing);
  await save('video-recording');
  await tester.tap(find.byTooltip('Стоп'));
  await waitForAction('Отправить');
  expect(find.byTooltip('Без звука'), findsOneWidget);
  await save('video-review');
  await tester.tap(find.byTooltip('Отмена'));
  await tester.pumpAndSettle();
  expect(videoButton.hitTestable(), findsOneWidget);
}
