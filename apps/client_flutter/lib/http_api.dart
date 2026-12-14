import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'transport.dart';

/// Shared bounded HTTPS path for onboarding and authenticated fallback.
Future<dynamic> meshHttp(
  HttpClient http,
  Uri endpoint,
  String route, {
  Map<String, dynamic>? data,
  String? method,
  String? token,
  String? notFoundCode,
  int maxResponseBytes = 262144,
  Future<void> Function()? beforeWrite,
  WriteGuard? guard,
}) async {
  final uri = endpoint.resolve(route);
  if (uri.scheme != 'https' ||
      uri.origin != endpoint.origin ||
      uri.userInfo.isNotEmpty) {
    throw ApiFailure(400, 'TLS_REQUIRED');
  }
  final request = await http.openUrl(
    method ?? (data == null ? 'GET' : 'POST'),
    uri,
  );
  request.followRedirects = false;
  request.headers.contentType = ContentType.json;
  if (token != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
  Future<HttpClientResponse>? requestDone;
  try {
    if (beforeWrite != null) await beforeWrite();
    if (guard != null) {
      if (data == null) throw StateError('MISSING_GUARDED_BODY');
      final body = utf8.encode(jsonEncode(data));
      request.contentLength = body.length;
      request.bufferOutput = false;
      guard(() {
        try {
          request.add(body);
          requestDone = request.close();
        } catch (_) {
          throw const TransportHandoffUncertain();
        }
      });
      if (requestDone == null) throw StateError('MISSING_GUARDED_ENQUEUE');
    } else {
      if (data != null) request.write(jsonEncode(data));
      requestDone = request.close();
    }
    final response = await requestDone!.timeout(const Duration(seconds: 20));
    if (response.statusCode == 404 && notFoundCode != null) {
      await response.listen(null).cancel();
      throw ApiFailure(404, notFoundCode);
    }
    final bytes = <int>[];
    await for (final chunk in response.timeout(const Duration(seconds: 20))) {
      if (bytes.length + chunk.length > maxResponseBytes) {
        throw ApiFailure(502, 'RESPONSE_TOO_LARGE');
      }
      bytes.addAll(chunk);
    }
    if (response.statusCode == HttpStatus.tooManyRequests && bytes.isEmpty) {
      final values = response.headers[HttpHeaders.retryAfterHeader];
      final seconds = values != null && values.length == 1
          ? int.tryParse(values.single)
          : null;
      if (seconds != null && seconds > 0) {
        throw ApiFailure(response.statusCode, 'RATE_LIMITED', seconds);
      }
    }
    dynamic body;
    if (bytes.isNotEmpty) body = jsonDecode(utf8.decode(bytes));
    if (response.statusCode >= 300) {
      throw ApiFailure(
        response.statusCode,
        body is Map && body['code'] is String
            ? body['code'] as String
            : 'HTTP_REJECTED',
      );
    }
    return body;
  } catch (_) {
    requestDone?.ignore();
    request.abort();
    rethrow;
  }
}
