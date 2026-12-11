// Real native delivery worker; launched twice to prove process-restart durability.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/native_write_handoff.dart';
import 'package:securemesh_client/session.dart';
import 'package:securemesh_client/src/rust/api.dart';
import 'package:securemesh_client/src/rust/frb_generated.dart';
import 'package:securemesh_client/tls_client.dart';
import 'package:securemesh_client/transport.dart';

Future<Map<String, dynamic>> command(
  NativeClient store,
  String op, [
  Map<String, dynamic> args = const {},
]) async =>
    jsonDecode(await store.execute(request: jsonEncode({'op': op, ...args})))
        as Map<String, dynamic>;

void require(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

Future<void> main(List<String> args) async {
  final file = File(args[0]);
  final phase = args[1];
  final fixture = jsonDecode(file.readAsStringSync()) as Map;
  final group = fixture['group'] as String;
  final ids = Map<String, dynamic>.from(fixture['ids'] as Map);
  final devices = fixture['devices'] as List;
  final library = ExternalLibrary.open(fixture['library'] as String);
  await RustLib.init(externalLibrary: library);
  final stores = <NativeClient>[];
  final clients = <HttpClient>[];
  final sessions = <AccountSession>[];
  final transports = <MeshTransport>[];
  final handoffs = <NativeWriteHandoff>[];
  final pumps = <NativeDelivery>[];
  var failures = 0;
  final clock = Stopwatch()..start();
  File marker(String name) => File('${file.parent.path}/$name');
  Future<void> cycle() async {
    await Future.wait([
      for (final pump in pumps)
        () async {
          try {
            await pump.tick(group, listedGroups: [group]);
          } on Exception {
            failures++;
          }
        }(),
    ]);
  }

  Future<void> until(Future<bool> Function() complete) async {
    while (!await complete()) {
      require(
        clock.elapsed < const Duration(seconds: 600),
        'DELIVERY_WATCHDOG',
      );
      await cycle();
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  try {
    for (final raw in devices) {
      final device = raw as Map;
      final store = await NativeClient.open(
        path: device['path'] as String,
        passphrase: device['passphrase'] as String,
      );
      stores.add(store);
      final handoff = await NativeWriteHandoff.requireStandard(
        store,
        library: library.ffiDynamicLibrary,
      );
      handoffs.add(handoff);
      final context = SecurityContext(withTrustedRoots: true)
        ..setTrustedCertificates(fixture['cert'] as String);
      final http = meshTlsClient(context)..maxConnectionsPerHost = 4;
      clients.add(http);
      var profile = Map<String, dynamic>.from(device['session'] as Map);
      final session = AccountSession(
        http: http,
        endpoint: Uri.parse(device['endpoint'] as String),
        profile: () => profile,
        persist: (updated) async {
          profile = {...profile, ...updated};
          await command(store, 'profile_put', {'profile': profile});
        },
      );
      sessions.add(session);
      final transport = MeshTransport(
        endpoint: Uri.parse(
          (device['stream_endpoint'] ?? device['endpoint']) as String,
        ),
        device: device['id'] as String,
        token: () => profile['accessToken'] as String,
        http: http,
        https: (route, {data}) => session.request(route, data: data),
        guardedHttps: (route, data, check, guard) => session.request(
          route,
          data: data,
          beforeWrite: check,
          guard: guard,
        ),
      );
      transports.add(transport);
      pumps.add(
        NativeDelivery(
          transport: transport,
          standardWrite: handoff.run,
          crypto: (op, [args = const {}]) => command(store, op, args),
        ),
      );
    }
    final target = {'id': ids['source'], 'sender': devices[0]['id']};
    if (phase == 'queue') {
      await command(stores[0], 'queue', {
        'group': group,
        'id': ids['source'],
        'text': 'action source',
      });
      await until(() async {
        for (final store in stores) {
          if ((await command(store, 'cursor', {'group': group}))['seq'] != 1) {
            return false;
          }
        }
        return true;
      });
      marker('baseline-ready').writeAsStringSync('1');
      while (!marker('offline-active').existsSync()) {
        require(
          clock.elapsed < const Duration(seconds: 120),
          'OFFLINE_COORDINATION',
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await command(stores[0], 'edit_queue', {
        'group': group,
        'id': ids['edit'],
        'target': target,
        'text': 'edited source',
      });
      await command(stores[0], 'delete_queue', {
        'group': group,
        'id': ids['delete'],
        'target': target,
      });
      await command(stores[1], 'reaction_queue', {
        'group': group,
        'id': ids['reaction'],
        'target': target,
        'emoji': '👍',
      });
      for (var i = 0; i < 2; i++) {
        await command(stores[i], 'queue', {
          'group': group,
          'id': ids['later$i'],
          'text': 'after actions $i',
        });
      }
      // Actual delivery attempt under 100% netem loss, not an in-memory adapter.
      await cycle();
      final pending = <String>{};
      for (final store in stores) {
        final out = await command(store, 'outbox');
        pending.addAll((out['messages'] as List).map((e) => e['id'] as String));
      }
      require(
        pending.length == 5 && !pending.contains(ids['source']),
        'OFFLINE_QUEUE_LOST',
      );
      marker('offline-queued').writeAsStringSync(
        jsonEncode({'pending': pending.toList(), 'failures': failures}),
      );
    } else {
      require(phase == 'drain', 'UNKNOWN_PHASE');
      final reopened = <String>{};
      for (final store in stores) {
        reopened.addAll(
          ((await command(store, 'outbox'))['messages'] as List).map(
            (e) => e['id'] as String,
          ),
        );
      }
      require(reopened.length == 5, 'RESTART_QUEUE_LOST');
      await until(() async {
        for (final store in stores) {
          final cursor = await command(store, 'cursor', {'group': group});
          final pending = await command(store, 'outbox_pending');
          if (cursor['seq'] != 6 ||
              cursor['cursorVerified'] != true ||
              pending['pending'] != false) {
            return false;
          }
        }
        return true;
      });
      final checked = <Map<String, dynamic>>[];
      for (final store in stores) {
        final timeline = await command(store, 'timeline', {'group': group});
        final messages = timeline['messages'] as List;
        final byId = {for (final e in messages) e['id']: e};
        require(
          messages.length == 3 &&
              byId.length == 3 &&
              byId[ids['source']]?['deleted'] == true &&
              byId[ids['source']]?['text'] == '' &&
              byId[ids['source']]?['mutationPending'] == false &&
              (byId[ids['source']]?['reactions'] as List).isEmpty,
          'CONTROL_BUBBLE_OR_DELETE_PROJECTION',
        );
        for (var i = 0; i < 2; i++) {
          require(
            byId[ids['later$i']]?['text'] == 'after actions $i',
            'LATER_TEXT_MISSING',
          );
        }
        final old = await command(store, 'search_history', {
          'group': group,
          'query': 'source',
        });
        require((old['messages'] as List).isEmpty, 'DELETED_TEXT_SEARCH_LEAK');
        checked.add({
          'timeline_rows': messages.length,
          'cursor': 6,
          'outbox_empty': true,
        });
      }
      File(fixture['output'] as String).writeAsStringSync(
        jsonEncode({
          'outcome': 'PASS',
          'phase': phase,
          'reopened_pending': reopened.length,
          'recovery_seconds': clock.elapsedMilliseconds / 1000,
          'transient_failures': failures,
          'devices': checked,
          'transport_modes': transports.map((t) => t.mode).toList(),
          'restart': 'distinct Dart process',
          'production_delivery': true,
        }),
      );
    }
  } finally {
    for (final pump in pumps) {
      pump.close();
    }
    for (final handoff in handoffs) {
      handoff.close();
    }
    for (final transport in transports) {
      transport.close();
    }
    for (final session in sessions) {
      session.close();
    }
    for (final client in clients) {
      client.close(force: true);
    }
    for (final store in stores) {
      store.dispose();
    }
    RustLib.dispose();
  }
}
