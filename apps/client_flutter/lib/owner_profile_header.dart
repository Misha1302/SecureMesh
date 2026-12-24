import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'display_name.dart';
import 'identity_qr.dart';
import 'profile_link.dart';
import 'profile_photo.dart';
import 'profile_text.dart';

/// The signed-in identity. Data is scoped to the current session and widget.
class OwnerProfileHeader extends StatefulWidget {
  const OwnerProfileHeader({
    super.key,
    required this.russian,
    required this.username,
    required this.endpoint,
    required this.trusted,
    required this.api,
    this.expanded = false,
    this.onPhotoEdited,
  });
  final bool russian, trusted, expanded;
  final VoidCallback? onPhotoEdited;
  final String username, endpoint;
  final DisplayNameApi api;

  @override
  State<OwnerProfileHeader> createState() => _OwnerProfileHeaderState();
}

class _OwnerProfileHeaderState extends State<OwnerProfileHeader> {
  String? name, bio, status;
  ImageProvider? photo;
  var generation = 0;
  bool partial = false;
  String tr(String ru, String en) => widget.russian ? ru : en;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(OwnerProfileHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.api != widget.api ||
        oldWidget.username != widget.username ||
        oldWidget.trusted != widget.trusted ||
        oldWidget.endpoint != widget.endpoint ||
        oldWidget.expanded != widget.expanded) {
      name = bio = status = null;
      photo = null;
      partial = false;
      load();
    }
  }

  Future<void> load() async {
    final ticket = ++generation;
    if (!widget.trusted) return;
    final api = widget.api;
    final expanded = widget.expanded;
    var missed = false;
    Future<Map> read(String path) async {
      try {
        return await api(path) as Map;
      } catch (_) {
        missed = true;
        return const {};
      }
    }

    final fields = await Future.wait([
      read('/v1/users/me'),
      read('/v1/users/me/photo'),
      if (expanded) read('/v1/users/me/profile-text'),
    ]);
    if (!mounted || generation != ticket) return;
    ImageProvider? picture;
    try {
      final rgb = photoPixels(fields[1]['pixels']);
      if (rgb != null) picture = MemoryImage(photoBitmap(rgb));
    } on FormatException {
      missed = true;
    }
    setState(() {
      name = peerDisplayName(fields[0]['displayName']);
      photo = picture;
      bio = expanded
          ? safeProfileText(fields[2]['bio'], 280, multiline: true)
          : null;
      status = expanded ? safeProfileText(fields[2]['status'], 80) : null;
      partial = missed;
    });
  }

  Future<void> edit(Widget editor) async {
    final ticket = generation;
    await showDialog<void>(context: context, builder: (_) => editor);
    if (mounted && ticket == generation && widget.trusted) await load();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final identity =
        name ??
        (widget.username.isEmpty
            ? tr('Мой профиль', 'My profile')
            : widget.username);
    ProfileQr? qr;
    if (widget.trusted) {
      try {
        qr = ProfileQr(widget.endpoint, widget.username);
      } on FormatException {
        // Old local profiles can lack a shareable origin or handle.
      }
    }
    void editName() =>
        edit(DisplayNameEditor(api: widget.api, russian: widget.russian));
    Future<void> editPhoto() async {
      final owner = widget.api;
      await edit(ProfilePhotoEditor(api: owner, russian: widget.russian));
      if (mounted && widget.api == owner && widget.trusted) {
        widget.onPhotoEdited?.call();
      }
    }

    void editText() =>
        edit(ProfileTextEditor(api: widget.api, russian: widget.russian));

    Future<void> copyUsername() async {
      final messenger = ScaffoldMessenger.of(context);
      await Clipboard.setData(ClipboardData(text: '@${widget.username}'));
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            tr('Имя пользователя скопировано', 'Username copied'),
          ),
        ),
      );
    }

    Future<void> copyProfileLink(String link) async {
      final messenger = ScaffoldMessenger.of(context);
      await Clipboard.setData(ClipboardData(text: link));
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            tr('Ссылка на профиль скопирована', 'Profile link copied'),
          ),
        ),
      );
    }

    Widget field(String label, String? value, VoidCallback? action) => ListTile(
      title: Text(value ?? label),
      subtitle: value == null ? null : Text(label),
      trailing: action == null
          ? null
          : const Icon(Icons.chevron_right, size: 19),
      onTap: action,
    );
    final profileLink = widget.trusted
        ? profileWebLink(widget.endpoint, widget.username)
        : null;
    return Column(
      children: [
        Stack(
          children: [
            SizedBox(
              width: double.infinity,
              child: Column(
                children: [
                  if (!widget.expanded && widget.trusted)
                    Tooltip(
                      message: tr('Фото профиля', 'Profile photo'),
                      child: Semantics(
                        button: true,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: editPhoto,
                          child: ExcludeSemantics(
                            child: Stack(
                              children: [
                                ChatAvatar(
                                  name: identity,
                                  image: photo,
                                  radius: 45,
                                ),
                                PositionedDirectional(
                                  end: 0,
                                  bottom: 0,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.primary,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: colors.surfaceContainerLow,
                                        width: 2,
                                      ),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: Icon(
                                        Icons.camera_alt_rounded,
                                        size: 15,
                                        color: colors.onPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    ExcludeSemantics(
                      child: ChatAvatar(
                        name: identity,
                        image: photo,
                        radius: 45,
                      ),
                    ),
                  const SizedBox(height: 14),
                  Text(
                    identity,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 3),
                  if (widget.username.isNotEmpty)
                    Text(
                      '@${widget.username}',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            if (qr != null)
              PositionedDirectional(
                start: 0,
                top: 0,
                child: IconButton(
                  icon: const Icon(Icons.qr_code_rounded),
                  tooltip: tr('QR-код профиля', 'Profile QR code'),
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text('@${widget.username}'),
                      content: SizedBox.square(
                        dimension: 240,
                        child: CustomPaint(painter: qr),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(tr('Закрыть', 'Close')),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (partial)
          TextButton.icon(
            onPressed: load,
            icon: const Icon(Icons.refresh),
            label: Text(tr('Обновить данные профиля', 'Retry profile details')),
          ),
        if (widget.expanded) ...[
          if (widget.trusted)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: editPhoto,
                    icon: const Icon(Icons.add_a_photo_outlined),
                    label: Text(tr('Фото профиля', 'Profile photo')),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: editName,
                    icon: const Icon(Icons.edit_outlined),
                    label: Text(tr('Изменить имя', 'Edit name')),
                  ),
                ],
              ),
            ),
          if (widget.trusted)
            Card(
              margin: EdgeInsets.zero,
              elevation: 0,
              color: colors.surfaceContainerLow,
              child: Column(
                children: [
                  if (widget.username.isNotEmpty)
                    ListTile(
                      title: Text('@${widget.username}'),
                      subtitle: Text(
                        tr('Имя пользователя', 'Username'),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.copy, size: 19),
                        tooltip: tr(
                          'Скопировать имя пользователя',
                          'Copy username',
                        ),
                        onPressed: copyUsername,
                      ),
                      onTap: copyUsername,
                    ),
                  if (profileLink != null)
                    ListTile(
                      title: Text(profileLink),
                      subtitle: Text(
                        tr('Ссылка на профиль', 'Profile link'),
                      ),
                      onTap: () => copyProfileLink(profileLink),
                    ),
                  field(tr('О себе', 'Bio'), bio, editText),
                  field(
                    tr('Текст статуса', 'Status message'),
                    status,
                    editText,
                  ),
                ],
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                tr(
                  'Подтвердите устройство, чтобы редактировать профиль.',
                  'Approve this device to edit your profile.',
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              tr('SecureMesh · Локальная альфа', 'SecureMesh · Local alpha'),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
        ],
      ],
    );
  }
}
