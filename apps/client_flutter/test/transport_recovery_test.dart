import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/transport.dart';

class _PendingUpgrade implements HttpClient {
  final opening = Completer<HttpClientRequest>();
  int attempts = 0;
  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    attempts++;
    return opening.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const group = '00000000-0000-4000-8000-000000000001';
Map<String, dynamic> page() => {
  'conversationId': group,
  'messages': [],
  'nextCursor': 'next',
  'hasMore': false,
  'peerProcessedSequence': 0,
};

void main() {
  test(
    'HTTPS fallback requires a durable receipt and checks any supplied IDs',
    () async {
      const id = '00000000-0000-4000-8000-000000000002';
      final message = {
        'group': group,
        'id': id,
        'epoch': 1,
        'kind': 1,
        'ciphertext': 'AQ==',
      };
      final legacy = <String, dynamic>{
        'durable': true,
        'serverSequence': 1,
        'serverMessageId': group,
        'alreadyCommitted': false,
      };
      var reply = legacy;
      final transport = MeshTransport(
        endpoint: Uri.https('localhost'),
        device: group,
        token: () => 'fixture',
        http: _PendingUpgrade(),
        upgradeTimeout: const Duration(milliseconds: 5),
        https: (_, {data}) async => reply,
      );
      try {
        expect(await transport.send(message), legacy);
        reply = {
          ...legacy,
          'conversationId': group,
          'clientMessageId': id,
          'alreadyCommitted': true,
        };
        expect(await transport.send(message), reply);
        for (final fields in [
          {'conversationId': id, 'clientMessageId': id},
          {'clientMessageId': group},
          {'conversationId': group},
          {'durable': false},
          {'serverSequence': 0},
          {'serverMessageId': 'bad'},
          {'alreadyCommitted': null},
        ]) {
          reply = {...legacy, ...fields};
          await expectLater(
            transport.send(message),
            throwsA(
              isA<ApiFailure>().having(
                (error) => error.code,
                'code',
                'INVALID_DURABLE_ACK',
              ),
            ),
          );
        }
      } finally {
        transport.close();
      }
    },
  );

  test(
    'a settled protected attempt skips witness renewal and all writes',
    () async {
      final http = _PendingUpgrade();
      var settled = true, checks = 0, refreshes = 0, writes = 0, allow = false;
      final transport = MeshTransport(
        endpoint: Uri.https('localhost'),
        device: group,
        token: () => 'fixture',
        http: http,
        upgradeTimeout: const Duration(milliseconds: 5),
        https: (_, {data}) async => fail('unguarded fallback'),
        guardedHttps: (_, data, before, guard) async {
          await before();
          guard!(() {
            writes++;
          });
          return <String, dynamic>{
            'durable': true,
            'serverSequence': 1,
            'serverMessageId': group,
            'alreadyCommitted': false,
          };
        },
        refreshDirectory: (_, _) async {
          refreshes++;
          return true;
        },
      );
      addTearDown(transport.close);
      Future<dynamic> send() => transport.send(
        {
          'group': group,
          'id': group,
          'epoch': 1,
          'kind': 1,
          'ciphertext': 'AQ==',
        },
        beforeWrite: () async {},
        guard: (write) {
          if (!allow) throw StateError('DIRECTORY_HANDOFF_REQUIRED');
          write();
        },
        isAlreadySaved: () async {
          checks++;
          return settled;
        },
      );
      await expectLater(send(), throwsA(isA<EnvelopeAlreadySaved>()));
      expect([checks, refreshes, writes], [1, 0, 0]);
      settled = false;
      await expectLater(send(), throwsStateError);
      expect([checks, refreshes, writes], [3, 1, 0]);
      allow = true;
      expect((await send())['durable'], true);
      expect([checks, refreshes, writes], [3, 1, 1]);
    },
  );

  test(
    'concurrent callers share one upgrade deadline and serialize fallback',
    () async {
      final http = _PendingUpgrade();
      final gates = List.generate(3, (_) => Completer<void>());
      final started = List.generate(3, (_) => Completer<void>());
      var calls = 0, active = 0;
      final transport = MeshTransport(
        endpoint: Uri.https('localhost'),
        device: group,
        token: () => 'fixture',
        http: http,
        upgradeTimeout: const Duration(milliseconds: 20),
        https: (route, {data}) async {
          final index = calls++;
          expect(++active, 1);
          started[index].complete();
          await gates[index].future;
          active--;
          if (index == 0) throw TimeoutException('fixture');
          return page();
        },
      );
      final results = List.generate(
        3,
        (_) => transport
            .sync(transport.device, '')
            .then(
              (_) => true,
              onError: (Object error) {
                expect(error, isA<TimeoutException>());
                return false;
              },
            ),
      );
      for (var i = 0; i < gates.length; i++) {
        await started[i].future;
        expect(calls, i + 1);
        gates[i].complete();
      }
      expect(await Future.wait(results), [false, true, true]);
      expect(http.attempts, 1);
      expect(transport.upgradeTimeouts, 1);
      expect(transport.helloTimeouts + transport.frameTimeouts, 0);
      expect(transport.fallbackAttempts, 3);
      expect(transport.fallbackTimeouts, 1);
      transport.close();
      http.opening.completeError(const SocketException('fixture cleanup'));
    },
  );

  test(
    'fallback sync validates the entire page before handing it to the inbox',
    () async {
      final http = _PendingUpgrade();
      var response = page();
      final transport = MeshTransport(
        endpoint: Uri.https('localhost'),
        device: group,
        token: () => 'fixture',
        http: http,
        https: (route, {data}) async => response,
      );
      addTearDown(transport.close);
      final first = transport.sync(group, '');
      http.opening.completeError(const SocketException('offline'));
      await first;
      for (final fields in [
        {'conversationId': 'other'},
        {'hasMore': true},
        {'hasMore': null},
        {'nextCursor': ''},
        {'peerProcessedSequence': -1},
        {
          'messages': [
            {'conversationId': 'other', 'serverSequence': 1},
          ],
        },
        {
          'messages': [
            {'conversationId': group, 'serverSequence': 2},
            {'conversationId': group, 'serverSequence': 2},
          ],
        },
      ]) {
        response = {...page(), ...fields};
        await expectLater(
          transport.sync(group, ''),
          throwsA(isA<ApiFailure>()),
        );
      }
    },
  );

  test('close prevents queued recovery calls from reaching HTTPS', () async {
    final http = _PendingUpgrade();
    final active = Completer<void>(), release = Completer<void>();
    var calls = 0;
    final transport = MeshTransport(
      endpoint: Uri.https('localhost'),
      device: group,
      token: () => 'fixture',
      http: http,
      https: (route, {data}) async {
        calls++;
        active.complete();
        await release.future;
        return page();
      },
    );
    final first = transport.sync(transport.device, '');
    final second = expectLater(
      transport.sync(transport.device, ''),
      throwsA(isA<SocketException>()),
    );
    http.opening.completeError(const SocketException('offline'));
    await active.future;
    transport.close();
    release.complete();
    await first;
    await second;
    expect(calls, 1);
    expect(transport.upgradeAttempts, 1);
  });
}
