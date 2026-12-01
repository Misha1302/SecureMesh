import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class DesktopChatSplit extends StatefulWidget {
  const DesktopChatSplit({
    super.key,
    required this.directory,
    required this.conversation,
    required this.adjustable,
    required this.resizeLabel,
  });

  final Widget directory, conversation;
  final bool adjustable;
  final String resizeLabel;

  @override
  State<DesktopChatSplit> createState() => _DesktopChatSplitState();
}

class _DesktopChatSplitState extends State<DesktopChatSplit> {
  double? preferred;
  bool focused = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final total = constraints.maxWidth;
      final minWidth = widget.adjustable ? 330.0 : 310.0;
      final maxWidth = widget.adjustable
          ? (total - 368).clamp(minWidth, total)
          : 410.0;
      final width = (preferred ?? total * (widget.adjustable ? .34 : .31))
          .clamp(minWidth, maxWidth)
          .toDouble();
      final direction = Directionality.of(context) == TextDirection.ltr
          ? 1
          : -1;
      void adjust(double delta) => setState(() {
        final current = preferred?.clamp(minWidth, maxWidth) ?? width;
        preferred = (current + delta).clamp(minWidth, maxWidth).toDouble();
      });
      return Row(
        children: [
          SizedBox(width: width, child: widget.directory),
          if (widget.adjustable)
            Semantics(
              label: widget.resizeLabel,
              value: '${width.round()}',
              increasedValue: width < maxWidth
                  ? '${(width + 24).clamp(minWidth, maxWidth).round()}'
                  : null,
              decreasedValue: width > minWidth
                  ? '${(width - 24).clamp(minWidth, maxWidth).round()}'
                  : null,
              onIncrease: width < maxWidth ? () => adjust(24) : null,
              onDecrease: width > minWidth ? () => adjust(-24) : null,
              child: Focus(
                onFocusChange: (value) => setState(() => focused = value),
                onKeyEvent: (_, event) {
                  if (event is KeyUpEvent) return KeyEventResult.ignored;
                  if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                    adjust(24.0 * direction);
                  } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                    adjust(-24.0 * direction);
                  } else {
                    return KeyEventResult.ignored;
                  }
                  return KeyEventResult.handled;
                },
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (event) =>
                        adjust(event.delta.dx * direction),
                    child: SizedBox(
                      width: 8,
                      child: VerticalDivider(
                        width: 1,
                        thickness: focused ? 2 : 1,
                        color: focused
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            const VerticalDivider(width: 1),
          Expanded(child: widget.conversation),
        ],
      );
    },
  );
}
