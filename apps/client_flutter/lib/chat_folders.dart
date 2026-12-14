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
  final int? count;
  final bool selected;
  final VoidCallback? onPressed;

  static const _labelStyle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w600,
    letterSpacing: 0,
  );
  static const _countStyle = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w500,
    letterSpacing: 0,
  );

  // Measure whole tabs before deciding which folders need the overflow menu.
  double width(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        style: DefaultTextStyle.of(context).style,
        children: [
          TextSpan(text: label, style: _labelStyle),
          if (count != null) TextSpan(text: '$count', style: _countStyle),
        ],
      ),
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble() + (count == null ? 40 : 30);
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fg = selected ? colors.primary : colors.onSurfaceVariant;
    final tab = Stack(
      alignment: AlignmentDirectional.center,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    style: _labelStyle.copyWith(color: fg),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 5),
                  Text('$count', style: _countStyle.copyWith(color: fg)),
                ],
                if (onPressed == null)
                  Icon(Icons.expand_more, size: 18, color: fg),
              ],
            ),
          ),
        ),
        if (selected)
          Positioned(
            bottom: 0,
            left: 10,
            right: 10,
            height: 3,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.primary,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
      ],
    );
    return Semantics(
      selected: selected,
      button: true,
      child: onPressed == null ? tab : InkWell(onTap: onPressed, child: tab),
    );
  }
}
