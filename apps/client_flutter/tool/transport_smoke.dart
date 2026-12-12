import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:securemesh_client/http_api.dart';
import 'package:securemesh_client/native_write_handoff.dart';
import 'package:securemesh_client/src/rust/api.dart';
import 'package:securemesh_client/src/rust/frb_generated.dart';
import 'package:securemesh_client/tls_client.dart';
import 'package:securemesh_client/transport.dart';
import 'package:securemesh_client/delivery_client.dart';

void require(bool value, String code) {
  if (!value) throw StateError(code);
}

Future<Map<String, dynamic>> crypto(
  NativeClient store,
  String op, [
  Map<String, dynamic> args = const {},
]) async =>
    jsonDecode(await store.execute(request: jsonEncode({'op': op, ...args})))
        as Map<String, dynamic>;

Future<void> main(List<String> args) async {
  final fixture =
      jsonDecode(File(args.single).readAsStringSync()) as Map<String, dynamic>;
  final library = ExternalLibrary.open(fixture['library'] as String);
  await RustLib.init(externalLibrary: library);
  final stores = <NativeClient>[],
      clients = <HttpClient>[],
      handoffs = <NativeWriteHandoff>[],
      transports = <MeshTransport>[];
  final mode = File(fixture['mode'] as String);
  final group = fixture['group'] as String;
  final endpoint = Uri.parse(fixture['endpoint'] as String);
  try {
    for (final d in fixture['devices'] as List) {
      stores.add(
        await NativeClient.open(
          path: d['path'] as String,
          passphrase: d['passphrase'] as String,
        ),
      );
      handoffs.add(
        await NativeWriteHandoff.requireStandard(
          stores.last,
          library: library.ffiDynamicLibrary,
        ),
      );
      final context = SecurityContext(withTrustedRoots: true)
        ..setTrustedCertificates(fixture['cert'] as String);
      final http = meshTlsClient(
        context,
        connectionTimeout: const Duration(seconds: 2),
      );
      clients.add(http);
      transports.add(
        MeshTransport(
          endpoint: endpoint,
          device: d['id'] as String,
          token: () => d['token'] as String,
          http: http,
          timeout: const Duration(seconds: 1),
          probeDelay: const Duration(milliseconds: 100),
          https: (route, {data}) => meshHttp(
            http,
            endpoint,
            route,
            data: data,
            token: d['token'] as String,
          ),
          guardedHttps: (route, data, check, guard) => meshHttp(
            http,
            endpoint,
            route,
            data: data,
            token: d['token'] as String,
            beforeWrite: check,
            guard: guard,
          ),
        ),
      );
    }
    final sent = <String>{};
    Future<Map<String, dynamic>> queue(int index) async {
      final random = Random.secure();
      final id = uuidString(List.generate(16, (_) => random.nextInt(256)));
      sent.add(id);
      return crypto(stores[index], 'queue', {
        'group': group,
        'id': id,
        'text': 'Native transport private fixture $index',
      });
    }

    Future<Map<String, dynamic>> dispatch(
      int index,
      Map<String, dynamic> message,
    ) {
      final attempt = Map<String, dynamic>.unmodifiable(message);
      return transports[index].send(
        attempt,
        beforeWrite: () async {},
        guard: (write) => handoffs[index].run(attempt, write),
      );
    }

    Future<void> send(int index, {bool duplicate = false}) async {
      final m = await queue(index);
      final ack = await dispatch(index, m);
      require(
        ack['durable'] == true && ack['alreadyCommitted'] == duplicate,
        'ACK_SEMANTICS: expected duplicate=$duplicate, actual=${ack['alreadyCommitted']}, mode=${transports[index].mode}',
      );
      await crypto(stores[index], 'saved', {
        'group': group,
        'id': m['id'],
        'seq': ack['serverSequence'],
      });
    }

    await send(0);
    await send(1);
    for (var i = 0; i < 3; i++) {
      await queue(0);
    }
    // Change the epoch while the sender has three offline envelopes. The
    // normal client must sync first, then hand only new-epoch bytes to WSS.
    final update = await crypto(stores[1], 'stage_rekey', {
      'group': group,
      'id': uuidString(List.generate(16, (_) => Random.secure().nextInt(256))),
    });
    final updated = await dispatch(1, update);
    await crypto(stores[1], 'commit_saved', {
      'group': group,
      'id': update['id'],
      'seq': updated['serverSequence'],
    });
    final attempts = <int>[];
    final cycle = NativeDelivery(
      transport: transports[0],
      crypto: (op, [args = const {}]) => crypto(stores[0], op, args),
      standardWrite: (attempt, write) {
        handoffs[0].run(attempt, write);
        attempts.add(attempt['epoch'] as int);
      },
    );
    var saved = 0;
    final draining = Stopwatch()..start();
    while ((await crypto(stores[0], 'outbox'))['messages'].isNotEmpty) {
      saved += (await cycle.tick(group)).sent;
      require(
        draining.elapsed < const Duration(seconds: 10),
        'NATIVE_CYCLE_STALLED',
      );
    }
    // Include completions since the final tick took its progress snapshot.
    saved += (await cycle.tick(group)).sent;
    require(saved == 3, 'PIPELINED_NATIVE_CYCLE_FAILED');
    require(
      attempts.length == 3 &&
          attempts.every((epoch) => epoch == (update['epoch'] as int) + 1),
      'STALE_EPOCH_HANDOFF',
    );
    cycle.close();
    require(transports.every((t) => t.mode == 'wss'), 'WSS_NOT_PRIMARY');
    mode.writeAsStringSync('halfopen');
    await send(0);
    require(transports[0].mode == 'https', 'HALFOPEN_NO_FALLBACK');
    mode.writeAsStringSync('pass');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await send(0);
    require(transports[0].mode == 'wss', 'WSS_DID_NOT_RECOVER');
    mode.writeAsStringSync('lostack');
    await send(0, duplicate: true);
    require(transports[0].mode == 'https', 'LOST_ACK_NO_FALLBACK');
    mode.writeAsStringSync('blocked');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await send(0);
    require(transports[0].mode == 'https', 'BLOCKED_WSS_NO_FALLBACK');
    mode.writeAsStringSync('pass');
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await send(0);
    final bad = await queue(0);
    final fallbackBefore = transports[0].fallbackAttempts;
    var uncertain = false;
    try {
      await transports[0].send(
        bad,
        beforeWrite: () async {},
        guard: (_) => handoffs[0].run(
          bad,
          () => throw const SocketException('FIXTURE_ENQUEUE_FAILED'),
        ),
      );
    } on TransportHandoffUncertain {
      uncertain = true;
    }
    require(
      uncertain && transports[0].fallbackAttempts == fallbackBefore,
      'UNCERTAIN_ENQUEUE_FELL_BACK',
    );
    await transports[0].sync(group, '');
    require(transports[0].mode == 'wss', 'WSS_NOT_RESTORED_AFTER_UNCERTAIN');
    mode.writeAsStringSync('malformed');
    var rejected = false;
    try {
      await dispatch(0, bad);
    } on ApiFailure catch (e) {
      rejected = e.code == 'INVALID_STREAM_FRAME';
    }
    require(rejected, 'MALFORMED_FRAME_ACCEPTED');
    require(
      (await crypto(
        stores[0],
        'outbox',
      ))['messages'].any((m) => m['id'] == bad['id']) as bool,
      'OUTBOX_LOST',
    );
    mode.writeAsStringSync('badupgrade');
    var invalidUpgrade = false;
    try {
      await dispatch(0, bad);
    } on ApiFailure catch (error) {
      invalidUpgrade = error.code == 'INVALID_STREAM_UPGRADE';
    }
    require(invalidUpgrade, 'INVALID_UPGRADE_ACCEPTED');
    mode.writeAsStringSync('pass');
    final retried = await dispatch(0, bad);
    require(
      retried['alreadyCommitted'] == true,
      'INVALID_ACK_RETRY_NOT_IDEMPOTENT',
    );
    await crypto(stores[0], 'saved', {
      'group': group,
      'id': bad['id'],
      'seq': retried['serverSequence'],
    });
    for (var index = 0; index < 2; index++) {
      var cursor =
          (await crypto(stores[index], 'cursor', {'group': group}))['cursor']
              as String;
      while (true) {
        final page = await transports[index].sync(group, cursor, limit: 2);
        final events = page['messages'] as List;
        for (var i = 0; i < events.length; i++) {
          final m = events[i] as Map;
          await crypto(stores[index], 'ingest', {
            'group': group,
            'id': m['clientMessageId'],
            'sender': m['senderDeviceId'],
            'seq': m['serverSequence'],
            'epoch': m['mlsEpoch'],
            'kind': m['envelopeKind'],
            'ciphertext': m['ciphertext'],
            'digest': m['ciphertextSha256'],
            'cursor': i == events.length - 1 ? page['nextCursor'] : '',
          });
        }
        cursor = page['nextCursor'] as String;
        if (page['hasMore'] != true) break;
      }
      final seq =
          (await crypto(stores[index], 'cursor', {'group': group}))['seq']
              as int;
      require(seq == sent.length + 1, 'CURSOR_NOT_CONTIGUOUS');
      await transports[index].ack(group, seq);
      final timeline =
          (await crypto(stores[index], 'timeline', {
                'group': group,
              }))['messages']
              as List;
      require(
        timeline.length == sent.length &&
            timeline.map((m) => m['id']).toSet().containsAll(sent),
        'LOGICAL_DUP_OR_LOSS',
      );
    }
    // A server cursor alone cannot confirm delivery. Both production clients
    // must publish and verify a peer proof, including on an empty sync page.
    final pumps = [
      for (var index = 0; index < stores.length; index++)
        NativeDelivery(
          transport: transports[index],
          standardWrite: handoffs[index].run,
          crypto: (op, [args = const {}]) => crypto(stores[index], op, args),
        ),
    ];
    try {
      final elapsed = Stopwatch()..start();
      while (true) {
        await Future.wait([for (final pump in pumps) pump.tick(group)]);
        var allConfirmed = true;
        for (final store in stores) {
          final timeline =
              (await crypto(store, 'timeline', {'group': group}))['messages']
                  as List;
          final authored = timeline.where((event) => event['own'] == true);
          allConfirmed &=
              authored.isNotEmpty &&
              authored.every((event) => event['status'] == 'device_confirmed');
        }
        if (allConfirmed) break;
        require(
          elapsed.elapsed < const Duration(seconds: 6),
          'PEER_DEVICE_PROOF_MISSING',
        );
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
      require(transports.every((t) => t.mode == 'wss'), 'RECEIPT_NOT_OVER_WSS');
    } finally {
      for (final pump in pumps) {
        pump.close();
      }
    }
    // A separate unlocked SQLite connection commits revocation after an
    // optimistic preflight, before this process can enqueue the private frame.
    final devices = fixture['devices'] as List;
    final sender = devices.first as Map;
    final peer = devices.last as Map;
    await crypto(stores[0], 'profile_put', {
      'profile': {'deviceId': sender['id'], 'trustState': 'DEVICE_TRUSTED'},
    });
    final competing = await NativeClient.open(
      path: sender['path'] as String,
      passphrase: sender['passphrase'] as String,
    );
    try {
      final attempt = Map<String, dynamic>.unmodifiable(await queue(0));
      final bytesBefore = transports[0].sentApplicationBytes;
      final fallbacksBefore = transports[0].fallbackAttempts;
      var denied = false;
      try {
        await transports[0].send(
          attempt,
          beforeWrite: () async {
            final stale = await crypto(stores[0], 'dispatch_current', attempt);
            require(stale['current'] == true, 'FIXTURE_PREFLIGHT_NOT_CURRENT');
            await crypto(competing, 'remember_device_revocations', {
              'actor': sender['id'],
              'devices': [peer['id']],
            });
          },
          guard: (write) => handoffs[0].run(attempt, write),
        );
      } on StateError catch (failure) {
        denied = failure.message == 'STANDARD_HANDOFF_REQUIRED';
      }
      require(
        denied &&
            transports[0].sentApplicationBytes == bytesBefore &&
            transports[0].fallbackAttempts == fallbacksBefore,
        'STALE_PREFLIGHT_RELEASED_PRIVATE_FRAME',
      );
    } finally {
      competing.dispose();
    }
    // Close an active real WSS while the proxy drops close frames. The child
    // must still terminate; a cancelled raw reader used to leak CLOSE_WAIT.
    mode.writeAsStringSync('halfopen');
    for (final transport in transports) {
      transport.close();
    }
    await Future<void>.delayed(const Duration(seconds: 7));
    stdout.writeln(
      'PASS: native Standard WSS and HTTPS enqueue guard; a second SQLCipher handle revoked a peer after preflight and no private frame or fallback was released; uncertain enqueue did not fall back; guarded epoch refresh, lost-ACK idempotence and verified peer receipts for all 11 delivered IDs.',
    );
  } finally {
    mode.writeAsStringSync('pass');
    for (final t in transports) {
      t.close();
    }
    for (final handoff in handoffs) {
      handoff.close();
    }
    for (final http in clients) {
      http.close(force: true);
    }
    for (final store in stores) {
      store.dispose();
    }
    RustLib.dispose();
  }
}
