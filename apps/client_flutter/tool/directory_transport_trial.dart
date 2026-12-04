// Exercise the Linux verifier at both real transport write sites using a loopback
// TLS observer. The observer drops the first ACK and never claims durable storage.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:securemesh_client/src/rust/api.dart';
import 'package:securemesh_client/src/rust/frb_generated.dart';
import 'package:securemesh_client/http_api.dart';
import 'package:securemesh_client/linux_directory_handoff.dart';
import 'package:securemesh_client/src/wire/wire.pb.dart' as wire;
import 'package:securemesh_client/transport.dart';

Future<void> main(List<String> args) async {
  final fixtureDir = Directory(args[0]);
  final fixture = jsonDecode(
    File('${fixtureDir.path}/fixture.json').readAsStringSync(),
  ) as Map;
  final attempt = Map<String, dynamic>.from(fixture['attempt'] as Map);
  final wrong = {...attempt, 'epoch': (attempt['epoch'] as int) + 1};
  final library =
      '${File(Platform.resolvedExecutable).parent.path}/lib/libsecuremesh_crypto.so';
  await RustLib.init(externalLibrary: ExternalLibrary.open(library));
  final native = await NativeClient.open(
    path: '${fixtureDir.path}/profile.db',
    passphrase: fixture['passphrase'] as String,
  );
  final policy = jsonDecode(
    await native.execute(request: '{"op":"dispatch_policy"}'),
  );
  final handle = LinuxDirectoryHandoff.tryOpen(policy['handle'] as String);
  if (handle == null) throw StateError('Fixture did not open');
  final tls = SecurityContext()
    ..useCertificateChain(args[1])
    ..usePrivateKey(args[2]);
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    tls,
  );
  final endpoint = Uri.parse('https://127.0.0.1:${server.port}');
  final http = HttpClient(
    context: SecurityContext()..setTrustedCertificates(args[1]),
  );
  final verificationMicros = <int>[];
  void verify(Map<String, dynamic> candidate, void Function() write) {
    final timer = Stopwatch()..start();
    handle.run(candidate, () {
      verificationMicros.add(timer.elapsedMicroseconds);
      write();
    });
  }

  final socketWrites = <String>[], httpWrites = <String>[];
  final clients = <WebSocket>[];
  final fresh = File('${fixtureDir.path}/fresh.bundle').readAsBytesSync();
  final stale = File('${fixtureDir.path}/stale.bundle').readAsBytesSync();
  final damaged = fresh.toList();
  damaged[damaged.length - 1] ^= 1;
  int refreshes = 0;
  server.listen((request) async {
    if (request.uri.path == '/v1/directory/witness-observations') {
      if (request.headers.value(HttpHeaders.authorizationHeader) != null) {
        throw StateError('Public witness endpoint received credentials');
      }
      final bundle = switch (++refreshes) {
        1 => damaged,
        2 => stale,
        _ => fresh,
      };
      request.response.write(
        jsonEncode({'observations': base64Encode(bundle)}),
      );
      await request.response.close();
    } else if (WebSocketTransformer.isUpgradeRequest(request)) {
      final socket = await WebSocketTransformer.upgrade(request);
      clients.add(socket);
      await for (final data in socket) {
        final bytes = data as List<int>;
        int start = 0;
        while ((bytes[start++] & 128) != 0) {}
        final frame = wire.Frame.fromBuffer(bytes.sublist(start));
        if (frame.kind == wire.FrameKind.HELLO) {
          socket.add(data);
        } else if (frame.kind == wire.FrameKind.SEND_ENCRYPTED) {
          socketWrites.add(base64Encode(frame.encrypted.opaqueCiphertext));
          await socket.close();
        } else {
          throw StateError('Unexpected wire operation');
        }
      }
    } else {
      try {
        final body = await utf8.decoder.bind(request).join();
        if (body.isNotEmpty) {
          httpWrites.add(jsonDecode(body)['ciphertext'] as String);
        }
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
      } on IOException {
        // A denied body write explicitly aborts its pending HTTP request.
      }
    }
  });
  MeshTransport openTransport() => MeshTransport(
    refreshDirectory: handle.refreshAfterDenial,
    endpoint: endpoint,
    device: fixture['owner'] as String,
    http: http,
    token: () => 'loopback-test',
    https: (_, {data}) => throw StateError('unguarded path'),
    guardedHttps: (path, data, check, guard) => meshHttp(
      http,
      endpoint,
      path,
      data: data,
      beforeWrite: check,
      guard: guard,
    ),
    timeout: const Duration(seconds: 4),
    probeDelay: const Duration(minutes: 2),
  );
  final transport = openTransport();
  Future<void> expectDenied(WriteGuard guard, {MeshTransport? link}) async {
    try {
      await (link ?? transport).send(
        attempt,
        beforeWrite: () async {},
        guard: guard,
      );
    } on StateError catch (e) {
      if (e.message == 'DIRECTORY_HANDOFF_REQUIRED') return;
      rethrow;
    }
    throw StateError('Expected directory denial');
  }

  try {
    await expectDenied((write) => verify(attempt, write));
    await expectDenied((write) => verify(attempt, write));
    if (socketWrites.isNotEmpty) throw StateError('Rejected WSS body escaped');
    var handoffs = 0;
    await expectDenied((write) {
      handoffs++;
      verify(verificationMicros.isEmpty ? attempt : wrong, write);
    });
    if (refreshes != 3 ||
        handoffs != 3 ||
        socketWrites.single != attempt['ciphertext'] ||
        httpWrites.isNotEmpty) {
      throw StateError('Fallback reused WSS authorization');
    }
    try {
      await transport.send(
        attempt,
        beforeWrite: () async {},
        guard: (write) => verify(attempt, write),
      );
      throw StateError('Observer cannot issue a durable ACK');
    } on ApiFailure catch (failure) {
      if (failure.status != HttpStatus.forbidden) rethrow;
    }
    if (httpWrites.single != attempt['ciphertext'] ||
        socketWrites.length != 1) {
      throw StateError('Unexpected wire ciphertext');
    }
    final ownerProfile = jsonDecode(
      await native.execute(request: '{"op":"profile"}'),
    ) as Map<String, dynamic>;
    Future<void> saveOwnerProfile(Map<String, dynamic> profile) =>
        native.execute(
          request: jsonEncode({'op': 'profile_put', 'profile': profile}),
        );
    await saveOwnerProfile({
      ...ownerProfile,
      'trustState': 'DEVICE_PENDING_TRUST',
    });
    final downgradedSocket = openTransport();
    try {
      await expectDenied((write) => verify(attempt, write));
      await expectDenied(
        (write) => verify(attempt, write),
        link: downgradedSocket,
      );
    } finally {
      downgradedSocket.close();
      await saveOwnerProfile(ownerProfile);
    }
    if (socketWrites.length != 1 ||
        httpWrites.length != 1 ||
        verificationMicros.length != 2) {
      throw StateError('Untrusted witnessed owner reached transport');
    }
    // Model a separate delivery worker committing an ACK between selection and
    // handoff. The prior wire observer still never manufactured an ACK.
    await native.execute(
      request: jsonEncode({
        'op': 'saved',
        'group': attempt['group'],
        'id': attempt['id'],
        'seq': 1,
      }),
    );
    Future<void> expectSettled(MeshTransport link) async {
      try {
        await link.send(
          attempt,
          beforeWrite: () async {},
          guard: (write) => verify(attempt, write),
          isAlreadySaved: () async {
            final row = jsonDecode(
              await native.execute(
                request: jsonEncode({
                  'op': 'dispatch_settled',
                  'attempt': attempt,
                }),
              ),
            );
            return row['alreadySaved'] == true;
          },
        );
      } on EnvelopeAlreadySaved {
        return;
      }
      throw StateError('Expected an exact local no-write result');
    }

    await expectSettled(transport); // Still within the HTTPS fallback period.
    final websocket = openTransport();
    try {
      await expectSettled(websocket);
    } finally {
      websocket.close();
    }
    if (socketWrites.length != 1 ||
        httpWrites.length != 1 ||
        refreshes != 3 ||
        verificationMicros.length != 2) {
      throw StateError(
        'Settled envelope reached transport or refreshed witnesses',
      );
    }
    stdout.writeln(
      'PASS: protected WSS and HTTPS skipped the settled envelope before a write or witness request',
    );
    await native.execute(request: '{"op":"lock"}');
    await expectDenied((write) => verify(attempt, write));
    if (httpWrites.length != 1 || refreshes != 3) {
      throw StateError('Locked store authorized a retry');
    }
    stdout.writeln(
      'PASS: rejected damaged and expired witness bundles, automatically refreshed pinned quorum before write',
    );
    stdout.writeln(
      'Accepted handoff checks (microseconds): $verificationMicros',
    );
    stdout.writeln(
      'PASS: rejected WSS, verified WSS write, lost ACK, rejected HTTPS retry, verified HTTPS write',
    );
  } finally {
    handle.close();
    native.dispose();
    transport.close();
    http.close(force: true);
    for (final client in clients) {
      unawaited(client.close());
    }
    await server.close(force: true);
  }
}
