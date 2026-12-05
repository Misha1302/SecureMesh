import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'attachment_transfer.dart';

const videoRecordLimit = Duration(seconds: 12);
const videoPlaybackLimit = Duration(
  seconds: 14,
); // Native recorder finalization.
bool get supportsVideoMessages => Platform.isAndroid || Platform.isIOS;

// Restrict the local player to self-contained camera MP4s. In particular,
// reject reference movies, external track data and playlist-like inputs.
bool isLocalVideo(Uint8List bytes) {
  if (bytes.length < 24 || bytes.length > attachmentLimit) return false;
  final data = ByteData.sublistView(bytes);
  var movie = false;
  var payload = false;
  var tracks = 0;
  var localReferences = 0;
  bool boxes(int start, int end, String parent) {
    for (var i = start; i < end;) {
      if (end - i < 8) return false;
      var size = data.getUint32(i);
      final type = String.fromCharCodes(bytes, i + 4, i + 8);
      var header = 8;
      if (size == 1) {
        // Some native muxers reserve the 64-bit mdat header even on short clips.
        if (end - i < 16 || data.getUint32(i + 8) != 0) return false;
        size = data.getUint32(i + 12);
        header = 16;
      } else if (size == 0 && parent.isEmpty && type == 'mdat') {
        size = end - i;
      }
      if (size < header || size > end - i) return false;
      final body = i + header;
      final stop = i + size;
      if (i == 0 && type != 'ftyp') return false;
      if (type == 'rmra' || type == 'moof' || type == 'mvex') return false;
      const parents = {
        'moov': '',
        'trak': 'moov',
        'mdia': 'trak',
        'minf': 'mdia',
        'dinf': 'minf',
        'dref': 'dinf',
      };
      if (parents.containsKey(type)) {
        if (parent != parents[type]) return false;
        if (type == 'moov') {
          if (movie) return false;
          movie = true;
        }
        if (type == 'trak') tracks++;
        if (type == 'dref') {
          if (stop - body != 20 ||
              data.getUint32(body + 4) != 1 ||
              data.getUint32(body + 8) != 12 ||
              String.fromCharCodes(bytes, body + 12, body + 16) != 'url ' ||
              data.getUint32(body + 16) != 1) {
            return false;
          }
          localReferences++;
        } else if (!boxes(body, stop, type)) {
          return false;
        }
      }
      if (type == 'mdat' && parent.isEmpty && stop > body) payload = true;
      i = stop;
    }
    return true;
  }

  return boxes(0, bytes.length, '') &&
      movie &&
      payload &&
      tracks > 0 &&
      localReferences == tracks;
}

class VideoScratch {
  static Future<Directory>? _root;
  static Future<Directory> root() async {
    final dir = await (_root ??= _clearPreviousRun());
    // Mobile OSes may evict the cache between clips in the same process.
    return dir.create();
  }

  static Future<Directory> _clearPreviousRun() async {
    try {
      final dir = Directory(
        '${(await getTemporaryDirectory()).path}/securemesh-video-v1',
      );
      if (await dir.exists()) await dir.delete(recursive: true);
      return dir;
    } catch (_) {
      // Retry crash cleanup on the next access if the OS cache was unavailable.
      _root = null;
      rethrow;
    }
  }
}

class VideoMessageDialog extends StatefulWidget {
  const VideoMessageDialog({
    super.key,
    required this.tr,
    this.received,
    this.inline = false,
    this.onClose,
    this.listCameras = availableCameras,
  }) : assert(!inline || (received != null && onClose != null));
  final bool inline;
  final VoidCallback? onClose;
  final Future<List<CameraDescription>> Function() listCameras;
  final String Function(String, String) tr;
  final Uint8List? received;
  @override
  State<VideoMessageDialog> createState() => _VideoMessageDialogState();
}

class _VideoMessageDialogState extends State<VideoMessageDialog>
    with WidgetsBindingObserver {
  CameraController? camera;
  List<CameraDescription> cameras = const [];
  final elapsed = WidgetsBinding.instance.samplingClock.stopwatch();
  bool paused = false, pauseUnavailable = false, torchUnavailable = false;
  Route<void>? fullscreen;
  VideoPlayerController? player;
  Directory? folder;
  File get file => File('${folder!.path}/clip.mp4');
  Timer? timer;
  bool busy = true;
  bool recording = false;
  bool closed = false;
  bool failed = false;
  bool canRetake = false;
  Future<void> pending = Future.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    pending = run(openMedia);
  }

  Future<void> openMedia() async {
    failed = false;
    canRetake = false;
    elapsed
      ..stop()
      ..reset();
    paused = false;
    pauseUnavailable = false;
    torchUnavailable = false;
    final received = widget.received;
    if (received != null && !isLocalVideo(received)) {
      throw const FormatException();
    }
    cameras = received == null
        ? await widget.listCameras()
        : const <CameraDescription>[];
    if (closed) return;
    folder = await (await VideoScratch.root()).createTemp('clip-');
    if (closed) return;
    if (received != null) {
      await file.writeAsBytes(received, flush: true);
      await preview();
      return;
    }
    final front = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.front,
      orElse: () => cameras.first,
    );
    camera = CameraController(
      front,
      ResolutionPreset.medium,
      videoBitrate: 750000,
      audioBitrate: 48000,
    );
    await camera!.initialize();
  }

  Future<void> run(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      failed = true;
      timer?.cancel();
      try {
        await releaseMedia();
      } catch (_) {
        // The operation remains failed. Retry any remaining scratch on close.
      }
    } finally {
      if (mounted && !closed) setState(() => busy = false);
    }
  }

  void perform(Future<void> Function() action) {
    if (busy || closed) return;
    setState(() => busy = true);
    pending = run(action);
  }

  Future<void> start() async {
    // CameraX acknowledges startup after it has seen recorded bytes or time.
    // Charge that interval to the same budget as the rest of the recording.
    elapsed
      ..reset()
      ..start();
    await CameraPlatform.instance.startVideoCapturing(
      VideoCaptureOptions(
        camera!.cameraId,
        videoOutputPath: file.path,
        enablePersistentRecording: false,
      ),
    );
    recording = true;
    if (!closed) {
      if (elapsed.elapsed >= videoRecordLimit) {
        await stop();
        return;
      }
      timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || closed || !recording) return;
        if (elapsed.elapsed >= videoRecordLimit && !busy) {
          perform(stop);
        } else if (!paused) {
          setState(() {});
        }
      });
    }
  }

  Future<void> togglePause() async {
    try {
      if (paused) {
        await CameraPlatform.instance.resumeVideoRecording(camera!.cameraId);
      } else {
        await CameraPlatform.instance.pauseVideoRecording(camera!.cameraId);
      }
      if (closed) return;
      paused = !paused;
      if (paused) {
        elapsed.stop();
      } else {
        elapsed.start();
      }
    } catch (_) {
      pauseUnavailable = true;
    }
  }

  Future<void> switchCamera() async {
    final current = camera!.description;
    final next = cameras.firstWhere(
      (c) => c.lensDirection != current.lensDirection,
      orElse: () => cameras[(cameras.indexOf(current) + 1) % cameras.length],
    );
    await camera!.setDescription(next);
    torchUnavailable = false;
  }

  Future<void> toggleTorch() async {
    final cam = camera!;
    try {
      await cam.setFlashMode(
        cam.value.flashMode == FlashMode.torch
            ? FlashMode.off
            : FlashMode.torch,
      );
    } catch (_) {
      // A missing torch must leave camera recording and stop/review available.
      torchUnavailable = cam.value.flashMode != FlashMode.torch;
    }
  }

  Future<void> stop() async {
    timer?.cancel();
    elapsed.stop();
    final result = await CameraPlatform.instance.stopVideoRecording(
      camera!.cameraId,
    );
    recording = false;
    if (closed) return;
    try {
      if (result.path != file.path || await file.length() > attachmentLimit) {
        throw const FormatException();
      }
      final captured = await file.readAsBytes();
      if (!isLocalVideo(captured)) throw const FormatException();
      await camera!.dispose();
      camera = null;
      await preview();
    } catch (_) {
      canRetake = true;
      rethrow;
    }
  }

  Future<void> preview() async {
    if (closed) return;
    final controller = player = VideoPlayerController.file(file);
    await controller.initialize();
    final value = controller.value;
    if (value.duration <= Duration.zero ||
        value.duration > videoPlaybackLimit ||
        value.size.isEmpty ||
        value.size.longestSide > 1920) {
      throw const FormatException();
    }
  }

  void dismiss([Uint8List? result]) {
    if (!mounted || closed) return;
    final route = fullscreen;
    if (route?.isActive == true) route!.navigator!.removeRoute(route);
    if (!widget.inline && ModalRoute.of(context)?.isCurrent != true) return;
    setState(() => closed = true);
    timer?.cancel();
    unawaited(discardPreview().catchError((Object _) {}));
    if (widget.inline) {
      widget.onClose!();
    } else {
      Navigator.pop(context, result);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      dismiss();
    }
  }

  @override
  void dispose() {
    closed = true;
    final route = fullscreen;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator!.removeRoute(route);
      });
    }
    WidgetsBinding.instance.removeObserver(this);
    // A parent vault lock can arrive before the recorder or decoder responds.
    unawaited(discardPreview().catchError((Object _) {}));
    timer?.cancel();
    unawaited(
      pending
          .then((_) async {
            try {
              if (recording && camera != null) {
                await CameraPlatform.instance.stopVideoRecording(
                  camera!.cameraId,
                );
              }
            } catch (_) {
            } finally {
              await releaseMedia();
            }
          })
          .catchError((Object _) {}),
    );
    super.dispose();
  }

  Future<void> removeScratch() async {
    final scratch = folder;
    if (scratch == null) return;
    folder = null;
    try {
      if (await scratch.exists()) await scratch.delete(recursive: true);
    } catch (_) {
      folder ??= scratch;
      rethrow;
    }
  }

  Future<void> discardPreview() async {
    final playback = player;
    player = null;
    // A native decoder may stall creating or disposing its player. The mobile
    // file can be unlinked independently while the platform releases its handle.
    if (playback != null) {
      unawaited(playback.dispose().catchError((Object _) {}));
    }
    await removeScratch();
  }

  Future<void> releaseMedia() async {
    try {
      await discardPreview();
    } finally {
      final cam = camera;
      camera = null;
      recording = false;
      await cam?.dispose();
    }
  }

  void openFullscreen(VideoPlayerController playback) {
    if (fullscreen != null || closed) return;
    final route = MaterialPageRoute<void>(
      builder: (ctx) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          title: Text(widget.tr('Видеосообщение', 'Video message')),
        ),
        bottomNavigationBar: SafeArea(
          child: ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: playback,
            builder: (context, v, _) => TextButton.icon(
              onPressed: () => perform(() => togglePlayback(playback)),
              icon: Icon(v.isPlaying ? Icons.pause : Icons.play_arrow),
              label: Text(
                v.isPlaying
                    ? widget.tr('Пауза', 'Pause')
                    : widget.tr('Смотреть', 'Play'),
              ),
            ),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: AspectRatio(
              aspectRatio: playback.value.aspectRatio,
              child: VideoPlayer(playback),
            ),
          ),
        ),
      ),
    );
    fullscreen = route;
    unawaited(
      Navigator.of(context).push(route).whenComplete(() => fullscreen = null),
    );
  }

  Future<void> togglePlayback(VideoPlayerController playback) async {
    if (playback.value.isPlaying) {
      await playback.pause();
      return;
    }
    if (playback.value.position >= playback.value.duration) {
      await playback.seekTo(Duration.zero);
    }
    await playback.play();
  }

  List<Widget> playbackTools(
    VideoPlayerController playback,
    VideoPlayerValue v,
  ) {
    final tr = widget.tr;
    return [
      IconButton(
        tooltip: v.volume > 0
            ? tr('Без звука', 'Mute')
            : tr('Включить звук', 'Unmute'),
        icon: Icon(
          v.volume > 0 ? Icons.volume_up_outlined : Icons.volume_off_outlined,
        ),
        onPressed: busy
            ? null
            : () => perform(() => playback.setVolume(v.volume > 0 ? 0 : 1)),
      ),
      IconButton(
        tooltip: tr('Во весь экран', 'Fullscreen'),
        icon: const Icon(Icons.fullscreen),
        onPressed: busy ? null : () => openFullscreen(playback),
      ),
    ];
  }

  static final captureTheme = ThemeData.dark(useMaterial3: true);

  String clock(Duration time) =>
      '${time.inMinutes}:${time.inSeconds.remainder(60).toString().padLeft(2, '0')}';

  Widget captureOverlay(Widget surface, VideoPlayerController? preview) {
    final tr = widget.tr;
    final primary = recording
        ? tr('Стоп', 'Stop')
        : preview == null
        ? tr('Записать', 'Record')
        : tr('Отправить', 'Send');
    final cancel = tr('Отмена', 'Cancel');
    final cam = camera;
    final showTorch =
        cam != null &&
        cam.value.isInitialized &&
        cam.description.lensDirection == CameraLensDirection.back &&
        !torchUnavailable;
    final torchOn = cam?.value.flashMode == FlashMode.torch;
    final glassButton = IconButton.styleFrom(
      backgroundColor: const Color(0xc5202c39),
      foregroundColor: Colors.white,
    );

    final elapsedTime = elapsed.elapsed;
    final recordProgress =
        (elapsedTime.inMilliseconds / videoRecordLimit.inMilliseconds).clamp(
          0.0,
          1.0,
        );

    Widget ring(double value, String label) => IgnorePointer(
      child: CircularProgressIndicator(
        strokeWidth: 2.5,
        strokeCap: StrokeCap.round,
        value: value,
        color: Colors.white,
        backgroundColor: Colors.white24,
        semanticsLabel: label,
      ),
    );
    return Dialog.fullscreen(
      backgroundColor: const Color(0xb5101a29),
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: 1,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(4),
                              child: ClipOval(child: surface),
                            ),
                            if (preview == null)
                              ring(
                                recordProgress,
                                tr('Длительность записи', 'Recording progress'),
                              )
                            else
                              ValueListenableBuilder<VideoPlayerValue>(
                                valueListenable: preview,
                                builder: (_, v, _) => ring(
                                  (v.position.inMilliseconds /
                                          v.duration.inMilliseconds.clamp(
                                            1,
                                            14000,
                                          ))
                                      .clamp(0.0, 1.0),
                                  tr('Позиция видео', 'Video progress'),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    children: [
                      if (preview != null)
                        ValueListenableBuilder<VideoPlayerValue>(
                          valueListenable: preview,
                          builder: (_, v, _) => Row(
                            children: [
                              IconButton(
                                tooltip: v.isPlaying
                                    ? tr('Пауза', 'Pause')
                                    : tr('Смотреть', 'Play'),
                                icon: Icon(
                                  v.isPlaying
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                                onPressed: busy
                                    ? null
                                    : () => perform(
                                        () => togglePlayback(preview),
                                      ),
                              ),
                              ...playbackTools(preview, v),
                            ],
                          ),
                        )
                      else ...[
                        if (!recording && cameras.length > 1)
                          IconButton(
                            style: glassButton,
                            tooltip: tr('Переключить камеру', 'Switch camera'),
                            onPressed: busy
                                ? null
                                : () => perform(switchCamera),
                            icon: const Icon(Icons.cameraswitch_outlined),
                          ),
                        if (showTorch)
                          IconButton(
                            style: glassButton,
                            tooltip: torchOn
                                ? tr('Выключить фонарь', 'Turn torch off')
                                : tr('Включить фонарь', 'Turn torch on'),
                            onPressed: busy ? null : () => perform(toggleTorch),
                            icon: Icon(
                              torchOn
                                  ? Icons.flash_on_rounded
                                  : Icons.flash_off_rounded,
                            ),
                          ),
                        if (recording) ...[
                          const Spacer(),
                          if (pauseUnavailable)
                            Flexible(
                              child: Text(
                                tr('Пауза недоступна', 'Pause unavailable'),
                                style: const TextStyle(color: Colors.white),
                              ),
                            )
                          else
                            IconButton(
                              style: glassButton,
                              tooltip: paused
                                  ? tr('Продолжить запись', 'Resume recording')
                                  : tr('Пауза записи', 'Pause recording'),
                              onPressed: busy
                                  ? null
                                  : () => perform(togglePause),
                              icon: Icon(
                                paused
                                    ? Icons.play_arrow_rounded
                                    : Icons.pause_rounded,
                              ),
                            ),
                        ],
                      ],
                      if (!recording && preview == null)
                        Expanded(
                          child: Text(
                            tr(
                              'До 12 секунд · 4 МиБ. Отправляется весь кадр.',
                              'Up to 12 seconds · 4 MiB. The full frame is sent.',
                            ),
                            style: const TextStyle(color: Colors.white70),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 6, 6),
                  child: Stack(
                    alignment: AlignmentDirectional.centerEnd,
                    children: [
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 30),
                        child: Material(
                          color: const Color(0xf0202c39),
                          borderRadius: BorderRadius.circular(26),
                          child: Padding(
                            padding: const EdgeInsetsDirectional.only(end: 28),
                            child: Row(
                              children: [
                                if (preview != null) ...[
                                  IconButton(
                                    tooltip: cancel,
                                    onPressed: dismiss,
                                    icon: const Icon(Icons.delete_outline),
                                  ),
                                  Expanded(
                                    child: VideoProgressIndicator(
                                      preview,
                                      allowScrubbing: !busy,
                                      colors: const VideoProgressColors(
                                        playedColor: Color(0xff70c8ff),
                                        bufferedColor: Colors.white38,
                                        backgroundColor: Colors.white24,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 22,
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                    child: Text(
                                      clock(preview.value.duration),
                                      style: const TextStyle(
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ] else ...[
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      start: 14,
                                      end: 6,
                                    ),
                                    child: Icon(
                                      Icons.circle,
                                      size: 9,
                                      color: recording && !paused
                                          ? const Color(0xffff666b)
                                          : Colors.white54,
                                    ),
                                  ),
                                  Text(
                                    recording
                                        ? "${clock(elapsedTime)}${tr(',', '.')}${elapsedTime.inMilliseconds ~/ 100 % 10}"
                                        : clock(elapsedTime),
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                  Expanded(
                                    child: TextButton(
                                      onPressed: dismiss,
                                      child: Text(
                                        cancel,
                                        style: const TextStyle(
                                          color: Color(0xff8bd3ff),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                      IconButton.filled(
                        tooltip: primary,
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xff258bd0),
                          foregroundColor: Colors.white,
                          minimumSize: const Size.square(66),
                        ),
                        onPressed: busy
                            ? null
                            : () => perform(
                                preview != null
                                    ? () async =>
                                          dismiss(await file.readAsBytes())
                                    : recording
                                    ? stop
                                    : start,
                              ),
                        icon: Icon(
                          preview != null
                              ? Icons.send_rounded
                              : recording
                              ? Icons.stop_rounded
                              : Icons.videocam_rounded,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The modal can still paint during its reverse transition after dismissal.
    if (closed) return const SizedBox.shrink();
    final tr = widget.tr;
    final playback = player;
    final cam = camera;
    Widget surface = const Center(child: CircularProgressIndicator());
    if (playback != null && playback.value.isInitialized) {
      surface = FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: playback.value.size.width,
          height: playback.value.size.height,
          child: VideoPlayer(playback),
        ),
      );
    } else if (cam != null && cam.value.isInitialized) {
      surface = FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(width: 240, child: CameraPreview(cam)),
      );
    }
    if (!failed && widget.received == null) {
      return Theme(
        data: captureTheme,
        child: captureOverlay(
          surface,
          playback?.value.isInitialized == true ? playback : null,
        ),
      );
    }
    final content = failed
        ? Text(
            canRetake
                ? tr(
                    'Не удалось подготовить запись. Запишите видео ещё раз.',
                    'Could not prepare this recording. Record the video again.',
                  )
                : tr(
                    'Видео недоступно. Проверьте разрешения камеры и микрофона или выберите другой файл.',
                    'Video unavailable. Check camera and microphone permissions or choose another file.',
                  ),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 184),
                child: AspectRatio(
                  aspectRatio: 1,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: ClipOval(child: surface),
                      ),
                      if (playback != null && playback.value.isInitialized)
                        ValueListenableBuilder<VideoPlayerValue>(
                          valueListenable: playback,
                          builder: (_, value, _) => IgnorePointer(
                            child: CircularProgressIndicator(
                              strokeWidth: 3,
                              value:
                                  (value.position.inMilliseconds /
                                          value.duration.inMilliseconds.clamp(
                                            1,
                                            14000,
                                          ))
                                      .clamp(0, 1),
                              semanticsLabel: tr(
                                'Позиция видео',
                                'Video progress',
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (playback != null && playback.value.isInitialized)
                ValueListenableBuilder<VideoPlayerValue>(
                  valueListenable: playback,
                  builder: (_, v, _) => Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${v.position.inSeconds.clamp(0, v.duration.inSeconds)}/${v.duration.inSeconds} ${tr('с', 's')}',
                      ),
                      ...playbackTools(playback, v),
                    ],
                  ),
                ),
            ],
          );
    final actions = <Widget>[
      if (failed && canRetake)
        FilledButton(
          onPressed: busy ? null : () => perform(openMedia),
          child: Text(tr('Записать ещё раз', 'Record again')),
        ),
      TextButton(onPressed: dismiss, child: Text(tr('Закрыть', 'Close'))),
      if (!failed && playback != null && playback.value.isInitialized)
        ValueListenableBuilder<VideoPlayerValue>(
          valueListenable: playback,
          builder: (_, v, _) => TextButton(
            onPressed: busy
                ? null
                : () => perform(() => togglePlayback(playback)),
            child: Text(
              v.isPlaying ? tr('Пауза', 'Pause') : tr('Смотреть', 'Play'),
            ),
          ),
        ),
    ];
    if (widget.inline) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          content,
          Wrap(children: actions),
        ],
      );
    }
    return AlertDialog(
      title: Text(tr('Видеосообщение', 'Video message')),
      scrollable: true,
      content: content,
      actions: actions,
    );
  }
}
