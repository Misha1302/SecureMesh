import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'profile_files.dart';

export 'owner_profile_header.dart';

/// Only these two installation preferences are readable before profile unlock.
class AppearancePreferences {
  AppearancePreferences({this.directory = localProfileDirectory});
  final Future<Directory> Function() directory;

  Future<String?> _read(String name) async {
    final file = File('${(await directory()).path}/ui-$name');
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  Future<(ThemeMode?, bool?)> read() async {
    final mode = await _read('theme');
    final language = await _read('language');
    return (
      ThemeMode.values.where((item) => item.name == mode).firstOrNull,
      switch (language) {
        'ru' => true,
        'en' => false,
        _ => null,
      },
    );
  }

  Future<void> _write(String name, String value) async {
    final root = await directory();
    await root.create(recursive: true);
    final temporary = await root.createTemp('.ui-');
    try {
      final file = File('${temporary.path}/value');
      await file.writeAsString(value, flush: true);
      await file.rename('${root.path}/ui-$name');
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  Future<void> saveLanguage(bool russian) =>
      _write('language', russian ? 'ru' : 'en');
  Future<void> saveTheme(ThemeMode mode) => _write('theme', mode.name);
}

enum SettingsSection {
  profile(Icons.person_outline, 'Мой профиль', 'My profile'),
  notifications(Icons.notifications_outlined, 'Уведомления', 'Notifications'),
  privacy(
    Icons.lock_outline,
    'Конфиденциальность и безопасность',
    'Privacy and security',
  ),
  devices(Icons.devices_outlined, 'Устройства', 'Devices'),
  storage(Icons.storage_outlined, 'Данные и память', 'Data and storage'),
  appearance(Icons.palette_outlined, 'Оформление', 'Appearance'),
  language(Icons.language_outlined, 'Язык', 'Language'),
  advanced(Icons.info_outline, 'Дополнительно', 'Advanced');

  const SettingsSection(this.icon, this.ru, this.en);
  final IconData icon;
  final String ru, en;
}

class SettingsHierarchy extends StatefulWidget {
  const SettingsHierarchy({
    super.key,
    required this.russian,
    required this.sections,
    required this.content,
    required this.summary,
    this.profileHeader,
  });
  final bool russian;
  final Widget? profileHeader;
  final List<SettingsSection> sections;
  final List<Widget> Function(SettingsSection) content;
  final String? Function(SettingsSection) summary;

  @override
  State<SettingsHierarchy> createState() => SettingsHierarchyState();
}

class SettingsHierarchyState extends State<SettingsHierarchy> {
  SettingsSection? selected;
  final search = TextEditingController();
  bool searching = false;
  String query = '';

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  bool backToMenu() {
    if (selected != null) {
      setState(() => selected = null);
    } else if (searching) {
      setState(() {
        searching = false;
        search.clear();
        query = '';
      });
    } else {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.sections.contains(selected) ? selected : null;
    final colors = Theme.of(context).colorScheme;
    const groups = [
      [
        SettingsSection.profile,
        SettingsSection.appearance,
        SettingsSection.privacy,
        SettingsSection.notifications,
        SettingsSection.storage,
      ],
      [
        SettingsSection.devices,
        SettingsSection.language,
        SettingsSection.advanced,
      ],
    ];
    const tints = {
      SettingsSection.profile: Color(0xff1679c5),
      SettingsSection.notifications: Color(0xffbc405c),
      SettingsSection.privacy: Color(0xff318251),
      SettingsSection.devices: Color(0xff168190),
      SettingsSection.storage: Color(0xff526bc2),
      SettingsSection.appearance: Color(0xffab601b),
      SettingsSection.language: Color(0xff3976ad),
      SettingsSection.advanced: Color(0xff7458a6),
    };
    String label(SettingsSection section) =>
        widget.russian ? section.ru : section.en;
    String menuLabel(SettingsSection section) => switch (section) {
      SettingsSection.privacy =>
        widget.russian ? 'Конфиденциальность' : 'Privacy',
      SettingsSection.profile => widget.russian ? 'Аккаунт' : 'Account',
      _ => label(section),
    };
    bool visible(SettingsSection section) =>
        widget.sections.contains(section) &&
        [
          label(section),
          menuLabel(section),
          widget.summary(section) ?? '',
        ].any((text) => text.toLowerCase().contains(query));
    final title = current == null
        ? (widget.russian ? 'Настройки' : 'Settings')
        : label(current);
    return Material(
      color: colors.brightness == Brightness.dark
          ? colors.surfaceContainerLow
          : colors.surfaceContainerLowest,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            key: ValueKey(current),
            padding: EdgeInsets.fromLTRB(
              10,
              4,
              10,
              MediaQuery.paddingOf(context).bottom + 20,
            ),
            children: [
              if (current != null || widget.profileHeader == null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      if (current != null)
                        BackButton(onPressed: backToMenu)
                      else
                        const SizedBox(width: 12),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            title,
                            textAlign: current == null
                                ? TextAlign.center
                                : TextAlign.start,
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (current == null) ...[
                if (widget.profileHeader != null)
                  if (searching)
                    Row(
                      children: [
                        BackButton(onPressed: backToMenu),
                        Expanded(
                          child: TextField(
                            controller: search,
                            autofocus: true,
                            decoration: InputDecoration(
                              hintText: widget.russian
                                  ? 'Поиск по настройкам'
                                  : 'Search settings',
                              filled: false,
                              border: InputBorder.none,
                            ),
                            onChanged: (value) => setState(
                              () => query = value.trim().toLowerCase(),
                            ),
                          ),
                        ),
                      ],
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.fromLTRB(2, 8, 2, 12),
                      child: Stack(
                        children: [
                          Semantics(
                            header: true,
                            label: title,
                            child: widget.profileHeader,
                          ),
                          PositionedDirectional(
                            top: 0,
                            end: 0,
                            child: IconButton.filledTonal(
                              tooltip: widget.russian
                                  ? 'Поиск по настройкам'
                                  : 'Search settings',
                              icon: const Icon(Icons.search_rounded),
                              onPressed: () => setState(() => searching = true),
                            ),
                          ),
                        ],
                      ),
                    ),
                if (searching && !widget.sections.any(visible))
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.russian
                          ? 'Настроек не найдено'
                          : 'No matching settings',
                      textAlign: TextAlign.center,
                    ),
                  ),
                for (final group in groups)
                  if (group.any(visible))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        margin: EdgeInsets.zero,
                        elevation: 0,
                        color: colors.brightness == Brightness.dark
                            ? colors.surface
                            : colors.surfaceContainerLow,
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (final section in group.where(visible))
                              ListTile(
                                minTileHeight: 56,
                                minVerticalPadding: 5,
                                horizontalTitleGap: 12,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                titleTextStyle: Theme.of(context)
                                    .textTheme
                                    .bodyLarge
                                    ?.copyWith(
                                      color: colors.onSurface,
                                      fontWeight: FontWeight.w500,
                                    ),
                                subtitleTextStyle: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: colors.onSurfaceVariant),
                                leading: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: tints[section],
                                    borderRadius: BorderRadius.circular(9),
                                  ),
                                  child: SizedBox.square(
                                    dimension: 29,
                                    child: Icon(
                                      section.icon,
                                      size: 19,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                title: Text(menuLabel(section)),
                                subtitle: switch (widget.summary(section)) {
                                  final String value => Text(value),
                                  null => null,
                                },
                                onTap: () => setState(() => selected = section),
                              ),
                          ],
                        ),
                      ),
                    ),
              ] else
                ...widget.content(current),
            ],
          ),
        ),
      ),
    );
  }
}

class ProfileStorageSize extends StatefulWidget {
  const ProfileStorageSize({
    super.key,
    required this.path,
    required this.russian,
  });
  final String path;
  final bool russian;
  @override
  State<ProfileStorageSize> createState() => _ProfileStorageSizeState();
}

class _ProfileStorageSizeState extends State<ProfileStorageSize> {
  late final bytes = File(widget.path).length();
  @override
  Widget build(BuildContext context) => FutureBuilder<int>(
    future: bytes,
    builder: (_, snapshot) => ListTile(
      title: Text(
        widget.russian
            ? 'Файл зашифрованного профиля'
            : 'Encrypted profile file',
      ),
      subtitle: Text(
        snapshot.hasData
            ? '${snapshot.data} ${widget.russian ? 'байт' : 'bytes'}'
            : snapshot.hasError
            ? (widget.russian ? 'Размер недоступен' : 'Size unavailable')
            : (widget.russian ? 'Подсчёт…' : 'Calculating…'),
      ),
    ),
  );
}
