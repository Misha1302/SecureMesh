import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kLongPressTimeout, kTouchSlop;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'message_markup.dart';

typedef _MessageKey = (String, String);
_MessageKey _key(dynamic message) =>
    (message['sender'] as String, message['id'] as String);

DateTime? _localTime(dynamic message) {
  final ms = message['localTimeMs'];
  if (ms is! int || ms <= 0 || ms > 8640000000000000) return null;
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

String _dateLabel(BuildContext context, DateTime date, TranslateMarkup tr) {
  final today = DateTime.now();
  if (DateUtils.isSameDay(date, today)) return tr('Сегодня', 'Today');
  if (DateUtils.isSameDay(
    date,
    DateTime(today.year, today.month, today.day - 1),
  )) {
    return tr('Вчера', 'Yesterday');
  }
  return tr(
    '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}',
    MaterialLocalizations.of(context).formatMediumDate(date),
  );
}

class ConversationTimeline extends StatefulWidget {
  const ConversationTimeline({
    super.key,
    required this.messages,
    required this.scroll,
    required this.replyPreview,
    required this.attachment,
    required this.onReply,
    this.onReaction,
    this.onEdit,
    this.onDelete,
    this.onOlder,
    this.onRetryQueue,
    this.onCopyToDraft,
    this.onForward,
    this.senderLabel,
    this.onSave,
    this.onPin,
    this.pin,
    required this.tr,
  });

  final List<dynamic> messages;
  final ScrollController scroll;
  final String Function(String, String) replyPreview;
  final Widget Function(BuildContext, String, Map<String, dynamic>) attachment;
  final void Function(String, String)? onReply;
  final void Function(String id, String sender, String emoji)? onReaction;
  final void Function(String id, String sender, String text)? onEdit;
  final void Function(String id, String sender)? onDelete;
  final TranslateMarkup tr;
  final VoidCallback? onOlder;
  final VoidCallback? onRetryQueue;
  final void Function(String group, String text)? onCopyToDraft;

  /// Asks the owner to forward one message to a conversation chosen by the user.
  /// The callback receives the source identifier and author, never the body: the
  /// core resolves the text from its own store so a forward cannot be rewritten.
  final void Function(String id, String sender)? onForward;

  /// Display name for a sender id, used to attribute a forward. The server never
  /// supplies it, so an unknown id renders as an explicit placeholder.
  final String Function(String sender)? senderLabel;
  final Map<String, dynamic>? pin;
  final Future<void> Function(Map item, bool pinned)? onPin;
  final Future<void> Function(List<dynamic> rows)? onSave;

  @override
  State<ConversationTimeline> createState() => _ConversationTimelineState();
}

class _ConversationTimelineState extends State<ConversationTimeline> {
  final selected = <_MessageKey>{};
  final unreadMarker = GlobalKey();
  final pinnedMarker = GlobalKey();
  final quoteMarker = GlobalKey();
  _MessageKey? quoteTarget;
  Timer? quoteHighlight;
  bool showingUnavailable = false;
  int navigationRequest = 0;
  _MessageKey? firstUnread;
  bool away = false;
  bool movingToBottom = false;

  double? viewportWidth;
  bool pinDuringReflow = false;
  late final resizePhysics = _TimelineResizePhysics(() => pinDuringReflow);

  PageStorageBucket? routeStorage;
  Object get bookmarkId => (ConversationTimeline, widget.key);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final storage = PageStorage.maybeOf(context);
    if (identical(storage, routeStorage)) return;
    routeStorage = storage;
    if (widget.key is! PageStorageKey) return;
    final bookmark = storage?.readState(context, identifier: bookmarkId);
    if (bookmark case (double offset, bool atEnd)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.scroll.hasClients) return;
        final position = widget.scroll.position;
        if (position.isScrollingNotifier.value) return;
        final target = atEnd
            ? position.maxScrollExtent
            : offset.clamp(position.minScrollExtent, position.maxScrollExtent);
        if (position.pixels != target) {
          if (atEnd) pinForLayout();
          position.jumpTo(target);
        }
      });
    }
  }

  @override
  void deactivate() {
    // Capture the last visible frame before the viewport is detached. Its
    // pixel extent can be different when a lazy timeline is rebuilt.
    if (widget.key is PageStorageKey && widget.scroll.positions.length == 1) {
      final position = widget.scroll.position;
      if (position.hasContentDimensions && position.keepScrollOffset) {
        routeStorage?.writeState(context, (
          position.pixels,
          position.extentAfter <= 1,
        ), identifier: bookmarkId);
      }
    }
    super.deactivate();
  }

  void pinForLayout() {
    pinDuringReflow = true;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => pinDuringReflow = false,
    );
  }

  void prepareLayout(double width) {
    final oldWidth = viewportWidth;
    viewportWidth = width;
    if (oldWidth == null || oldWidth == width || !widget.scroll.hasClients) {
      return;
    }
    final position = widget.scroll.position;
    if (position.hasContentDimensions &&
        !position.isScrollingNotifier.value &&
        !position.outOfRange &&
        position.extentAfter <= 1) {
      // Capture the reader's position before the slivers rewrap their text.
      pinForLayout();
    }
  }

  @override
  void didUpdateWidget(ConversationTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.messages, oldWidget.messages)) return;
    if (selected.isNotEmpty || firstUnread != null) {
      final keys = widget.messages.map(_key).toSet();
      selected.retainAll(keys);
      if (!keys.contains(firstUnread)) firstUnread = null;
    }
    if (firstUnread != null || !away || oldWidget.messages.isEmpty) return;
    // Queued local messages have no server sequence and can remain at the end
    // as a new incoming message is inserted ahead of them.
    final previous = oldWidget.messages.map(_key).toSet();
    for (final entry in widget.messages) {
      final key = _key(entry);
      if (entry['own'] == false && !previous.contains(key)) {
        firstUnread = key;
        break;
      }
    }
  }

  void syncScroll() {
    if (!mounted || !widget.scroll.hasClients) return;
    final nowAway = widget.scroll.position.extentAfter >= 96;
    if (nowAway != away || (!nowAway && firstUnread != null)) {
      setState(() {
        away = nowAway;
        if (!away) firstUnread = null;
      });
    }
  }

  Future<void> goToBottom() async {
    if (!widget.scroll.hasClients || movingToBottom) return;
    movingToBottom = true;
    try {
      final scroll = widget.scroll;
      await scroll.animateTo(
        scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
      // A lazy list refines its estimate as variable-height rows are laid out.
      if (mounted && scroll.hasClients) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
    } finally {
      movingToBottom = false;
    }
  }

  String? copyable(dynamic m) {
    if (m['attachment'] != null || m['deleted'] == true) return null;
    return m['text'] as String?;
  }

  Future<void> copySelected() async {
    final text = widget.messages
        .where((m) => selected.contains(_key(m)))
        .map(copyable)
        .whereType<String>()
        .join('\n');
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) setState(selected.clear);
  }

  void toggle(_MessageKey key) => setState(() {
    if (!selected.remove(key)) selected.add(key);
  });

  Future<void> save(List<dynamic> rows) async {
    final available = rows.where((row) => row['deleted'] != true).toList();
    if (available.isEmpty) return;
    try {
      await widget.onSave!(available);
      if (!mounted) return;
      setState(selected.clear);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            widget.tr('В избранном на этом устройстве', 'Saved on this device'),
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.tr(
                'Не удалось сохранить в избранное',
                'Could not save message',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> setPin(Map item, bool pin) async {
    try {
      await widget.onPin!(item, pin);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              widget.tr(
                'Не удалось изменить закрепление',
                'Could not update pinned message',
              ),
            ),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    quoteHighlight?.cancel();
    super.dispose();
  }

  void originalUnavailable() {
    if (showingUnavailable) return;
    showingUnavailable = true;
    ScaffoldMessenger.of(context)
        .showSnackBar(
          SnackBar(
            content: Text(
              widget.tr(
                'Оригинал недоступен в открытой истории на этом устройстве.',
                'Original unavailable in the loaded history on this device.',
              ),
            ),
          ),
        )
        .closed
        .whenComplete(() => showingUnavailable = false);
  }

  void openQuote(_MessageKey target) {
    if (!widget.messages.any((m) => _key(m) == target)) {
      originalUnavailable();
      return;
    }
    quoteHighlight?.cancel();
    setState(() {
      quoteTarget = target;
      quoteHighlight = Timer(const Duration(milliseconds: 1500), () {
        setState(() => quoteHighlight = null);
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || quoteTarget != target || selected.isNotEmpty) return;
      final anchor = quoteMarker.currentContext;
      if (anchor == null) {
        originalUnavailable();
        return;
      }
      revealMessage(anchor);
    });
  }

  Future<void> revealMessage(BuildContext anchor) async {
    final request = ++navigationRequest;
    await Scrollable.ensureVisible(
      anchor,
      alignment: .35,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    // Reading the offset again after layout also handles instant/reduced-motion
    // jumps across variable-height lazy slivers.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted &&
        request == navigationRequest &&
        selected.isEmpty &&
        anchor.mounted &&
        widget.scroll.hasClients &&
        !widget.scroll.position.isScrollingNotifier.value) {
      await Scrollable.ensureVisible(anchor, alignment: .35);
    }
  }

  void openPinned(Map pin) {
    final anchor = pinnedMarker.currentContext;
    if (anchor != null) {
      revealMessage(anchor);
      return;
    }
    final tr = widget.tr;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Закреплено на устройстве', 'Pinned on this device')),
        content: SingleChildScrollView(
          child: pin['attachmentName'] is String
              ? Text(pin['attachmentName'] as String)
              : MessageMarkup(pin['text'] as String, tr: tr),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Закрыть', 'Close')),
          ),
        ],
      ),
    );
  }

  Widget bubble(BuildContext ctx, int i) {
    final m = widget.messages[i];
    final own = m['own'] == true;
    final key = _key(m);
    final time = _localTime(m);
    final previous = i > 0 ? _localTime(widget.messages[i - 1]) : null;
    final next = i + 1 < widget.messages.length
        ? _localTime(widget.messages[i + 1])
        : null;
    final showDate = time != null && !DateUtils.isSameDay(previous, time);
    bool groupedWith(int index, DateTime? other) {
      if (time == null || other == null || !DateUtils.isSameDay(time, other)) {
        return false;
      }
      final adjacent = widget.messages[index];
      return adjacent['sender'] == key.$1 &&
          adjacent['own'] == own &&
          time.difference(other).abs() <= const Duration(minutes: 5);
    }

    final prevSame = key != firstUnread && groupedWith(i - 1, previous);
    final nextSame =
        groupedWith(i + 1, next) && _key(widget.messages[i + 1]) != firstUnread;
    final tr = widget.tr;
    final colors = Theme.of(ctx).colorScheme;
    final selectedHere = selected.contains(key);
    final (statusIcon, statusLabel) = _deliveryStatus(m['status'], tr);
    final held =
        own && (m['status'] == 'held' || m['status'] == 'local_pending');
    final deleted = m['deleted'] == true;
    final canReply = !held && !deleted && widget.onReply != null;
    final text = copyable(m);
    final copyDraft =
        own &&
            m['status'] == 'held' &&
            !deleted &&
            selected.isEmpty &&
            m['group'] is String &&
            text != null &&
            widget.onCopyToDraft != null
        ? () => widget.onCopyToDraft!(m['group'] as String, text)
        : null;
    final draftLabel = tr('Скопировать в черновик', 'Copy to draft');
    final platform = Theme.of(ctx).platform;
    final touchMenu =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;
    final isPinned = widget.pin?['id'] == key.$2 && widget.pin?['own'] == own;
    final menuColor = colors.brightness == Brightness.dark
        ? colors.surfaceContainerHigh
        : colors.surfaceContainerLowest;

    // Give keyboard users an entry point at the first enabled menu action.
    var needsMenuFocus = true;
    bool firstMenuAction() {
      if (!needsMenuFocus) return false;
      needsMenuFocus = false;
      return true;
    }

    final dark = colors.brightness == Brightness.dark;
    final highlighted = key == quoteTarget && quoteHighlight != null;
    final bubbleColor = selectedHere
        ? colors.secondaryContainer
        : highlighted
        ? colors.tertiaryContainer
        : own
        ? (dark ? const Color(0xff174f48) : const Color(0xffccf2e7))
        : (dark ? const Color(0xff202f34) : colors.surfaceContainerLowest);
    final bodyColor = selectedHere
        ? colors.onSecondaryContainer
        : highlighted
        ? colors.onTertiaryContainer
        : own
        ? (dark ? const Color(0xfff0fff8) : const Color(0xff12342f))
        : colors.onSurface;
    final metaColor = selectedHere || highlighted
        ? bodyColor
        : own
        ? colors.primary
        : colors.onSurfaceVariant;
    final bodyStyle = Theme.of(ctx).textTheme.bodyLarge!.copyWith(
      color: bodyColor,
      fontSize: 16,
      height: 1.32,
      letterSpacing: 0,
    );
    final clock = time == null
        ? null
        : tr(
            '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
            MaterialLocalizations.of(ctx).formatTimeOfDay(
              TimeOfDay.fromDateTime(time),
              alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(ctx),
            ),
          );
    const round = Radius.circular(19);
    const joined = Radius.circular(7);
    final upper = prevSame ? joined : round;
    final lower = nextSame ? joined : const Radius.circular(5);
    final content = Padding(
      padding: EdgeInsets.only(top: prevSame ? 3 : 7),
      child: Align(
        alignment: own ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: math.min(
              560,
              (viewportWidth ?? MediaQuery.sizeOf(ctx).width) * .78,
            ),
          ),
          child: _SwipeReplyBubble(
            key: ValueKey((key, selected.isEmpty && canReply)),
            onReply: selected.isEmpty && canReply
                ? () => widget.onReply?.call(key.$2, key.$1)
                : null,
            color: bubbleColor,
            borderRadius: BorderRadius.only(
              topLeft: own ? round : upper,
              topRight: own ? upper : round,
              bottomLeft: own ? round : lower,
              bottomRight: own ? lower : round,
            ),
            child: Semantics(
              container: true,
              selected: selectedHere,
              label: own
                  ? '${tr('Ваше сообщение', 'Your message')}. $statusLabel'
                  : tr('Сообщение собеседника', 'Message from contact'),
              child: _MessageBackdrop(
                builder: (shade) => MenuAnchor(
                  onClose: shade.hide,
                  style: const MenuStyle(
                    backgroundColor: WidgetStatePropertyAll(Colors.transparent),
                    surfaceTintColor: WidgetStatePropertyAll(
                      Colors.transparent,
                    ),
                    elevation: WidgetStatePropertyAll(0),
                    padding: WidgetStatePropertyAll(EdgeInsets.zero),
                    alignment: AlignmentDirectional.bottomStart,
                  ),
                  consumeOutsideTap: true,
                  alignmentOffset: const Offset(0, 3),
                  menuChildren: [
                    if (!held && !deleted && widget.onReaction != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 5),
                        child: _EmojiReactions(
                          tr: tr,
                          color: menuColor,
                          onReply: (emoji) => widget.onReaction?.call(
                            key.$2,
                            key.$1,
                            (m['reactions'] as List? ?? const []).any(
                                  (r) =>
                                      r['emoji'] == emoji && r['own'] == true,
                                )
                                ? ''
                                : emoji,
                          ),
                        ),
                      ),
                    Material(
                      elevation: 3,
                      color: menuColor,
                      borderRadius: BorderRadius.circular(15),
                      clipBehavior: Clip.antiAlias,
                      child: SizedBox(
                        width: math.min(232, MediaQuery.sizeOf(ctx).width - 32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (own) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Row(
                                  children: [
                                    Icon(statusIcon, size: 18),
                                    const SizedBox(width: 11),
                                    Expanded(child: Text(statusLabel)),
                                  ],
                                ),
                              ),
                              const Divider(height: 1),
                            ],
                            if (own &&
                                m['status'] == 'queued' &&
                                widget.onRetryQueue != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.refresh),
                                onPressed: widget.onRetryQueue,
                                child: Text(
                                  tr(
                                    'Повторить отправку очереди',
                                    'Retry sending queued messages',
                                  ),
                                ),
                              ),
                            if (copyDraft != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.edit_outlined),
                                onPressed: copyDraft,
                                child: Text(draftLabel),
                              ),
                            if (own &&
                                !held &&
                                !deleted &&
                                text != null &&
                                widget.onEdit != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.edit_outlined),
                                onPressed: () =>
                                    widget.onEdit?.call(key.$2, key.$1, text),
                                child: Text(
                                  tr('Изменить текст', 'Edit message'),
                                ),
                              ),
                            if (own &&
                                !held &&
                                !deleted &&
                                text != null &&
                                widget.onDelete != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.delete_outline),
                                onPressed: () =>
                                    widget.onDelete?.call(key.$2, key.$1),
                                child: Text(
                                  tr(
                                    'Удалить у участников',
                                    'Delete for participants',
                                  ),
                                ),
                              ),
                            if (canReply)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.reply),
                                onPressed: () =>
                                    widget.onReply?.call(key.$2, key.$1),
                                child: Text(tr('Ответить', 'Reply')),
                              ),
                            if (!held && !deleted && widget.onForward != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.forward_to_inbox),
                                onPressed: () =>
                                    widget.onForward?.call(key.$2, key.$1),
                                child: Text(tr('Переслать', 'Forward')),
                              ),
                            if (text != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.copy_outlined),
                                onPressed: () => Clipboard.setData(
                                  ClipboardData(text: text),
                                ),
                                child: Text(
                                  tr('Скопировать текст', 'Copy text'),
                                ),
                              ),
                            if (text != null && touchMenu)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(Icons.select_all),
                                onPressed: () => showDialog<void>(
                                  context: ctx,
                                  builder: (context) => AlertDialog(
                                    title: Text(
                                      tr('Выбрать текст', 'Select text'),
                                    ),
                                    content: SingleChildScrollView(
                                      child: SelectableText(text),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(context),
                                        child: Text(tr('Готово', 'Done')),
                                      ),
                                    ],
                                  ),
                                ),
                                child: Text(tr('Выбрать текст', 'Select text')),
                              ),
                            if (!deleted && widget.onPin != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(
                                  Icons.push_pin_outlined,
                                ),
                                onPressed: () => setPin(m as Map, !isPinned),
                                child: Text(
                                  isPinned
                                      ? tr('Открепить', 'Unpin message')
                                      : tr(
                                          'Закрепить на устройстве',
                                          'Pin on this device',
                                        ),
                                ),
                              ),
                            if (!deleted && widget.onSave != null)
                              MenuItemButton(
                                autofocus: firstMenuAction(),
                                leadingIcon: const Icon(
                                  Icons.bookmark_add_outlined,
                                ),
                                onPressed: () => save([m]),
                                child: Text(tr('В избранное', 'Save message')),
                              ),
                            MenuItemButton(
                              autofocus: firstMenuAction(),
                              leadingIcon: const Icon(
                                Icons.check_circle_outline,
                              ),
                              onPressed: () => toggle(key),
                              child: Text(
                                selectedHere
                                    ? tr('Снять выделение', 'Deselect')
                                    : tr('Выделить', 'Select'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  builder: (context, controller, child) {
                    void openMenu({Offset? position}) {
                      if (touchMenu && !controller.isOpen) shade.show();
                      controller.open(position: position);
                    }

                    return GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: selected.isEmpty ? openMenu : null,
                      onLongPress: openMenu,
                      onSecondaryTapUp: (details) =>
                          openMenu(position: details.localPosition),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          13,
                          9,
                          12,
                          9,
                        ),
                        child: _MessageLayout(
                          bodyStyle: bodyStyle,
                          text:
                              !held &&
                                  m['edited'] != true &&
                                  m['mutationPending'] != true &&
                                  m['reactionsPending'] != true &&
                                  (m['reactions'] as List? ?? const []).isEmpty
                              ? text
                              : null,
                          clock: clock,
                          icon: selectedHere
                              ? Icons.check_circle
                              : own
                              ? statusIcon
                              : clock == null
                              ? Icons.more_horiz
                              : null,
                          metaColor: metaColor,
                          actionLabel: tr(
                            'Действия сообщения',
                            'Message actions',
                          ),
                          onTap: selected.isEmpty
                              ? openMenu
                              : () => toggle(key),
                          body: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (!deleted)
                                if (m['replyTo'] case {
                                  'id': String id,
                                  'sender': String sender,
                                })
                                  Tooltip(
                                    message: tr(
                                      'Перейти к оригиналу',
                                      'Show original message',
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.only(bottom: 3),
                                      child: Material(
                                        color: colors.primary.withValues(
                                          alpha: dark ? .10 : .065,
                                        ),
                                        borderRadius: BorderRadius.circular(5),
                                        clipBehavior: Clip.antiAlias,
                                        child: InkWell(
                                          onTap: selected.isEmpty
                                              ? () => openQuote((sender, id))
                                              : null,
                                          child: Container(
                                            padding:
                                                const EdgeInsetsDirectional.fromSTEB(
                                                  7,
                                                  3,
                                                  7,
                                                  4,
                                                ),
                                            decoration: BoxDecoration(
                                              border: BorderDirectional(
                                                start: BorderSide(
                                                  color: metaColor,
                                                  width: 3,
                                                ),
                                              ),
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Text(
                                                  tr(
                                                    'В ответ на сообщение',
                                                    'In reply to',
                                                  ),
                                                  style: Theme.of(ctx)
                                                      .textTheme
                                                      .labelMedium
                                                      ?.copyWith(
                                                        color: metaColor,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                      ),
                                                ),
                                                Text(
                                                  widget.replyPreview(
                                                    id,
                                                    sender,
                                                  ),
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: Theme.of(ctx)
                                                      .textTheme
                                                      .bodySmall
                                                      ?.copyWith(
                                                        color: bodyColor,
                                                        fontSize: 13,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              if (!deleted)
                                if (m['forwardFrom'] case {
                                  'id': String _,
                                  'sender': String sender,
                                })
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 3),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.forward_to_inbox,
                                          size: 13,
                                          color: metaColor,
                                        ),
                                        const SizedBox(width: 4),
                                        Flexible(
                                          child: Text(
                                            tr(
                                              'Переслано от ${widget.senderLabel?.call(sender) ?? sender}',
                                              'Forwarded from ${widget.senderLabel?.call(sender) ?? sender}',
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(ctx)
                                                .textTheme
                                                .labelMedium
                                                ?.copyWith(
                                                  color: metaColor,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              if (deleted)
                                Text(
                                  tr('Сообщение удалено', 'Message deleted'),
                                  style: Theme.of(ctx).textTheme.bodyMedium
                                      ?.copyWith(
                                        fontStyle: FontStyle.italic,
                                        color: metaColor,
                                      ),
                                )
                              else if (m['attachment']
                                  case final Map<String, dynamic> data)
                                widget.attachment(ctx, key.$2, data)
                              else
                                DefaultTextStyle(
                                  style: bodyStyle,
                                  child: MessageMarkup(
                                    text ?? '',
                                    tr: tr,
                                    selectable: !touchMenu,
                                    onContextMenu: openMenu,
                                  ),
                                ),
                              if (held && !deleted)
                                _DeliveryNotice(
                                  paused: m['status'] == 'held',
                                  statusLabel: statusLabel,
                                  draftLabel: draftLabel,
                                  copyDraft: copyDraft,
                                ),
                              if (!deleted && m['edited'] == true)
                                Text(
                                  tr('изменено', 'edited'),
                                  style: Theme.of(ctx).textTheme.labelSmall
                                      ?.copyWith(color: metaColor),
                                ),
                              if (m['mutationPending'] == true)
                                Text(
                                  deleted
                                      ? tr(
                                          'Удаление в очереди',
                                          'Deletion queued',
                                        )
                                      : tr(
                                          'Изменение в очереди',
                                          'Edit queued',
                                        ),
                                  style: Theme.of(ctx).textTheme.labelSmall
                                      ?.copyWith(color: metaColor),
                                ),
                              if (!deleted)
                                if (m['reactions'] case final List reactions)
                                  Wrap(
                                    spacing: 4,
                                    children: [
                                      if (m['reactionsPending'] == true)
                                        Tooltip(
                                          message: tr(
                                            'Изменение реакции в очереди',
                                            'Reaction change queued',
                                          ),
                                          child: Icon(
                                            Icons.schedule,
                                            size: 18,
                                            semanticLabel: tr(
                                              'Изменение реакции в очереди',
                                              'Reaction change queued',
                                            ),
                                          ),
                                        ),
                                      for (final reaction in reactions)
                                        if (reaction case {
                                          'emoji': String emoji,
                                          'count': int count,
                                          'own': bool mine,
                                        })
                                          Tooltip(
                                            message: mine
                                                ? tr(
                                                    'Убрать свою реакцию $emoji',
                                                    'Remove your reaction $emoji',
                                                  )
                                                : tr(
                                                    'Реакция $emoji',
                                                    'React with $emoji',
                                                  ),
                                            child: FilterChip(
                                              label: Text('$emoji $count'),
                                              selected: mine,
                                              showCheckmark: false,
                                              onSelected:
                                                  held ||
                                                      widget.onReaction ==
                                                          null ||
                                                      selected.isNotEmpty
                                                  ? null
                                                  : (_) => widget.onReaction!(
                                                      key.$2,
                                                      key.$1,
                                                      mine ? '' : emoji,
                                                    ),
                                            ),
                                          ),
                                    ],
                                  ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Column(
      key: ValueKey(key),
      children: [
        if (showDate)
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 2),
            child: Text(
              _dateLabel(ctx, time, tr),
              style: Theme.of(ctx).textTheme.labelMedium?.copyWith(
                fontSize: 13,
                letterSpacing: 0,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        content,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final boundary = firstUnread == null
        ? -1
        : widget.messages.indexWhere((m) => _key(m) == firstUnread);
    final canCopy =
        selected.isNotEmpty &&
        widget.messages.any(
          (m) => selected.contains(_key(m)) && copyable(m) != null,
        );
    final candidatePin = widget.pin;
    final pinDeleted =
        candidatePin != null &&
        widget.messages.any(
          (row) =>
              row['id'] == candidatePin['id'] &&
              row['own'] == candidatePin['own'] &&
              row['deleted'] == true,
        );
    final pin = pinDeleted ? null : candidatePin;
    final pinIndex = pin == null
        ? -1
        : widget.messages.indexWhere(
            (m) => m['id'] == pin['id'] && m['own'] == pin['own'],
          );
    final quoteIndex = quoteTarget == null
        ? -1
        : widget.messages.indexWhere((m) => _key(m) == quoteTarget);
    Widget list(int start, int count) => SliverList.builder(
      itemCount: count,
      itemBuilder: (ctx, i) => bubble(ctx, start + i),
    );
    Widget rows(int start, int count) {
      // Eager anchors give the viewport a real offset for distant rows.
      // All intervening variable-height messages remain lazily built.
      final anchors = {
        pinIndex,
        quoteIndex,
      }.where((i) => i >= start && i < start + count).toList()..sort();
      if (anchors.isEmpty) return list(start, count);
      final slivers = <Widget>[];
      var cursor = start;
      for (final i in anchors) {
        if (cursor < i) slivers.add(list(cursor, i - cursor));
        Widget row = bubble(context, i);
        if (i == pinIndex) row = KeyedSubtree(key: pinnedMarker, child: row);
        if (i == quoteIndex) row = KeyedSubtree(key: quoteMarker, child: row);
        slivers.add(SliverToBoxAdapter(child: row));
        cursor = i + 1;
      }
      if (cursor < start + count) {
        slivers.add(list(cursor, start + count - cursor));
      }
      return SliverMainAxisGroup(slivers: slivers);
    }

    return Column(
      children: [
        if (pin != null && selected.isEmpty)
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: () => openPinned(pin),
                    child: Container(
                      margin: const EdgeInsetsDirectional.fromSTEB(20, 8, 4, 8),
                      padding: const EdgeInsetsDirectional.only(start: 12),
                      decoration: BoxDecoration(
                        border: BorderDirectional(
                          start: BorderSide(
                            width: 3,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            tr(
                              'Закреплено на устройстве',
                              'Pinned on this device',
                            ),
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                          ),
                          Text(
                            pin['attachmentName'] as String? ??
                                messagePreview(pin['text'] as String, tr),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (widget.onPin != null)
                  IconButton(
                    tooltip: tr('Открепить', 'Unpin message'),
                    onPressed: () => setPin(pin, false),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
        if (selected.isNotEmpty)
          Row(
            children: [
              IconButton(
                tooltip: tr('Снять выделение', 'Clear selection'),
                onPressed: () => setState(selected.clear),
                icon: const Icon(Icons.close),
              ),
              Expanded(
                child: Text(
                  tr(
                    'Выбрано: ${selected.length}',
                    'Selected: ${selected.length}',
                  ),
                ),
              ),
              if (widget.onSave != null)
                IconButton(
                  tooltip: tr(
                    'Сохранить выделенные сообщения',
                    'Save selected messages',
                  ),
                  onPressed: () => save(
                    widget.messages
                        .where((m) => selected.contains(_key(m)))
                        .toList(),
                  ),
                  icon: const Icon(Icons.bookmark_add_outlined),
                ),
              if (canCopy)
                IconButton(
                  tooltip: tr(
                    'Скопировать текст выделенных сообщений',
                    'Copy selected text',
                  ),
                  onPressed: copySelected,
                  icon: const Icon(Icons.copy),
                ),
            ],
          ),
        Expanded(
          child: Stack(
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification.depth == 0) {
                    if (notification is ScrollStartNotification &&
                        notification.dragDetails != null) {
                      navigationRequest++;
                    }
                    WidgetsBinding.instance.addPostFrameCallback(
                      (_) => syncScroll(),
                    );
                  }
                  return false;
                },
                child: LayoutBuilder(
                  builder: (_, constraints) {
                    prepareLayout(constraints.maxWidth);
                    return Align(
                      alignment: Alignment.bottomCenter,
                      child: CustomScrollView(
                        // Only measure histories that can fit on screen. Large
                        // histories keep the ordinary lazily laid-out viewport.
                        shrinkWrap:
                            widget.messages.length * 18 <
                            MediaQuery.sizeOf(context).height,
                        controller: widget.scroll,
                        physics: resizePhysics,
                        slivers: [
                          if (widget.onOlder != null)
                            SliverToBoxAdapter(
                              child: Center(
                                child: TextButton.icon(
                                  onPressed: widget.onOlder,
                                  icon: const Icon(Icons.history),
                                  label: Text(
                                    tr(
                                      'Более ранние сообщения',
                                      'Earlier messages',
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            sliver: rows(
                              0,
                              boundary < 0 ? widget.messages.length : boundary,
                            ),
                          ),
                          if (boundary >= 0) ...[
                            SliverToBoxAdapter(
                              child: Center(
                                key: unreadMarker,
                                child: Text(
                                  tr('Новые сообщения', 'New messages'),
                                ),
                              ),
                            ),
                            SliverPadding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              sliver: rows(
                                boundary,
                                widget.messages.length - boundary,
                              ),
                            ),
                          ],
                          const SliverToBoxAdapter(child: SizedBox(height: 4)),
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (away)
                PositionedDirectional(
                  end: 8,
                  bottom: 4,
                  child: Material(
                    elevation: 1,
                    borderRadius: BorderRadius.circular(24),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (boundary >= 0)
                          TextButton(
                            onPressed: () {
                              final marker = unreadMarker.currentContext;
                              if (marker != null) {
                                Scrollable.ensureVisible(
                                  marker,
                                  duration: const Duration(milliseconds: 200),
                                );
                              }
                            },
                            child: Text(tr('К новым', 'First new')),
                          ),
                        IconButton(
                          tooltip: tr(
                            'К последнему сообщению',
                            'Latest message',
                          ),
                          onPressed: goToBottom,
                          icon: const Icon(Icons.keyboard_arrow_down),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DeliveryNotice extends StatelessWidget {
  const _DeliveryNotice({
    required this.paused,
    required this.statusLabel,
    required this.draftLabel,
    required this.copyDraft,
  });
  final bool paused;
  final String statusLabel, draftLabel;
  final VoidCallback? copyDraft;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ink = paused ? colors.onErrorContainer : colors.onSurface;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Material(
        color: paused ? colors.errorContainer : colors.surface,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: EdgeInsets.fromLTRB(10, 8, 10, copyDraft == null ? 8 : 0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The parent bubble already announces this status.
              ExcludeSemantics(
                child: Text(
                  statusLabel,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w500, color: ink),
                ),
              ),
              if (copyDraft != null)
                TextButton.icon(
                  onPressed: copyDraft,
                  style: TextButton.styleFrom(
                    foregroundColor: ink,
                    minimumSize: const Size(48, 48),
                    padding: EdgeInsets.zero,
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: Text(draftLabel),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MessageLayout extends StatelessWidget {
  const _MessageLayout({
    required this.body,
    required this.bodyStyle,
    required this.text,
    required this.clock,
    required this.icon,
    required this.metaColor,
    required this.actionLabel,
    required this.onTap,
  });

  final Widget body;
  final TextStyle bodyStyle;
  final String? text, clock;
  final IconData? icon;
  final Color metaColor;
  final String actionLabel;
  final VoidCallback onTap;

  static final _markup = RegExp(r'[\n\\*_~|`\[]|^[->] ');
  static const _gap = 10.0;
  static const _iconSize = 16.0;
  static const _iconGap = 4.0;

  @override
  Widget build(BuildContext context) {
    final clockStyle = Theme.of(context).textTheme.bodySmall!.copyWith(
      color: metaColor,
      fontSize: 12,
      height: 1.25,
      letterSpacing: 0,
    );
    final metadata = Tooltip(
      message: actionLabel,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (clock != null) Flexible(child: Text(clock!, style: clockStyle)),
            if (clock != null && icon != null) const SizedBox(width: _iconGap),
            if (icon != null) Icon(icon, size: _iconSize, color: metaColor),
          ],
        ),
      ),
    );
    final flow = Wrap(
      spacing: _gap,
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.end,
      children: [body, metadata],
    );
    // Wrap handles short messages, custom markup, attachments and status rows.
    // Plain wrapped text can share the last line with the timestamp.
    final source = text;
    final timestamp = clock;
    if (timestamp == null ||
        source == null ||
        _markup.hasMatch(source) ||
        Directionality.of(context) != TextDirection.ltr ||
        MediaQuery.boldTextOf(context)) {
      return flow;
    }
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          locale: Localizations.maybeLocaleOf(context),
          text: TextSpan(text: source, style: bodyStyle),
        );
        try {
          painter.layout(maxWidth: constraints.maxWidth);
          final lines = painter.computeLineMetrics();
          if (lines.length < 2) return flow;
          final last = lines.last;
          var available = constraints.maxWidth - last.left - last.width - _gap;
          if (icon != null) available -= _iconSize + _iconGap;
          painter.text = TextSpan(text: timestamp, style: clockStyle);
          painter.layout();
          if (painter.height > last.height || available < painter.width) {
            return flow;
          }
          return SizedBox(
            width: constraints.maxWidth,
            child: Stack(
              alignment: Alignment.bottomRight,
              children: [body, metadata],
            ),
          );
        } finally {
          painter.dispose();
        }
      },
    );
  }
}

// The portal belongs to the message, so removing its row removes the shade too.
class _MessageBackdrop extends StatefulWidget {
  const _MessageBackdrop({required this.builder});

  final Widget Function(OverlayPortalController) builder;

  @override
  State<_MessageBackdrop> createState() => _MessageBackdropState();
}

class _MessageBackdropState extends State<_MessageBackdrop> {
  final controller = OverlayPortalController();

  @override
  Widget build(BuildContext context) => OverlayPortal.overlayChildLayoutBuilder(
    controller: controller,
    overlayChildBuilder: (_, layout) => IgnorePointer(
      child: CustomPaint(
        key: const ValueKey('message-menu-shade'),
        painter: _BackdropPainter(
          MatrixUtils.transformRect(
            layout.childPaintTransform,
            Offset.zero & layout.childSize,
          ),
        ),
      ),
    ),
    // Keep the shade and menu portal traversal identities on separate nodes.
    // Merging them drops the menu actions from Android accessibility.
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      child: widget.builder(controller),
    ),
  );
}

class _BackdropPainter extends CustomPainter {
  const _BackdropPainter(this.bubble);
  final Rect bubble;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(bubble, const Radius.circular(8)));
    canvas.drawPath(path, Paint()..color = const Color(0x70000000));
  }

  @override
  bool shouldRepaint(_BackdropPainter oldDelegate) =>
      oldDelegate.bubble != bubble;
}

/// Corrects the offset during layout, before painting a narrower or wider pane.
class _TimelineResizePhysics extends ScrollPhysics {
  const _TimelineResizePhysics(this.pinToEnd, {super.parent});
  final bool Function() pinToEnd;

  @override
  _TimelineResizePhysics applyTo(ScrollPhysics? ancestor) =>
      _TimelineResizePhysics(pinToEnd, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    if (pinToEnd() && !isScrolling) return newPosition.maxScrollExtent;
    return super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
  }
}

class _EmojiReactions extends StatefulWidget {
  const _EmojiReactions({
    required this.tr,
    required this.color,
    required this.onReply,
  });
  final TranslateMarkup tr;
  final Color color;
  final ValueChanged<String> onReply;
  @override
  State<_EmojiReactions> createState() => _EmojiReactionsState();
}

class _EmojiReactionsState extends State<_EmojiReactions> {
  bool expanded = false;

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final emojis = [
      ('🔥', 'Огонь', 'Fire'),
      ('❤️', 'Сердце', 'Heart'),
      ('👍', 'Нравится', 'Thumbs up'),
      ('😂', 'Смех', 'Laugh'),
      ('👏', 'Аплодисменты', 'Applause'),
      if (expanded) ...[
        ('🎉', 'Праздник', 'Celebrate'),
        ('🤝', 'Рукопожатие', 'Handshake'),
        ('🙏', 'Спасибо', 'Thanks'),
        ('😮', 'Удивление', 'Surprise'),
        ('💯', 'Сто баллов', 'Hundred points'),
        ('🙂', 'Улыбка', 'Smile'),
      ],
    ];
    return Material(
      color: widget.color,
      elevation: 3,
      borderRadius: BorderRadius.circular(expanded ? 18 : 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.min(288, MediaQuery.sizeOf(context).width - 32),
        ),
        child: Wrap(
          children: [
            for (final (emoji, ru, en) in emojis)
              SizedBox.square(
                dimension: 48,
                child: IconButton(
                  tooltip: tr('Реакция «$ru»', 'React with $en emoji'),
                  icon: ExcludeSemantics(
                    child: Text(
                      emoji,
                      style: const TextStyle(
                        fontSize: 24,
                        fontFamilyFallback: [
                          'Noto Color Emoji',
                          'Apple Color Emoji',
                          'Segoe UI Emoji',
                        ],
                      ),
                    ),
                  ),
                  onPressed: () {
                    MenuController.maybeOf(context)?.close();
                    widget.onReply(emoji);
                  },
                ),
              ),
            SizedBox.square(
              dimension: 48,
              child: IconButton(
                tooltip: expanded
                    ? tr('Свернуть эмодзи', 'Fewer reactions')
                    : tr('Ещё реакции', 'More reactions'),
                icon: Icon(
                  expanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                ),
                onPressed: () => setState(() => expanded = !expanded),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

(IconData, String) _deliveryStatus(Object? status, TranslateMarkup tr) =>
    switch (status) {
      'queued' => (
        Icons.schedule,
        tr(
          'В очереди на устройстве. Повторять отправку не нужно',
          'Queued on this device. No need to resend',
        ),
      ),
      'local_pending' => (
        Icons.hourglass_empty,
        tr(
          'Сохранено на устройстве. Ждём безопасного обновления чата',
          'Saved on this device. Waiting for a secure chat update',
        ),
      ),
      'held' => (
        Icons.pause_circle_outline,
        tr(
          'Отправка приостановлена. Проверьте состав чата перед повторной отправкой',
          'Sending paused. Check the chat members before resending',
        ),
      ),
      'saved' => (Icons.check, tr('Принято сервером', 'Accepted by server')),
      'device_confirmed' => (
        Icons.done_all,
        tr('Получено другим устройством чата', 'Received on the other device'),
      ),
      'delivered' => (
        // The legacy name is derived from a server-supplied cursor. Only a
        // durable server acknowledgement is established for this message.
        Icons.check,
        tr(
          'Принято сервером. Получение устройством не подтверждено',
          'Accepted by server. Device delivery is unconfirmed',
        ),
      ),
      _ => (Icons.more_horiz, tr('Статус неизвестен', 'Status unknown')),
    };

class _SwipeReplyBubble extends StatefulWidget {
  const _SwipeReplyBubble({
    super.key,
    required this.onReply,
    required this.color,
    required this.borderRadius,
    required this.child,
  });
  final VoidCallback? onReply;
  final Color color;
  final BorderRadius borderRadius;
  final Widget child;

  @override
  State<_SwipeReplyBubble> createState() => _SwipeReplyBubbleState();
}

class _SwipeReplyBubbleState extends State<_SwipeReplyBubble> {
  static const threshold = 56.0;
  int? pointer;
  Offset origin = Offset.zero;
  Duration downAt = Duration.zero;
  double distance = 0;
  bool dragging = false;

  void finish({required bool released}) {
    pointer = null;
    if (!dragging) return;
    final reply = released && distance >= threshold;
    setState(() {
      distance = 0;
      dragging = false;
    });
    if (reply) widget.onReply?.call();
  }

  // Observe touch alongside the text selection area. Its tap/drag recognizer
  // owns the gesture arena even on an ordinary one-finger horizontal swipe.
  @override
  Widget build(BuildContext context) {
    final bubble = Material(
      color: widget.color,
      borderRadius: widget.borderRadius,
      child: widget.child,
    );
    if (widget.onReply == null) return bubble;
    return Listener(
      onPointerDown: (event) {
        if (pointer != null) {
          finish(released: false);
          return;
        }
        if (event.kind != PointerDeviceKind.touch &&
            event.kind != PointerDeviceKind.stylus) {
          return;
        }
        pointer = event.pointer;
        origin = event.position;
        downAt = event.timeStamp;
      },
      onPointerMove: (event) {
        if (event.pointer != pointer) return;
        final delta = event.position - origin;
        if (!dragging) {
          if (delta.distance < kTouchSlop) return;
          if (event.timeStamp - downAt >= kLongPressTimeout ||
              -delta.dx <= delta.dy.abs() * 1.5) {
            finish(released: false);
            return;
          }
        }
        setState(() {
          dragging = true;
          distance = (-delta.dx).clamp(0, threshold + 12);
        });
      },
      onPointerUp: (event) {
        if (event.pointer == pointer) finish(released: true);
      },
      onPointerCancel: (event) {
        if (event.pointer == pointer) finish(released: false);
      },
      child: Stack(
        alignment: Alignment.centerRight,
        clipBehavior: Clip.none,
        children: [
          if (distance > 0)
            Positioned(
              right: 8,
              child: ExcludeSemantics(
                child: Opacity(
                  opacity: (distance / threshold).clamp(0, 1),
                  child: Icon(
                    Icons.reply,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ),
          AnimatedContainer(
            duration: dragging || MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            transform: Matrix4.translationValues(-distance, 0, 0),
            child: bubble,
          ),
        ],
      ),
    );
  }
}
