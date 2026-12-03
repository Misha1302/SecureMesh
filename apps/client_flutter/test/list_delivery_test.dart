import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/transport.dart';

class _Relay implements MeshTransport {
  @override
  int recoveryGeneration = 0;
  final pulled = <String>[];
  final sent = <String>[];

  @override
  Future<Map<String, dynamic>> sync(
    String group,
    String cursor, {
    int limit = 6,
  }) async {
    pulled.add(group);
    return {'messages': [], 'nextCursor': cursor};
  }

  @override
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> message, {
    Future<void> Function()? beforeWrite,
  }) async {
    await beforeWrite!();
    sent.add(message['id'] as String);
    return {'durable': true, 'serverSequence': 1};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'closing while reading the outbox does not dispatch the pending envelope',
    () async {
      final relay = _Relay();
      final pending = Completer<Map<String, dynamic>>();
      final delivery = NativeDelivery(
        transport: relay,
        crypto: (op, [args = const {}]) async {
          if (op == 'outbox') return pending.future;
          return {'cursor': '', 'seq': 0};
        },
      );
      final tick = delivery.tick('chat');
      delivery.close();
      pending.complete({
        'messages': [
          {'kind': 1, 'id': 'queued', 'group': 'chat'},
        ],
      });
      await expectLater(tick, throwsStateError);
      expect(relay.sent, isEmpty);
      expect(relay.pulled, isEmpty);
    },
  );

  test('list view drains the outbox and rotates verified chats; an open chat takes precedence', () async {
    final relay = _Relay();
    final outbox = <Map<String, dynamic>>[
      {'kind': 1, 'id': 'm', 'group': 'second'},
    ];
    final delivery = NativeDelivery(
      transport: relay,
      crypto: (op, [args = const {}]) async {
        switch (op) {
          case 'outbox':
            return {'messages': outbox.toList()};
          case 'dispatch_current':
            return {'current': true};
          case 'cursor':
            return {'cursor': '', 'seq': 0};
          case 'saved':
            expect(args['group'], 'second');
            outbox.clear();
            return {};
          default:
            throw StateError(op);
        }
      },
    );
    for (var i = 0; i < 3; i++) {
      await delivery.tick('first', listedGroups: ['first', 'second']);
      await Future<void>.delayed(Duration.zero);
    }
    final duringConversation = await delivery.tick('selected');
    expect(duringConversation.delay, const Duration(milliseconds: 250));
    expect(relay.pulled, ['first', 'second', 'first', 'selected']);
    expect(relay.sent, ['m']);
    expect(outbox, isEmpty);
    for (var i = 0; i < 8; i++) {
      await delivery.tick('selected');
    }
    final idle = await delivery.tick('selected');
    expect(idle.delay, const Duration(seconds: 3));
    delivery.close();
  });
}
