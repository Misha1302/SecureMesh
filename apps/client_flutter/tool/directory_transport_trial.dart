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
  final transport = MeshTransport(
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
  Future<void> expectDenied(WriteGuard guard) async {
    try {
      await transport.send(attempt, beforeWrite: () async {}, guard: guard);
    } on StateError catch (e) {
      if (e.message == 'DIRECTORY_HANDOFF_REQUIRED') return;
      rethrow;
    }
    throw StateError('Expected directory denial');
  }

  try {
    await expectDenied((write) => verify(wrong, write));
    if (socketWrites.isNotEmpty) throw StateError('Rejected WSS body escaped');
    var handoffs = 0;
    await expectDenied(
      (write) => verify(++handoffs == 1 ? attempt : wrong, write),
    );
    if (handoffs != 2 ||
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
    await native.execute(request: '{"op":"lock"}');
    await expectDenied((write) => verify(attempt, write));
    if (httpWrites.length != 1) {
      throw StateError('Locked store authorized a retry');
    }
    stdout.writeln('Accepted handoff checks (microseconds): $verificationMicros');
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
