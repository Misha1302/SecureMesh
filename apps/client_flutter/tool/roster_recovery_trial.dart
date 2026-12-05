import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/native_write_handoff.dart';
import 'package:securemesh_client/session.dart';
import 'package:securemesh_client/src/rust/api.dart';
import 'package:securemesh_client/src/rust/frb_generated.dart';
import 'package:securemesh_client/tls_client.dart';
import 'package:securemesh_client/transport.dart';

Future<void> main(List<String> args) async {
  final fixture = jsonDecode(File(args.single).readAsStringSync()) as Map;
  await RustLib.init(
    externalLibrary: ExternalLibrary.open(fixture['library'] as String),
  );
  final group = fixture['group'] as String;
  final epoch = fixture['epoch'] as int;
  final endpoint = Uri.parse(fixture['endpoint'] as String);
  final clients = <NativeClient>[];
  final connections = <HttpClient>[];
  final transports = <MeshTransport>[];
  final runners = <NativeDelivery>[];
  final handoffs = <NativeWriteHandoff>[];
  final commands = <CryptoCommand>[];
  final recoveryPosts = <String>[];
  var addPosts = 0;
  var statusLookups = 0;
  var controlLookups = 0;
  var conflicts = 0;
  var forgedRejected = 0;
  try {
    for (final device in fixture['devices'] as List) {
      final store = await NativeClient.open(
        path: device['path'] as String,
        passphrase: device['password'] as String,
      );
      clients.add(store);
      Future<Map<String, dynamic>> crypto(
        String op, [
        Map<String, dynamic> data = const {},
      ]) async => jsonDecode(
        await store.execute(request: jsonEncode({'op': op, ...data})),
      ) as Map<String, dynamic>;
      commands.add(crypto);
      final policy = await crypto('dispatch_policy');
      final handoff = NativeWriteHandoff.tryOpen(
        policy['handle'] as String,
        'securemesh_roster_handoff_v1',
        library: DynamicLibrary.open(fixture['library'] as String),
        failurePrefix: 'ROSTER_HANDOFF',
      )!;
      final standard = await NativeWriteHandoff.requireStandard(
        store,
        library: DynamicLibrary.open(fixture['library'] as String),
      );
      handoffs.addAll([handoff, standard]);
      final context = SecurityContext(withTrustedRoots: false)
        ..setTrustedCertificates(fixture['cert'] as String);
      final http = meshTlsClient(
        context,
        connectionTimeout: const Duration(seconds: 5),
      );
      connections.add(http);
      var profile = Map<String, dynamic>.from(device['session'] as Map);
      final session = AccountSession(
        http: http,
        endpoint: endpoint,
        profile: () => profile,
        persist: (update) async {
          profile = {...profile, ...update};
          await crypto('profile_put', {'profile': profile});
        },
      );
      final transport = MeshTransport(
        endpoint: endpoint,
        device: device['id'] as String,
        token: () => profile['accessToken'] as String,
        http: http,
        guardedHttps: (route, data, check, guard) => session.request(
          route,
          data: data,
          beforeWrite: check,
          guard: guard,
        ),
        https: (route, {data}) async {
          if (route.contains('/recovery-control/')) {
            controlLookups++;
            if (fixture['interruptControlLookup'] == true) {
              throw ApiFailure(503, 'FIXTURE_CONTROL_STATUS_UNAVAILABLE');
            }
          }
          if (route.contains('/roster-status/')) {
            statusLookups++;
            if (fixture['denyStatus'] == true) {
              throw ApiFailure(503, 'FIXTURE_STATUS_UNAVAILABLE');
            }
          }
          try {
            final response = await session.request(route, data: data);
            final transition = response is Map ? response['transition'] : null;
            if (transition is Map && transition['recovery'] == true) {
              var accepted = false;
              try {
                await crypto('roster_authorize_recovery', {
                  'transition': {
                    ...transition,
                    'signature': base64Encode(List<int>.filled(64, 0)),
                  },
                });
                accepted = true;
              } catch (_) {
                forgedRejected++;
              }
              if (accepted) throw StateError('Forged recovery accepted');
            }
            return response;
          } on ApiFailure catch (failure) {
            if (failure.code == 'ROSTER_POSITION_CONFLICT') conflicts++;
            rethrow;
          }
        },
      );
      transports.add(transport);
      runners.add(
        NativeDelivery(
          crypto: crypto,
          standardWrite: standard.run,
          transport: transport,
          recoverRevokedRoster: true,
          rosterRequest: (transition) async {
            if (transition['action'] == 'add') {
              addPosts++;
              if (fixture['forbidAddRetry'] == true) {
                throw StateError('Unexpected Add retry');
              }
            }
            if (transition['recovery'] == true) {
              recoveryPosts.add(transition['id'] as String);
            }
            if (fixture['denyRecoveryPost'] == true) {
              throw ApiFailure(503, 'FIXTURE_RETRY_UNAVAILABLE');
            }
            try {
              final ack = await session.request(
                '/v1/roster/transitions',
                data: transition,
                guard: (write) => handoff.run(transition, write),
              );
              if (((fixture['loseRecoveryAck'] == true &&
                          transition['recovery'] == true) ||
                      (fixture['loseAddAck'] == true &&
                          transition['action'] == 'add')) &&
                  ack is Map &&
                  ack['durable'] == true) {
                // Crash before persisting the durable roster acknowledgement.
                Process.killPid(pid, ProcessSignal.sigkill);
                await Future<void>.delayed(const Duration(seconds: 1));
                throw StateError('Expected SIGKILL');
              }
              return ack;
            } on ApiFailure catch (failure) {
              if (failure.code == 'ROSTER_POSITION_CONFLICT') conflicts++;
              rethrow;
            }
          },
          onRosterChange: (_, _) =>
              throw StateError('Unexpected roster prompt'),
        ),
      );
    }

    final deadline = Stopwatch()..start();
    while (deadline.elapsed < const Duration(seconds: 35)) {
      for (final runner in runners) {
        await runner.tick(group);
      }
      final rosters = await Future.wait(
        commands.map(
          (crypto) =>
              crypto('roster_state', {'group': group, 'forRemoval': true}),
        ),
      );
      if (rosters.every(
        (roster) =>
            roster['epoch'] == epoch && (roster['members'] as List).length == 2,
      )) {
        if (fixture['awaitDelivery'] case final String id) {
          final timelines = await Future.wait(
            commands.map((crypto) => crypto('timeline', {'group': group})),
          );
          if (!timelines.every(
            (timeline) => (timeline['messages'] as List).any(
              (row) =>
                  row['id'] == id &&
                  row['status'] != 'held' &&
                  row['status'] != 'queued',
            ),
          )) {
            continue;
          }
        }
        stdout.writeln(
          jsonEncode({
            'recoveryPosts': recoveryPosts,
            'addPosts': addPosts,
            'statusLookups': statusLookups,
            'controlLookups': controlLookups,
            'conflicts': conflicts,
            'forgedRejected': forgedRejected,
          }),
        );
        return;
      }
    }
    throw StateError('Roster recovery timed out');
  } on ApiFailure catch (failure) {
    if (fixture['interruptControlLookup'] != true ||
        failure.code != 'FIXTURE_CONTROL_STATUS_UNAVAILABLE') {
      rethrow;
    }
    stdout.writeln(jsonEncode({'controlLookupInterrupted': true}));
  } finally {
    for (final runner in runners) {
      runner.close();
    }
    for (final transport in transports) {
      transport.close();
    }
    for (final http in connections) {
      http.close(force: true);
    }
    for (final handoff in handoffs) {
      handoff.close();
    }
    for (final client in clients) {
      client.dispose();
    }
    RustLib.dispose();
  }
}
