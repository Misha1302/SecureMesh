/// Browser reader link for a public channel on the account's HTTPS origin.
///
/// Returns null when the origin is not a bare HTTPS origin or the handle does
/// not match the channel slug grammar. Invite-only channels have no public link.
final _channelSlug = RegExp(r'^[a-z0-9_]{3,32}$');

/// [pagePath] is the browser reader path relative to the origin, for example
/// `/app/channels.html`. It must be an absolute path of safe ASCII characters
/// without query or fragment, so a misconfigured value cannot change the target.
String? publicChannelWebLink(
  String origin,
  String slug, {
  String pagePath = '/app/channels.html',
}) {
  final base = Uri.tryParse(origin.trim());
  if (base == null ||
      base.scheme != 'https' ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasPort ||
      base.hasQuery ||
      base.hasFragment ||
      (base.path.isNotEmpty && base.path != '/')) {
    return null;
  }
  if (!RegExp(r'^/[A-Za-z0-9._~/-]+$').hasMatch(pagePath) ||
      pagePath.contains('..') ||
      pagePath.contains('//')) {
    return null;
  }
  if (!_channelSlug.hasMatch(slug)) return null;
  return '${base.origin}$pagePath#/c/$slug';
}
