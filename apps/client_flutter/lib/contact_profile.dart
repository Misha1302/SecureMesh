import 'package:material_ui/material_ui.dart';

import 'identity_comparison.dart';

enum ContactKeyState { unverified, verified, changed }

Future<bool> showContactProfile(
  BuildContext context, {
  required Widget avatar,
  required String displayName,
  required String username,
  required ContactKeyState keyState,
  required String? verifiedFingerprint,
  Widget? profileText,
  required IdentityTranslation tr,
  required Future<void> Function(BuildContext) openMedia,
}) async {
  final verified = keyState == ContactKeyState.verified;
  final changed = keyState == ContactKeyState.changed;
  return await Navigator.of(context, rootNavigator: true).push<bool>(
        MaterialPageRoute(
          builder: (ctx) {
            final theme = Theme.of(ctx);
            final colors = theme.colorScheme;
            final stateLabel = switch (keyState) {
              ContactKeyState.verified => tr(
                'Ключ устройства проверен',
                'Device key verified',
              ),
              ContactKeyState.unverified => tr(
                'Требуется проверка личности',
                'Identity verification required',
              ),
              ContactKeyState.changed => tr(
                'Ключ или устройство изменились. Чат заблокирован.',
                'Key or device changed. This chat is blocked.',
              ),
            };
            return Scaffold(
              appBar: AppBar(
                toolbarHeight: 52,
                centerTitle: true,
                leading: BackButton(onPressed: () => Navigator.pop(ctx, false)),
                title: Text(tr('Профиль собеседника', 'Contact profile')),
              ),
              body: SafeArea(
                top: false,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                      children: [
                        Center(
                          child: ExcludeSemantics(
                            child: SizedBox.square(
                              dimension: 88,
                              child: FittedBox(
                                fit: BoxFit.contain,
                                child: avatar,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Semantics(
                          header: true,
                          child: Text(
                            displayName,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        SelectableText(
                          '@$username',
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                        const SizedBox(height: 16),
                        if (!changed) ...[
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (verified) ...[
                                Expanded(
                                  child: _ProfileAction(
                                    icon: Icons.perm_media_outlined,
                                    label: tr('Медиа диалога', 'Shared media'),
                                    onTap: () => openMedia(ctx),
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Expanded(
                                child: _ProfileAction(
                                  icon: Icons.verified_user_outlined,
                                  label: verified
                                      ? tr('Сверить ещё раз', 'Compare again')
                                      : tr(
                                          'Проверить личность',
                                          'Verify identity',
                                        ),
                                  onTap: () => Navigator.pop(ctx, true),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                        ],
                        Card(
                          margin: EdgeInsets.zero,
                          elevation: 0,
                          color: colors.surfaceContainer,
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      changed
                                          ? Icons.gpp_bad_outlined
                                          : Icons.shield_outlined,
                                      color: changed
                                          ? colors.error
                                          : colors.primary,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        tr('Безопасность', 'Security'),
                                        style: theme.textTheme.titleSmall,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  stateLabel,
                                  style: TextStyle(
                                    color: changed
                                        ? colors.error
                                        : colors.onSurface,
                                  ),
                                ),
                                if (verified &&
                                    verifiedFingerprint != null) ...[
                                  const Divider(height: 24),
                                  Text(
                                    tr(
                                      'Код устройства собеседника',
                                      'Contact’s device code',
                                    ),
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                  ),
                                  const SizedBox(height: 6),
                                  SelectableText(
                                    verifiedFingerprint,
                                    textDirection: TextDirection.ltr,
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        if (verified && profileText != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: profileText,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ) ??
      false;
}

class _ProfileAction extends StatelessWidget {
  const _ProfileAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerHigh,
    borderRadius: BorderRadius.circular(14),
    clipBehavior: Clip.antiAlias,
    child: Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Column(
            children: [
              Icon(icon, size: 22),
              const SizedBox(height: 4),
              Text(
                label,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
