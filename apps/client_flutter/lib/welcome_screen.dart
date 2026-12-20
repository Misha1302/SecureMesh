import 'package:material_ui/material_ui.dart';

import 'profile_files.dart';

/// Authentication remains in ClientApp. This screen only chooses a route.
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    super.key,
    required this.profiles,
    required this.russian,
    required this.onCreate,
    required this.onSignIn,
    required this.onOpenProfile,
    required this.onOpenSaved,
    required this.onRecover,
  });

  final List<ProfileFileInfo> profiles;
  final bool russian;
  final VoidCallback onCreate, onSignIn, onOpenSaved, onRecover;
  final ValueChanged<ProfileFileInfo> onOpenProfile;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    String tr(String ru, String en) => russian ? ru : en;
    final hasSavedProfiles = profiles.isNotEmpty;
    final shown = profiles.take(3).toList();
    final create = tr('Создать аккаунт', 'Create account');
    return LayoutBuilder(
      builder: (context, bounds) {
        final compact =
            bounds.maxHeight < 620 ||
            bounds.maxWidth < 350 ||
            MediaQuery.textScalerOf(context).scale(16) > 19;
        final size = compact
            ? 122.0
            : hasSavedProfiles
            ? 176.0
            : 232.0;
        final actionText = theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
          letterSpacing: 0,
        );
        return SingleChildScrollView(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: bounds.maxHeight,
                maxWidth: 456,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 8),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RepaintBoundary(
                          child: CustomPaint(
                            size: Size.square(size),
                            painter: const _MessageLandscape(),
                          ),
                        ),
                        SizedBox(height: compact ? 16 : 28),
                        Text(
                          'SecureMesh',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.headlineLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            fontSize: compact ? 28 : 36,
                            letterSpacing: -.9,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          hasSavedProfiles
                              ? profiles.length == 1
                                    ? tr(
                                        'На этом устройстве есть сохранённый профиль.',
                                        'A saved profile is available on this device.',
                                      )
                                    : tr(
                                        'Найдены сохранённые профили: ${profiles.length}',
                                        'Saved profiles found: ${profiles.length}',
                                      )
                              : tr(
                                  'Личные сообщения со сквозным шифрованием. Без номера телефона.',
                                  'End-to-end encrypted messaging. No phone number required.',
                                ),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: colors.onSurfaceVariant,
                            letterSpacing: 0,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 28, bottom: 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (hasSavedProfiles) ...[
                            for (var i = 0; i < shown.length; i++) ...[
                              if (i > 0) const SizedBox(height: 8),
                              Card(
                                margin: EdgeInsets.zero,
                                child: ListTile(
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 4,
                                  ),
                                  leading: const Icon(Icons.lock_outline),
                                  title: Text(
                                    shown[i].title(russian),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    shown[i].details(context, russian),
                                  ),
                                  trailing: FilledButton(
                                    onPressed: () => onOpenProfile(shown[i]),
                                    child: Text(tr('Войти', 'Sign in')),
                                  ),
                                ),
                              ),
                            ],
                            if (profiles.length > 3) ...[
                              const SizedBox(height: 8),
                              Text(
                                tr(
                                  'Показаны первые 3 из ${profiles.length}. Полный список — по кнопке «Открыть сохранённый профиль».',
                                  'Showing the first 3 of ${profiles.length}. Use “Open a saved profile” for the full list.',
                                ),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                            const SizedBox(height: 16),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 54),
                                textStyle: actionText,
                              ),
                              onPressed: onOpenSaved,
                              child: Text(
                                tr(
                                  'Открыть сохранённый профиль',
                                  'Open a saved profile',
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 54),
                                backgroundColor: colors.primaryContainer,
                                foregroundColor: colors.onPrimaryContainer,
                                textStyle: actionText,
                              ),
                              onPressed: onSignIn,
                              child: Text(
                                tr(
                                  'Войти в другой аккаунт',
                                  'Sign in to another account',
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextButton(
                              onPressed: onCreate,
                              child: Text(create),
                            ),
                          ] else ...[
                            FilledButton(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 54),
                                textStyle: actionText,
                              ),
                              onPressed: onCreate,
                              child: Text(create, textAlign: TextAlign.center),
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(48, 54),
                                backgroundColor: colors.primaryContainer,
                                foregroundColor: colors.onPrimaryContainer,
                                textStyle: actionText,
                              ),
                              onPressed: onSignIn,
                              child: Text(
                                tr(
                                  'Войти на этом устройстве',
                                  'Sign in on this device',
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          TextButton(
                            onPressed: onRecover,
                            child: Text(
                              tr('Как вернуть доступ', 'Regain access'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Original vector illustration. All paths share a 240-unit artboard.
class _MessageLandscape extends CustomPainter {
  const _MessageLandscape();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.shortestSide / 240);
    const ink = Color(0xff075c57);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..color = ink
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 2.5;
    void fill(int rgb, Path path) =>
        canvas.drawPath(path, Paint()..color = Color(rgb));
    final disk = Path()
      ..addOval(Rect.fromCircle(center: const Offset(120, 122), radius: 114));
    canvas.save();
    canvas.clipPath(disk, doAntiAlias: true);
    fill(0xffcff2eb, disk);
    canvas.drawCircle(
      const Offset(174, 114),
      44,
      Paint()..color = const Color(0xfffff4cc),
    );
    fill(
      0xff7dd2c1,
      Path()
        ..moveTo(0, 130)
        ..lineTo(42, 105)
        ..lineTo(88, 140)
        ..lineTo(135, 117)
        ..lineTo(165, 135)
        ..lineTo(220, 92)
        ..lineTo(240, 110)
        ..lineTo(240, 240)
        ..lineTo(0, 240),
    );
    fill(
      0xff38aa9e,
      Path()
        ..moveTo(0, 106)
        ..cubicTo(48, 90, 67, 175, 140, 153)
        ..lineTo(240, 118)
        ..lineTo(240, 240)
        ..lineTo(0, 240),
    );
    fill(0xffb5ecda, Path()..addRect(const Rect.fromLTWH(0, 155, 240, 95)));
    fill(
      0xff087d75,
      Path()
        ..moveTo(0, 116)
        ..quadraticBezierTo(47, 127, 100, 171)
        ..lineTo(0, 190)
        ..moveTo(240, 100)
        ..quadraticBezierTo(199, 144, 126, 165)
        ..lineTo(240, 170),
    );
    fill(
      0xff005550,
      Path()
        ..moveTo(0, 157)
        ..quadraticBezierTo(52, 150, 125, 193)
        ..lineTo(0, 227)
        ..moveTo(240, 139)
        ..lineTo(172, 171)
        ..lineTo(240, 182),
    );
    fill(
      0xff2bafa0,
      Path()
        ..moveTo(0, 201)
        ..quadraticBezierTo(156, 196, 240, 180)
        ..lineTo(240, 240)
        ..lineTo(0, 240),
    );
    fill(
      0xff093d3d,
      Path()
        ..moveTo(0, 177)
        ..cubicTo(91, 174, 90, 231, 210, 241)
        ..lineTo(0, 240)
        ..moveTo(240, 172)
        ..quadraticBezierTo(187, 176, 127, 223)
        ..lineTo(240, 240),
    );
    canvas.drawPath(
      Path()
        ..moveTo(124, 175)
        ..relativeLineTo(45, 0)
        ..moveTo(138, 181)
        ..relativeLineTo(14, 0)
        ..moveTo(106, 162)
        ..relativeLineTo(11, 0)
        ..moveTo(115, 203)
        ..relativeLineTo(20, 0),
      stroke..color = const Color(0xfffff4cc),
    );
    final trail = Path()
      ..moveTo(22, 126)
      ..cubicTo(95, 98, 42, 65, 40, 84)
      ..quadraticBezierTo(36, 104, 100, 75);
    stroke.color = ink;
    for (final section in trail.computeMetrics()) {
      for (double i = 0; i < section.length; i += 9) {
        canvas.drawPath(section.extractPath(i, i + 3), stroke);
      }
    }
    canvas.restore();
    canvas.translate(131, 73);
    canvas.rotate(-.23);
    final envelope = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-58, -42, 116, 84),
      const Radius.circular(14),
    );
    canvas.drawRRect(envelope.shift(const Offset(3, 5)), Paint()..color = ink);
    canvas.drawRRect(envelope, Paint()..color = const Color(0xff80dfc5));
    final seam = Path()
      ..moveTo(-54, 37)
      ..lineTo(0, -6)
      ..lineTo(54, 37);
    fill(
      0xffb3f1de,
      Path.from(seam)
        ..lineTo(45, 41)
        ..lineTo(-45, 41),
    );
    canvas.drawPath(seam, stroke);
    final flap = Path()
      ..moveTo(-57, -31)
      ..lineTo(-10, 7)
      ..quadraticBezierTo(0, 14, 10, 7)
      ..lineTo(57, -31);
    fill(
      0xfffffdf5,
      Path.from(flap)
        ..lineTo(48, -42)
        ..lineTo(-48, -42),
    );
    canvas.drawPath(flap, stroke);
    canvas.drawRRect(envelope, stroke);
    canvas.drawCircle(const Offset(0, 10), 15, Paint()..color = ink);
    canvas.drawPath(
      Path()
        ..moveTo(-7, 10)
        ..lineTo(-2, 15)
        ..lineTo(7, 5),
      stroke
        ..color = Colors.white
        ..strokeWidth = 3.2,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MessageLandscape oldDelegate) => false;
}
