import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/src/rust/api.dart';
import 'package:securemesh_client/src/rust/frb_generated.dart';
import 'package:securemesh_client/transport.dart';

import '../test/delivery_replay_test.dart' show ReplayRelay;

CryptoCommand commands(NativeClient store) =>
    (op, [data = const {}]) async => jsonDecode(
      await store.execute(request: jsonEncode({'op': op, ...data})),
    ) as Map<String, dynamic>;

void main() {
  test('reopen SQLCipher during replay and validate original MLS envelopes before dispatch', () async {
    await RustLib.init(
      externalLibrary: ExternalLibrary.open(
        Platform.environment['SECUREMESH_CRYPTO_LIB']!,
      ),
    );
    final directory = await Directory.systemTemp.createTemp(
      'securemesh-replay-',
    );
    Future<NativeClient> open(String name) => NativeClient.open(
      path: '${directory.path}/$name.db',
      passphrase: 'fixture-only-passphrase',
    );
    final a = await open('a');
    var b = await open('b');
    final sender = commands(a);
    var receiver = commands(b);
    final relay = ReplayRelay()..tail = 13;
    var client = NativeDelivery(crypto: receiver, transport: relay);
    addTearDown(() async {
      client.close();
      a.dispose();
      b.dispose();
      RustLib.dispose();
      await directory.delete(recursive: true);
    });
    final first = await sender('init', {'identity': 'a'});
    final second = await receiver('init', {'identity': 'b'});
    await sender('pin', {
      'identity': 'b',
      'public_key': second['public_key'],
      'confirmed': true,
    });
    await receiver('pin', {
      'identity': 'a',
      'public_key': first['public_key'],
      'confirmed': true,
    });
    const group = {'group': 'g'};
    await sender('create', group);
    final kp = await receiver('keypackage');
    final added = await sender('add', {
      ...group,
      'keypackage': kp['keypackage'],
    });
    await receiver('join', {...group, 'welcome': added['welcome']});
    expect((await receiver('cursor', group))['hasReceived'], false);
    for (var seq = 1; seq <= 13; seq++) {
      final id = '00000000-0000-4000-8000-${seq.toString().padLeft(12, '0')}';
      final envelope = await sender('queue', {
        ...group,
        'id': id,
        'text': 'message $seq',
      });
      await receiver('ingest', {
        ...envelope,
        'sender': 'a',
        'seq': seq,
        'cursor': 'expired',
      });
      relay.envelopes[seq] = {
        'clientMessageId': id,
        'senderDeviceId': 'a',
        'mlsEpoch': envelope['epoch'],
        'ciphertext': envelope['ciphertext'],
      };
    }
    expect((await receiver('cursor', group))['hasReceived'], true);
    await receiver('queue', {
      ...group,
      'id': '00000000-0000-4000-8000-000000000099',
      'text': 'after replay',
    });
    await client.tick('g');
    expect((await receiver('cursor', group))['cursor'], 'expired');
    expect(relay.receipts, isEmpty);
    client.close();
    b.dispose();
    b = await open('b');
    receiver = commands(b);
    client = NativeDelivery(crypto: receiver, transport: relay);
    relay.tail = 3;
    await client.tick('g');
    await expectLater(client.tick('g'), throwsA(isA<ApiFailure>()));
    expect(relay.sends, 0);
    expect((await receiver('cursor', group))['cursor'], 'expired');
    relay.tail = 13;
    await client.tick('g');
    await client.tick('g');
    expect((await receiver('cursor', group))['cursor'], '13');
    expect((await receiver('history', group))['events'], hasLength(13));
    expect(relay.sends, 0);
    await client.tick('g');
    expect(relay.sends, 1);
  });
}
