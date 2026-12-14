import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'message_markup.dart';
import 'messenger_theme.dart';
import 'voice_note.dart';

class ConversationComposer extends StatelessWidget {
  const ConversationComposer({
    super.key,
    this.editor,
    this.focusNode,
    required this.controller,
    required this.onSend,
    required this.onFile,
    this.onPastePhoto,
    required this.onVoice,
    this.onVoiceHold,
    this.microphoneKey,
    required this.onVideo,
    required this.videoSupported,
    required this.tr,
  });

  /// Replaces the editor while a draft is loading or being recovered.
  final Widget? editor;
  final FocusNode? focusNode;
  final TextEditingController controller;
  final VoidCallback? onSend, onFile, onVoice, onVideo, onPastePhoto;
  final Future<void> Function(ValueNotifier<VoiceHold>)? onVoiceHold;
  final Key? microphoneKey;
  final bool videoSupported;
  final TranslateMarkup tr;

  @override
  Widget build(BuildContext context) {
    final file = tr('Прикрепить файл (до 4 МиБ)', 'Attach file (up to 4 MiB)');
    final voice = tr('Записать голосовое сообщение', 'Record a voice note');
    final video = tr('Записать видеосообщение', 'Record video message');
    final send = tr('Поставить сообщение в очередь', 'Queue message');
    final colors = Theme.of(context).colorScheme;
    final attachments = tr('Вложения', 'Attachments');
    final media = [
      (file, Icons.insert_drive_file_outlined, onFile),
      if (videoSupported) (video, Icons.videocam_outlined, onVideo),
      if (onPastePhoto != null)
        (
          tr('Вставить изображение', 'Paste image'),
          Icons.content_paste,
          onPastePhoto,
        ),
      (voice, Icons.mic_none, onVoice),
    ];
    final desktop = usesDesktopConversationLayout(context);
    // Keep the hold target mounted while an active recording disables actions.
    final showCamera = videoSupported && editor == null;
    final camera = IconButton(
      tooltip: video,
      onPressed: onVideo,
      color: colors.onSurfaceVariant,
      icon: Icon(Icons.videocam_outlined, semanticLabel: video),
    );
    final mic = _HoldMicButton(
      key: microphoneKey,
      label: voice,
      tap: onVoice,
      hold: onVoiceHold,
      filled: !desktop,
    );
    final editorWidget =
        editor ??
        MessageComposer(
          controller: controller,
          focusNode: focusNode,
          toolbarAtEnd: desktop,
          tr: tr,
          leadingWhenEmpty: showCamera ? (desktop ? mic : camera) : null,
          onSubmitted: (_) => onSend?.call(),
        );
    final attachment = PopupMenuButton<int>(
      tooltip: attachments,
      icon: Transform.rotate(
        angle: .48,
        child: Icon(
          Icons.attach_file_rounded,
          color: colors.onSurfaceVariant,
          semanticLabel: attachments,
        ),
      ),
      itemBuilder: (_) => [
        for (var i = 0; i < media.length; i++)
          PopupMenuItem(
            value: i,
            enabled: media[i].$3 != null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(media[i].$2),
                const SizedBox(width: 12),
                Flexible(child: Text(media[i].$1)),
              ],
            ),
          ),
      ],
      onSelected: (i) => media[i].$3?.call(),
    );
    final action = ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        if (editor == null && value.text.trim().isNotEmpty) {
          return IconButton.filled(
            tooltip: send,
            onPressed: onSend,
            icon: Icon(
              Icons.send_rounded,
              semanticLabel: send,
              color: desktop && onSend != null ? colors.primary : null,
            ),
          );
        }
        return desktop && showCamera ? camera : mic;
      },
    );
    return Padding(
      padding: desktop
          ? EdgeInsets.zero
          : MediaQuery.sizeOf(context).width < 360
          ? const EdgeInsets.fromLTRB(8, 6, 8, 8)
          : const EdgeInsets.fromLTRB(13, 6, 13, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Material(
              color: desktop ? colors.surfaceContainerLow : colors.surface,
              shape: desktop
                  ? null
                  : RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26),
                    ),
              child: Padding(
                padding: desktop
                    ? EdgeInsets.zero
                    : const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (desktop) attachment,
                    Expanded(
                      key: const ValueKey('composer-editor'),
                      child: CallbackShortcuts(
                        bindings: {
                          if (onFile != null) ...{
                            const SingleActivator(
                              LogicalKeyboardKey.keyO,
                              control: true,
                            ): onFile!,
                            const SingleActivator(
                              LogicalKeyboardKey.keyO,
                              meta: true,
                            ): onFile!,
                          },
                          if (editor == null && onSend != null)
                            for (final key in [
                              LogicalKeyboardKey.enter,
                              LogicalKeyboardKey.numpadEnter,
                            ]) ...{
                              SingleActivator(key, control: true): onSend!,
                              SingleActivator(key, meta: true): onSend!,
                            },
                        },
                        child: editorWidget,
                      ),
                    ),
                    if (!desktop) attachment,
                    if (desktop)
                      SizedBox.square(
                        dimension: 48,
                        child: IconButtonTheme(
                          data: IconButtonThemeData(
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.transparent,
                              foregroundColor: colors.onSurfaceVariant,
                            ),
                          ),
                          child: action,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (!desktop) ...[
            const SizedBox(width: 8),
            SizedBox.square(
              dimension: 52,
              child: IconButtonTheme(
                data: IconButtonThemeData(
                  style: IconButton.styleFrom(
                    backgroundColor: colors.primary,
                    foregroundColor: colors.onPrimary,
                    fixedSize: const Size.square(52),
                  ),
                ),
                child: action,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A tap (including semantic and keyboard activation) opens manual recording.
class _HoldMicButton extends StatefulWidget {
  const _HoldMicButton({
    super.key,
    required this.label,
    required this.tap,
    required this.hold,
    required this.filled,
  });
  final bool filled;
  final String label;
  final VoidCallback? tap;
  final Future<void> Function(ValueNotifier<VoiceHold>)? hold;
  @override
  State<_HoldMicButton> createState() => _HoldMicButtonState();
}

class _HoldMicButtonState extends State<_HoldMicButton> {
  ValueNotifier<VoiceHold>? active;
  int? pointer;
  Offset origin = Offset.zero;

  Future<void> begin() async {
    final capture = widget.hold;
    if (capture == null || active != null) return;
    final hold = active = ValueNotifier(VoiceHold.recording);
    try {
      await capture(hold);
    } finally {
      active = null;
      hold.dispose();
    }
  }

  void move(Offset delta) {
    final hold = active;
    if (hold == null || hold.value != VoiceHold.recording) return;
    if (delta.dx.abs() >= 56 && delta.dx.abs() >= delta.dy.abs()) {
      hold.value = VoiceHold.cancelled;
    } else if (delta.dy <= -56) {
      hold.value = VoiceHold.locked;
    }
  }

  @override
  void dispose() {
    final hold = active;
    if (hold != null) hold.value = VoiceHold.cancelled;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Tooltip(
    message: widget.label,
    triggerMode: TooltipTriggerMode.manual,
    child: Listener(
      onPointerDown: (event) {
        if (pointer != null) return;
        pointer = event.pointer;
        origin = event.position;
      },
      onPointerMove: (event) {
        if (pointer == event.pointer) move(event.position - origin);
      },
      onPointerUp: (event) {
        if (pointer != event.pointer) return;
        pointer = null;
        // A platform can coalesce the last movement and the lift. Apply
        // its displacement before deciding whether to show the preview.
        move(event.position - origin);
        final hold = active;
        if (hold?.value == VoiceHold.recording) hold!.value = VoiceHold.preview;
      },
      onPointerCancel: (event) {
        if (pointer != event.pointer) return;
        pointer = null;
        final hold = active;
        if (hold?.value == VoiceHold.recording) {
          hold!.value = VoiceHold.cancelled;
        }
      },
      child: GestureDetector(
        excludeFromSemantics: true,
        onLongPressStart: widget.hold == null && active == null
            ? null
            : (_) => begin(),
        child: widget.filled
            ? IconButton.filled(
                onPressed: widget.tap,
                icon: Icon(Icons.mic_none_rounded, semanticLabel: widget.label),
              )
            : IconButton(
                onPressed: widget.tap,
                icon: Icon(Icons.mic_none_rounded, semanticLabel: widget.label),
              ),
      ),
    ),
  );
}
