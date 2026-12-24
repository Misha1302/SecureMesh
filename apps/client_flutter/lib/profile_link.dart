/// Browser link for the owner's profile on the account's HTTPS origin.
///
/// Returns null when the origin is not a bare HTTPS origin (a port is allowed)
/// or the username does not match the profile handle grammar. Opening the link
/// neither sends a request nor verifies a cryptographic identity.
final _profileUsername = RegExp(r'^[a-z0-9_]{3,32}$');

String? profileWebLink(String origin, String username) {
  final trimmed = origin.trim();
  final base = Uri.tryParse(trimmed);
  if (base == null ||
      trimmed.length > 320 ||
      base.scheme != 'https' ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment ||
      (base.path.isNotEmpty && base.path != '/')) {
    return null;
  }
  if (!_profileUsername.hasMatch(username)) return null;
  return '${base.origin}/app/profile.html#/@$username';
}
