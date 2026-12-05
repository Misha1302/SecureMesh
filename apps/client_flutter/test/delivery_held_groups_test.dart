import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/transport.dart';

/// A relay that answers every sync with an empty page and records the group it
/// was asked for. Used to observe which conversations the delivery loop visits.
class SilentRelay implements MeshTransport {
  @override
  int recoveryGeneration = 0;
  final pulled = <String>[];

  @override
  Future<Map<String, dynamic>> sync(
    String group,
    String cursor, {
    int limit = 6,
    int? knownDeviceSequence,
  }) async {
    pulled.add(group);
    return {
      'messages': const <Map<String, dynamic>>[],
      'nextCursor': cursor,
      'hasMore': false,
      'peerProcessedSequence': 0,
    };
  }

  @override
  Future<void> ack(String group, int sequence, {String? deviceProof}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A crypto surface that reproduces only what the delivery loop reads: an empty
/// encrypted outbox plus whatever parked text / held groups the case declares.
class ParkedStore {
  ParkedStore({this.parked = 0, this.held = const <String>[]});
  final int parked;
  final List<String> held;

  Future<Map<String, dynamic>> crypto(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    switch (op) {
      case 'outbox':
        if (args['dispatch'] == true) {
          return {
            'messages': const <Map<String, dynamic>>[],
            'preparing': false,
            'heldGroups': held,
          };
        }
        return {
          'messages': const <Map<String, dynamic>>[],
          'localPendingCount': parked,
        };
      case 'cursor':
        return {'cursor': '', 'seq': 0, 'hasReceived': false};
      default:
        throw StateError(op);
    }
  }
}

void main() {
  test('the queued count includes text parked behind a blocked group', () async {
    final relay = SilentRelay();
    final store = ParkedStore(parked: 2, held: ['blocked']);
    final delivery = NativeDelivery(crypto: store.crypto, transport: relay);
    addTearDown(delivery.close);

    final progress = await delivery.tick('blocked');
    // The encrypted outbox is empty; only the parked composition remains.
    // A zero count would let the loop fall back to its slow idle delay and hide
    // the fact that the user still has unsent text.
    expect(progress.queued, 2);
    expect(progress.heldGroups, {'blocked'});
  });

  test('a held group stays in the pull rotation from another chat', () async {
    final relay = SilentRelay();
    final store = ParkedStore(parked: 1, held: ['revoked-chat']);
    final delivery = NativeDelivery(crypto: store.crypto, transport: relay);
    addTearDown(delivery.close);

    // The user is looking at unrelated conversations; the blocked one is not
    // listed but still has to learn a later canonical epoch from the journal.
    for (var i = 0; i < 4; i++) {
      await delivery.tick(
        'open-chat',
        listedGroups: const ['open-chat', 'other-chat'],
      );
    }
    expect(relay.pulled, contains('revoked-chat'));
  });

  test('without a held group only listed chats are pulled', () async {
    final relay = SilentRelay();
    final store = ParkedStore();
    final delivery = NativeDelivery(crypto: store.crypto, transport: relay);
    addTearDown(delivery.close);

    for (var i = 0; i < 4; i++) {
      await delivery.tick(
        'open-chat',
        listedGroups: const ['open-chat', 'other-chat'],
      );
    }
    expect(relay.pulled.toSet(), {'open-chat', 'other-chat'});
  });
}
