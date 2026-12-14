import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:fixnum/fixnum.dart';

import 'src/wire/wire.pb.dart' as wire;

class ApiFailure implements Exception {
  final int status;
  final String code;
  final int? retryAfterSeconds;
  ApiFailure(this.status, [this.code = '', this.retryAfterSeconds]);
}

/// The exact local envelope was already durably accepted before this write.
class EnvelopeAlreadySaved implements Exception {
  const EnvelopeAlreadySaved();
}

/// No bytes were enqueued. A later pump can recheck the complete attempt.
class ProfileWriterBusy implements Exception {
  const ProfileWriterBusy();
}

/// A guarded enqueue was entered, so transport fallback must not replay it.
class TransportHandoffUncertain implements Exception {
  const TransportHandoffUncertain();
}

/// Runs the concrete socket/body write synchronously inside its authorization check.
typedef WriteGuard = void Function(void Function() write);

typedef HttpsRequest = Future<dynamic> Function(
  String route, {
  Map<String, dynamic>? data,
});

typedef RosterRequest = Future<dynamic> Function(
  Map<String, dynamic> transition,
);

/// A bounded window permits text and sync to share a high-RTT connection.
/// Durable outbox and cursor ownership stay with
/// the encrypted store; changing transport never creates another message ID.
class MeshTransport {
  MeshTransport({
    required this.endpoint,
    required this.device,
    required this.token,
    required this.http,
    required this.https,
    this.guardedHttps,
    this.refreshDirectory,
    Duration? timeout,
    Duration? upgradeTimeout,
    this.probeDelay = const Duration(seconds: 30),
  }) : timeout = timeout ?? const Duration(seconds: 40),
       upgradeTimeout =
           upgradeTimeout ?? timeout ?? const Duration(seconds: 45) {
    if (endpoint.scheme != 'https' || endpoint.userInfo.isNotEmpty) {
      throw ArgumentError('TLS_REQUIRED');
    }
  }

  final Uri endpoint;
  final String device;
  final String Function() token;
  final HttpClient http;
  final Future<bool> Function(HttpClient, Uri)? refreshDirectory;
  final HttpsRequest https;
  final Future<dynamic> Function(
    String route,
    Map<String, dynamic> data,
    Future<void> Function() beforeWrite,
    WriteGuard? guard,
  )?
  guardedHttps;
  final Duration timeout, upgradeTimeout, probeDelay;
  int upgradeAttempts = 0,
      upgradeTimeouts = 0,
      upgradeIoFailures = 0,
      helloTimeouts = 0,
      frameTimeouts = 0,
      fallbackAttempts = 0,
      fallbackTimeouts = 0,
      fallbackIoFailures = 0;
  Future<void> _fallbackTail = Future<void>.value();
  WebSocket? _socket;
  Socket? _rawSocket;
  final Map<String, Completer<wire.Frame>> _pending = {};
  Future<void>? _connecting;
  DateTime _probeAfter = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closed = false;
  int _operations = 0;
  int _recoveryGeneration = 0;
  int get recoveryGeneration => _recoveryGeneration;
  String mode = 'disconnected';
  int sentApplicationBytes = 0, receivedApplicationBytes = 0;
  static const maxFrame = 131072;
  static const maxInFlight = 6;

  void close() {
    _closed = true;
    _disconnect();
  }

  void _disconnect() {
    final socket = _socket;
    final raw = _rawSocket;
    _socket = null;
    _rawSocket = null;
    if (socket != null) {
      _recoveryGeneration++;
      unawaited(socket.close(WebSocketStatus.goingAway).catchError((_) {}));
    }
    // Upgrade sockets leave HttpClient ownership. The SDK close handshake can
    // retain CLOSE_WAIT descriptors after loss; explicitly release both halves.
    raw?.destroy();
    final pending = _pending.values.toList();
    _pending.clear();
    for (final request in pending) {
      if (!request.isCompleted) {
        request.completeError(const SocketException('STREAM_DISCONNECTED'));
      }
    }
    if (_closed) mode = 'closed';
  }

  void _receive(dynamic data) {
    try {
      if (data is! List<int> || data.length > maxFrame + 5) {
        throw const FormatException('INVALID_STREAM_FRAME');
      }
      receivedApplicationBytes += data.length;
      var length = 0, offset = 0, shift = 0;
      while (true) {
        if (offset >= data.length || offset >= 5) {
          throw const FormatException('INVALID_FRAME_LENGTH');
        }
        final byte = data[offset++];
        length |= (byte & 127) << shift;
        if (byte < 128) break;
        shift += 7;
      }
      if (length < 1 || length > maxFrame || length != data.length - offset) {
        throw const FormatException('INVALID_FRAME_LENGTH');
      }
      final response = wire.Frame.fromBuffer(data.sublist(offset));
      final key = base64Encode(response.requestId);
      final pending = _pending[key];
      if (response.protocolVersion != 1 || pending == null) {
        throw const FormatException('STREAM_CORRELATION_FAILED');
      }
      _pending.remove(key);
      pending.complete(response);
    } catch (_) {
      final pending = _pending.values.toList();
      _pending.clear();
      for (final request in pending) {
        if (!request.isCompleted) {
          request.completeError(ApiFailure(502, 'INVALID_STREAM_FRAME'));
        }
      }
      _disconnect();
    }
  }

  Future<wire.Frame> _exchange(wire.Frame frame, {WriteGuard? guard}) async {
    if (_closed) throw const SocketException('TRANSPORT_CLOSED');
    if (_pending.length >= maxInFlight) throw StateError('STREAM_BACKPRESSURE');
    final random = Random.secure();
    frame
      ..protocolVersion = 1
      ..requestId = List.generate(16, (_) => random.nextInt(256));
    final bytes = frame.writeToBuffer();
    if (bytes.length > maxFrame) throw ApiFailure(413, 'FRAME_TOO_LARGE');
    final prefix = <int>[];
    var remaining = bytes.length;
    while (remaining > 127) {
      prefix.add((remaining & 127) | 128);
      remaining >>= 7;
    }
    prefix.add(remaining);
    final pending = Completer<wire.Frame>();
    final key = base64Encode(frame.requestId);
    _pending[key] = pending;
    // Install the timeout/error listener before sending on a possibly dead socket.
    final future = pending.future.timeout(
      timeout,
      onTimeout: () {
        if (frame.kind == wire.FrameKind.HELLO) {
          helloTimeouts++;
        } else {
          frameTimeouts++;
        }
        throw TimeoutException('STREAM_RESPONSE_TIMEOUT');
      },
    );
    final packet = Uint8List.fromList([...prefix, ...bytes]);
    void write() {
      try {
        _socket!.add(packet);
        sentApplicationBytes += packet.length;
      } catch (_) {
        if (guard != null) throw const TransportHandoffUncertain();
        _disconnect();
      }
    }

    try {
      if (guard == null) {
        write();
      } else {
        guard(write);
      }
    } catch (error, stack) {
      if (!pending.isCompleted) pending.completeError(error, stack);
      if (error is TransportHandoffUncertain) _disconnect();
    }
    wire.Frame response;
    try {
      response = await future;
    } finally {
      _pending.remove(key);
    }
    if (response.kind == wire.FrameKind.SERVER_ERROR) {
      throw ApiFailure(
        response.serverError.code,
        response.serverError.stableCode,
      );
    }
    return response;
  }

  Future<void> _connect() async {
    if (_connecting != null) return _connecting;
    if (_socket != null) return;
    _connecting = _openConnection().whenComplete(() => _connecting = null);
    return _connecting;
  }

  Future<void> _openConnection() async {
    final uri = endpoint.resolve('/v1/stream');
    var abandoned = false;
    HttpClientRequest? upgrade;
    Socket? raw;
    Future<WebSocket> connect() async {
      final request = upgrade = await http.getUrl(uri);
      if (abandoned || _closed) {
        request.abort();
        throw const SocketException('TRANSPORT_CLOSED');
      }
      final random = Random.secure();
      final key = base64Encode(List.generate(16, (_) => random.nextInt(256)));
      request.followRedirects = false;
      request.headers
        ..set(HttpHeaders.authorizationHeader, 'Bearer ${token()}')
        ..set(HttpHeaders.connectionHeader, 'Upgrade')
        ..set(HttpHeaders.upgradeHeader, 'websocket')
        ..set('Sec-WebSocket-Version', '13')
        ..set('Sec-WebSocket-Key', key);
      final response = await request.close();
      if (abandoned || _closed) {
        request.abort();
        throw const SocketException('TRANSPORT_CLOSED');
      }
      if (response.statusCode != HttpStatus.switchingProtocols) {
        if (response.statusCode == 401) {
          throw ApiFailure(401, 'STREAM_UNAUTHORIZED');
        }
        throw const WebSocketException('STREAM_UPGRADE_REJECTED');
      }
      // RFC 6455 accept challenge. Hashing is the vetted crypto package, not
      // an E2EE primitive or an authentication substitute; TLS stays verified.
      final accept = base64Encode(
        hashes.sha1
            .convert(utf8.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
            .bytes,
      );
      final connection =
          response.headers[HttpHeaders.connectionHeader]
              ?.join(',')
              .toLowerCase()
              .split(',')
              .map((v) => v.trim()) ??
          const <String>[];
      if (response.headers.value(HttpHeaders.upgradeHeader)?.toLowerCase() !=
              'websocket' ||
          !connection.contains('upgrade') ||
          response.headers.value('Sec-WebSocket-Accept') != accept ||
          response.headers.value('Sec-WebSocket-Extensions') != null ||
          response.headers.value('Sec-WebSocket-Protocol') != null) {
        throw ApiFailure(502, 'INVALID_STREAM_UPGRADE');
      }
      raw = await response.detachSocket();
      if (abandoned || _closed) {
        raw!.destroy();
        throw const SocketException('TRANSPORT_CLOSED');
      }
      return WebSocket.fromUpgradedSocket(
        raw!,
        serverSide: false,
        compression: CompressionOptions.compressionOff,
      );
    }

    late WebSocket socket;
    try {
      upgradeAttempts++;
      socket = await connect().timeout(
        upgradeTimeout,
        onTimeout: () {
          upgradeTimeouts++;
          abandoned = true;
          upgrade?.abort();
          raw?.destroy();
          throw TimeoutException('STREAM_CONNECT_TIMEOUT');
        },
      );
    } catch (error) {
      if (error is IOException) upgradeIoFailures++;
      abandoned = true;
      upgrade?.abort();
      raw?.destroy();
      rethrow;
    }
    if (_closed) {
      raw?.destroy();
      unawaited(socket.close());
      throw const SocketException('TRANSPORT_CLOSED');
    }
    _rawSocket = raw;
    _socket = socket;
    socket.listen(
      (data) {
        if (identical(socket, _socket)) _receive(data);
      },
      onError: (_) {
        if (identical(socket, _socket)) _disconnect();
      },
      onDone: () {
        if (identical(socket, _socket)) _disconnect();
      },
      cancelOnError: true,
    );
    try {
      final hello = await _exchange(
        wire.Frame(
          kind: wire.FrameKind.HELLO,
          hello: wire.Hello(
            supportedVersions: [1],
            clientDeviceId: uuidBytes(device),
          ),
        ),
      );
      if (hello.kind != wire.FrameKind.HELLO ||
          !hello.hello.supportedVersions.contains(1)) {
        throw ApiFailure(502, 'INVALID_HELLO');
      }
    } catch (_) {
      if (identical(socket, _socket)) _disconnect();
      rethrow;
    }
    mode = 'wss';
  }

  Future<dynamic> _perform(
    wire.Frame frame,
    dynamic Function(wire.Frame) decode,
    String route, {
    Map<String, dynamic>? data,
    Future<void> Function()? beforeWrite,
    WriteGuard? guard,
  }) async {
    if (_closed) throw const SocketException('TRANSPORT_CLOSED');
    if (_operations >= maxInFlight) throw StateError('TRANSPORT_BACKPRESSURE');
    _operations++;
    try {
      if (!DateTime.now().isBefore(_probeAfter)) {
        WebSocket? owner;
        try {
          await _connect();
          owner = _socket;
          if (owner == null) throw const SocketException('STREAM_DISCONNECTED');
          if (beforeWrite != null) {
            await beforeWrite();
            if (!identical(owner, _socket)) {
              throw const SocketException('STREAM_CHANGED');
            }
          }
          return decode(await _exchange(frame, guard: guard));
        } on ApiFailure catch (failure) {
          if (failure.status != 401) {
            if (failure.status == 502 &&
                owner != null &&
                identical(owner, _socket)) {
              _disconnect();
            }
            rethrow;
          }
        } on TimeoutException {
          // The operation remains durable across fallback.
        } on IOException {
          // A closed stream can finish its old requests after a replacement opens.
        }
        if (owner != null && identical(owner, _socket)) _disconnect();
        if (_socket == null) _probeAfter = DateTime.now().add(probeDelay);
      }
      // A broken multiplexed stream can release all send and sync slots at
      // once. Reuse a single HTTPS connection while the weak link recovers.
      final previous = _fallbackTail;
      final done = Completer<void>();
      _fallbackTail = done.future;
      try {
        await previous;
        if (_closed) throw const SocketException('TRANSPORT_CLOSED');
        if (_socket == null) mode = 'https';
        fallbackAttempts++;
        if (guard != null && (guardedHttps == null || beforeWrite == null)) {
          throw StateError('DIRECTORY_HANDOFF_REQUIRED');
        }
        if (beforeWrite != null) {
          if (guardedHttps != null) {
            return await guardedHttps!(route, data!, beforeWrite, guard);
          }
          await beforeWrite();
          if (_closed) throw const SocketException('TRANSPORT_CLOSED');
        }
        return await https(route, data: data);
      } on TimeoutException {
        _recoveryGeneration++;
        fallbackTimeouts++;
        rethrow;
      } on IOException {
        _recoveryGeneration++;
        if (!_closed) fallbackIoFailures++;
        rethrow;
      } finally {
        done.complete();
      }
    } finally {
      _operations--;
    }
  }

  Future<Map<String, dynamic>> send(
    Map<String, dynamic> message, {
    Future<void> Function()? beforeWrite,
    WriteGuard? guard,
    Future<bool> Function()? isAlreadySaved,
  }) async {
    Future<dynamic> attempt() => _perform(
      wire.Frame(
        kind: wire.FrameKind.SEND_ENCRYPTED,
        encrypted: wire.EncryptedEnvelope(
          conversationId: uuidBytes(message['group'] as String),
          clientMessageId: uuidBytes(message['id'] as String),
          mlsEpoch: Int64(message['epoch'] as int),
          envelopeKind: wire.EnvelopeKind.valueOf(message['kind'] as int),
          opaqueCiphertext: base64Decode(message['ciphertext'] as String),
        ),
      ),
      (response) {
        final ack = response.durableAck;
        if (response.kind != wire.FrameKind.DURABLE_ACK ||
            uuidString(ack.conversationId) != message['group'] ||
            uuidString(ack.clientMessageId) != message['id'] ||
            ack.serverSequence <= Int64.ZERO) {
          throw ApiFailure(502, 'INVALID_DURABLE_ACK');
        }
        return {
          'durable': true,
          'serverSequence': ack.serverSequence.toInt(),
          'serverMessageId': uuidString(ack.serverMessageId),
          'alreadyCommitted': ack.alreadyCommitted,
        };
      },
      '/v1/messages',
      beforeWrite: beforeWrite,
      guard: guard,
      data: {
        'conversationId': message['group'],
        'clientMessageId': message['id'],
        'mlsEpoch': message['epoch'],
        'envelopeKind': message['kind'],
        'ciphertext': message['ciphertext'],
      },
    );
    dynamic result;
    var refreshed = false;
    var writerRetries = 0;
    while (true) {
      try {
        result = await attempt();
        break;
      } on ProfileWriterBusy {
        // A concurrent profile operation preempted the enqueue. Give its
        // worker time to finish, then recheck the complete attempt on the wire.
        if (_closed || writerRetries == 4) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 4 << writerRetries));
        writerRetries++;
      } on StateError catch (error) {
        final directoryDenial = error.message == 'DIRECTORY_HANDOFF_REQUIRED';
        if ((!directoryDenial &&
                error.message != 'STANDARD_HANDOFF_REQUIRED') ||
            guard == null ||
            _closed) {
          rethrow;
        }
        if (isAlreadySaved != null && await isAlreadySaved()) {
          throw const EnvelopeAlreadySaved();
        }
        if (!directoryDenial) rethrow;
        final refresh = refreshDirectory;
        if (refreshed ||
            refresh == null ||
            _closed ||
            !await refresh(http, endpoint) ||
            _closed) {
          rethrow;
        }
        refreshed = true;
      }
    }
    if (result is! Map<String, dynamic> ||
        result['durable'] != true ||
        result['serverSequence'] is! int ||
        (result['serverSequence'] as int) <= 0 ||
        result['alreadyCommitted'] is! bool ||
        result['serverMessageId'] is! String) {
      throw ApiFailure(502, 'INVALID_DURABLE_ACK');
    }
    try {
      uuidBytes(result['serverMessageId'] as String);
    } on FormatException {
      throw ApiFailure(502, 'INVALID_DURABLE_ACK');
    }
    // Older HTTPS servers omit both correlation IDs. If either is supplied,
    // require the exact pair, including on an idempotent retry.
    if ((result.containsKey('conversationId') ||
            result.containsKey('clientMessageId')) &&
        (result['conversationId'] != message['group'] ||
            result['clientMessageId'] != message['id'])) {
      throw ApiFailure(502, 'INVALID_DURABLE_ACK');
    }
    return result;
  }

  Future<Map<String, dynamic>> sync(
    String group,
    String cursor, {
    int limit = 6,
    int? knownDeviceSequence,
  }) async {
    final query = Uri(
      queryParameters: {
        'conversationId': group,
        'cursor': cursor,
        'limit': '$limit',
        if (knownDeviceSequence != null)
          'knownDeviceSequence': '$knownDeviceSequence',
      },
    ).query;
    final result = await _perform(
      wire.Frame(
        kind: wire.FrameKind.SYNC_REQUEST,
        syncRequest: wire.SyncRequest(
          conversationId: uuidBytes(group),
          opaqueCursor: utf8.encode(cursor),
          limit: limit,
          knownDeviceSequence: knownDeviceSequence == null
              ? null
              : Int64(knownDeviceSequence),
        ),
      ),
      (response) {
        final page = response.syncResponse;
        if (response.kind != wire.FrameKind.SYNC_RESPONSE ||
            uuidString(page.conversationId) != group ||
            page.messages.length > limit) {
          throw ApiFailure(502, 'INVALID_SYNC_RESPONSE');
        }
        return {
          'conversationId': group,
          'nextCursor': utf8.decode(page.nextCursor),
          'hasMore': page.hasMore,
          'peerProcessedSequence': page.peerProcessedSequence.toInt(),
          if (page.deviceProof.isNotEmpty)
            'deviceProof': base64Encode(page.deviceProof),
          'messages': page.messages
              .map(
                (m) => {
                  'conversationId': uuidString(m.conversationId),
                  'clientMessageId': uuidString(m.clientMessageId),
                  'senderDeviceId': uuidString(m.senderDeviceId),
                  'serverMessageId': uuidString(m.serverMessageId),
                  'serverSequence': m.serverSequence.toInt(),
                  'mlsEpoch': m.mlsEpoch.toInt(),
                  'envelopeKind': m.envelopeKind.value,
                  'ciphertext': base64Encode(m.opaqueCiphertext),
                  'ciphertextSha256': base64Encode(m.ciphertextSha256),
                },
              )
              .toList(),
        };
      },
      '/v1/sync?$query',
    );
    if (result is! Map<String, dynamic> || result['conversationId'] != group) {
      throw ApiFailure(502, 'INVALID_SYNC_RESPONSE');
    }
    final rows = result['messages'];
    final next = result['nextCursor'];
    final more = result['hasMore'];
    final processed = result['peerProcessedSequence'];
    if (rows is! List ||
        rows.length > limit ||
        next is! String ||
        next.isEmpty ||
        next.length > 2048 ||
        more is! bool ||
        (more && rows.isEmpty) ||
        processed is! int ||
        processed < 0) {
      throw ApiFailure(502, 'INVALID_SYNC_RESPONSE');
    }
    var previous = 0;
    for (final row in rows) {
      if (row is! Map || row['conversationId'] != group) {
        throw ApiFailure(502, 'INVALID_SYNC_RESPONSE');
      }
      final seq = row['serverSequence'];
      if (seq is! int || seq <= previous) {
        throw ApiFailure(502, 'INVALID_SYNC_RESPONSE');
      }
      previous = seq;
    }
    return result;
  }

  Future<void> ack(String group, int sequence, {String? deviceProof}) async {
    await _perform(
      wire.Frame(
        kind: wire.FrameKind.PROCESSED_ACK,
        processedAck: wire.ProcessedAck(
          conversationId: uuidBytes(group),
          highestContiguousPersistedSequence: Int64(sequence),
          deviceProof: deviceProof == null ? null : base64Decode(deviceProof),
        ),
      ),
      (response) {
        if (response.kind != wire.FrameKind.PROCESSED_ACK ||
            uuidString(response.processedAck.conversationId) != group ||
            response.processedAck.highestContiguousPersistedSequence.toInt() !=
                sequence) {
          throw ApiFailure(502, 'INVALID_PROCESSED_ACK');
        }
        return null;
      },
      '/v1/acks',
      data: {
        'conversationId': group,
        'sequence': sequence,
        'deviceProof': ?deviceProof,
      },
    );
  }
}

List<int> uuidBytes(String value) {
  if (!RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
      .hasMatch(value)) {
    throw const FormatException('INVALID_UUID');
  }
  final hex = value.replaceAll('-', '');
  return List.generate(
    16,
    (i) => int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16),
  );
}

String uuidString(List<int> bytes) {
  if (bytes.length != 16) throw const FormatException('INVALID_UUID');
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
