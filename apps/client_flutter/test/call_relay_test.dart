import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/call_relay.dart';
import 'package:securemesh_client/call_media.dart';

Map<String, dynamic> response(DateTime now) {
  final expiry = now.millisecondsSinceEpoch ~/ 1000 + 1800;
  return {
    'version': 1,
    'policy': 'relay',
    'expiresAt': expiry,
    'iceServers': [
      {
        'urls': ['turns:relay.example.test:5349?transport=tcp'],
        'username': '$expiry:${'a' * 32}',
        'credential': '${'A' * 27}=',
      },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('bounded temporary relay config never offers direct ICE', () {
    final now = DateTime.utc(2026, 12, 11);
    final lease = CallRelayLease.parse(response(now), now: now);
    expect(lease.configuration['iceTransportPolicy'], 'relay');
    expect(lease.configuration['iceCandidatePoolSize'], 0);
    expect((lease.configuration['iceServers'] as List), hasLength(1));
    // Receipt clock is deliberately unrelated to this machine's wall clock.
    // Open must use the bounded monotonic budget, not recompute from expiresAt.
    expect(lease.remaining, lessThanOrEqualTo(const Duration(minutes: 30)));
    expect(lease.remaining, greaterThan(const Duration(minutes: 29)));
    final copy = lease.configuration;
    (copy['iceServers'][0]['urls'] as List).clear();
    expect(lease.configuration['iceServers'][0]['urls'], hasLength(1));
    for (final change in <void Function(Map<String, dynamic>)>[
      (v) => v['policy'] = 'all',
      (v) => v['version'] = 2,
      (v) => v['expiresAt'] = now.millisecondsSinceEpoch ~/ 1000 + 5,
      (v) => v['expiresAt'] = now.millisecondsSinceEpoch ~/ 1000 + 3600,
      (v) => v['iceServers'] = [],
      (v) => v['iceServers'][0]['urls'] = ['stun:relay.example.test'],
      (v) => v['iceServers'][0]['urls'] = [
        'turns:relay.example.test:5349?transport=udp',
      ],
      (v) => v['iceServers'][0]['urls'] = [
        'turn:relay.example.test:99999?transport=udp',
      ],
      (v) => v['iceServers'][0]['urls'] = [
        'turn:user:password@relay.example.test:3478?transport=udp',
      ],
      (v) => v['iceServers'][0]['username'] = 'stale:account',
      (v) => v['iceServers'][0]['credential'] = 'malformed',
    ]) {
      final value = response(now);
      change(value);
      expect(
        () => CallRelayLease.parse(value, now: now),
        throwsFormatException,
      );
    }
  });

  test(
    'missing or failed relay authorization cannot create capture/transport',
    () async {
      for (final media in [
        DirectMedia(),
        DirectMedia(loadRelay: () async => throw StateError('unavailable')),
      ]) {
        await expectLater(
          media.open(false, (_) {}, (_) {}, () {}),
          throwsStateError,
        );
        await media.close();
      }
    },
  );

  test(
    'lock while relay request pending prevents native peer/capture creation',
    () async {
      final pending = Completer<CallRelayLease>();
      final media = DirectMedia(loadRelay: () => pending.future);
      final opening = media.open(true, (_) {}, (_) {}, () {});
      final assertion = expectLater(opening, throwsStateError);
      await media.close();
      pending.complete(CallRelayLease.parse(response(DateTime.now())));
      await assertion;
    },
  );
}
