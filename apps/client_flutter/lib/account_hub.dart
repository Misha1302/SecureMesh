import 'account_username.dart';
import 'chat_folders.dart';
import 'display_name.dart';
import 'identity_comparison.dart';
import 'identity_qr.dart'
    show EnrollmentQr, scanEnrollmentCode, scanProfileCode;
import 'chat_preview.dart';
import 'contact_profile.dart';
import 'contact_blocks.dart';
import 'attachment_transfer.dart';
import 'conversation_media.dart';
import 'profile_photo.dart';
import 'profile_text.dart';
import 'notification_preferences.dart';
import 'public_channels.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'local_client.dart';
import 'linked_roster.dart';
import 'roster_reconciliation.dart';
import 'transport.dart';

typedef LocalCrypto = Future<Map<String, dynamic>> Function(
  String op, [
  Map<String, dynamic> args,
]);

class AccountHub extends StatefulWidget {
  const AccountHub({
    super.key,
    required this.profile,
    required this.crypto,
    required this.api,
    required this.saveProfile,
    this.saveChanges,
    this.mediaAttachments,
    this.onMute,
    required this.openChat,
    this.channelApi,
    this.rosterRequest,
    this.establishRequest,
    this.onDirectory,
    this.onUnreadChats,
    this.onShowContacts,
    this.russian = true,
    this.contactsOnly = false,
    this.desktopPane = false,
  });
  final Map<String, dynamic> profile;
  final DisplayNameApi? channelApi;
  final LocalCrypto crypto;
  final Future<void> Function(String group, bool muted)? onMute;
  final ValueChanged<List<dynamic>>? onDirectory;
  final ValueChanged<int>? onUnreadChats;
  final VoidCallback? onShowContacts;
  final PrivateAttachments Function(String group)? mediaAttachments;
  final HttpsRequest api;
  final RosterRequest? rosterRequest;
  final Future<dynamic> Function(Map<String, dynamic>)? establishRequest;
  final Future<void> Function(Map<String, dynamic>) saveProfile;
  final Future<void> Function(
    Map<String, dynamic> changes,
    Set<String> removed,
  )?
  saveChanges;
  final Future<void> Function(String, String, String, String) openChat;
  final bool russian;
  final bool contactsOnly, desktopPane;
  @override
  State<AccountHub> createState() => _AccountHubState();
}

enum _InboxPage { chats, search, compose, devices }

class _AccountHubState extends State<AccountHub> {
  late Map<String, dynamic> account;
  final chatSearch = TextEditingController();
  final username = TextEditingController(),
      enrollmentId = TextEditingController();
  List<dynamic> requests = [], welcomes = [], chats = [], rosterWelcomes = [];
  Map<String, dynamic>? certificate;
  String? actionError, refreshError;
  String? get error => actionError ?? refreshError;
  String chatQuery = '';
  Map<String, ChatPreview> previews = {};
  String? selectedFolder;
  bool archiveOpen = false, unreadOnly = false;
  ChatFolderMap get folders => readChatFolders(account['chatFolders']);

  Future<void> chooseFolders(String id) async {
    final value = await showDialog<ChatFolderMap>(
      context: context,
      builder: (_) => ChatFolderPicker(folders, id, tr),
    );
    if (!mounted || value == null) return;
    await save({...account, 'chatFolders': value});
    if (!value.containsKey(selectedFolder)) selectedFolder = null;
  }

  _InboxPage page = _InboxPage.chats;
  bool get composing => page == _InboxPage.compose;
  bool get deviceTools => page == _InboxPage.devices;
  bool get searching => page == _InboxPage.search;
  bool get filtering =>
      searching || (widget.desktopPane && chatQuery.isNotEmpty);
  LocalHistoryEntry? inboxPage;

  void openInboxPage(_InboxPage next, {String? recipient}) {
    if (recipient != null && searching) inboxPage?.remove();
    if (inboxPage != null) return;
    final previous = username.value;
    if (recipient != null) {
      username.value = TextEditingValue(
        text: recipient,
        selection: TextSelection.collapsed(offset: recipient.length),
      );
    }
    selectionEntry?.remove();
    final entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () {
        inboxPage = null;
        if (!mounted || page == _InboxPage.chats) return;
        if (recipient != null && username.text == recipient) {
          username.value = previous;
        }
        final clear = searching || !widget.desktopPane;
        if (clear) chatSearch.clear();
        setState(() {
          page = _InboxPage.chats;
          if (clear) chatQuery = '';
        });
      },
    );
    ModalRoute.of(context)!.addLocalHistoryEntry(entry);
    setState(() {
      inboxPage = entry;
      page = next;
    });
  }

  final selectedChats = <String>{};
  LocalHistoryEntry? selectionEntry;

  void toggleSelection(String id) {
    if (selectedChats.length == 1 && selectedChats.contains(id)) {
      selectionEntry?.remove();
      return;
    }
    if (selectionEntry == null) {
      final entry = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          selectionEntry = null;
          if (mounted && selectedChats.isNotEmpty) {
            setState(selectedChats.clear);
          }
        },
      );
      ModalRoute.of(context)!.addLocalHistoryEntry(entry);
      selectionEntry = entry;
    }
    setState(() {
      if (!selectedChats.remove(id)) selectedChats.add(id);
    });
  }

  Future<void> organizeSelected(String field) async {
    final current = ids(field);
    if (selectedChats.every(current.contains)) {
      current.removeAll(selectedChats);
    } else {
      current.addAll(selectedChats);
    }
    await save({...account, field: current.toList()});
    if (mounted) selectionEntry?.remove();
  }

  bool channelsOpen = false;
  Set<String> ids(String field) =>
      (account[field] as List? ?? const []).whereType<String>().toSet();

  Future<void> toggleChat(String field, String id) async {
    final values = ids(field);
    if (!values.remove(id)) values.add(id);
    await save({...account, field: values.toList()});
  }

  List<dynamic> visibleChats() {
    final pinned = ids('pinnedChats');
    final archived = ids('archivedChats');
    final members = folders[selectedFolder]?.toSet();
    final matches = chats.where(
      (chat) =>
          archived.contains(chat['id']) == archiveOpen &&
          (archiveOpen ||
              !unreadOnly ||
              (previews[chat['id']]?.unread ?? 0) > 0) &&
          (archiveOpen || members == null || members.contains(chat['id'])) &&
          ((chat['peerName'] as String).toLowerCase().contains(chatQuery) ||
              (peerDisplayName(chat['peerDisplayName']) ?? '')
                  .toLowerCase()
                  .contains(chatQuery)),
    );
    final result = matches.toList();
    final positions = {
      for (final (index, chat) in result.indexed) chat['id']: index,
    };
    result.sort((a, b) {
      final firstPinned = pinned.contains(a['id']);
      final secondPinned = pinned.contains(b['id']);
      if (firstPinned != secondPinned) return firstPinned ? -1 : 1;
      final order = (previews[b['id']]?.timeMs ?? 0).compareTo(
        previews[a['id']]?.timeMs ?? 0,
      );
      return order != 0
          ? order
          : positions[a['id']]!.compareTo(positions[b['id']]!);
    });
    return result;
  }

  void clearChatSearch() {
    chatSearch.clear();
    setState(() => chatQuery = '');
  }

  KeyEventResult handleSearchKey(FocusNode _, KeyEvent event) {
    const escape = SingleActivator(
      LogicalKeyboardKey.escape,
      includeRepeats: false,
    );
    final value = chatSearch.value;
    if (!escape.accepts(event, HardwareKeyboard.instance) ||
        value.text.isEmpty ||
        (value.composing.isValid && !value.composing.isCollapsed)) {
      return KeyEventResult.ignored;
    }
    clearChatSearch();
    return KeyEventResult.handled;
  }

  Iterable<MapEntry<dynamic, dynamic>> get offlineChats {
    final saved = account['verifiedChats'] as Map?;
    if (!trusted || saved == null) {
      return const [];
    }
    final live = chats.map((c) => c['id']).toSet();
    return saved.entries.where(
      (e) =>
          e.key is String &&
          e.value is Map &&
          e.value['device'] is String &&
          e.value['key'] is String &&
          !live.contains(e.key),
    );
  }

  Iterable<MapEntry<dynamic, dynamic>> get localOnly {
    final members = folders[selectedFolder]?.toSet();
    final archived = ids('archivedChats');
    return offlineChats.where(
      (item) =>
          (archiveOpen || !unreadOnly) &&
          (archiveOpen || members == null || members.contains(item.key)) &&
          archived.contains(item.key) == archiveOpen &&
          (item.value['name']?.toString() ?? '').toLowerCase().contains(
            chatQuery,
          ),
    );
  }

  final Set<String> locallyBlockedAvatars = {};
  int trustRevision = 0;
  bool directoryLoaded = false;
  bool working = false, fetching = false, trusted = false;
  bool get blocked => working || fetching;
  Timer? timer;
  String tr(String a, String b) => widget.russian ? a : b;
  @override
  void initState() {
    super.initState();
    account = {...widget.profile};
    trusted =
        account['trustState'] == 'DEVICE_TRUSTED' &&
        account['requiresEnrollment'] != true;
    unawaited(refresh());
    timer = Timer.periodic(
      const Duration(seconds: 8),
      (_) => unawaited(refresh()),
    );
  }

  @override
  void didUpdateWidget(AccountHub oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.desktopPane && !widget.desktopPane && !searching) {
      chatSearch.clear();
      chatQuery = '';
    }
    // Keep fields changed by the shell, including active chat and refreshed
    // credentials, even when the running directory request began earlier.
    for (final entry in widget.profile.entries) {
      if (!oldWidget.profile.containsKey(entry.key) ||
          oldWidget.profile[entry.key] != entry.value) {
        account[entry.key] = entry.value;
      }
    }
    for (final key in oldWidget.profile.keys) {
      if (!widget.profile.containsKey(key)) account.remove(key);
    }
    final trustChanged = const [
      'trustState',
      'requiresEnrollment',
      'enrollmentVerified',
    ].any((key) => oldWidget.profile[key] != widget.profile[key]);
    if (trustChanged &&
        (account['trustState'] != 'DEVICE_TRUSTED' ||
            (account['requiresEnrollment'] == true &&
                account['enrollmentVerified'] != true))) {
      trustRevision++;
      trusted = false;
      previews = {};
      certificate = null;
    }
  }

  @override
  void dispose() {
    page = _InboxPage.chats;
    selectedChats.clear();
    selectionEntry?.remove();
    inboxPage?.remove();
    timer?.cancel();
    chatSearch.dispose();
    username.dispose();
    enrollmentId.dispose();
    super.dispose();
  }

  Future<void> save(Map<String, dynamic> value) async {
    if (!mounted) return;
    final revision = trustRevision;
    final changes = <String, dynamic>{
      for (final entry in value.entries)
        if (!account.containsKey(entry.key) ||
            account[entry.key] != entry.value)
          entry.key: entry.value,
    };
    final removed = account.keys
        .where((key) => !value.containsKey(key))
        .toSet();
    if (changes.isEmpty && removed.isEmpty) return;
    if (widget.saveChanges case final persist?) {
      await persist(changes, removed);
    } else {
      await widget.saveProfile(
        {...account, ...changes}
          ..removeWhere((key, _) => removed.contains(key)),
      );
    }
    if (!mounted || revision != trustRevision) return;
    account = {...account, ...changes}
      ..removeWhere((key, _) => removed.contains(key));
  }

  bool locallyKnownIdentity(Map chat) {
    final entry = (account['verifiedChats'] as Map?)?[chat['id']];
    return entry is Map &&
        entry['key'] is String &&
        entry['device'] is String &&
        entry['key'] == chat['peerKey'] &&
        entry['device'] == chat['peerDevice'] &&
        entry['name'] == chat['peerName'];
  }

  Future<Map<String, ChatPreview>> localPreviews(List<dynamic> existing) async {
    final identities = existing
        .whereType<Map>()
        .where(locallyKnownIdentity)
        .toList();
    if (identities.isEmpty) return {};
    try {
      final result = await widget.crypto('conversation_previews');
      final rows = result['previews'];
      if (rows is! Map) return {};
      return {
        for (final chat in identities)
          chat['id'] as String: ?ChatPreview.read(rows[chat['id']]),
      };
    } catch (_) {
      // Older cores can still open conversations without directory previews.
      return {};
    }
  }

  Future<void> refresh() async {
    if (fetching || working || !mounted) return;
    final revision = trustRevision;
    setState(() => fetching = true);
    try {
      final me = await widget.api('/v1/users/me') as Map;
      if (!mounted || trustRevision != revision) return;
      final canUse =
          me['trustState'] == 'DEVICE_TRUSTED' &&
          (account['requiresEnrollment'] != true ||
              account['enrollmentVerified'] == true);
      if (!canUse && mounted) {
        widget.onUnreadChats?.call(0);
        selectionEntry?.remove();
        inboxPage?.remove();
        setState(() {
          trusted = false;
          chatSearch.clear();
          chatQuery = '';
          previews = {};
        });
      }
      await save({
        ...account,
        'userId': me['userId'],
        'trustState': me['trustState'],
      });
      if (!mounted || trustRevision != revision) return;
      if (canUse) {
        final incoming = await widget.api('/v1/chat-requests') as List;
        final pending = await widget.api('/v1/crypto/welcomes') as List;
        final existing = await widget.api('/v1/conversations') as List;
        final linked = await widget.api('/v1/roster/welcomes') as List;
        final summaries = widget.contactsOnly
            ? <String, ChatPreview>{}
            : await localPreviews(existing);
        if (mounted && trustRevision == revision) {
          if (selectedChats.isNotEmpty) {
            final live = existing.whereType<Map>().map((c) => c['id']).toSet();
            selectedChats.retainAll(live);
            if (selectedChats.isEmpty) selectionEntry?.remove();
          }
          setState(() {
            previews = summaries;
            requests = incoming;
            welcomes = pending;
            rosterWelcomes = linked;
            chats = existing;
            locallyBlockedAvatars.clear();
            directoryLoaded = true;
            trusted = true;
            refreshError = null;
          });
          if (!widget.contactsOnly) {
            final archived = ids('archivedChats');
            widget.onUnreadChats?.call(
              summaries.entries
                  .where((e) => e.value.unread > 0 && !archived.contains(e.key))
                  .length,
            );
          }
          widget.onDirectory?.call(existing);
        }
      } else {
        Map<String, dynamic>? grant;
        if (account['enrollmentId'] != null) {
          grant = await widget.api(
            '/v1/devices/enrollment/${account['enrollmentId']}',
          ) as Map<String, dynamic>;
        }
        if (mounted && trustRevision == revision) {
          setState(() {
            trusted = false;
            previews = {};
            certificate = grant;
            refreshError = null;
          });
        }
      }
    } catch (failure) {
      if (mounted && trustRevision == revision) {
        setState(() {
          if (!trusted) certificate = null;
          refreshError =
              failure is ApiFailure && failure.code == 'ENROLLMENT_NOT_FOUND'
              ? tr(
                  'Заявка недоступна. Создайте новую и повторите подключение.',
                  'Request unavailable. Create another request and try again.',
                )
              : tr(
                  'Не удалось обновить аккаунт. Проверьте соединение и повторите.',
                  'Could not refresh your account. Check the connection and retry.',
                );
        });
      }
    } finally {
      if (mounted) setState(() => fetching = false);
    }
  }

  Future<void> action(Future<void> Function() run) async {
    if (blocked) return;
    setState(() {
      working = true;
      actionError = null;
    });
    try {
      await run();
    } catch (failure) {
      if (mounted) {
        setState(
          () => actionError =
              failure is ApiFailure &&
                  const {
                    'ACTIVATION_NOT_AVAILABLE',
                    'ENROLLMENT_NOT_FOUND',
                    'ENROLLMENT_NOT_PENDING',
                  }.contains(failure.code)
              ? tr(
                  'Заявка недоступна. Создайте новую на подключаемом устройстве.',
                  'Request unavailable. Create another request on the new device.',
                )
              : failure is ApiFailure && failure.code == 'NO_FRESH_KEYPACKAGE'
              ? tr(
                  'Устройство собеседника ещё не готово начать защищённый чат. Попросите собеседника открыть приложение и повторите попытку.',
                  'Your contact’s device is still getting ready for this chat. Ask them to open the app, then try again.',
                )
              : failure is ApiFailure &&
                    failure.code == 'KEYPACKAGE_LEASE_EXPIRED'
              ? tr(
                  'Время подключения истекло. Попросите собеседника отправить новый запрос.',
                  'The connection window expired. Ask your contact to send a new request.',
                )
              : failure is ApiFailure &&
                    failure.code == 'ROSTER_POSITION_CONFLICT'
              ? tr(
                  'Пока вы подтверждали изменение, чат обновился. Откройте переписку и повторите изменение списка устройств.',
                  'The chat changed during confirmation. Open the conversation, then try updating its devices again.',
                )
              : failure is ApiFailure && failure.code == 'CONTACT_REQUEST_LIMIT'
              ? tr(
                  'Достигнут суточный лимит запросов этому пользователю.',
                  'Daily request limit for this contact reached.',
                )
              : rosterFailureText(failure, tr) ??
                    tr(
                      'Действие не завершено. Проверьте сеть и ключи, затем повторите.',
                      'The action did not complete. Check the connection and device keys, then retry.',
                    ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => working = false);
        unawaited(refresh());
      }
    }
  }

  Future<ContactKeyState> contactKeyState(
    String peer,
    String key, {
    String? group,
    String? name,
  }) async {
    final saved = (account['verifiedChats'] as Map?)?[group] as Map?;
    final pin = await widget.crypto('peer_key_status', {
      'identity': peer,
      'public_key': key,
    });
    final status = pin['status'];
    if (status == 'changed' ||
        (saved != null && (saved['device'] != peer || saved['key'] != key))) {
      return ContactKeyState.changed;
    }
    if (status == 'matches' && saved != null && saved['name'] == name) {
      return ContactKeyState.verified;
    }
    if (status != 'unknown' && status != 'matches') {
      throw StateError('UNKNOWN_PEER_KEY_STATUS');
    }
    return ContactKeyState.unverified;
  }

  Future<bool> compare(
    String peer,
    String key, {
    String? group,
    String? name,
    bool pinAfterConfirmation = true,
    bool recheck = false,
    bool linking = false,
  }) async {
    final revision = trustRevision;
    final keyState = await contactKeyState(peer, key, group: group, name: name);
    if (!mounted) return false;
    if (keyState == ContactKeyState.changed) {
      setState(
        () => actionError = linking
            ? tr(
                'Ключ устройства изменился. Подключение остановлено.',
                'Device key changed. Linking stopped.',
              )
            : tr(
                'Ключ или устройство собеседника изменились. Чат заблокирован. Свяжитесь с собеседником другим способом.',
                'Your contact’s key or device changed. This chat is blocked. Contact them through another channel.',
              ),
      );
      return false;
    }
    if (!recheck && keyState == ContactKeyState.verified) return true;
    final own = await widget.crypto('identity');
    if (!mounted) return false;
    if (!await compareDeviceKey(
          context,
          own['public_key'] as String,
          key,
          tr,
          linking: linking,
        ) ||
        !mounted ||
        revision != trustRevision) {
      return false;
    }
    if (pinAfterConfirmation) {
      await widget.crypto('pin', {
        'identity': peer,
        'public_key': key,
        'confirmed': true,
      });
    }
    return true;
  }

  Future<void> invite() async {
    final name = accountUsername(username.text, allowAt: true);
    if (name == null) {
      setState(
        () => actionError = tr(
          'Введите от 3 до 32 символов. Подойдут латинские буквы, цифры и знак _.',
          'Use 3–32 Latin letters, digits or underscores.',
        ),
      );
      return;
    }
    final pending = Map<String, dynamic>.from(
      account['outgoingRequest'] as Map? ?? {},
    );
    final retry = pending['username'] == name;
    if (retry && pending['recipientAccountId'] == null) {
      await save({...account}..remove('outgoingRequest'));
      if (mounted) {
        setState(
          () => actionError = tr(
            'Старый запрос не привязан к аккаунту. Проверьте имя и отправьте новый запрос.',
            'The old request has no account binding. Check the username and send a new request.',
          ),
        );
      }
      return;
    }
    final id = retry ? pending['id'] as String : newUuid();
    final recipient = retry
        ? pending['recipientAccountId'] as String
        : (await widget.api(
                '/v1/chat-requests/resolve',
                data: {'username': name},
              ) as Map)['recipientAccountId']
              as String;
    if (!mounted) return;
    await save({
      ...account,
      'outgoingRequest': {
        'username': name,
        'id': id,
        'recipientAccountId': recipient,
      },
    });
    await widget.api(
      '/v1/chat-requests',
      data: {'id': id, 'recipientAccountId': recipient},
    );
    await save({...account}..remove('outgoingRequest'));
    if (!mounted) return;
    username.clear();
    if (composing) {
      inboxPage?.remove();
      if (widget.desktopPane) clearChatSearch();
      if (!widget.contactsOnly) {
        setState(() {
          selectedFolder = null;
          unreadOnly = false;
          archiveOpen = false;
        });
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Запрос отправлен', 'Request sent'))),
      );
    }
  }

  Future<void> accept(Map request) async {
    final peer = request['senderDevice'] as String,
        key = request['senderKey'] as String;
    if (!await compare(peer, key)) return;
    await recordConsent(
      request['id'] as String,
      peer,
      key,
      request['username'] as String,
    );
    final invitation = request['id'] as String;
    final package = await widget.crypto('directory_consent_package', {
      'invitation': invitation,
    });
    Future<void> publish(Map<String, dynamic> offer) async {
      await widget.api(
        '/v1/crypto/keypackages',
        data: {'payload': offer['keypackage'], 'invitationId': invitation},
      );
    }

    try {
      await publish(package);
    } on ApiFailure catch (failure) {
      if (failure.code != 'KEYPACKAGE_UNAVAILABLE' &&
          failure.code != 'INVALID_KEYPACKAGE') {
        rethrow;
      }
      final replacement = await widget.crypto('directory_consent_package', {
        'invitation': invitation,
        'replace': package['keypackage'],
      });
      await publish(replacement);
    }
    await widget.api('/v1/chat-requests/${request['id']}/accept', data: {});
  }

  Future<void> create(Map request) async {
    final establish = widget.establishRequest;
    if (establish == null) throw StateError('ESTABLISH_HANDOFF_REQUIRED');
    final currentTrust = trustRevision;
    final peer = request['recipientDevice'] as String,
        key = request['recipientKey'] as String;
    if (!await compare(peer, key)) return;
    if (!mounted || trustRevision != currentTrust) return;
    final leases = Map<String, dynamic>.from(
      account['pendingLeases'] as Map? ?? {},
    );
    final invitation = request['id'] as String;
    leases[invitation] ??= newUuid();
    await save({...account, 'pendingLeases': leases});
    final existing = await widget.crypto('directory_pending', {
      'invitation': invitation,
    });
    Map<String, dynamic> prepared;
    if (existing['prepared'] == true) {
      prepared = Map<String, dynamic>.from(existing['request'] as Map);
    } else {
      final package = await widget.api(
        '/v1/crypto/keypackages/lease',
        data: {'invitationId': invitation, 'requestId': leases[invitation]},
      ) as Map;
      prepared = await widget.crypto('directory_prepare', {
        'invitation': invitation,
        'lease': leases[invitation],
        'recipient': peer,
        'reference': package['reference'],
        'keypackage': package['keypackage'],
      });
    }
    if (!mounted || trustRevision != currentTrust) return;
    await establish(prepared);
    if (!mounted || trustRevision != currentTrust) return;
    await widget.openChat(
      prepared['id'] as String,
      peer,
      request['username'] as String,
      key,
    );
  }

  Future<void> recordConsent(
    String invitation,
    String peer,
    String key,
    String name,
  ) async {
    await widget.crypto('directory_consent', {
      'invitation': invitation,
      'sender': peer,
      'senderKey': key,
      'username': name,
      'confirmed': true,
    });
  }

  void blockWelcome() {
    if (mounted) {
      setState(
        () => actionError = tr(
          'Чат заблокирован. Не удалось подтвердить запрос на этом устройстве. Попросите собеседника прислать новый запрос.',
          'Chat blocked. This device could not confirm the invitation. Ask your contact to send a new request.',
        ),
      );
    }
  }

  Future<void> join(Map welcome) async {
    final peer = welcome['sender'] as String,
        key = welcome['senderKey'] as String;
    final id = welcome['invitation'] as String;
    final row = requests.where((r) => r['id'] == id).firstOrNull;
    if (row != null &&
        (row['outgoing'] != false ||
            row['accepted'] != true ||
            row['senderDevice'] != peer ||
            row['senderKey'] != key ||
            row['recipientDevice'] != welcome['recipient'])) {
      blockWelcome();
      return;
    }
    final receipt = await widget.crypto('directory_consent_status', {
      'invitation': id,
    });
    if (receipt['accepted'] != true) {
      // Older profiles lack a local receipt. Resolve this single request even
      // when the bounded inbox page no longer includes it.
      final Map details;
      try {
        details = await widget.api('/v1/chat-requests/$id') as Map;
      } catch (_) {
        blockWelcome();
        return;
      }
      final own = await widget.crypto('identity');
      if (details['id'] != id ||
          details['senderDevice'] != peer ||
          details['senderKey'] != key ||
          details['recipientDevice'] != own['identity'] ||
          own['identity'] != welcome['recipient'] ||
          details['recipientKey'] != own['public_key']) {
        blockWelcome();
        return;
      }
      if (!mounted) return;
      final label = row?['username'] as String? ?? peer;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            tr(
              'Повторно принять приглашение?',
              'Accept this invitation again?',
            ),
          ),
          content: Text(
            tr(
              'На устройстве нет сохранённого согласия. Сверьте код с собеседником перед принятием запроса от $label.',
              'This device has no saved consent. Verify the device code with your contact before accepting the request from $label.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Отмена', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Сверить код', 'Verify code')),
            ),
          ],
        ),
      );
      if (confirmed != true || !await compare(peer, key, recheck: true)) return;
      await recordConsent(id, peer, key, row?['username'] as String? ?? '');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                'Приглашение принято. Нажмите на чат, чтобы открыть его.',
                'Invitation accepted. Tap the conversation to open it.',
              ),
            ),
          ),
        );
      }
      return;
    }
    if (receipt['sender'] != peer ||
        receipt['senderKey'] != key ||
        (receipt['group'] != null && receipt['group'] != welcome['group'])) {
      blockWelcome();
      return;
    }
    await widget.crypto('directory_join', {
      for (final field in [
        'sender',
        'recipient',
        'invitation',
        'group',
        'lease',
        'reference',
        'welcome',
        'signature',
      ])
        field: welcome[field],
    });
    await widget.api('/v1/crypto/welcomes/${welcome['group']}/ack', data: {});
    final name = receipt['username'] as String;
    await widget.openChat(
      welcome['group'] as String,
      peer,
      name.isEmpty ? tr('Собеседник', 'Contact') : name,
      key,
    );
  }

  Widget localKeyButton({bool compact = false}) => TextButton.icon(
    icon: const Icon(Icons.key),
    label: Text(
      compact
          ? tr('Мой код', 'My code')
          : tr('Показать ключ этого устройства', 'Show this device’s key'),
    ),
    onPressed: blocked
        ? null
        : () => action(() async {
            final identity = await widget.crypto('identity');
            if (!mounted) return;
            final code = deviceFingerprint(identity['public_key'] as String);
            if (code == null) throw StateError('Invalid device key');
            await showOwnDeviceCode(context, code, tr);
          }),
  );

  EnrollmentQr? _requestCode() {
    final endpoint = account['endpoint'];
    final id = account['enrollmentId'];
    if (endpoint is! String || id is! String) return null;
    try {
      return EnrollmentQr(endpoint, id);
    } on FormatException {
      return null; // Legacy profiles can still copy the request identifier.
    }
  }

  Future<void> scanRequest(String endpoint) async {
    final revision = trustRevision;
    try {
      final id = await scanEnrollmentCode(context, tr, endpoint);
      if (!mounted ||
          !trusted ||
          !deviceTools ||
          revision != trustRevision ||
          account['endpoint'] != endpoint ||
          id == null) {
        return;
      }
      enrollmentId.text = id;
      setState(() => actionError = null);
    } catch (_) {
      if (mounted && deviceTools && revision == trustRevision) {
        setState(
          () => actionError = tr(
            'Не удалось прочитать заявку. Проверьте сервер или введите номер вручную.',
            'Could not read the request. Check the server or enter the identifier manually.',
          ),
        );
      }
    }
  }

  Future<void> startEnrollment() async {
    certificate = null;
    final request = await widget.api('/v1/devices/enrollment', data: {}) as Map;
    final proof = await widget.crypto('enrollment_proof', {
      'payload': request['payload'],
      'account': account['userId'],
    });
    await widget.api(
      '/v1/devices/enrollment/${request['id']}/proof',
      data: {'signature': proof['signature']},
    );
    await save({
      ...account,
      'enrollmentId': request['id'],
      'requiresEnrollment': true,
      'enrollmentVerified': false,
    });
  }

  Future<void> approveDevice() async {
    final id = enrollmentId.text.trim().toLowerCase();
    try {
      uuidBytes(id);
    } on FormatException {
      setState(
        () => actionError = tr(
          'Введите номер заявки с нового устройства.',
          'Enter the request identifier from your new device.',
        ),
      );
      return;
    }
    final request = await widget.api('/v1/devices/enrollment/$id') as Map;
    final parts = utf8
        .decode(base64Decode(request['payload'] as String))
        .split('\n');
    // enrollment_approve verifies the signed request and commits the pin.
    if (parts.length != 8 || parts[4] != id || request['id'] != id) {
      throw StateError('ENROLLMENT_REQUEST_MISMATCH');
    }
    if (!mounted ||
        !trusted ||
        !await compare(
          parts[2],
          parts[3],
          pinAfterConfirmation: false,
          linking: true,
        )) {
      return;
    }
    final signed = await widget.crypto('enrollment_approve', {
      'payload': request['payload'],
      'account': account['userId'],
      'candidate_signature': request['candidateSignature'],
      'confirmed': true,
    });
    if (request['approved'] != true) {
      try {
        await widget.api(
          '/v1/devices/enrollment/$id/approve',
          data: {'signature': signed['signature']},
        );
      } on ApiFailure catch (failure) {
        if (failure.status != 409) rethrow;
        final latest = await widget.api('/v1/devices/enrollment/$id') as Map;
        if (latest['grantSignature'] != signed['signature'] ||
            latest['approverId'] != signed['approver']) {
          rethrow;
        }
      }
    } else if (request['grantSignature'] != signed['signature'] ||
        request['approverId'] != signed['approver']) {
      throw StateError('ENROLLMENT_GRANT_CHANGED');
    }
    if (!mounted) return;
    enrollmentId.clear();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          tr(
            'Заявка подтверждена. Завершите подключение на новом устройстве.',
            'Request approved. Finish linking on the new device.',
          ),
        ),
      ),
    );
  }

  Future<void> acceptGrant() async {
    final grant = certificate!;
    if (grant['id'] != account['enrollmentId']) {
      throw StateError('ENROLLMENT_REQUEST_MISMATCH');
    }
    if (!await compare(
      grant['approverId'] as String,
      grant['approverKey'] as String,
      linking: true,
    )) {
      return;
    }
    final accepted = await widget.crypto('enrollment_accept', {
      'payload': grant['payload'],
      'account': account['userId'],
      'candidate_signature': grant['candidateSignature'],
      'approver': grant['approverId'],
      'grant_signature': grant['grantSignature'],
    });
    await widget.api(
      '/v1/devices/enrollment/${grant['id']}/activate',
      data: {'signature': accepted['activation_signature']},
    );
    await save({
      ...account,
      'enrollmentVerified': true,
      'requiresEnrollment': false,
    });
  }

  Future<void> publishLinkedPackage() async {
    final package = await widget.crypto('keypackage');
    await widget.api(
      '/v1/crypto/keypackages',
      data: {'payload': package['keypackage']},
    );
  }

  Future<void> manageRoster(Map chat, bool adding) async {
    final group = chat['id'] as String;
    final initial = await widget.crypto('roster_pending', {'group': group});
    if (!mounted) return;
    if (initial['reconciliation'] case final Map reservation) {
      await reconcileRevokedRoster(
        group: group,
        reservation: reservation,
        get: (path) => widget.api(path),
        crypto: widget.crypto,
        active: () => mounted,
      );
      if (!mounted) return;
    }
    final state = await widget.crypto('roster_state', {
      'group': group,
      if (!adding) 'forRemoval': true,
    });
    final members = state['members'] as List;
    if (adding && members.length != 2) {
      throw StateError('ONLY_ONE_EXTRA_DEVICE_SUPPORTED');
    }
    final devices = await widget.api('/v1/devices') as List;
    if (!mounted) return;
    final me = account['deviceId'] as String;
    final selected = await chooseRosterDevice(
      context,
      devices: devices,
      members: members.map((m) => m['device'] as String).toSet(),
      own: me,
      adding: adding,
      tr: tr,
    );
    if (selected == null || !mounted) return;
    final device = selected.device;
    final target = device['id'] as String;
    uuidBytes(target);
    final epoch = state['epoch'];
    final actionName = adding ? 'add' : 'remove';
    Map<String, dynamic> cert = {};
    String? key;
    if (adding) {
      final enrollment = selected.enrollment!;
      uuidBytes(enrollment);
      final grant =
          await widget.api('/v1/devices/enrollment/$enrollment') as Map;
      final parts = utf8
          .decode(base64Decode(grant['payload'] as String))
          .split('\n');
      if (parts.length != 8 ||
          parts[1] != account['userId'] ||
          parts[2] != target ||
          parts[4] != enrollment ||
          grant['id'] != enrollment ||
          grant['approverId'] != me ||
          grant['activationSignature'] is! String) {
        throw StateError('ACTIVATED_ENROLLMENT_REQUIRED');
      }
      key = parts[3];
      cert = {
        'account': account['userId'],
        'payload': grant['payload'],
        'candidate_signature': grant['candidateSignature'],
        'grant_signature': grant['grantSignature'],
        'activation_signature': grant['activationSignature'],
      };
    }
    if (!adding) {
      key =
          members.where((m) => m['device'] == target).firstOrNull?['key']
              as String?;
    }
    if (key == null || key != device['publicKey']) {
      throw StateError('DEVICE_KEY_MISMATCH');
    }
    if (!mounted ||
        !await confirmRosterChange(
          context,
          group: group,
          adding: adding,
          chatName: contactName(chat),
          deviceName: rosterDeviceLabel(device, tr),
          description: '$target\n${deviceFingerprint(key) ?? key}',
          tr: tr,
        )) {
      return;
    }
    final args = {
      'group': group,
      'epoch': epoch,
      'device': target,
      'approver': me,
      'action': actionName,
    };
    final pendingState = await widget.crypto('roster_pending', {
      'group': group,
    });
    if (pendingState['reconciliation'] != null) {
      throw StateError('DIFFERENT_PENDING_TRANSITION');
    }
    final pending = pendingState['transition'];
    Map transition;
    if (pending is Map) {
      if (pending['device'] != target || pending['action'] != actionName) {
        throw StateError('DIFFERENT_PENDING_TRANSITION');
      }
      transition = pending;
    } else {
      await widget.crypto('roster_approve', {
        ...args,
        ...cert,
        'confirmed': true,
      });
      final id = newUuid();
      final package = adding
          ? await widget.api(
              '/v1/conversations/$group/roster-packages/$target/$id',
              data: {},
            ) as Map
          : <String, dynamic>{};
      transition = await widget.crypto('roster_stage', {
        ...args,
        'id': id,
        ...Map<String, dynamic>.from(package),
      });
    }
    final Map ack;
    try {
      final submit = widget.rosterRequest;
      if (submit == null) throw StateError('ROSTER_HANDOFF_REQUIRED');
      ack = await submit(Map<String, dynamic>.from(transition)) as Map;
    } on ApiFailure catch (failure) {
      // The server checks its durable idempotency record before the position.
      // An ambiguous network failure must retain the exact staged transition.
      if (failure.status == 409 && failure.code == 'ROSTER_POSITION_CONFLICT') {
        await widget.crypto('roster_rejected', {
          'group': group,
          'id': transition['id'],
          'digest': transition['digest'],
          'epoch_conflict_confirmed': true,
        });
      }
      rethrow;
    }
    await widget.crypto('roster_saved', {
      'group': group,
      'id': transition['id'],
      ...Map<String, dynamic>.from(ack),
    });
  }

  Future<void> joinLinked(Map welcome) async {
    final group = welcome['group'] as String;
    final chat = chats.where((c) => c['id'] == group).firstOrNull;
    if (chat == null) throw StateError('CHAT_NOT_AVAILABLE');
    final peer = chat['peerDevice'] as String;
    final key = chat['peerKey'] as String;
    final approver = welcome['committer'] as String;
    final own = account['deviceId'] as String;
    final expected = [own, approver, peer];
    if (expected.toSet().length != 3 || welcome['device'] != own) {
      throw StateError('ROSTER_NOT_SUPPORTED');
    }
    if (!await compare(
      peer,
      key,
      group: group,
      name: chat['peerName'] as String,
    )) {
      return;
    }
    if (!mounted ||
        !await confirmRosterChange(
          context,
          group: group,
          adding: true,
          chatName: contactName(chat),
          deviceName: tr('Это устройство', 'This device'),
          description:
              '${expected.join('\n')}\n$peer: ${deviceFingerprint(key) ?? key}',
          tr: tr,
        )) {
      return;
    }
    await widget.crypto('roster_join', {
      'transition': welcome,
      'expected_members': expected,
      'confirmed': true,
    });
    // Persist the verified chat before acknowledging its Welcome. Retry is idempotent.
    await save({
      ...account,
      'verifiedChats': {
        ...?account['verifiedChats'] as Map?,
        group: {'device': peer, 'key': key, 'name': chat['peerName']},
      },
    });
    await widget.api(
      '/v1/acks',
      data: {'conversationId': group, 'sequence': welcome['seq']},
    );
    await widget.openChat(group, peer, chat['peerName'] as String, key);
  }

  @override
  Widget build(BuildContext context) {
    final content = channelsOpen && trusted && widget.channelApi != null
        ? SafeArea(
            top: false,
            left: false,
            right: false,
            child: PublicChannels(
              api: widget.channelApi!,
              russian: widget.russian,
              endpoint: account['endpoint'] as String?,
              close: () => setState(() => channelsOpen = false),
            ),
          )
        : _hub(context);
    if (!widget.desktopPane) return content;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _desktopFolders(),
        const VerticalDivider(width: 1),
        Expanded(child: content),
      ],
    );
  }

  bool showAllRequests = false;

  List<Widget> _invitations() {
    final handles = {
      for (final r in requests) r['id']: r['username'] as String,
    };
    final ready = {for (final w in welcomes) w['invitation']};
    bool matches(Object? id) =>
        chatQuery.isEmpty ||
        (handles[id]?.toLowerCase().contains(chatQuery) ?? false);
    final pending = requests
        .whereType<Map>()
        .where(
          (r) =>
              r['established'] != true &&
              !ready.contains(r['id']) &&
              matches(r['id']),
        )
        .toList();
    bool actionable(Map r) =>
        (r['outgoing'] == true) == (r['accepted'] == true);
    final matchingWelcomes = welcomes
        .whereType<Map>()
        .where((w) => matches(w['invitation']))
        .toList();
    final count = pending.length + matchingWelcomes.length;
    if (count == 0) return const [];
    final title = tr('Запросы на чат', 'Chat requests');
    final grouped = count > 1 && !filtering;
    if (grouped && !showAllRequests) {
      final colors = Theme.of(context).colorScheme;
      final String hint;
      if (matchingWelcomes.isNotEmpty) {
        final name = handles[matchingWelcomes.first['invitation']];
        hint = [
          if (name != null) '@$name',
          tr('Проверьте приглашение', 'Check the invitation'),
        ].join(' · ');
      } else {
        final first = pending.firstWhere(
          actionable,
          orElse: () => pending.first,
        );
        final who = '@${first['username']}';
        if (first['outgoing'] == true) {
          hint = first['accepted'] == true
              ? tr(
                  '$who ждёт создания чата',
                  '$who is waiting for you to create the chat',
                )
              : tr('Ждём ответа от $who', 'Waiting for $who to accept');
        } else if (first['accepted'] != true) {
          hint = tr('$who хочет начать чат', '$who wants to chat');
        } else if (first['recipientDevice'] == account['deviceId']) {
          hint = tr(
            'Ждём, пока $who создаст чат',
            'Waiting for $who to create the chat',
          );
        } else {
          hint = tr(
            '$who · Принято на другом устройстве',
            '$who · Accepted on another device',
          );
        }
      }
      return [
        ListTile(
          key: const ValueKey('chat-request-summary'),
          contentPadding: EdgeInsets.zero,
          minTileHeight: 76,
          horizontalTitleGap: 12,
          leading: CircleAvatar(
            radius: 24,
            backgroundColor: colors.primaryContainer,
            foregroundColor: colors.primary,
            child: const Icon(Icons.mail_outline_rounded, size: 23),
          ),
          title: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$title · $count',
                style: const TextStyle(
                  height: 1.25,
                  letterSpacing: 0,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                hint,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.primary,
                  fontSize: 14,
                  fontWeight: FontWeight.w400,
                  height: 1.25,
                  letterSpacing: 0,
                ),
              ),
            ],
          ),
          trailing: const Icon(Icons.chevron_right, size: 20),
          onTap: () => setState(() => showAllRequests = true),
        ),
        const Divider(height: 1),
      ];
    }
    return [
      Row(
        children: [
          if (grouped)
            IconButton(
              tooltip: tr('Свернуть', 'Show fewer'),
              icon: const Icon(Icons.expand_less),
              onPressed: () => setState(() => showAllRequests = false),
            ),
          Expanded(
            child: Text(
              count > 1 ? '$title · $count' : title,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          localKeyButton(compact: true),
        ],
      ),
      for (final w in matchingWelcomes)
        ListTile(
          key: ValueKey('welcome-${w['group']}'),
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.lock_outline),
          title: Text(
            tr('Защищённый чат готов', 'Secure conversation is ready'),
          ),
          subtitle: Text(
            [
              if (handles[w['invitation']] case final String name) '@$name',
              tr(
                'Открыть чат и проверить приглашение',
                'Open chat and check invitation',
              ),
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: blocked ? null : () => action(() => join(w)),
        ),
      for (final r in pending.where(actionable)) _requestTile(r),
      for (final r in pending.where((r) => !actionable(r))) _requestTile(r),
      const Divider(),
    ];
  }

  Widget _requestTile(Map r) {
    final name = r['username'] as String;
    final outgoing = r['outgoing'] == true;
    final accepted = r['accepted'] == true;
    final here = r['recipientDevice'] == account['deviceId'];
    final status = outgoing
        ? accepted
              ? tr(
                  'Запрос принят. Сверьте ключи, чтобы начать переписку.',
                  'Request accepted. Compare keys to start chatting.',
                )
              : tr('Ожидаем согласия', 'Waiting for acceptance')
        : !accepted
        ? tr('Входящий запрос', 'Incoming request')
        : here
        ? tr(
            'Вы приняли запрос. Ждём, пока @$name создаст чат.',
            'Accepted. Waiting for @$name to create the chat.',
          )
        : tr(
            'Запрос принят на другом устройстве.',
            'Accepted on another device.',
          );
    return ListTile(
      key: ValueKey('request-${r['id']}'),
      contentPadding: EdgeInsets.zero,
      title: Text('@$name', maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: accepted, child: Text(status)),
          if (accepted && outgoing) ...[
            const SizedBox(height: 8),
            FilledButton(
              onPressed: blocked ? null : () => action(() => create(r)),
              child: Text(tr('Создать чат', 'Create chat')),
            ),
          ],
        ],
      ),
      trailing: accepted
          ? !outgoing && here
                ? PopupMenuButton<String>(
                    enabled: !blocked,
                    tooltip: tr('Действия с запросом', 'Request options'),
                    onSelected: (_) => action(() => accept(r)),
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'renew',
                        child: Text(
                          tr(
                            'Повторно отправить ключ подключения',
                            'Resend connection key',
                          ),
                        ),
                      ),
                    ],
                  )
                : null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (r['outgoing'] != true)
                  IconButton(
                    tooltip: tr('Принять', 'Accept'),
                    icon: const Icon(Icons.check),
                    onPressed: blocked ? null : () => action(() => accept(r)),
                  ),
                if (r['outgoing'] == false && widget.channelApi != null)
                  IconButton(
                    tooltip: tr('Заблокировать запросы', 'Block invitations'),
                    icon: const Icon(Icons.block),
                    onPressed: blocked
                        ? null
                        : () => action(
                            () => manageContactBlocks(r['username'] as String),
                          ),
                  ),
                IconButton(
                  tooltip: r['outgoing'] == true
                      ? tr('Отменить запрос', 'Cancel request')
                      : tr('Отклонить запрос', 'Decline request'),
                  icon: const Icon(Icons.close),
                  onPressed: blocked
                      ? null
                      : () => action(() async {
                          if (r['outgoing'] == false) {
                            await widget.crypto('directory_withdraw_consent', {
                              'invitation': r['id'],
                            });
                          }
                          await widget.api(
                            '/v1/chat-requests/${r['id']}/dismiss',
                            data: {},
                          );
                        }),
                ),
              ],
            ),
    );
  }

  Widget _hub(BuildContext context) {
    if (trusted && widget.contactsOnly && !composing && !deviceTools) {
      return _contactsPane();
    }
    final visible = trusted && !composing ? visibleChats() : const [];
    final pinned = ids('pinnedChats');
    final archived = ids('archivedChats');
    final archiveCount = {
      for (final c in chats) c['id'],
      for (final entry in offlineChats) entry.key,
    }.where(archived.contains).length;
    final invitations =
        trusted &&
            !composing &&
            selectedChats.isEmpty &&
            (filtering ||
                (!archiveOpen && !unreadOnly && selectedFolder == null))
        ? _invitations()
        : const <Widget>[];
    final header = <Widget>[
      if (error != null)
        Semantics(
          liveRegion: true,
          child: Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      if (!trusted) ...[
        Text(
          tr('Устройство ожидает подтверждения', 'Device approval required'),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        Text(
          tr(
            'Пароль открыл только аккаунт. Подтвердите устройство с уже доверенного устройства. Сохранённую копию переписки можно открыть отдельно с её ключом.',
            'Your password unlocked only the account. Approve this device from an existing trusted device. A saved chat backup can be opened separately with its recovery key.',
          ),
        ),
        const SizedBox(height: 16),
        if (account['enrollmentId'] == null)
          FilledButton(
            onPressed: blocked ? null : () => action(startEnrollment),
            child: Text(
              tr('Создать заявку на подключение', 'Request device approval'),
            ),
          )
        else ...[
          if (certificate?['approved'] == true) ...[
            Text(
              tr(
                'Заявка подтверждена. Сверьте ключ старого устройства и завершите подключение.',
                'Request approved. Compare the old device’s key to finish linking.',
              ),
            ),
            FilledButton(
              onPressed: blocked ? null : () => action(acceptGrant),
              child: Text(
                tr('Сверить ключ и подключить', 'Verify key and link'),
              ),
            ),
          ] else if (certificate != null) ...[
            Text(
              tr(
                'На старом устройстве откройте «Чаты» → меню → «Подключение устройств». Отсканируйте заявку или введите её номер. На подключение есть 5 минут с момента создания заявки.',
                'On your old device, open Chats → menu → Link devices. Scan the request or enter its identifier. Complete linking within 5 minutes of creating the request.',
              ),
            ),
            if (_requestCode() case final EnrollmentQr qr)
              Center(
                child: Semantics(
                  label: tr('QR-код заявки', 'Request QR code'),
                  image: true,
                  child: CustomPaint(size: const Size.square(200), painter: qr),
                ),
              ),
            SelectableText(
              account['enrollmentId'] as String,
              textDirection: TextDirection.ltr,
            ),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: account['enrollmentId'] as String),
                );
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      tr(
                        'Номер заявки скопирован',
                        'Request identifier copied',
                      ),
                    ),
                  ),
                );
              },
              icon: const Icon(Icons.copy),
              label: Text(
                tr('Скопировать номер заявки', 'Copy request identifier'),
              ),
            ),
            Text(
              tr(
                'Затем сверьте ключи обоих устройств. QR-код заявки только переносит номер.',
                'Then compare both device keys. The request QR code only copies the identifier.',
              ),
            ),
          ],
          localKeyButton(),
          TextButton(
            onPressed: blocked ? null : () => action(startEnrollment),
            child: Text(
              tr(
                'Создать новую заявку, если срок истёк',
                'Request again if the previous request expired',
              ),
            ),
          ),
        ],
      ] else ...[
        if (composing) ...[
          const SizedBox(height: 8),
          TextField(
            controller: username,
            autofocus: true,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => action(invite),
            enabled: !blocked,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: tr('Имя собеседника', 'Contact username'),
              hintText: '@alex_m',
              suffixIcon: IconButton(
                tooltip: tr(
                  'Сканировать QR-код профиля',
                  'Scan profile QR code',
                ),
                icon: const Icon(Icons.qr_code_scanner),
                onPressed: blocked
                    ? null
                    : () async {
                        final endpoint = account['endpoint'] as String?;
                        if (endpoint == null) return;
                        try {
                          final name = await scanProfileCode(
                            context,
                            tr,
                            endpoint,
                          );
                          if (mounted &&
                              composing &&
                              account['endpoint'] == endpoint &&
                              name != null) {
                            username.text = name;
                          }
                        } on FormatException {
                          if (mounted) {
                            setState(
                              () => actionError = tr(
                                'Нужен QR-код профиля с вашего сервера.',
                                'Choose a profile QR code from your server.',
                              ),
                            );
                          }
                        } catch (_) {
                          if (mounted) {
                            setState(
                              () => actionError = tr(
                                'Не удалось прочитать QR-код.',
                                'Could not read the QR code.',
                              ),
                            );
                          }
                        }
                      },
              ),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(
              onPressed: blocked ? null : () => action(invite),
              child: Text(tr('Отправить запрос на чат', 'Send chat request')),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (!composing) ...[
          ...invitations,
          if (!filtering)
            for (final welcome in rosterWelcomes)
              ListTile(
                title: Text(
                  tr(
                    'Приглашение для связанного устройства',
                    'Linked-device conversation invitation',
                  ),
                ),

                onTap: blocked
                    ? null
                    : () => action(() => joinLinked(welcome as Map)),
              ),
          if (!directoryLoaded && fetching) const LinearProgressIndicator(),
          if (archiveOpen || archiveCount > 0)
            ListTile(
              contentPadding: EdgeInsets.zero,
              minTileHeight: 58,
              leading: CircleAvatar(
                radius: 22,
                backgroundColor: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest,
                child: Icon(
                  archiveOpen ? Icons.arrow_back : Icons.archive_outlined,
                ),
              ),
              title: Text(
                archiveOpen
                    ? tr('Все чаты', 'All chats')
                    : tr('Архив', 'Archive'),
              ),
              trailing: archiveOpen ? null : Text('$archiveCount'),
              onTap: () {
                selectionEntry?.remove();
                setState(() => archiveOpen = !archiveOpen);
              },
            ),
          for (final item in localOnly)
            _LocalHistoryTile(
              key: ValueKey(item.key),
              name:
                  item.value['name']?.toString() ?? tr('Собеседник', 'Contact'),
              tr: tr,
              load: () => widget.crypto('timeline', {'group': item.key}),
            ),
        ],
      ],
    ];
    final listPage = trusted && !composing && !deviceTools;
    final recipient =
        filtering && !archiveOpen && !unreadOnly && selectedFolder == null
        ? accountUsername(chatSearch.text, allowAt: true)
        : null;
    final empty =
        listPage &&
        directoryLoaded &&
        visible.isEmpty &&
        localOnly.isEmpty &&
        invitations.isEmpty &&
        (filtering || rosterWelcomes.isEmpty);
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        if (selectedChats.isEmpty || widget.desktopPane) _inboxBar(),
        if (selectedChats.isNotEmpty) _selectionBar(),
        if (listPage &&
            !widget.desktopPane &&
            !archiveOpen &&
            (chats.isNotEmpty || offlineChats.isNotEmpty || folders.isNotEmpty))
          _folderTabs(),
        Divider(height: 1, thickness: 0.5, color: colors.outlineVariant),
        Expanded(
          child: deviceTools && trusted
              ? ListView(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    16,
                    16,
                    MediaQuery.paddingOf(context).bottom + 16,
                  ),
                  children: [
                    if (error != null)
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          error!,
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    ..._deviceControls(),
                  ],
                )
              : RefreshIndicator(
                  onRefresh: refresh,
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.paddingOf(context).bottom + 20,
                    ),
                    itemCount: header.length + visible.length + (empty ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index < header.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: header[index],
                        );
                      }
                      final row = index - header.length;
                      if (row < visible.length) {
                        return _chatRow(visible[row] as Map, pinned);
                      }
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(24, 64, 24, 24),
                        child: Column(
                          children: [
                            Icon(
                              filtering
                                  ? Icons.search
                                  : Icons.chat_bubble_outline,
                              size: 44,
                              color: colors.primary,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              filtering
                                  ? tr('Чатов не найдено', 'No matching chats')
                                  : archiveOpen
                                  ? tr('Архив пуст', 'No archived chats')
                                  : unreadOnly
                                  ? tr(
                                      'Все сообщения прочитаны',
                                      'All messages read',
                                    )
                                  : selectedFolder != null
                                  ? tr(
                                      'В этой папке пока нет чатов',
                                      'No chats in this folder',
                                    )
                                  : tr('Пока нет чатов', 'No chats yet'),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (recipient != null &&
                                !chats.any(
                                  (chat) => chat['peerName'] == recipient,
                                ) &&
                                account['outgoingRequest'] == null) ...[
                              const SizedBox(height: 12),
                              FilledButton(
                                onPressed: blocked
                                    ? null
                                    : () => openInboxPage(
                                        _InboxPage.compose,
                                        recipient: '@$recipient',
                                      ),
                                child: Text(
                                  tr(
                                    'Новый чат с @$recipient',
                                    'New chat with @$recipient',
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ],
                            if (!filtering &&
                                !unreadOnly &&
                                selectedFolder == null &&
                                !archiveOpen) ...[
                              const SizedBox(height: 6),
                              FilledButton.icon(
                                onPressed: () =>
                                    openInboxPage(_InboxPage.compose),
                                icon: const Icon(Icons.person_add_outlined),
                                label: Text(
                                  tr(
                                    'Начать переписку',
                                    'Start a conversation',
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  List<Widget> _deviceControls() => [
    if (account['enrollmentVerified'] == true) ...[
      SelectableText(account['enrollmentId'] as String? ?? ''),
      TextButton(
        onPressed: blocked ? null : () => action(publishLinkedPackage),
        child: Text(
          tr(
            'Опубликовать пакет для чата',
            'Publish linked-device key package',
          ),
        ),
      ),
    ],
    Text(
      tr(
        'Откройте заявку на новом устройстве. После ввода номера сверьте ключи на обоих устройствах.',
        'Open the request on your new device. After entering its identifier, compare the keys on both devices.',
      ),
    ),
    if (account['endpoint'] case final String endpoint)
      OutlinedButton.icon(
        icon: const Icon(Icons.qr_code_scanner),
        onPressed: blocked ? null : () => scanRequest(endpoint),
        label: Text(tr('Сканировать QR-код заявки', 'Scan request QR code')),
      ),
    const SizedBox(height: 12),
    TextField(
      controller: enrollmentId,
      enabled: !blocked,
      autocorrect: false,
      decoration: InputDecoration(
        labelText: tr(
          'Номер заявки с нового устройства',
          'Request identifier from the new device',
        ),
        border: const OutlineInputBorder(),
      ),
    ),
    const SizedBox(height: 12),
    Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton(
        onPressed: blocked ? null : () => action(approveDevice),
        child: Text(tr('Проверить устройство', 'Verify device')),
      ),
    ),
    localKeyButton(),
  ];

  Widget _inboxBar() {
    final inner = inboxPage != null;
    final inline =
        widget.desktopPane && trusted && !inner && !widget.contactsOnly;
    final seenPeers = <String>{};
    final faces =
        !inner &&
            trusted &&
            !widget.contactsOnly &&
            (inline || widget.onShowContacts != null)
        ? chats
              .whereType<Map>()
              .where(
                (c) =>
                    locallyKnownIdentity(c) &&
                    !locallyBlockedAvatars.contains(c['peerName']) &&
                    seenPeers.add(c['peerName'] as String),
              )
              .take(2)
              .toList()
        : const <Map>[];
    final colors = Theme.of(context).colorScheme;
    final title = composing
        ? (widget.contactsOnly
              ? tr('Новый контакт', 'New contact')
              : tr('Новый чат', 'New chat'))
        : deviceTools
        ? tr('Подключение устройств', 'Link devices')
        : trusted
        ? (widget.contactsOnly
              ? tr('Контакты', 'Contacts')
              : tr('Чаты', 'Chats'))
        : tr('Ваш аккаунт', 'Your account');
    final avatars = faces.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsetsDirectional.only(end: 7),
            child: Builder(
              builder: (_) {
                final stack = SizedBox(
                  width: 30 + (faces.length - 1) * 18.0,
                  height: 48,
                  child: Stack(
                    alignment: AlignmentDirectional.centerStart,
                    children: [
                      for (final (index, c) in faces.indexed)
                        PositionedDirectional(
                          start: index * 18.0,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.surface,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: colors.primary,
                                width: 1,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: SizedBox.square(
                                dimension: 24,
                                child: FittedBox(child: contactAvatar(c)),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
                if (!inline || widget.onShowContacts == null) {
                  return ExcludeSemantics(child: stack);
                }
                return Semantics(
                  button: true,
                  child: Tooltip(
                    message: tr('Открыть контакты', 'Open contacts'),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: widget.onShowContacts,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 48),
                        child: ExcludeSemantics(child: stack),
                      ),
                    ),
                  ),
                );
              },
            ),
          );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: widget.desktopPane ? 50 : 56),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: inner
              ? 4
              : widget.desktopPane
              ? 10
              : 16,
          end: 4,
        ),
        child: Row(
          children: [
            if (inner)
              IconButton(
                tooltip: tr('Назад', 'Back'),
                icon: const Icon(Icons.arrow_back),
                onPressed: () => inboxPage?.remove(),
              ),
            Expanded(
              child: searching || inline
                  ? Focus(
                      canRequestFocus: false,
                      onKeyEvent: handleSearchKey,
                      child: TextField(
                        key: const ValueKey('search-chats'),
                        controller: chatSearch,
                        autofocus: !inline,
                        style: inline
                            ? Theme.of(context).textTheme.bodyMedium
                            : null,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: inline
                              ? tr('Поиск', 'Search')
                              : (widget.contactsOnly
                                    ? tr('Поиск контактов', 'Search contacts')
                                    : tr('Поиск по чатам', 'Search chats')),
                          filled: inline,
                          fillColor: colors.surfaceContainerHigh,
                          isDense: inline,
                          contentPadding: inline
                              ? const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                )
                              : null,
                          border: inline
                              ? const OutlineInputBorder(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(22),
                                  ),
                                  borderSide: BorderSide.none,
                                )
                              : InputBorder.none,
                          enabledBorder: inline
                              ? const OutlineInputBorder(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(22),
                                  ),
                                  borderSide: BorderSide.none,
                                )
                              : InputBorder.none,
                          focusedBorder: inline
                              ? OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(22),
                                  borderSide: BorderSide(color: colors.primary),
                                )
                              : InputBorder.none,
                        ),
                        onChanged: (value) {
                          selectionEntry?.remove();
                          setState(
                            () => chatQuery = value
                                .trim()
                                .replaceFirst(RegExp(r'^@'), '')
                                .toLowerCase(),
                          );
                        },
                      ),
                    )
                  : Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontSize: !inner && !widget.desktopPane ? 26 : null,
                      ),
                    ),
            ),
            if (avatars != null && inline && chatSearch.text.isEmpty) avatars,
            if ((searching || inline) && chatSearch.text.isNotEmpty)
              IconButton(
                tooltip: tr('Очистить поиск', 'Clear search'),
                icon: const Icon(Icons.close),
                onPressed: clearChatSearch,
              ),
            if (!inner && trusted) ...[
              if (!inline)
                IconButton(
                  tooltip: (widget.contactsOnly
                      ? tr('Поиск контактов', 'Search contacts')
                      : tr('Поиск по чатам', 'Search chats')),
                  icon: const Icon(Icons.search),
                  onPressed: () => openInboxPage(_InboxPage.search),
                ),
              if (!inline && !widget.contactsOnly)
                IconButton(
                  tooltip: tr('Новый чат', 'New chat'),
                  icon: Icon(Icons.edit_outlined, color: colors.primary),
                  onPressed: () => openInboxPage(_InboxPage.compose),
                ),
              PopupMenuButton<String>(
                tooltip: widget.contactsOnly
                    ? tr('Меню контактов', 'Contacts menu')
                    : tr('Меню чатов', 'Chats menu'),
                icon: const Icon(Icons.more_vert),
                onSelected: (choice) {
                  switch (choice) {
                    case 'compose':
                      openInboxPage(_InboxPage.compose);
                    case 'contacts':
                      widget.onShowContacts?.call();
                    case 'refresh':
                      unawaited(refresh());
                    case 'channels':
                      selectionEntry?.remove();
                      setState(() => channelsOpen = true);
                    case 'blocked':
                      unawaited(action(manageContactBlocks));
                    case 'devices':
                      openInboxPage(_InboxPage.devices);
                  }
                },
                itemBuilder: (_) => [
                  if (!inline &&
                      !widget.contactsOnly &&
                      widget.onShowContacts != null)
                    PopupMenuItem(
                      value: 'contacts',
                      child: Tooltip(
                        message: tr('Открыть контакты', 'Open contacts'),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ?avatars,
                            Flexible(child: Text(tr('Контакты', 'Contacts'))),
                          ],
                        ),
                      ),
                    ),
                  if (inline)
                    PopupMenuItem(
                      value: 'compose',
                      child: Text(tr('Новый чат', 'New chat')),
                    ),
                  PopupMenuItem(
                    value: 'refresh',
                    enabled: !blocked,
                    child: Text(tr('Обновить', 'Refresh')),
                  ),
                  if (widget.channelApi != null) ...[
                    PopupMenuItem(
                      value: 'channels',
                      child: Text(tr('Каналы', 'Channels')),
                    ),
                    PopupMenuItem(
                      value: 'blocked',
                      enabled: !blocked,
                      child: Text(
                        tr('Заблокированные аккаунты', 'Blocked accounts'),
                      ),
                    ),
                  ],
                  PopupMenuItem(
                    value: 'devices',
                    child: Text(tr('Подключение устройств', 'Link devices')),
                  ),
                ],
              ),
            ] else if (!inner)
              IconButton(
                tooltip: tr('Обновить', 'Refresh'),
                onPressed: blocked ? null : refresh,
                icon: const Icon(Icons.refresh),
              ),
          ],
        ),
      ),
    );
  }

  Widget _selectionBar() {
    final pinned = ids('pinnedChats');
    final unpin = selectedChats.every(pinned.contains);
    final single = selectedChats.length == 1
        ? chats.whereType<Map>().firstWhere(
            (c) => c['id'] == selectedChats.first,
          )
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: tr('Отменить выбор', 'Cancel selection'),
            onPressed: () => selectionEntry?.remove(),
            icon: const Icon(Icons.close),
          ),
          Expanded(
            child: Semantics(
              liveRegion: true,
              label: tr('Выбрано чатов', 'Chats selected'),
              child: Text(
                '${selectedChats.length}',
                key: const ValueKey('inbox-selected-count'),
                style: Theme.of(context).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          if (single != null && widget.onMute != null)
            IconButton(
              tooltip: isMuted(single)
                  ? tr('Включить уведомления', 'Unmute chat')
                  : tr('Отключить уведомления', 'Mute chat'),
              icon: Icon(
                isMuted(single)
                    ? Icons.notifications_outlined
                    : Icons.notifications_off_outlined,
              ),
              onPressed: blocked
                  ? null
                  : () => action(() async {
                      await widget.onMute!(
                        single['id'] as String,
                        !isMuted(single),
                      );
                      if (mounted) selectionEntry?.remove();
                    }),
            ),
          IconButton(
            tooltip: unpin ? tr('Открепить', 'Unpin') : tr('Закрепить', 'Pin'),
            icon: Icon(unpin ? Icons.push_pin : Icons.push_pin_outlined),
            onPressed: blocked
                ? null
                : () => action(() => organizeSelected('pinnedChats')),
          ),
          IconButton(
            tooltip: archiveOpen
                ? tr('Из архива', 'Unarchive')
                : tr('В архив', 'Archive chat'),
            icon: Icon(
              archiveOpen ? Icons.unarchive_outlined : Icons.archive_outlined,
            ),
            onPressed: blocked
                ? null
                : () => action(() => organizeSelected('archivedChats')),
          ),
          if (single != null)
            Builder(
              builder: (anchor) => IconButton(
                tooltip: tr('Другие действия', 'More actions'),
                icon: const Icon(Icons.more_vert),
                onPressed: blocked
                    ? null
                    : () => _chatActions(anchor, single, pinned),
              ),
            ),
        ],
      ),
    );
  }

  List<({String label, int count, String? folder, bool unread})>
  _folderOptions() {
    final archived = ids('archivedChats');
    final active = <String>{
      for (final c in chats) c['id'] as String,
      for (final e in offlineChats) e.key as String,
    }..removeAll(archived);
    final unreadCount = active
        .where((id) => (previews[id]?.unread ?? 0) > 0)
        .length;
    final unread = (
      label: tr('Непрочитанные', 'Unread'),
      count: unreadCount,
      folder: null,
      unread: true,
    );
    return [
      (
        label: tr('Все', 'All'),
        count: active.length,
        folder: null,
        unread: false,
      ),
      if (widget.desktopPane) unread,
      for (final entry in folders.entries)
        (
          label: entry.key,
          count: entry.value.toSet().intersection(active).length,
          folder: entry.key,
          unread: false,
        ),
      if (!widget.desktopPane) unread,
    ];
  }

  void selectFolder(String? folder, bool unread) {
    selectionEntry?.remove();
    inboxPage?.remove();
    setState(() {
      channelsOpen = false;
      archiveOpen = false;
      selectedFolder = folder;
      unreadOnly = unread;
    });
  }

  Widget _desktopFolders() {
    final colors = Theme.of(context).colorScheme;
    final shell = Scaffold.maybeOf(context);
    return SizedBox(
      width: 64,
      child: Material(
        color: colors.surfaceContainerLow,
        child: Column(
          children: [
            SizedBox(
              height: 50,
              child: IconButton(
                tooltip: tr('Главное меню', 'Main menu'),
                onPressed: shell?.hasDrawer == true ? shell!.openDrawer : null,
                icon: const Icon(Icons.menu, size: 22),
              ),
            ),
            if (trusted)
              Expanded(
                child: ListView(
                  children: [
                    for (final option in _folderOptions())
                      Builder(
                        builder: (context) {
                          final chosen =
                              selectedFolder == option.folder &&
                              unreadOnly == option.unread &&
                              !archiveOpen &&
                              !channelsOpen &&
                              !composing &&
                              !deviceTools;
                          final fg = chosen
                              ? colors.primary
                              : colors.onSurfaceVariant;
                          return Semantics(
                            selected: chosen,
                            button: true,
                            child: Tooltip(
                              message: '${option.label} · ${option.count}',
                              child: InkWell(
                                onTap: () =>
                                    selectFolder(option.folder, option.unread),
                                child: Ink(
                                  color: chosen
                                      ? colors.primaryContainer.withValues(
                                          alpha: .36,
                                        )
                                      : null,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 3,
                                      vertical: 8,
                                    ),
                                    child: Column(
                                      children: [
                                        Badge.count(
                                          isLabelVisible: option.count > 0,
                                          count: option.count,
                                          backgroundColor: colors.primary,
                                          textColor: colors.onPrimary,
                                          child: Icon(
                                            option.unread
                                                ? Icons
                                                      .mark_chat_unread_outlined
                                                : option.folder == null
                                                ? Icons.forum_outlined
                                                : Icons.folder_outlined,
                                            size: 21,
                                            color: fg,
                                          ),
                                        ),
                                        const SizedBox(height: 4),
                                        Text(
                                          option.label,
                                          textAlign: TextAlign.center,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .labelSmall
                                              ?.copyWith(color: fg),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _folderTabs() {
    final options = _folderOptions();
    final tabs = [
      for (final option in options)
        InboxFolderTab(
          label: option.label,
          count: option.count,
          selected:
              selectedFolder == option.folder && unreadOnly == option.unread,
          onPressed: () => selectFolder(option.folder, option.unread),
        ),
    ];
    final more = tr('Ещё', 'More');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: LayoutBuilder(
        builder: (context, bounds) {
          final menu = InboxFolderTab(
            label: more,
            count: null,
            selected: false,
            onPressed: null,
          );
          var space = bounds.maxWidth;
          final reserve = menu.width(context);
          var visible = 0;
          for (final tab in tabs) {
            final width = tab.width(context);
            if (space < width + (tab == tabs.last ? 0 : reserve)) break;
            space -= width;
            visible++;
          }
          final overflow = tabs.skip(visible).toList();
          final selected = overflow.where((tab) => tab.selected).firstOrNull;
          return Row(
            children: [
              ...tabs.take(visible),
              if (overflow.isNotEmpty)
                Flexible(
                  child: PopupMenuButton<({String? folder, bool unread})>(
                    tooltip: tr('Другие папки', 'More folders'),
                    onSelected: (option) =>
                        selectFolder(option.folder, option.unread),
                    itemBuilder: (_) => [
                      for (final option in options.skip(visible))
                        PopupMenuItem(
                          value: (folder: option.folder, unread: option.unread),
                          child: Row(
                            children: [
                              Expanded(child: Text(option.label)),
                              const SizedBox(width: 12),
                              Text('${option.count}'),
                            ],
                          ),
                        ),
                    ],
                    child: selected == null
                        ? menu
                        : InboxFolderTab(
                            label: selected.label,
                            count: selected.count,
                            selected: true,
                            onPressed: null,
                          ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _contactsPane() {
    final colors = Theme.of(context).colorScheme;
    // The directory can include several established conversations for a peer.
    final grouped = <String, List<Map>>{};
    for (final c in chats.whereType<Map>()) {
      final handle = c['peerName'] as String;
      if (handle.toLowerCase().contains(chatQuery) ||
          contactName(c).toLowerCase().contains(chatQuery)) {
        (grouped[handle] ??= []).add(c);
      }
    }
    String sortKey(Map c) => contactName(c).toLowerCase().replaceAll('ё', 'е');
    final contacts = grouped.values.toList()
      ..sort((a, b) {
        final nameOrder = sortKey(a.first).compareTo(sortKey(b.first));
        return nameOrder != 0
            ? nameOrder
            : (a.first['peerName'] as String).compareTo(
                b.first['peerName'] as String,
              );
      });
    String initial(List<Map> contact) =>
        contactName(contact.first).characters.first.toUpperCase();
    return Column(
      children: [
        _inboxBar(),
        Expanded(
          child: RefreshIndicator(
            onRefresh: refresh,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (!searching)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(10, 4, 10, 4),
                      child: Material(
                        color: colors.surfaceContainerLow,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          leading: CircleAvatar(
                            radius: 17,
                            backgroundColor: colors.primaryContainer,
                            child: Icon(
                              Icons.person_add_alt_1,
                              size: 20,
                              color: colors.onPrimaryContainer,
                            ),
                          ),
                          title: Text(tr('Добавить контакт', 'Add contact')),
                          onTap: () => openInboxPage(_InboxPage.compose),
                        ),
                      ),
                    ),
                  ),
                if (error != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          error!,
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    ),
                  ),
                if (!directoryLoaded && fetching)
                  const SliverToBoxAdapter(child: LinearProgressIndicator()),
                if (contacts.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 12),
                    sliver: DecoratedSliver(
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      sliver: SliverMainAxisGroup(
                        slivers: [
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                              child: Text(
                                tr('По алфавиту', 'By name'),
                                style: Theme.of(context).textTheme.labelLarge
                                    ?.copyWith(color: colors.primary),
                              ),
                            ),
                          ),
                          SliverList.builder(
                            itemCount: contacts.length,
                            itemBuilder: (context, index) {
                              final group = contacts[index];
                              final c = group.first;
                              final letter = initial(group);
                              final startsSection =
                                  index == 0 ||
                                  initial(contacts[index - 1]) != letter;
                              return ListTile(
                                key: ValueKey("contact-${c['peerName']}"),
                                minTileHeight: 64,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                horizontalTitleGap: 12,
                                leading: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 20,
                                      child: ExcludeSemantics(
                                        child: Text(
                                          startsSection ? letter : '',
                                          style: TextStyle(
                                            color: colors.onSurfaceVariant,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox.square(
                                      dimension: 44,
                                      child: contactAvatar(c),
                                    ),
                                  ],
                                ),
                                title: Text(
                                  contactName(c),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  '@${c['peerName']}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onTap: blocked
                                    ? null
                                    : () => _selectContact(group),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  )
                else if (directoryLoaded)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 64, 20, 24),
                      child: Text(
                        searching
                            ? tr('Контактов не найдено', 'No matching contacts')
                            : tr(
                                'Здесь появятся собеседники ваших чатов.',
                                'People you chat with will appear here.',
                              ),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(height: MediaQuery.paddingOf(context).bottom),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _selectContact(List<Map> conversations) async {
    final c = conversations.length == 1
        ? conversations.single
        : await showModalBottomSheet<Map>(
            context: context,
            builder: (ctx) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  ListTile(
                    title: Text(
                      tr('Выберите диалог', 'Choose conversation'),
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                  for (final c in conversations)
                    ListTile(
                      leading: const Icon(Icons.chat_bubble_outline),
                      title: Text(contactName(c)),
                      subtitle: Text(
                        '${tr('Устройство', 'Device')} · ${c['peerDevice']}',
                      ),
                      onTap: () => Navigator.pop(ctx, c),
                    ),
                ],
              ),
            ),
          );
    if (!mounted || c == null || blocked) return;
    await action(() => _openConversation(c));
  }

  String contactName(Map chat) =>
      peerDisplayName(chat['peerDisplayName']) ?? chat['peerName'] as String;

  Widget contactAvatar(Map chat) => PeerAvatar(
    key: ValueKey(chat['id']),
    username: contactName(chat),
    fetch: widget.api,
    route: locallyBlockedAvatars.contains(chat['peerName'])
        ? null
        : peerPhotoRoute(chat['id'], chat['peerPhotoVersion']),
  );

  Future<void> manageContactBlocks([String? username]) async {
    final api = widget.channelApi;
    if (api == null) return;
    await showContactBlocks(
      context,
      api: api,
      tr: tr,
      username: username,
      onBlocked: (name) {
        if (mounted) setState(() => locallyBlockedAvatars.add(name));
      },
    );
  }

  Future<void> inspectContact(Map chat) async {
    final group = chat['id'] as String;
    final peer = chat['peerDevice'] as String;
    final key = chat['peerKey'] as String;
    final name = chat['peerName'] as String;
    final keyState = await contactKeyState(peer, key, group: group, name: name);
    if (!mounted) return;
    final profileRoute = peerProfileTextRoute(group, peer);
    final verify = await showContactProfile(
      context,
      avatar: contactAvatar(chat),
      displayName: contactName(chat),
      username: name,
      keyState: keyState,
      profileText: keyState == ContactKeyState.verified && profileRoute != null
          ? PeerProfileText(
              load: () => widget.api(profileRoute),
              russian: widget.russian,
            )
          : null,
      openMedia: (profileContext) async {
        ContactKeyState? currentState;
        try {
          currentState = await contactKeyState(
            peer,
            key,
            group: group,
            name: name,
          );
        } catch (_) {
          // An unreadable local pin cannot authorize opening private media.
        }
        if (!mounted ||
            !profileContext.mounted ||
            ModalRoute.of(profileContext)?.isCurrent != true) {
          return;
        }
        if (currentState != ContactKeyState.verified) {
          ScaffoldMessenger.of(profileContext).showSnackBar(
            SnackBar(
              content: Text(
                tr(
                  'Не удалось подтвердить ключ собеседника.',
                  'Could not verify this contact’s device key.',
                ),
              ),
            ),
          );
          return;
        }
        await Navigator.of(profileContext).push<void>(
          MaterialPageRoute(
            builder: (_) => ConversationMedia(
              group: group,
              tr: tr,
              crypto: (op, args) => widget.crypto(op, args),
              createTransfer: widget.mediaAttachments,
              canDownload: () async {
                final current = await widget.api('/v1/conversations') as List;
                if (!mounted ||
                    !current.whereType<Map>().any(
                      (row) =>
                          row['id'] == group &&
                          row['peerDevice'] == peer &&
                          row['peerKey'] == key &&
                          row['peerName'] == name,
                    )) {
                  return false;
                }
                return await contactKeyState(
                      peer,
                      key,
                      group: group,
                      name: name,
                    ) ==
                    ContactKeyState.verified;
              },
            ),
          ),
        );
      },
      verifiedFingerprint: keyState == ContactKeyState.verified
          ? deviceFingerprint(key)
          : null,
      tr: tr,
    );
    if (!verify || !mounted) return;
    if (await compare(peer, key, group: group, name: name, recheck: true)) {
      await save({
        ...account,
        'verifiedChats': {
          ...?account['verifiedChats'] as Map?,
          group: {'device': peer, 'key': key, 'name': name},
        },
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr('Ключ устройства проверен', 'Device key verified'),
            ),
          ),
        );
      }
    }
  }

  bool isMuted(Map chat) =>
      NotificationPreferences.fromProfile(widget.profile).mutedGroups
          .contains(chat['id']);

  Future<void> _chatActions(
    BuildContext rowContext,
    Map c,
    Set<String> pinned,
  ) async {
    final box = rowContext.findRenderObject() as RenderBox;
    final overlay =
        Navigator.of(rowContext).overlay!.context.findRenderObject()
            as RenderBox;
    final origin = box.localToGlobal(Offset.zero, ancestor: overlay);
    final field = await showMenu<String>(
      context: rowContext,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(origin.dx, origin.dy, box.size.width, box.size.height),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: 'pinnedChats',
          child: Text(
            pinned.contains(c['id'])
                ? tr('Открепить', 'Unpin')
                : tr('Закрепить', 'Pin'),
          ),
        ),
        PopupMenuItem(
          value: 'archivedChats',
          child: Text(
            archiveOpen
                ? tr('Из архива', 'Unarchive')
                : tr('В архив', 'Archive chat'),
          ),
        ),
        if (widget.onMute != null)
          PopupMenuItem(
            value: 'mute',
            child: Text(
              isMuted(c)
                  ? tr('Включить уведомления', 'Unmute chat')
                  : tr('Отключить уведомления', 'Mute chat'),
            ),
          ),
        PopupMenuItem(
          value: 'folders',
          child: Text(tr('Папки чата', 'Chat folders')),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'rosterAdd',
          child: Text(tr('Добавить связанное устройство', 'Add linked device')),
        ),
        PopupMenuItem(
          value: 'rosterRemove',
          child: Text(
            tr('Удалить отозванное устройство', 'Remove revoked device'),
          ),
        ),
      ],
    );
    if (!mounted ||
        field == null ||
        blocked ||
        !trusted ||
        !chats.whereType<Map>().any(
          (current) =>
              current['id'] == c['id'] &&
              current['peerName'] == c['peerName'] &&
              current['peerDevice'] == c['peerDevice'] &&
              current['peerKey'] == c['peerKey'],
        )) {
      return;
    }
    await action(() async {
      if (field == 'rosterAdd' || field == 'rosterRemove') {
        await manageRoster(c, field == 'rosterAdd');
      } else if (field == 'mute') {
        await widget.onMute!(c['id'] as String, !isMuted(c));
      } else if (field == 'folders') {
        await chooseFolders(c['id'] as String);
      } else {
        await toggleChat(field, c['id'] as String);
      }
      if (mounted) selectionEntry?.remove();
    });
  }

  Future<void> _openConversation(Map c) async {
    if (rosterWelcomes.any((w) => w['group'] == c['id'])) {
      await joinLinked(
        rosterWelcomes.firstWhere((w) => w['group'] == c['id']) as Map,
      );
      return;
    }
    if (await compare(
      c['peerDevice'] as String,
      c['peerKey'] as String,
      group: c['id'] as String,
      name: c['peerName'] as String,
    )) {
      await widget.openChat(
        c['id'] as String,
        c['peerDevice'] as String,
        c['peerName'] as String,
        c['peerKey'] as String,
      );
    }
  }

  Widget _chatRow(Map c, Set<String> pinned) {
    final colors = Theme.of(context).colorScheme;
    final info = previews[c['id']];
    final time = info?.timeLabel(context, russian: widget.russian);
    final unread = info?.unread ?? 0;
    final isPinned = pinned.contains(c['id']);
    final muted = isMuted(c);
    final id = c['id'] as String;
    final desktop = widget.desktopPane;
    final active =
        widget.profile['group'] == id &&
        (!desktop ||
            (widget.profile['peerDevice'] is String &&
                widget.profile['peerKey'] is String &&
                widget.profile['peerDevice'] == c['peerDevice'] &&
                widget.profile['peerKey'] == c['peerKey'] &&
                widget.profile['peerName'] == c['peerName']));
    final checked = selectedChats.contains(id);
    final selecting = selectedChats.isNotEmpty;
    return Builder(
      builder: (rowContext) => Column(
        children: [
          ListTile(
            key: ValueKey('chat-${c['id']}'),
            selected: checked || (!selecting && active),
            selectedColor: colors.onSurface,
            selectedTileColor: desktop && active && !selecting
                ? Color.alphaBlend(
                    colors.primary.withValues(alpha: .28),
                    colors.surface,
                  )
                : colors.primaryContainer.withValues(alpha: .42),
            contentPadding: desktop
                ? const EdgeInsetsDirectional.fromSTEB(10, 0, 12, 0)
                : const EdgeInsets.symmetric(horizontal: 16),
            minTileHeight: desktop ? 53 : 72,
            minVerticalPadding: desktop ? 2 : 8,
            horizontalTitleGap: desktop ? 6 : 12,
            titleAlignment: ListTileTitleAlignment.center,
            leading: selecting
                ? ExcludeSemantics(
                    child: SizedBox.square(
                      dimension: desktop ? 48 : 52,
                      child: Stack(
                        children: [
                          Positioned.fill(child: contactAvatar(c)),
                          if (checked)
                            PositionedDirectional(
                              bottom: 0,
                              end: 0,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: colors.primary,
                                  border: Border.all(
                                    color: colors.surface,
                                    width: 2,
                                  ),
                                ),
                                child: Icon(
                                  Icons.check_rounded,
                                  size: 15,
                                  color: colors.onPrimary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  )
                : IconButton(
                    tooltip: '${tr('Профиль', 'Profile')} · ${contactName(c)}',
                    padding: EdgeInsets.zero,
                    iconSize: desktop ? 40 : 52,
                    onPressed: blocked
                        ? null
                        : () => action(() => inspectContact(c)),
                    icon: desktop
                        ? SizedBox.square(
                            dimension: 40,
                            child: FittedBox(child: contactAvatar(c)),
                          )
                        : contactAvatar(c),
                  ),
            title: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        contactName(c),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: desktop ? 14 : 17,
                          height: 1.3,
                          letterSpacing: 0,
                          color: colors.onSurface,
                        ),
                      ),
                    ),
                    if (muted) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.notifications_off_outlined,
                        size: 15,
                        color: colors.onSurfaceVariant,
                        semanticLabel: tr(
                          'Уведомления отключены',
                          'Notifications muted',
                        ),
                      ),
                    ],
                  ],
                ),
                SizedBox(height: desktop ? 2 : 4),
                Text(
                  info?.summary(widget.russian) ?? '@${c['peerName']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: desktop ? 13 : 15,
                    fontWeight: FontWeight.w400,
                    height: 1.3,
                    letterSpacing: 0,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            trailing: Tooltip(
              message: selecting
                  ? (checked
                        ? tr('Снять выбор', 'Deselect chat')
                        : tr('Выбрать чат', 'Select chat'))
                  : tr('Действия с чатом', 'Chat actions'),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: blocked
                    ? null
                    : selecting
                    ? () => toggleSelection(id)
                    : () => _chatActions(rowContext, c, pinned),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: desktop ? 36 : 48,
                    minHeight: desktop ? 40 : 48,
                    maxWidth: 90,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (time != null)
                        Flexible(
                          child: Text(
                            time,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: desktop ? 11 : 12,
                              fontWeight: FontWeight.w400,
                              color: unread > 0 && !muted
                                  ? colors.primary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (unread > 0) ...[
                        const SizedBox(height: 3),
                        Semantics(
                          label:
                              '${tr('Непрочитанные', 'Unread messages')}: $unread',
                          child: ExcludeSemantics(
                            child: Badge.count(
                              count: unread,
                              largeSize: desktop ? 20 : 22,
                              textStyle: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                              backgroundColor: muted
                                  ? colors.surfaceContainerHighest
                                  : colors.primary,
                              textColor: muted
                                  ? colors.onSurfaceVariant
                                  : colors.onPrimary,
                            ),
                          ),
                        ),
                      ] else if (isPinned)
                        Icon(
                          Icons.push_pin_outlined,
                          size: desktop ? 15 : 18,
                          color: colors.onSurfaceVariant,
                          semanticLabel: tr('Закреплён', 'Pinned'),
                        )
                      else if (time == null)
                        Icon(
                          Icons.more_horiz,
                          size: 18,
                          color: colors.onSurfaceVariant,
                        )
                      else if (!desktop)
                        const SizedBox(height: 22),
                    ],
                  ),
                ),
              ),
            ),
            onLongPress: blocked ? null : () => toggleSelection(id),
            onTap: blocked
                ? null
                : selecting
                ? () => toggleSelection(id)
                : () => action(() => _openConversation(c)),
          ),
          Divider(
            height: 1,
            thickness: .5,
            indent: desktop ? 72 : 80,
            color: colors.outlineVariant.withValues(alpha: .45),
          ),
        ],
      ),
    );
  }
}

class _LocalHistoryTile extends StatefulWidget {
  const _LocalHistoryTile({
    super.key,
    required this.name,
    required this.tr,
    required this.load,
  });
  final String name;
  final String Function(String, String) tr;
  final Future<Map<String, dynamic>> Function() load;
  @override
  State<_LocalHistoryTile> createState() => _LocalHistoryTileState();
}

class _LocalHistoryTileState extends State<_LocalHistoryTile> {
  Future<Map<String, dynamic>>? timeline;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    leading: const Icon(Icons.history),
    title: Text(widget.name),
    subtitle: Text(
      widget.tr(
        'Локальная история · только чтение',
        'Local history · read only',
      ),
    ),
    onExpansionChanged: (open) {
      final result = open ? widget.load() : null;
      setState(() {
        timeline = result;
      });
    },
    children: [
      if (timeline != null)
        FutureBuilder<Map<String, dynamic>>(
          future: timeline,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            final messages = snapshot.data?['messages'];
            if (snapshot.hasError || messages is! List) {
              return Text(
                widget.tr(
                  'Не удалось открыть историю.',
                  'Could not open history.',
                ),
              );
            }
            final rows = messages
                .whereType<Map>()
                .where((row) => row['text'] is String)
                .toList();
            if (rows.isEmpty) {
              return Text(
                widget.tr(
                  'В этой части истории нет текстовых сообщений.',
                  'No text messages in this part of the chat.',
                ),
              );
            }
            return ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView.builder(
                primary: false,
                shrinkWrap: true,
                itemCount: rows.length,
                itemBuilder: (_, i) => ListTile(
                  title: SelectableText(rows[i]['text'] as String),
                  subtitle: Text(
                    rows[i]['own'] == true
                        ? widget.tr('Вы', 'You')
                        : widget.name,
                  ),
                ),
              ),
            );
          },
        ),
    ],
  );
}
