/// Parses a user-entered handle before applying ASCII case normalization.
String? accountUsername(String input, {bool allowAt = false}) {
  final text = input.replaceAll(RegExp(r'^ +| +$'), '');
  final name = allowAt && text.startsWith('@') ? text.substring(1) : text;
  if (name.length < 3 ||
      name.length > 32 ||
      RegExp(r'[^A-Za-z0-9_]').hasMatch(name)) {
    return null;
  }
  return name.toLowerCase();
}
