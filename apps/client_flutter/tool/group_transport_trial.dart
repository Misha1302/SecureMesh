// Real Linux native group gate at both production TLS transport write sites.
// The observer records opaque bytes and deliberately never issues a durable ACK.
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
  final activation = Map<String, dynamic>.from(fixture['activation'] as Map);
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
  final handle = LinuxDirectoryHandoff.tryOpenGroup(policy['handle'] as String);
  if (handle == null) throw StateError('Group native support missing');
  var rejected = false;
  try {
    handle.acceptGroupActivation({...activation, 'receipts': []});
  } on StateError catch (error) {
    rejected = error.message == 'GROUP_ACTIVATION_REQUIRED';
  }
  if (!rejected) throw StateError('Incomplete activation accepted');
  handle.acceptGroupActivation(activation);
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
  final socketWrites = <String>[], httpWrites = <String>[];
  final clients = <WebSocket>[];
  server.listen((request) async {
    if (WebSocketTransformer.isUpgradeRequest(request)) {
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
    endpoint: endpoint,
    device: fixture['owner'] as String,
    http: http,
    token: () => 'synthetic-group-observer',
    https: (_, {data}) => throw StateError('Unguarded path'),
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
    } on StateError catch (error) {
      if (error.message == 'DIRECTORY_HANDOFF_REQUIRED') return;
      rethrow;
    }
    throw StateError('Expected native group denial');
  }

  try {
    await expectDenied((write) => handle.run(wrong, write));
    if (socketWrites.isNotEmpty || httpWrites.isNotEmpty) {
      throw StateError('Changed envelope reached transport');
    }
    var handoffs = 0;
    await expectDenied((write) {
      handle.run(++handoffs == 1 ? attempt : wrong, write);
    });
    if (handoffs != 2 ||
        socketWrites.single != attempt['ciphertext'] ||
        httpWrites.isNotEmpty) {
      throw StateError('HTTPS reused WSS authorization');
    }
    try {
      await transport.send(
        attempt,
        beforeWrite: () async {},
        guard: (write) => handle.run(attempt, write),
      );
      throw StateError('Observer cannot issue durable ACK');
    } on ApiFailure catch (failure) {
      if (failure.status != HttpStatus.forbidden) rethrow;
    }
    if (httpWrites.single != attempt['ciphertext']) {
      throw StateError('HTTPS bytes differ from immutable queue');
    }
    final profile = Map<String, dynamic>.from(
      jsonDecode(await native.execute(request: '{"op":"profile"}')) as Map,
    );
    await native.execute(
      request: jsonEncode({
        'op': 'profile_put',
        'profile': {...profile, 'trustState': 'DEVICE_PENDING_TRUST'},
      }),
    );
    final websocket = openTransport();
    try {
      await expectDenied((write) => handle.run(attempt, write));
      await expectDenied(
        (write) => handle.run(attempt, write),
        link: websocket,
      );
    } finally {
      websocket.close();
      await native.execute(
        request: jsonEncode({'op': 'profile_put', 'profile': profile}),
      );
    }
    await native.execute(request: '{"op":"lock"}');
    await expectDenied((write) => handle.run(attempt, write));
    if (socketWrites.length != 1 || httpWrites.length != 1) {
      throw StateError('Untrusted or locked group reached transport');
    }
    stdout.writeln(
      'PASS: native group activation rejected incomplete certificate; '
      'exact queued ciphertext crossed WSS and HTTPS; changed retry, pending '
      'owner and locked profile wrote no bytes. No durable observer ACK.',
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
