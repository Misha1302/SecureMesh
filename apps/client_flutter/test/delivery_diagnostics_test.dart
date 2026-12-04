import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/delivery_diagnostics.dart';
import 'package:securemesh_client/transport.dart';

class _RejectingRelay implements MeshTransport {
  @override
  int recoveryGeneration = 0;
  _RejectingRelay(this.marker);
  final String marker;

  @override
  Future<Map<String, dynamic>> sync(
    String group,
    String cursor, {
    int limit = 6,
    int? knownDeviceSequence,
  }) async => throw ApiFailure(503, marker);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('history holds the last 64 events at failure and expires at lock', () {
    final history = DeliveryDiagnostics();
    history.record(DeliveryEvent.cursorRestarted);
    for (var i = 0; i < DeliveryDiagnostics.capacity; i++) {
      history.record(DeliveryEvent.inboxCommitted);
    }
    history.record(DeliveryEvent.sendFailed, DeliveryFailure.timeout);
    final snapshot = history.lastFailure;
    expect(snapshot, hasLength(64));
    expect(snapshot.first, endsWith('inboxCommitted'));
    expect(snapshot.last, endsWith('sendFailed timeout'));
    expect(snapshot, isNot(contains(endsWith('cursorRestarted'))));
    history.record(DeliveryEvent.outboxCommitted);
    expect(history.lastFailure, same(snapshot));
    history.close();
    history.record(DeliveryEvent.receiptFailed, DeliveryFailure.other);
    expect(history.lastFailure, isEmpty);
  });

  test('a rejected sync preserves its caller error and exposes only local event codes', () async {
    const marker = 'synthetic-private-input@example.invalid';
    final delivery = NativeDelivery(
      transport: _RejectingRelay(marker),
      crypto: (op, [args = const {}]) async => switch (op) {
        'outbox' => {'messages': []},
        'cursor' => {'cursor': marker, 'seq': 0},
        _ => throw StateError(op),
      },
    );
    addTearDown(delivery.close);
    await delivery.tick(marker);
    await expectLater(delivery.tick(marker), throwsA(isA<ApiFailure>()));
    final history = delivery.diagnostics.lastFailure;
    expect(history.single, matches(RegExp(r'^\+\d+s syncFailed service$')));
    expect(history.join(), isNot(contains(marker)));
    delivery.close();
    expect(delivery.diagnostics.lastFailure, isEmpty);
  });
}
