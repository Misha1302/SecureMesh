import 'dart:io';

import 'http_api.dart';
import 'transport.dart';

/// Refresh tokens are single-use. Concurrent HTTP/WSS fallback and settings
/// requests share one rotation, persisted before the new session is used.
class AccountSession {
  AccountSession({
    required this.http,
    required this.endpoint,
    required this.profile,
    required this.persist,
    this.prepareRefresh,
  });
  final HttpClient http;
  final Uri endpoint;
  final Map<String, dynamic> Function() profile;
  final Future<void> Function(Map<String, dynamic>) persist;
  final Future<Map<String, dynamic>> Function()? prepareRefresh;
  Future<void>? _rotation;
  Future<void>? _replacement;
  bool _closed = false;
  void close() {
    _closed = true;
  }

  void _check() {
    if (_closed) throw ApiFailure(499, 'SESSION_CLOSED');
  }

  Future<void> replaceTokens(Map<String, dynamic> verifiedTokens) {
    _check();
    if (_replacement != null) throw ApiFailure(409, 'SESSION_REPLACING');
    final previousRotation = _rotation;
    final replacing = () async {
      // A rotation that had already started may be writing old tokens.
      // Let it settle before committing the verified replacement.
      try {
        await previousRotation;
      } catch (_) {}
      _check();
      await persist(verifiedTokens);
      _check();
    }();
    return _replacement = replacing.whenComplete(() => _replacement = null);
  }

  Future<dynamic> request(
    String route, {
    Map<String, dynamic>? data,
    String? method,
    String? notFoundCode,
    Future<void> Function()? beforeWrite,
    WriteGuard? guard,
    bool retried = false,
  }) async {
    final result = await authorized(
      (token) => meshHttp(
        http,
        endpoint,
        route,
        data: data,
        method: method,
        token: token,
        notFoundCode: notFoundCode,
        beforeWrite: beforeWrite,
        guard: guard,
      ),
      retried: retried,
    );
    _check();
    if (route == '/v1/users/me' &&
        data == null &&
        (method == null || method == 'GET')) {
      final owner = profile();
      if (result is! Map ||
          result['userId'] is! String ||
          result['deviceId'] is! String ||
          (owner['userId'] != null && result['userId'] != owner['userId']) ||
          (owner['deviceId'] != null &&
              result['deviceId'] != owner['deviceId'])) {
        throw ApiFailure(403, 'ACCOUNT_BINDING_MISMATCH');
      }
    }
    return result;
  }

  Future<T> authorized<T>(
    Future<T> Function(String token) action, {
    bool retried = false,
  }) async {
    _check();
    final replacing = _replacement;
    if (replacing != null) {
      await replacing;
      _check();
    }
    final token = profile()['accessToken'];
    if (token is! String || token.isEmpty) {
      throw ApiFailure(401, 'SESSION_REQUIRED');
    }
    try {
      final response = await action(token);
      _check();
      return response;
    } on ApiFailure catch (failure) {
      _check();
      if (failure.status != 401 || retried) rethrow;
      final replacing = _replacement;
      if (replacing != null) {
        await replacing;
        _check();
      }
      if (profile()['accessToken'] == token) {
        _rotation ??= (() async {
          final prepare = prepareRefresh;
          // A recovered reply can belong to a still-valid refresh family whose
          // access token expired while the device was offline.
          for (var attempt = 0; attempt < 2; attempt++) {
            final request = prepare == null
                ? {'token': profile()['refreshToken']}
                : await prepare();
            _check();
            final updated = await meshHttp(
              http,
              endpoint,
              prepare == null ? '/v1/auth/refresh' : '/v1/auth/refresh/device',
              data: request,
            ) as Map<String, dynamic>;
            _check();
            if (prepare != null &&
                (updated['requestId'] != request['requestId'] ||
                    updated['deviceId'] != request['deviceId'] ||
                    updated['refreshBinding'] != 'device-signature-v1')) {
              throw ApiFailure(502, 'REFRESH_RESPONSE_MISMATCH');
            }
            await persist(updated);
            _check();
            if (prepare == null || updated['expiresIn'] != 0) break;
          }
        })().whenComplete(() => _rotation = null);
        await _rotation;
      }
      return authorized(action, retried: true);
    }
  }
}
