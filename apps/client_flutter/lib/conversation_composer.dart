import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'message_markup.dart';
import 'voice_note.dart';

class ConversationComposer extends StatelessWidget {
  const ConversationComposer({
    super.key,
    required this.editor,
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
  final Widget editor;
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
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(8, 4, 8, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Material(
              color: colors.brightness == Brightness.dark
                  ? const Color(0xff22303e)
                  : colors.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(26),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  PopupMenuButton<int>(
                    tooltip: attachments,
                    icon: Icon(
                      Icons.attach_file_rounded,
                      semanticLabel: attachments,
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
                  ),
                  Expanded(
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
                        if (onSend != null)
                          for (final key in [
                            LogicalKeyboardKey.enter,
                            LogicalKeyboardKey.numpadEnter,
                          ]) ...{
                            SingleActivator(key, control: true): onSend!,
                            SingleActivator(key, meta: true): onSend!,
                          },
                      },
                      child: editor,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 5),
          SizedBox.square(
            dimension: 48,
            child: IconButtonTheme(
              data: colors.brightness == Brightness.dark
                  ? IconButtonThemeData(
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xff176fb5),
                        foregroundColor: Colors.white,
                      ),
                    )
                  : IconButtonTheme.of(context),
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, value, _) => value.text.trim().isEmpty
                    ? _HoldMicButton(
                        key: microphoneKey,
                        label: voice,
                        tap: onVoice,
                        hold: onVoiceHold,
                      )
                    : IconButton.filled(
                        tooltip: send,
                        onPressed: onSend,
                        icon: Icon(Icons.send_rounded, semanticLabel: send),
                      ),
              ),
            ),
          ),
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
  });
  final String label;
  final VoidCallback? tap;
  final Future<void> Function(ValueNotifier<VoiceHold>)? hold;
  @override
  State<_HoldMicButton> createState() => _HoldMicButtonState();
}

class _HoldMicButtonState extends State<_HoldMicButton> {
  ValueNotifier<VoiceHold>? active;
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
    if (delta.dx <= -56 && delta.dx <= delta.dy) {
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
      onPointerCancel: (_) {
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
        onLongPressMoveUpdate: (d) => move(d.offsetFromOrigin),
        onLongPressEnd: (_) {
          final hold = active;
          if (hold?.value == VoiceHold.recording) {
            hold!.value = VoiceHold.preview;
          }
        },
        child: IconButton.filled(
          onPressed: widget.tap,
          icon: Icon(Icons.mic_none, semanticLabel: widget.label),
        ),
      ),
    ),
  );
}
