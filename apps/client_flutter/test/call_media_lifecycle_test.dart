import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/call_media.dart';
import 'package:securemesh_client/call_relay.dart';

import 'call_relay_test.dart' show response;

// Runs the real Dart DirectMedia/plugin path against a native channel double.
// This does not qualify physical capture, OS suspend, or coturn expiry.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const method = MethodChannel('FlutterWebRTC.Method');
  const eventNames = [
    'FlutterWebRTC.Event',
    'FlutterWebRTC/peerConnectionEventtest-peer',
    'FlutterWebRTC/Texture7',
  ];
  final calls = <MethodCall>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    for (final name in eventNames) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    messenger.setMockMethodCallHandler(method, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'initialize':
        case 'trackDispose':
        case 'streamDispose':
        case 'peerConnectionClose':
        case 'peerConnectionDispose':
        case 'videoRendererSetSrcObject':
        case 'videoRendererDispose':
          return null;
        case 'createPeerConnection':
          return {'peerConnectionId': 'test-peer'};
        case 'createVideoRenderer':
          return {'textureId': 7};
        case 'getUserMedia':
          final video = call.arguments['constraints']['video'] != false;
          Map<String, dynamic> track(String kind) => {
            'id': '$kind-track',
            'label': kind,
            'kind': kind,
            'enabled': true,
          };
          return {
            'streamId': 'test-stream',
            'audioTracks': [track('audio')],
            'videoTracks': video ? [track('video')] : [],
          };
        case 'addTrack':
          return {
            'senderId': 'sender-${call.arguments['trackId']}',
            'track': <String, dynamic>{},
            'ownsTrack': false,
            'rtpParameters': {
              'encodings': [],
              'headerExtensions': [],
              'codecs': [],
              'rtcp': {'reducedSize': true},
            },
          };
        default:
          throw StateError('Unexpected native call: ${call.method}');
      }
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(method, null);
    for (final name in eventNames) {
      messenger.setMockMethodCallHandler(MethodChannel(name), null);
    }
  });

  List<String> names() => calls.map((c) => c.method).toList();
  void expectReleased(bool video) {
    final stops = calls.where((c) => c.method == 'trackDispose');
    expect(
      stops.map((c) => c.arguments['trackId']),
      unorderedEquals(['audio-track', if (video) 'video-track']),
    );
    for (final name in [
      'streamDispose',
      'peerConnectionClose',
      'peerConnectionDispose',
      if (video) 'videoRendererDispose',
    ]) {
      expect(calls.where((c) => c.method == name), hasLength(1), reason: name);
    }
    expect(
      names().lastIndexOf('trackDispose'),
      lessThan(names().indexOf('streamDispose')),
    );
    expect(
      names().indexOf('streamDispose'),
      lessThan(names().indexOf('peerConnectionClose')),
    );
  }

  for (final video in [false, true]) {
    testWidgets(
      'lease timer fails and releases ${video ? 'video and audio' : 'audio'}',
      (tester) async {
        var failures = 0;
        final pending = Completer<CallRelayLease>();
        final media = DirectMedia(loadRelay: () => pending.future);
        addTearDown(media.close);
        final opening = media.open(video, (_) {}, (_) {}, () => failures++);
        await tester.pump();
        expect(
          calls,
          isEmpty,
          reason: 'credentials must precede ICE, texture and capture',
        );
        pending.complete(CallRelayLease.parse(response(DateTime.now())));
        await tester.pump();
        await opening;
        final config = calls
            .singleWhere((c) => c.method == 'createPeerConnection')
            .arguments['configuration'];
        expect(config['iceTransportPolicy'], 'relay');
        expect(
          calls.where((c) => c.method == 'addTrack'),
          hasLength(video ? 2 : 1),
        );
        await tester.pump(const Duration(minutes: 29));
        expect(failures, 0);
        expect(names(), isNot(contains('trackDispose')));
        // Timer uses the fake scheduler. The lease's Stopwatch remains real.
        await tester.pump(const Duration(minutes: 1));
        // Peer and renderer event subscriptions each cancel asynchronously.
        for (var turn = 0; turn < 4; turn++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        expect(failures, 1);
        expectReleased(video);
        final closing = media.close();
        await tester.pump();
        await closing;
        await tester.pump(const Duration(minutes: 30));
        expect(failures, 1);
        expectReleased(video);
      },
    );
  }

  testWidgets('explicit close cancels lease timer and releases capture once', (
    tester,
  ) async {
    var failures = 0;
    final media = DirectMedia(
      loadRelay: () async => CallRelayLease.parse(response(DateTime.now())),
    );
    addTearDown(media.close);
    final opening = media.open(true, (_) {}, (_) {}, () => failures++);
    await tester.pump();
    await opening;
    await tester.runAsync(media.close);
    expectReleased(true);
    // Do not advance to expiry: testWidgets rejects any pending deadline timer
    // when this test ends, proving cancellation rather than only a closed guard.
    expect(failures, 0);
    await tester.runAsync(media.close);
    expectReleased(true);
  });
}
