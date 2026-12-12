/// Ephemeral TURN capabilities received over the authenticated API session.
/// Never persist, log, place in MLS signaling, or fall back to direct ICE.
class CallRelayLease {
  CallRelayLease._(this.expiresAt, this._server, this._budget)
    : _elapsed = Stopwatch()..start();
  final DateTime expiresAt;
  final Map<String, dynamic> _server;
  final Duration _budget;
  final Stopwatch _elapsed;
  // Wall-clock changes after receipt cannot extend the accepted capability.
  Duration get remaining => _budget - _elapsed.elapsed;

  factory CallRelayLease.parse(dynamic input, {DateTime? now}) {
    final clock = now ?? DateTime.now();
    if (input is! Map || input['version'] != 1 || input['policy'] != 'relay') {
      throw const FormatException('Relay configuration unavailable');
    }
    final expiry = input['expiresAt'];
    final servers = input['iceServers'];
    if (expiry is! int ||
        expiry <= 0 ||
        expiry > 8640000000000 ||
        servers is! List ||
        servers.length != 1 ||
        servers.single is! Map) {
      throw const FormatException('Invalid relay lease');
    }
    final expires = DateTime.fromMillisecondsSinceEpoch(expiry * 1000);
    final remaining = expires.difference(clock);
    if (remaining < const Duration(seconds: 10) ||
        remaining > const Duration(minutes: 30, seconds: 5)) {
      throw const FormatException('Expired or excessive relay lease');
    }
    final server = servers.single as Map;
    final urls = server['urls'],
        username = server['username'],
        password = server['credential'];
    if (urls is! List ||
        urls.isEmpty ||
        urls.length > 2 ||
        urls.toSet().length != urls.length ||
        urls.any((url) => url is! String || !_validUrl(url)) ||
        username is! String ||
        !RegExp('^$expiry:[0-9a-f]{32}\$').hasMatch(username) ||
        password is! String ||
        !RegExp(r'^[A-Za-z0-9+/]{27}=$').hasMatch(password)) {
      throw const FormatException('Invalid relay credentials');
    }
    return CallRelayLease._(
      expires,
      {
        'urls': List<String>.from(urls),
        'username': username,
        'credential': password,
      },
      remaining > const Duration(minutes: 30)
          ? const Duration(minutes: 30)
          : remaining,
    );
  }

  static bool _validUrl(String value) {
    if (value.length > 256) return false;
    final match = RegExp(
      r'^(turns?):([a-zA-Z0-9][a-zA-Z0-9.-]*|\[[0-9a-fA-F:]+\]):([1-9][0-9]{0,4})\?transport=(udp|tcp)$',
    ).firstMatch(value);
    return match != null &&
        int.parse(match[3]!) <= 65535 &&
        (match[1] != 'turns' || match[4] == 'tcp');
  }

  Map<String, dynamic> get configuration => {
    'iceServers': [
      {..._server, 'urls': List<String>.from(_server['urls'] as List)},
    ],
    'iceTransportPolicy': 'relay',
    'iceCandidatePoolSize': 0,
    'sdpSemantics': 'unified-plan',
    'bundlePolicy': 'max-bundle',
  };
}
