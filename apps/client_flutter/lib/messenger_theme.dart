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
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff3390ec),
        brightness: brightness,
      ).copyWith(
        primary: dark ? const Color(0xff68c4ff) : const Color(0xff1265ab),
        onPrimary: dark ? const Color(0xff062c49) : Colors.white,
        surface: dark ? const Color(0xff1d2834) : Colors.white,
        surfaceContainerLow: dark
            ? const Color(0xff17212b)
            : const Color(0xfff4f7fa),
        surfaceContainerHigh: dark
            ? const Color(0xff2a3948)
            : const Color(0xffeaf0f6),
        onSurface: dark ? const Color(0xfff1f5f9) : const Color(0xff17212b),
        onSurfaceVariant: dark
            ? const Color(0xffa7b6c4)
            : const Color(0xff526575),
        outlineVariant: dark
            ? const Color(0xff354350)
            : const Color(0xffdbe3eb),
        primaryContainer: dark
            ? const Color(0xff1d4660)
            : const Color(0xffdbedff),
        onPrimaryContainer: dark
            ? const Color(0xffe2f2ff)
            : const Color(0xff103451),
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
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surfaceContainerLow,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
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
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(14, 3, 14, 7),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Material(
            shape: const StadiumBorder(),
            color: colors.surfaceContainerHigh.withValues(alpha: .97),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(3),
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
                          child: Material(
                            color: selected == index
                                ? colors.primaryContainer
                                : Colors.transparent,
                            shape: const StadiumBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () => onSelect(index),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 50,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 4,
                                    horizontal: 2,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      if (index == destinations.length - 1)
                                        SizedBox.square(
                                          dimension: 21,
                                          child: FittedBox(
                                            child: profileAvatar,
                                          ),
                                        )
                                      else
                                        Badge.count(
                                          count: unreadChats,
                                          isLabelVisible:
                                              index == 0 && unreadChats > 0,
                                          backgroundColor: colors.primary,
                                          textColor: colors.onPrimary,
                                          child: Icon(
                                            selected == index
                                                ? item.$2
                                                : item.$1,
                                            size: 21,
                                            color: selected == index
                                                ? colors.primary
                                                : colors.onSurface,
                                          ),
                                        ),
                                      if (!largeText || selected == index)
                                        Text(
                                          item.$3,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11,
                                            height: 1.3,
                                            fontWeight: selected == index
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: selected == index
                                                ? colors.primary
                                                : colors.onSurface,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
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
