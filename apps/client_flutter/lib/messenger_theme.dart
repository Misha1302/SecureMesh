import 'package:material_ui/material_ui.dart';

bool usesDesktopConversationLayout(BuildContext context) {
  final platform = Theme.of(context).platform;
  return MediaQuery.sizeOf(context).width >= 760 &&
      (platform == TargetPlatform.linux ||
          platform == TargetPlatform.windows ||
          platform == TargetPlatform.macOS);
}

ThemeData messengerTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  Color tone(int day, int night) => Color(dark ? night : day);
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff00695e),
        brightness: brightness,
      ).copyWith(
        primary: tone(0xff00695e, 0xff82decc),
        onPrimary: tone(0xffffffff, 0xff0c2826),
        primaryContainer: tone(0xffd5f3ec, 0xff204740),
        onPrimaryContainer: tone(0xff004e45, 0xffb7f5e8),
        surface: tone(0xfffcfdfd, 0xff10191c),
        surfaceContainerLowest: tone(0xffffffff, 0xff0e1619),
        surfaceContainerLow: tone(0xfff0f6f5, 0xff18262a),
        surfaceContainer: tone(0xffedf4f3, 0xff1a292d),
        surfaceContainerHigh: tone(0xffe6f0ee, 0xff203236),
        surfaceContainerHighest: tone(0xffdeebe9, 0xff2a3e41),
        onSurface: tone(0xff112829, 0xfff2f8f6),
        onSurfaceVariant: tone(0xff52676a, 0xffa1b7b9),
        outlineVariant: tone(0xffdce7e5, 0xff2c3c40),
      );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
  return ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    visualDensity: VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    scaffoldBackgroundColor: colors.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surfaceContainerLow,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
      hintStyle: TextStyle(color: colors.onSurfaceVariant),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
        borderSide: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(14),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(color: colors.primary, width: 2),
        borderRadius: BorderRadius.circular(14),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: shape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        shape: shape,
      ),
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant, thickness: 1),
  );
}

class MessengerTabBar extends StatelessWidget {
  const MessengerTabBar({
    super.key,
    required this.destinations,
    required this.selected,
    required this.onSelect,
    required this.profileAvatar,
    required this.unreadChats,
    required this.unreadLabel,
  });
  final List<(IconData, IconData, String)> destinations;
  final int selected, unreadChats;
  final String unreadLabel;
  final ValueChanged<int> onSelect;
  final Widget profileAvatar;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final largeText = MediaQuery.textScalerOf(context).scale(12) > 17;
    return Material(
      color: colors.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: colors.outlineVariant, width: .7),
          ),
        ),
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.symmetric(vertical: 4),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Row(
                children: [
                  for (final (index, item) in destinations.indexed)
                    Expanded(
                      child: Semantics(
                        selected: selected == index,
                        button: true,
                        excludeSemantics: true,
                        label: index == 0 && unreadChats > 0
                            ? '${item.$3}, $unreadLabel'
                            : item.$3,
                        onTap: () => onSelect(index),
                        child: Tooltip(
                          message: item.$3,
                          excludeFromSemantics: true,
                          child: InkWell(
                            onTap: () => onSelect(index),
                            borderRadius: BorderRadius.circular(16),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 64),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  AnimatedContainer(
                                    duration:
                                        MediaQuery.disableAnimationsOf(context)
                                        ? Duration.zero
                                        : const Duration(milliseconds: 160),
                                    width: 58,
                                    height: 32,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(18),
                                      color: selected == index
                                          ? colors.primaryContainer
                                          : Colors.transparent,
                                    ),
                                    child: index == destinations.length - 1
                                        ? SizedBox.square(
                                            dimension: 24,
                                            child: FittedBox(
                                              child: profileAvatar,
                                            ),
                                          )
                                        : Badge.count(
                                            count: unreadChats,
                                            isLabelVisible:
                                                index == 0 && unreadChats > 0,
                                            backgroundColor: colors.primary,
                                            textColor: colors.onPrimary,
                                            offset: const Offset(7, -3),
                                            child: Icon(
                                              selected == index
                                                  ? item.$2
                                                  : item.$1,
                                              size: 23,
                                              color: selected == index
                                                  ? colors.onPrimaryContainer
                                                  : colors.onSurfaceVariant,
                                            ),
                                          ),
                                  ),
                                  if (!largeText || selected == index)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 3),
                                      child: Text(
                                        item.$3,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          height: 1.25,
                                          fontWeight: selected == index
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: selected == index
                                              ? colors.primary
                                              : colors.onSurfaceVariant,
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ChatTextScaler extends TextScaler {
  const ChatTextScaler(this.system, this.factor);
  final TextScaler system;
  final double factor;
  @override
  double scale(double fontSize) => system.scale(fontSize * factor);
  @override
  double get textScaleFactor => scale(14) / 14;
  @override
  bool operator ==(Object other) =>
      other is ChatTextScaler &&
      system == other.system &&
      factor == other.factor;
  @override
  int get hashCode => Object.hash(system, factor);
}
