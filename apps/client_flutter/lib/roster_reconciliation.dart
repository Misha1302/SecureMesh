/// Resolve an exact pending Add without retransmitting its revoked Welcome.
Future<void> reconcileRevokedRoster({
  required String group,
  required Map reservation,
  required Future<dynamic> Function(String) get,
  required Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)
  crypto,
  required bool Function() active,
}) async {
  final id = reservation['id'] as String;
  final seq = reservation['seq'] as int;
  final digest = reservation['digest'] as String;
  final path = Uri(
    path: '/v1/conversations/$group/roster-status/$id',
    queryParameters: {
      'device': reservation['device'] as String,
      'seq': seq.toString(),
      'digest': digest,
    },
  );
  final verdict = await get(path.toString());
  if (!active()) return;
  if (verdict is! Map ||
      verdict['seq'] != seq ||
      verdict['digest'] != digest ||
      verdict['durable'] is! bool ||
      verdict['revokedUncommitted'] != (verdict['durable'] == false)) {
    throw StateError('INVALID_ROSTER_STATUS');
  }
  final saved = verdict['durable'] == true;
  await crypto(saved ? 'roster_saved' : 'roster_rejected', {
    'group': group,
    'id': id,
    'seq': seq,
    'digest': digest,
    if (saved) 'durable': true else 'revokedUncommitted': true,
  });
}
