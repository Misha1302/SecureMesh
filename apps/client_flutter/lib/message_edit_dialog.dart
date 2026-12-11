import 'package:material_ui/material_ui.dart';

import 'message_markup.dart';

/// The edit buffer is independent of the conversation draft. It remains visible
/// on storage failure and is disposed when the route closes or the vault locks.
class MessageEditDialog extends StatefulWidget {
  const MessageEditDialog({
    super.key,
    required this.original,
    required this.tr,
    required this.save,
  });

  final String original;
  final TranslateMarkup tr;
  final Future<void> Function(String) save;

  @override
  State<MessageEditDialog> createState() => _MessageEditDialogState();
}

class _MessageEditDialogState extends State<MessageEditDialog> {
  late final editor = TextEditingController(text: widget.original);
  bool saving = false;
  bool failed = false;

  @override
  void dispose() {
    editor.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving ||
        editor.text.trim().isEmpty ||
        editor.text.trim() == widget.original) {
      return;
    }
    setState(() {
      saving = true;
      failed = false;
    });
    try {
      await widget.save(editor.text.trim());
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.tr('Редактировать сообщение', 'Edit message')),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: editor,
              autofocus: true,
              readOnly: saving,
              minLines: 2,
              maxLines: 8,
              decoration: InputDecoration(
                labelText: widget.tr('Новый текст', 'Replacement text'),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            Text(
              widget.tr(
                'Изменение отправится, когда появится связь.',
                'The change will send when a connection is available.',
              ),
            ),
            if (failed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  widget.tr(
                    'Изменение не сохранено. Повторите или отмените.',
                    'Change was not saved. Retry or cancel.',
                  ),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => Navigator.of(context).pop(),
        child: Text(widget.tr('Отмена', 'Cancel')),
      ),
      FilledButton(
        onPressed:
            saving ||
                editor.text.trim().isEmpty ||
                editor.text.trim() == widget.original
            ? null
            : save,
        child: Text(
          saving
              ? widget.tr('Сохранение…', 'Saving…')
              : widget.tr('Сохранить', 'Save'),
        ),
      ),
    ],
  );
}
