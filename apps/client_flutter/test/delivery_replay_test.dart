import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/transport.dart';

class ReplayRelay implements MeshTransport {
  @override
  int recoveryGeneration = 0;
  int tail = 0;
  final requests = <String>[];
  final receipts = <int>[];
  final receiptProofs = <String?>[];
  Completer<void>? firstReceipt;
  final envelopes = <int, Map<String, dynamic>>{};
  int sends = 0;

  @override
  Future<Map<String, dynamic>> sync(
    String group,
    String cursor, {
    int limit = 6,
    int? knownDeviceSequence,
  }) async {
    requests.add(cursor);
    if (cursor == 'expired') throw ApiFailure(400, 'INVALID_CURSOR');
    final after = int.tryParse(cursor) ?? 0;
    final next = after < tail ? after + 1 : after;
    return {
      'messages': [
        if (next != after)
          {'serverSequence': next, 'envelopeKind': 1, ...?envelopes[next]},
      ],
      'nextCursor': next.toString(),
      'hasMore': next < tail,
      'peerProcessedSequence': tail,
    };
  }

  @override
  Future<void> ack(String group, int sequence, {String? deviceProof}) async {
    receipts.add(sequence);
    receiptProofs.add(deviceProof);
    if (receipts.length == 1) await firstReceipt?.future;
  }

  @override
  Future<Map<String, dynamic>> send(
    Map<String, dynamic> message, {
    Future<void> Function()? beforeWrite,
    WriteGuard? guard,
    Future<bool> Function()? isAlreadySaved,
  }) async {
    await beforeWrite!();
    sends++;
    return {'durable': true, 'serverSequence': tail + 1};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Inbox {
  Inbox(this.cursor, this.seq, {this.hasReceived = true, this.verified = true});
  String cursor;
  int seq;
  bool hasReceived, verified, queued = true;
  bool issueReceipts = false;
  Future<Map<String, dynamic>> crypto(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    switch (op) {
      case 'cursor':
        return {
          'cursor': cursor,
          'seq': seq,
          'hasReceived': hasReceived,
          'cursorVerified': verified,
          if (issueReceipts && (args['receiptAfter'] as int? ?? seq) < seq)
            'deliveryReceipt': {'proof': 'proof-$seq'},
        };
      case 'outbox':
        return {
          'messages': [
            if (queued) {'group': 'g', 'id': 'queued', 'kind': 1},
          ],
        };
      case 'dispatch_current':
        return {'current': true};
      case 'saved':
        queued = false;
        return {};
      case 'peer_processed':
        return {};
      case 'ingest':
        final next = args['seq'] as int;
        final duplicate = next <= seq;
        if (!duplicate) expect(next, seq + 1);
        if (!duplicate || args['cursor'] != '') {
          cursor = args['cursor'] as String;
          verified = cursor.isNotEmpty;
        }
        if (!duplicate) seq = next;
        hasReceived = true;
        return {'duplicate': duplicate};
      default:
        throw StateError(op);
    }
  }
}

void main() {
  test(
    'slow receipts coalesce and still send the latest durable proof',
    () async {
      final firstReceipt = Completer<void>();
      final relay = ReplayRelay()
        ..tail = 1
        ..firstReceipt = firstReceipt;
      final inbox = Inbox('', 0, hasReceived: false)
        ..queued = false
        ..issueReceipts = true;
      final delivery = NativeDelivery(crypto: inbox.crypto, transport: relay);
      addTearDown(delivery.close);

      await delivery.tick('g');
      expect(relay.receipts, [1]);
      await Future<void>.delayed(const Duration(milliseconds: 2600));
      firstReceipt.complete();
      await Future<void>.delayed(Duration.zero);

      relay.tail = 2;
      await delivery.tick('g');
      expect(inbox.seq, 2);
      expect(relay.receipts, [1]);

      await Future<void>.delayed(const Duration(seconds: 6));
      relay.tail = 3;
      await delivery.tick('g');
      expect(relay.receipts, [1, 3]);
      expect(relay.receiptProofs, ['proof-1', 'proof-3']);
    },
  );

  test('an exact envelope settled before the write is never sent again', () async {
    final relay = ReplayRelay();
    final inbox = Inbox('', 0, hasReceived: false);
    var settled = false;
    final client = NativeDelivery(
      transport: relay,
      crypto: (op, [args = const {}]) async {
        if (op == 'dispatch_current') {
          inbox.queued = false;
          settled = true;
          return {'current': false, 'alreadySaved': true};
        }
        return inbox.crypto(op, args);
      },
    );
    addTearDown(client.close);
    for (var i = 0; i < 5; i++) {
      await client.tick('g');
    }
    expect(settled, isTrue);
    expect(relay.sends, 0);
  });

  test(
    'an incomplete concurrent page defers a valid write in the same generation',
    () async {
      final relay = ReplayRelay();
      final inbox = Inbox('', 0, hasReceived: false);
      final ingesting = Completer<void>();
      final allowIngest = Completer<void>();
      final client = NativeDelivery(
        transport: relay,
        crypto: (op, [args = const {}]) async {
          if (op == 'dispatch_current') await ingesting.future;
          if (op == 'ingest' && args['seq'] == 1) {
            ingesting.complete();
            await allowIngest.future;
          }
          return inbox.crypto(op, args);
        },
      );
      addTearDown(client.close);
      await client.tick('g');
      relay.tail = 2;
      await client.tick('g');
      expect(relay.recoveryGeneration, 0);
      expect(relay.sends, 0);
      expect(inbox.queued, true);
      allowIngest.complete();
      for (var i = 0; i < 5 && inbox.queued; i++) {
        await client.tick('g');
      }
      expect(inbox.seq, 2);
      expect(inbox.queued, false);
      expect(relay.sends, 1);
    },
  );

  for (final throwFromCrypto in [false, true]) {
    test(
      'an invalid dispatch verdict still surfaces (throw=$throwFromCrypto)',
      () async {
        final relay = ReplayRelay();
        final inbox = Inbox('', 0, hasReceived: false);
        final client = NativeDelivery(
          transport: relay,
          crypto: (op, [args = const {}]) async {
            if (op == 'dispatch_current') {
              if (throwFromCrypto) throw FormatException('invalid envelope');
              return {'current': false};
            }
            return inbox.crypto(op, args);
          },
        );
        addTearDown(client.close);
        await client.tick('g');
        await client.tick('g');
        await expectLater(
          client.tick('g'),
          throwsA(throwFromCrypto ? isA<FormatException>() : isA<StateError>()),
        );
        expect(inbox.queued, true);
        expect(relay.sends, 0);
      },
    );
  }

  test('a generation change during the write guard requires fresh sync before retry', () async {
    final relay = ReplayRelay();
    final inbox = Inbox('', 0, hasReceived: false);
    var interrupt = true;
    final client = NativeDelivery(
      transport: relay,
      crypto: (op, [args = const {}]) async {
        final verdict = await inbox.crypto(op, args);
        if (op == 'dispatch_current' && interrupt) {
          relay.recoveryGeneration++;
          interrupt = false;
        }
        return verdict;
      },
    );
    addTearDown(client.close);
    await client.tick('g');
    await client.tick('g');
    expect(inbox.queued, true);
    expect(relay.sends, 0);
    for (var i = 0; i < 5 && inbox.queued; i++) {
      await client.tick('g');
    }
    expect(relay.requests.length, greaterThan(1));
    expect(inbox.queued, false);
    expect(relay.sends, 1);
  });

  test(
    'an unproven old cursor cannot authorize an empty or truncated relay tail',
    () async {
      final relay = ReplayRelay()..tail = 2;
      final inbox = Inbox('2', 4, verified: false);
      final client = NativeDelivery(crypto: inbox.crypto, transport: relay);
      addTearDown(client.close);
      await client.tick('g');
      await expectLater(client.tick('g'), throwsA(isA<ApiFailure>()));
      expect(relay.requests, ['2', '', '1']);
      expect(relay.sends, 0);
      expect(relay.receipts, isEmpty);
      relay.tail = 4;
      await client.tick('g');
      expect(inbox.cursor, '4');
      expect(inbox.verified, true);
      await client.tick('g');
      expect(relay.sends, 1);
      expect(relay.requests.last, '4');
    },
  );
  for (final tail in [0, 2]) {
    test(
      'terminal replay at $tail below saved sequence keeps the outbox closed',
      () async {
        final relay = ReplayRelay()..tail = tail;
        final inbox = Inbox('expired', 3);
        final client = NativeDelivery(crypto: inbox.crypto, transport: relay);
        addTearDown(client.close);
        await client.tick('g');
        await expectLater(
          client.tick('g'),
          throwsA(
            isA<ApiFailure>().having(
              (e) => e.code,
              'code',
              'INCOMPLETE_SYNC_REPLAY',
            ),
          ),
        );
        expect(inbox.cursor, 'expired');
        expect(inbox.seq, 3);
        expect(relay.sends, 0);
        expect(relay.receipts, isEmpty);
        relay.tail = 3;
        await client.tick('g');
        expect(inbox.cursor, '3');
        expect(relay.sends, 0);
        await client.tick('g');
        expect(relay.sends, 1);
      },
    );
  }

  for (final restart in [false, true]) {
    test(
      'replay spans the page budget then recovers (restart=$restart)',
      () async {
        final relay = ReplayRelay()..tail = 13;
        final inbox = Inbox('expired', 13);
        var client = NativeDelivery(crypto: inbox.crypto, transport: relay);
        addTearDown(() => client.close());
        await client.tick('g');
        expect(relay.requests.length, 10);
        expect(inbox.cursor, 'expired');
        expect(relay.receipts, isEmpty);
        if (restart) {
          client.close();
          client = NativeDelivery(crypto: inbox.crypto, transport: relay);
          await client.tick('g');
          expect(relay.requests[10], 'expired');
        }
        await client.tick('g');
        expect(relay.requests, contains('9'));
        expect(inbox.cursor, '13');
        expect(relay.sends, 0);
        await client.tick('g');
        expect(relay.sends, 1);
      },
    );
  }

  test(
    'empty durable cursor distinguishes interrupted ingest from an MLS Welcome',
    () async {
      for (final hasReceived in [true, false]) {
        final relay = ReplayRelay();
        final inbox = Inbox('', 12, hasReceived: hasReceived);
        final client = NativeDelivery(crypto: inbox.crypto, transport: relay);
        addTearDown(client.close);
        await client.tick('g');
        if (hasReceived) {
          await expectLater(client.tick('g'), throwsA(isA<ApiFailure>()));
          expect(relay.sends, 0);
        } else {
          await client.tick('g');
          expect(relay.sends, 1);
        }
      }
    },
  );
}
