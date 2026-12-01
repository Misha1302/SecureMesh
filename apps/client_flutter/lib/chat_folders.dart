import 'package:material_ui/material_ui.dart';

typedef ChatFolderMap = Map<String, List<String>>;

ChatFolderMap readChatFolders(Object? value) {
  if (value is! Map) return {};
  return {
    for (final entry in value.entries)
      if (entry.key is String && entry.value is List)
        entry.key as String: (entry.value as List).whereType<String>().toList(),
  };
}

class ChatFolderPicker extends StatefulWidget {
  const ChatFolderPicker(this.folders, this.chat, this.tr, {super.key});

  final ChatFolderMap folders;
  final String chat;
  final String Function(String, String) tr;

  @override
  State<ChatFolderPicker> createState() => _ChatFolderPickerState();
}

class _ChatFolderPickerState extends State<ChatFolderPicker> {
  final name = TextEditingController();
  late final selected = {
    for (final entry in widget.folders.entries)
      if (entry.value.contains(widget.chat)) entry.key,
  };

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void save() {
    final added = name.text.trim();
    if (added.isNotEmpty) selected.add(added);
    final result = <String, List<String>>{};
    for (final folder in {...widget.folders.keys, ...selected}) {
      final members = {...?widget.folders[folder]}..remove(widget.chat);
      if (selected.contains(folder)) members.add(widget.chat);
      if (members.isNotEmpty) result[folder] = members.toList();
    }
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    return AlertDialog(
      title: Text(tr('Папки чата', 'Chat folders')),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final folder in widget.folders.keys)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(folder),
              value: selected.contains(folder),
              onChanged: (yes) => setState(() {
                if (yes == true) {
                  selected.add(folder);
                } else {
                  selected.remove(folder);
                }
              }),
            ),
          TextField(
            controller: name,
            maxLength: 40,
            onSubmitted: (_) => save(),
            decoration: InputDecoration(
              labelText: tr('Новая папка', 'New folder'),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Отмена', 'Cancel')),
        ),
        FilledButton(onPressed: save, child: Text(tr('Сохранить', 'Save'))),
      ],
    );
  }
}

class InboxFolderTab extends StatelessWidget {
  const InboxFolderTab({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.onPressed,
  });
  final String label;
  final int count;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fg = selected ? colors.primary : colors.onSurfaceVariant;
    return Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onPressed,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: selected
                    ? colors.primaryContainer
                    : colors.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        color: fg,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 5),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: selected
                            ? colors.primary
                            : colors.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        child: Text(
                          '$count',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: selected
                                ? colors.onPrimary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
