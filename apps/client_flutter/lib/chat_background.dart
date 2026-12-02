import 'package:material_ui/material_ui.dart';

String _key(String? group, bool dark) =>
    '${group ?? 'global'}/${dark ? 'dark' : 'light'}';

const _colors = ['default', 'blue', 'mint'];

String? _choice(Map? profile, String? group, bool dark) {
  final saved = profile?['chatBackgrounds'];
  final value = saved is Map ? saved[_key(group, dark)] : null;
  return _colors.contains(value) ? value as String : null;
}

String chatBackground(Map? profile, String? group, bool dark) =>
    _choice(profile, group, dark) ??
    _choice(profile, null, dark) ??
    (_colors.contains(profile?['chatBackground'])
        ? profile!['chatBackground'] as String
        : 'default');

Map<String, dynamic> updateChatBackground(
  Map? profile,
  String? group,
  bool dark,
  String? color,
) {
  final old = profile?['chatBackgrounds'];
  final next = old is Map
      ? Map<String, dynamic>.from(old)
      : <String, dynamic>{};
  final key = _key(group, dark);
  if (color == null) {
    next.remove(key);
  } else {
    if (!_colors.contains(color)) throw ArgumentError.value(color);
    next[key] = color;
  }
  return next;
}

const _dimmingLevels = [0, 10, 20];

int? _savedDimming(Map? profile, String? group, bool dark) {
  final values = profile?['chatDimming'];
  final value = values is Map ? values[_key(group, dark)] : null;
  return value is int && _dimmingLevels.contains(value) ? value : null;
}

int chatDimming(Map? profile, String? group, bool dark) =>
    _savedDimming(profile, group, dark) ??
    _savedDimming(profile, null, dark) ??
    0;

Map<String, dynamic> updateChatDimming(
  Map? profile,
  String? group,
  bool dark,
  int? value,
) {
  final old = profile?['chatDimming'];
  final next = old is Map
      ? Map<String, dynamic>.from(old)
      : <String, dynamic>{};
  if (value == null) {
    next.remove(_key(group, dark));
  } else {
    if (!_dimmingLevels.contains(value)) throw ArgumentError.value(value);
    next[_key(group, dark)] = value;
  }
  return next;
}

Color chatBackgroundColor(ColorScheme scheme, String value, {int dimming = 0}) {
  final base = switch (value) {
    'blue' => Color.alphaBlend(
      scheme.primary.withValues(alpha: .085),
      scheme.surface,
    ),
    'mint' => Color.alphaBlend(
      const Color(0xff439779).withValues(alpha: .13),
      scheme.surface,
    ),
    _ =>
      scheme.brightness == Brightness.dark
          ? const Color(0xff141c29)
          : const Color(0xffe6eeed),
  };
  return Color.alphaBlend(Colors.black.withValues(alpha: dimming / 100), base);
}

/// Static line art drawn in logical pixels; no image fetch or animation.
class ChatContours extends CustomPainter {
  const ChatContours(this.ink);
  final Color ink;

  // One staggered tile. All motifs are original, local vector outlines.
  static final _contours = Path()
    // Orbit and crescent.
    ..addOval(const Rect.fromLTWH(12, 14, 17, 17))
    ..moveTo(13, 19)
    ..cubicTo(-1, 21, 6, 32, 24, 27)
    ..cubicTo(39, 23, 39, 16, 29, 17)
    ..moveTo(69, 48)
    ..cubicTo(51, 53, 56, 75, 74, 69)
    ..cubicTo(63, 67, 60, 59, 69, 48)
    // Camera, lens and viewfinder.
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(91, 13, 24, 16),
        const Radius.circular(4),
      ),
    )
    ..addOval(const Rect.fromLTWH(99, 17, 8, 8))
    ..moveTo(95, 13)
    ..lineTo(98, 9)
    ..lineTo(104, 9)
    ..lineTo(106, 13)
    // Leaf and stem.
    ..moveTo(18, 83)
    ..quadraticBezierTo(12, 66, 34, 64)
    ..quadraticBezierTo(35, 83, 18, 83)
    ..moveTo(15, 88)
    ..lineTo(29, 71)
    // Envelope with folded flap.
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(102, 91, 22, 16),
        const Radius.circular(3),
      ),
    )
    ..moveTo(104, 94)
    ..lineTo(113, 101)
    ..lineTo(122, 94)
    // Small glints between the larger shapes.
    ..moveTo(55, 17)
    ..lineTo(58, 12)
    ..lineTo(60, 17)
    ..lineTo(65, 19)
    ..lineTo(60, 21)
    ..lineTo(58, 26)
    ..lineTo(55, 21)
    ..lineTo(51, 19)
    ..close()
    ..addOval(const Rect.fromLTWH(113, 56, 4, 4))
    ..addOval(const Rect.fromLTWH(62, 98, 3, 3));

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var row = 0; row * 118.0 < size.height; row++) {
      for (double x = row.isEven ? 0 : -68; x < size.width; x += 136) {
        canvas.save();
        canvas.translate(x, row * 118.0);
        canvas.drawPath(_contours, stroke);
        canvas.restore();
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(ChatContours oldDelegate) => oldDelegate.ink != ink;
}

class ChatBackgroundSettings extends StatelessWidget {
  const ChatBackgroundSettings({
    super.key,
    required this.profile,
    required this.group,
    required this.name,
    required this.tr,
    required this.save,
    required this.saveDimming,
  });
  final Map? profile;
  final String? group, name;
  final String Function(String, String) tr;
  final void Function(String?, bool, String?) save;

  final void Function(String?, bool, int?) saveDimming;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final labels = [
      tr('Обычный', 'Default'),
      tr('Голубой', 'Blue'),
      tr('Мятный', 'Mint'),
    ];
    Widget options(String? id) {
      final selected = id == null
          ? chatBackground(profile, id, dark)
          : _choice(profile, id, dark);
      final dimming = chatDimming(profile, id, dark);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              if (id != null)
                ChoiceChip(
                  label: Text(tr('Как у всех чатов', 'Use global setting')),
                  selected: selected == null,
                  onSelected: (_) => save(id, dark, null),
                ),
              for (var i = 0; i < _colors.length; i++)
                ChoiceChip(
                  label: Text(labels[i]),
                  selected: selected == _colors[i],
                  avatar: CircleAvatar(
                    backgroundColor: chatBackgroundColor(
                      Theme.of(context).colorScheme,
                      _colors[i],
                      dimming: dimming,
                    ),
                  ),
                  onSelected: (_) => save(id, dark, _colors[i]),
                ),
            ],
          ),
          DropdownButtonFormField<int>(
            key: ValueKey((
              id,
              dark,
              dimming,
              _savedDimming(profile, id, dark),
            )),
            decoration: InputDecoration(
              labelText: tr('Затемнение фона', 'Background dimming'),
            ),
            initialValue: id == null
                ? dimming
                : _savedDimming(profile, id, dark) ?? -1,
            items: [
              if (id != null)
                DropdownMenuItem(
                  value: -1,
                  child: Text(tr('Как у всех чатов', 'Use global dimming')),
                ),
              for (final level in _dimmingLevels)
                DropdownMenuItem(value: level, child: Text('$level%')),
            ],
            onChanged: (level) {
              if (level != null) {
                saveDimming(id, dark, level == -1 ? null : level);
              }
            },
          ),
        ],
      );
    }

    return Column(
      children: [
        ListTile(
          title: Text(tr('Фон переписки', 'Chat background')),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                dark
                    ? tr('Все чаты · тёмная тема', 'All chats · dark theme')
                    : tr('Все чаты · светлая тема', 'All chats · light theme'),
              ),
              options(null),
            ],
          ),
        ),
        if (group != null && name != null)
          ListTile(
            title: Text(tr('Фон чата с @$name', 'Background for @$name')),
            subtitle: options(group),
          ),
      ],
    );
  }
}
