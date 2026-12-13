import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'src/rust/api.dart';
import 'local_client.dart';
import 'session.dart';
import 'session_inactivity.dart';
import 'vault_lifecycle.dart';
import 'security_email_tile.dart';
import 'delivery_client.dart';
import 'linux_directory_handoff.dart';
import 'native_write_handoff.dart';
import 'conversation_drafts.dart';
import 'chat_background.dart';
import 'conversation_composer.dart';
import 'conversation_timeline.dart';
import 'message_edit_dialog.dart';
import 'attachment_transfer.dart';
import 'attachment_selection.dart';
import 'clipboard_photo.dart';
import 'desktop_file_drop.dart';
import 'desktop_chat_split.dart';
import 'voice_note.dart';
import 'private_call.dart';
import 'call_media.dart';
import 'call_relay.dart';
import 'voice_wave.dart';
import 'video_message.dart';
import 'linux_notifications.dart';
import 'android_notifications.dart';
import 'notification_preferences.dart';
import 'message_markup.dart';
import 'history_search.dart';
import 'history_transfer.dart';
import 'earlier_history.dart';
import 'saved_messages.dart';
import 'onboarding.dart';
import 'profile_files.dart';
import 'official_help.dart';
import 'profile_archive.dart';
import 'profile_biometrics.dart';
import 'desktop_profile_keyring.dart';
import 'account_removal.dart';
import 'account_credentials.dart';
import 'account_recovery.dart';
import 'account_reauthentication.dart';
import 'native_passkeys.dart';
import 'account_passkey_list.dart';
import 'account_setup.dart';
import 'account_hub.dart';
import 'identity_comparison.dart';
import 'messenger_theme.dart';
import 'linked_roster.dart';
import 'display_name.dart';
import 'device_tile.dart';
import 'other_sessions.dart';
import 'nearby_support.dart';
import 'settings_hierarchy.dart';
import 'profile_photo.dart';
import 'transport.dart';

class CryptoFailure implements Exception {}

class ClientApp extends StatefulWidget {
  const ClientApp({super.key, this.videoCaptureAvailable});

  final bool? videoCaptureAvailable;
  @override
  State<ClientApp> createState() => _ClientAppState();
}

class _ClientAppState extends State<ClientApp> with WidgetsBindingObserver {
  final vaultEvents = const MethodChannel('securemesh/vault-events');
  late final vaultLifecycle = VaultLifecycle(lock);
  final archiveEvents = StreamController<ArchiveEvent>.broadcast(sync: true);
  bool concealed = false;
  int systemLockEpoch = 0;
  int hiddenEpoch = 0;
  bool nativeLockFailed = false;
  final navigator = GlobalKey<NavigatorState>();
  bool savingBackgroundLock = false;
  bool backgroundLockSaveFailed = false;
  bool? notificationBackend;
  bool changingNotifications = false;
  bool notificationSaveFailed = false;
  final androidNotifications = const AndroidNotifications();
  late final desktopNotifications = LinuxNotifications(
    bridge: Platform.isAndroid ? androidNotifications : null,
    allowsGroup: (group) =>
        NotificationPreferences.fromProfile(profile)
            .allows(group, DateTime.now()),
    allowed: () {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      return (Platform.isLinux || Platform.isAndroid) &&
          mounted &&
          store != null &&
          profile?['desktopNotifications'] == true &&
          !changingNotifications &&
          (lifecycle == AppLifecycleState.inactive ||
              lifecycle == AppLifecycleState.hidden ||
              lifecycle == AppLifecycleState.paused);
    },
    russian: () => ru,
    availability: (available) {
      if (mounted && store != null && notificationBackend != available) {
        setState(() => notificationBackend = available);
      }
    },
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    vaultEvents.setMethodCallHandler((call) async {
      if (call.method == 'lock') {
        systemLockEpoch++;
        lock();
      }
    });
    unawaited(restoreAppearance());
    unawaited(checkSavedProfiles());
    if (supportsVideoMessages) {
      unawaited(
        VideoScratch.root().then<void>((_) {}).catchError((Object _) {}),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) vaultLifecycle.resume();
    final hide = state != AppLifecycleState.resumed;
    if (mounted && concealed != hide) setState(() => concealed = hide);
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      hiddenEpoch++;
      if (store == null) {
        pass.clear();
        showUnlockPassword = false;
      }
      closeInlineMedia();
      if (directCall?.active == true) unawaited(directCall!.end());
    }
    if (store != null && state == AppLifecycleState.detached) lock();
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      vaultLifecycle.hide();
    }
    if ((state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) &&
        store != null &&
        profile?['lockWhenHidden'] == true) {
      lock();
    }
    if (state == AppLifecycleState.resumed) unawaited(refreshPeerLabel());
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.detached) {
      desktopNotifications.cancel();
    }
  }

  final path = TextEditingController(
    text: Platform.environment['SECUREMESH_PROFILE'] ?? '',
  );
  final pass = TextEditingController();
  bool showUnlockPassword = false;
  ProfileFileInfo? selectedProfile;
  String unlockedLabel = '';
  bool labelCleanupPending = false;
  final composer = TextEditingController();
  final composerFocus = FocusNode();
  ConversationDrafts? drafts;
  PrivateAttachments? attachments;
  VoicePlaybackPositions? voicePlaybackPositions;
  ({String id, Uint8List bytes})? inlineMedia;
  int mediaView = 0;
  void closeInlineMedia() {
    mediaView++;
    if (inlineMedia != null && mounted) setState(() => inlineMedia = null);
  }

  bool draftLoadFailed = false;
  int chatView = 0;
  Future<void> closingStore = Future.value();
  final chatScroll = ScrollController();
  bool showLocalUnlock = (Platform.environment['SECUREMESH_PROFILE'] ?? '')
      .trim()
      .isNotEmpty;
  bool sending = false;
  int generation = 0;
  int directoryRevision = 0;
  int unreadChats = 0, ownerPhotoRevision = 0;
  final directoryLabels =
      <(Object?, Object?, Object?), ({String? name, String? photo})>{};

  ({String? name, String? photo})? get currentPeerDetails =>
      directoryLabels[(
        profile?['group'],
        profile?['peerDevice'],
        profile?['peerKey'],
      )];

  String get currentPeerLabel =>
      currentPeerDetails?.name ?? profile!['peerName'] as String;

  /// Maps an authenticated sender id to a name this device already knows.
  /// Nothing here is trusted from the wire: a forward's author id is verified by
  /// the core, and the label comes from the local roster or the fallback.
  String senderLabel(String sender) {
    if (sender == profile?['deviceId']) {
      return profile?['ownName'] as String? ?? unlockedLabel;
    }
    final verified = profile?['verifiedChats'] as Map?;
    for (final entry in (verified ?? const {}).entries) {
      final chat = entry.value;
      if (chat is Map && chat['device'] == sender && chat['name'] is String) {
        return chat['name'] as String;
      }
    }
    final directory = directoryLabels;
    for (final entry in directory.entries) {
      if (entry.key.$2 == sender && entry.value.name != null) {
        return entry.value.name!;
      }
    }
    return sender;
  }

  void updateDirectoryLabels(List<dynamic> rows) {
    if (!mounted || profile == null) return;
    final previous = currentPeerDetails;
    directoryRevision++;
    directoryLabels.clear();
    for (final row in rows.whereType<Map>()) {
      directoryLabels[(row['id'], row['peerDevice'], row['peerKey'])] = (
        name: peerDisplayName(row['peerDisplayName']),
        photo: peerPhotoRoute(row['id'], row['peerPhotoVersion']),
      );
    }
    if (previous != currentPeerDetails) setState(() {});
  }

  Future<void> refreshPeerLabel() async {
    final active = session;
    if (active == null || profile?['group'] == null) return;
    final epoch = generation;
    final revision = ++directoryRevision;
    try {
      final rows = await active.request('/v1/conversations') as List;
      await observeMessageBlocks(active, epoch, rows);
      if (mounted &&
          identical(active, session) &&
          revision == directoryRevision) {
        updateDirectoryLabels(rows);
      }
    } catch (_) {
      // The verified conversation remains usable with its stored username offline.
    }
  }

  Future<void> observeMessageBlocks(
    AccountSession owner,
    int epoch,
    List<dynamic> rows,
  ) async {
    if (!mounted || generation != epoch || !identical(session, owner)) return;
    await crypto('observe_message_blocks', {'conversations': rows});
  }

  String connectionState = "offline";
  String? sendError, deviceError;
  bool revokingDevice = false,
      labRemovalAvailable = false,
      removingLocal = false;
  int deviceLoad = 0;
  NativeClient? store;
  HttpClient? http;
  MeshTransport? transport;
  AccountSession? session;
  bool reauthenticating = false;
  bool enrollingPasskey = false;
  bool resumeAccountOnUnlock = false;
  SessionInactivity? sessionInactivity;
  NativePasskeys? nativePasskeys;
  NativeDelivery? delivery;
  Map<String, dynamic>? profile;
  List<dynamic> messages = [];
  Map<String, dynamic>? olderHistory, pinnedMessage, peerRevocation;
  String? restoredHistoryGroup;
  List<dynamic> devices = [];
  Timer? timer;
  bool busy = false,
      loading = false,
      choosing = false,
      online = false,
      lite = false,
      ru = true;
  String? error;
  static const contactsTab = 1, settingsTab = 2, profileTab = 3;
  int tab = 0, failures = 0;
  Future<void> profileWrites = Future.value();
  ThemeMode theme = ThemeMode.system;
  String tr(String a, String b) => ru ? a : b;
  int queued = 0;
  Future<Map<String, dynamic>> crypto(
    String op, [
    Map<String, dynamic> args = const {},
  ]) async {
    final epoch = generation;
    final current = store;
    if (current == null) throw CryptoFailure();
    try {
      final result = jsonDecode(
        await current.execute(request: jsonEncode({...args, 'op': op})),
      ) as Map<String, dynamic>;
      if (epoch != generation) throw CryptoFailure();
      return result;
    } catch (_) {
      throw CryptoFailure();
    }
  }

  PrivateCall? directCall;
  bool get callsForeground =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  PrivateCall? bindCall(String group) {
    if (store == null || !callsForeground) return null;
    final verified = profile?['verifiedChats'] as Map?;
    final entry = verified?[group] as Map?;
    final selected =
        profile?['group'] == group && profile?['trustConfirmed'] == true;
    final peer = selected ? profile!['peerDevice'] : entry?['device'];
    final name = selected ? profile!['peerName'] : entry?['name'];
    if (peer is! String || name is! String) return null;
    final previous = directCall;
    if (previous?.group == group && previous?.peer == peer) return previous;
    if (previous?.active == true) return null;
    previous?.dispose();
    final next = PrivateCall(
      group,
      peer,
      name,
      (op, args) => crypto(op, args),
      () => unawaited(pump()),
      makeMedia: () => DirectMedia(
        loadRelay: () async {
          final owner = session;
          final epoch = generation;
          if (owner == null || !callsForeground) {
            throw StateError('Call unavailable');
          }
          final reply = await owner.request(
            '/v1/conversations/$group/call-relay',
            method: 'POST',
          );
          if (!mounted ||
              generation != epoch ||
              !identical(session, owner) ||
              !callsForeground) {
            throw StateError('Call session changed');
          }
          return CallRelayLease.parse(reply);
        },
      ),
    );
    directCall = next;
    next.addListener(() {
      if (mounted && identical(next, directCall)) setState(() {});
    });
    return next;
  }

  LinuxDirectoryHandoff? directoryHandoff;
  NativeWriteHandoff? rosterHandoff;
  NativeWriteHandoff? establishHandoff;
  NativeWriteHandoff? standardHandoff;

  void releaseLocalStore() {
    unlockedLabel = '';
    labelCleanupPending = false;
    directoryHandoff?.close();
    directoryHandoff = null;
    rosterHandoff?.close();
    rosterHandoff = null;
    standardHandoff?.close();
    standardHandoff = null;
    directCall?.dispose();
    directCall = null;
    attachments?.dispose();
    attachments = null;
    establishHandoff?.close();
    establishHandoff = null;
    voicePlaybackPositions = null;
    final current = store;
    final pending = drafts?.close();
    drafts = null;
    store = null;
    vaultLifecycle.close();
    if (current != null) {
      closingStore = () async {
        try {
          await pending;
        } finally {
          try {
            await current.execute(request: '{"op":"lock"}');
          } catch (_) {
            nativeLockFailed = true;
          } finally {
            current.dispose();
          }
        }
      }();
    }
  }

  Future<void> restoreDraft(String? group) async {
    closeInlineMedia();
    final active = drafts;
    if (active == null) return;
    if (directCall != null && directCall!.group != group) {
      directCall!.dispose();
      directCall = null;
    }
    attachments?.dispose();
    attachments = null;
    final currentSession = session;
    if (group != null && currentSession != null) {
      final current = PrivateAttachments(
        group,
        (op, args) => crypto(op, args),
        SessionBlobs(currentSession, group, (op, args) => crypto(op, args)),
        () {
          if (mounted && profile?['group'] == group) {
            unawaited(pump());
            unawaited(reload(follow: true).catchError((_) {}));
          }
        },
      );
      attachments = current;
      current.addListener(() {
        if (mounted && identical(current, attachments)) setState(() {});
      });
      unawaited(current.load());
    }
    final view = ++chatView;
    final restoring = active.select(group);
    if (mounted) {
      setState(() {
        messages = [];
        queued = 0;
        peerRevocation = null;
        draftLoadFailed = false;
        sendError = null;
      });
    }
    try {
      await restoring;
    } catch (_) {
      if (mounted && identical(active, drafts) && chatView == view) {
        setState(() => draftLoadFailed = true);
      }
    }
    if (mounted && identical(active, drafts)) setState(() {});
  }

  @override
  void dispose() {
    vaultEvents.setMethodCallHandler(null);
    unawaited(archiveEvents.close());
    WidgetsBinding.instance.removeObserver(this);
    desktopNotifications.cancel();
    timer?.cancel();
    delivery?.close();
    transport?.close();
    session?.close();
    http?.close(force: true);
    releaseLocalStore();
    path.dispose();
    pass.dispose();
    composerFocus.dispose();
    composer.dispose();
    chatScroll.dispose();
    super.dispose();
  }

  Future<void> unlock(
    BuildContext pageContext, {
    BiometricAction? biometric,
  }) async {
    if (loading || store != null || removingLocal) return;
    NativeClient? opening;
    final selectedPath = path.text.trim();
    final lockEpoch = systemLockEpoch;
    var visibleEpoch = hiddenEpoch;
    bool canFinishUnlock() {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      return mounted &&
          selectedPath == path.text.trim() &&
          lockEpoch == systemLockEpoch &&
          visibleEpoch == hiddenEpoch &&
          lifecycle != AppLifecycleState.paused &&
          lifecycle != AppLifecycleState.hidden &&
          lifecycle != AppLifecycleState.detached;
    }

    var secret = pass.text;
    String? boundDevice;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      await closingStore;
      if (nativeLockFailed) throw StateError('VAULT_CLOSE_FAILED');
      if (Platform.isIOS) await localProfileDirectory();
      if (!mounted) return;
      if (selectedPath.isEmpty || !await File(selectedPath).exists()) {
        throw const FileSystemException('PROFILE_FILE_MISSING');
      }
      final args = {'path': selectedPath, 'russian': ru};
      if (biometric == BiometricAction.forget) {
        if (DesktopProfileKeyring.supported) {
          await DesktopProfileKeyring.forget(selectedPath);
        } else {
          await profileBiometrics.invokeMethod<void>('forget', args);
        }
        return;
      }
      if (!canFinishUnlock()) return;
      if (biometric == BiometricAction.unlock) {
        final wrapped = DesktopProfileKeyring.supported
            ? await DesktopProfileKeyring.unlock(selectedPath)
            : await profileBiometrics.invokeMapMethod<String, String>(
                'unlock',
                args,
              );
        // A successful system prompt may have covered the app while awaiting user presence.
        if (!DesktopProfileKeyring.supported) visibleEpoch = hiddenEpoch;
        boundDevice = wrapped?['deviceId'];
        secret = wrapped?['passphrase'] ?? '';
        if (boundDevice == null || secret.isEmpty) throw CryptoFailure();
      }
      if (!canFinishUnlock()) return;
      await initializeNativeBridge();
      opening = await NativeClient.open(path: selectedPath, passphrase: secret);
      if (!canFinishUnlock()) {
        opening.dispose();
        opening = null;
        return;
      }
      final setup = jsonDecode(
        await opening.execute(request: jsonEncode({'op': 'onboarding_state'})),
      ) as Map;
      if (setup['stage'] == 'prepared' || setup['stage'] == 'authenticated') {
        if (boundDevice != null) throw CryptoFailure();
        final originalPath = selectedPath;
        opening.dispose();
        opening = null;
        pass.clear();
        if (!canFinishUnlock() || !pageContext.mounted) return;
        setState(() => loading = false);
        await showAccount(
          pageContext,
          resumePath: originalPath,
          resumePassphrase: secret,
        );
        return;
      }
      final saved = jsonDecode(
        await opening.execute(request: jsonEncode({'op': 'profile'})),
      ) as Map<String, dynamic>;
      if (!canFinishUnlock()) {
        opening.dispose();
        opening = null;
        return;
      }
      if (!supportsLocalProfile(saved)) {
        throw UnsupportedError('PROFILE_POLICY_UNAVAILABLE');
      }
      if (boundDevice != null && saved['deviceId'] != boundDevice) {
        throw CryptoFailure();
      }
      final directoryPolicy = jsonDecode(
        await opening.execute(request: jsonEncode({'op': 'dispatch_policy'})),
      ) as Map<String, dynamic>;
      final labelStore = opening;
      var cleanupPending = false;
      try {
        final directory = await localProfileDirectory();
        await cleanLegacyLabelScratch(directory);
        await migrateLegacyProfileLabel(File(selectedPath), directory, (value) async {
          await labelStore.execute(request: jsonEncode({'op': 'profile_label_import', 'label': value}));
        });
      } catch (_) {
        // Preserve the original for retry. A cosmetic preference cannot block sign-in.
        cleanupPending = true;
      }
      final storedLabel = jsonDecode(await labelStore.execute(request: '{"op":"profile_label"}')) as Map;
      if (biometric == BiometricAction.enable) {
        // The encrypted profile was successfully opened with the manually entered secret.
        if (DesktopProfileKeyring.supported) {
          await DesktopProfileKeyring.enable(
            selectedPath,
            saved['deviceId'] as String,
            secret,
          );
        } else {
          await profileBiometrics.invokeMethod<void>('enable', {
            ...args,
            'passphrase': secret,
            'deviceId': saved['deviceId'] as String,
          });
          visibleEpoch = hiddenEpoch;
        }
      }
      if (!canFinishUnlock()) {
        opening.dispose();
        opening = null;
        return;
      }
      final directoryRequired = directoryPolicy['required'] == true;
      if (directoryPolicy['handle'] case final String handle) {
        if (directoryRequired) {
          directoryHandoff = LinuxDirectoryHandoff.tryOpen(handle);
        } else {
          standardHandoff = NativeWriteHandoff.tryOpen(
            handle,
            'securemesh_standard_handoff_v1',
          );
        }
        rosterHandoff = NativeWriteHandoff.tryOpen(
          handle,
          'securemesh_roster_handoff_v1',
          failurePrefix: 'ROSTER_HANDOFF',
        );
        establishHandoff = NativeWriteHandoff.tryOpen(
          handle,
          'securemesh_establish_handoff_v1',
          failurePrefix: 'ESTABLISH_HANDOFF',
        );
      }
      unlockedLabel = storedLabel['label'] as String;
      labelCleanupPending = cleanupPending;
      profile = saved;
      final unlocked = opening;
      store = unlocked;
      vaultLifecycle.open();
      voicePlaybackPositions = VoicePlaybackPositions();
      opening = null;
      drafts = ConversationDrafts(
        composer,
        (operation, args) async {
          return jsonDecode(
            await unlocked.execute(
              request: jsonEncode({...args, 'op': operation}),
            ),
          ) as Map<String, dynamic>;
        },
        () {
          if (mounted) {
            setState(
              () => sendError = tr(
                'Не удалось сохранить черновик на устройстве.',
                'Could not save this draft on your device.',
              ),
            );
          }
        },
        onReplyChanged: () {
          if (mounted) setState(() {});
        },
      );
      http = nativeHttpClient();
      session = AccountSession(
        http: http!,
        endpoint: Uri.parse(profile!['endpoint'] as String),
        profile: () => profile!,
        prepareRefresh: () async {
          final result = await crypto('refresh_prepare', {
            'endpoint': profile!['endpoint'],
          });
          return Map<String, dynamic>.from(result['request'] as Map);
        },
        persist: (value) => persistProfile(value, sessionOnly: true),
      );
      sessionInactivity = SessionInactivity(session!.request);
      final activeSession = session!;
      final activeGeneration = generation;
      final activeStandardHandoff = standardHandoff;
      nativePasskeys = NativePasskeys(
        activeSession.endpoint,
        bindLoginRequest(activeSession.http, activeSession.endpoint),
        () {
          if (!mounted ||
              generation != activeGeneration ||
              !identical(session, activeSession)) {
            throw CryptoFailure();
          }
        },
      );
      transport = MeshTransport(
        refreshDirectory: directoryHandoff?.refreshAfterDenial,
        endpoint: Uri.parse(profile!['endpoint'] as String),
        device: profile!['deviceId'] as String,
        token: () => profile!['accessToken'] as String,
        http: http!,
        https: (route, {data}) => api(route, data: data),
        guardedHttps: (route, data, check, guard) =>
            api(route, data: data, beforeWrite: check, guard: guard),
      );
      delivery = NativeDelivery(
        directoryWrite: directoryRequired
            ? (attempt, write) {
                final handoff = directoryHandoff;
                if (handoff == null || generation != activeGeneration) {
                  throw StateError('DIRECTORY_HANDOFF_REQUIRED');
                }
                handoff.run(attempt, write);
              }
            : null,
        standardWrite: directoryRequired
            ? null
            : (attempt, write) {
                final handoff = activeStandardHandoff;
                if (handoff == null ||
                    !identical(standardHandoff, handoff) ||
                    generation != activeGeneration) {
                  throw StateError('STANDARD_HANDOFF_REQUIRED');
                }
                handoff.run(attempt, write);
              },
        crypto: crypto,
        transport: transport!,
        onRosterChange: approveIncomingRoster,
        rosterRequest: _bindRosterRequest(),
        recoverRevokedRoster: true,
        onCallSignal: (group) {
          unawaited(bindCall(group)?.poll());
        },
        onIncomingText: (Platform.isLinux || Platform.isAndroid)
            ? desktopNotifications.incoming
            : null,
      );
      if ((Platform.isLinux || Platform.isAndroid) &&
          saved['desktopNotifications'] == true) {
        unawaited(desktopNotifications.probe());
      }
      pass.clear();
      await restoreDraft(saved['group'] as String?);
      if (!mounted || !identical(unlocked, store)) return;
      unawaited(refreshPeerLabel());
      await reload();
      if (!mounted || !identical(unlocked, store)) return;
      timer?.cancel();
      if (saved['accessToken'] == null) setState(requireSignIn);
      if (resumeAccountOnUnlock) {
        resumeAccountOnUnlock = false;
        if (pageContext.mounted) unawaited(resumeAccount(pageContext));
      }
      unawaited(pump());
    } catch (cause) {
      opening?.dispose();
      transport?.close();
      session?.close();
      session = null;
      nativePasskeys = null;
      sessionInactivity = null;
      delivery?.close();
      transport = null;
      http?.close(force: true);
      releaseLocalStore();
      store = null;
      profile = null;
      error =
          cause is PlatformException &&
              (cause.code == 'cancelled' || cause.code == 'hardwareUnavailable')
          ? null
          : cause is UnsupportedError || cause == 'PROFILE_POLICY_UNAVAILABLE'
          ? tr(
              'Режим защиты этого профиля недоступен в этой сборке.',
              'This build cannot open the security mode required by this profile.',
            )
          : nativeLockFailed
          ? tr(
              'Перезапустите приложение для закрытия хранилища.',
              'Restart the app to finish closing the vault.',
            )
          : cause is FileSystemException &&
                cause.message == 'PROFILE_FILE_MISSING'
          ? tr(
              'Файл профиля не найден. Выберите существующее хранилище.',
              'Profile file not found. Select an existing profile.',
            )
          : biometric == null
          ? tr(
              'Не удалось открыть профиль. Проверьте путь и пароль.',
              'Could not unlock this profile. Check the path and passphrase.',
            )
          : DesktopProfileKeyring.supported
          ? tr(
              'Связка ключей недоступна. Введите пароль локального профиля.',
              'Keyring unlock did not complete. Enter your local profile passphrase.',
            )
          : tr(
              'Действие с биометрией не завершено. Введите пароль хранилища и нажмите «Открыть профиль».',
              'Biometric action did not complete. Enter the store passphrase and choose Unlock profile.',
            );
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> showAccount(
    BuildContext pageContext, {
    bool signIn = false,
    String? resumePath,
    String? resumePassphrase,
  }) {
    final openingEpoch = systemLockEpoch;
    return Navigator.of(pageContext).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AccountOnboarding(
          russian: ru,
          signIn: signIn,
          resumePath: resumePath,
          resumePassphrase: resumePassphrase,
          onReady: (created, secret) async {
            if (!mounted || systemLockEpoch != openingEpoch) {
              throw CryptoFailure();
            }
            selectedProfile = null;
            path.text = created;
            pass.text = secret;
            await unlock(pageContext);
            if (store == null) throw CryptoFailure();
          },
        ),
      ),
    );
  }

  bool hasSavedProfiles = false;
  int profileSelection = 0;

  Future<void> checkSavedProfiles() async {
    final selection = profileSelection;
    try {
      final profiles = await localProfiles();
      if (mounted && selection == profileSelection) {
        setState(() => hasSavedProfiles = profiles.isNotEmpty);
      }
    } catch (_) {
      // The sign-in action retries discovery and reports any storage error.
    }
  }

  void backToWelcome() {
    profileSelection++;
    unawaited(checkSavedProfiles());
    setState(() {
      pass.clear();
      error = null;
      choosing = false;
      showUnlockPassword = false;
      showLocalUnlock = false;
      resumeAccountOnUnlock = false;
    });
  }

  Future<void> openSavedProfile(
    BuildContext context, {
    bool signIn = false,
  }) async {
    setState(() {
      showLocalUnlock = true;
      resumeAccountOnUnlock = signIn;
      error = null;
    });
    if (path.text.isEmpty) {
      await chooseProfile(
        context,
        autoSelectOne: true,
        signInWhenEmpty: signIn,
      );
    } else {
      final value = path.text;
      final info = await inspectProfile(File(value));
      if (mounted && path.text == value) setState(() => selectedProfile = info);
    }
  }

  Future<void> pickOriginalProfile(BuildContext pageContext) async {
    if (loading || choosing) return;
    setState(() => choosing = true);
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(label: 'SecureMesh (.db)', extensions: ['db']),
        ],
      );
      if (!mounted || file == null) return;
      final info = await inspectProfile(File(file.path));
      if (!mounted) return;
      if (info == null) throw const FormatException('Invalid profile');
      setState(() {
        selectedProfile = info;
        path.text = info.file.path;
        pass.clear();
        showUnlockPassword = false;
        error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => error = tr(
            'Не удалось открыть выбранный файл профиля.',
            'Could not open the selected profile file.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => choosing = false);
    }
  }

  Future<void> editProfileLabel(BuildContext pageContext) async {
    final owner = store;
    if (owner == null) return;
    var name = unlockedLabel;
    final value = await showGeneralDialog<String>(
      context: pageContext,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(pageContext).modalBarrierDismissLabel,
      transitionDuration: Duration.zero,
      pageBuilder: (ctx, _, _) => AlertDialog(
        title: Text(tr('Метка на этом устройстве', 'Label on this device')),
        content: TextFormField(
          initialValue: name,
          enableIMEPersonalizedLearning: false,
          autocorrect: false,
          enableSuggestions: false,
          maxLength: 48,
          onChanged: (v) => name = v,
          decoration: InputDecoration(
            helperMaxLines: 3,
            helperText: tr(
              'Метка хранится в профиле и видна после разблокировки.',
              'This label is saved in your profile and shown after unlocking.',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name),
            child: Text(tr('Сохранить', 'Save')),
          ),
        ],
      ),
    );
    if (value == null || !mounted || !identical(store, owner)) return;
    try {
      final label = value.trim();
      if (!validProfileLabel(label)) {
        throw const FormatException('Invalid profile label');
      }
      await crypto('profile_label_set', {'label': label});
      if (mounted && identical(store, owner)) setState(() => unlockedLabel = label);
    } catch (_) {
      if (mounted && identical(store, owner)) {
        setState(
          () => error = tr(
            'Не удалось сохранить метку.',
            'Could not save the label.',
          ),
        );
      }
    }
  }

  Future<void> chooseProfile(
    BuildContext pageContext, {
    bool autoSelectOne = false,
    bool signInWhenEmpty = false,
  }) async {
    if (loading || choosing) return;
    final selection = ++profileSelection;
    setState(() => choosing = true);
    try {
      final files = await localProfiles();
      if (!mounted || selection != profileSelection || !pageContext.mounted) {
        return;
      }
      hasSavedProfiles = files.isNotEmpty;
      if (files.isEmpty) {
        if (signInWhenEmpty) {
          setState(() {
            showLocalUnlock = false;
            resumeAccountOnUnlock = false;
          });
          await showAccount(pageContext, signIn: true);
          return;
        }
        setState(
          () => error = tr(
            'Сохранённых профилей пока нет. Создайте аккаунт или войдите.',
            'There are no saved profiles yet. Create an account or sign in.',
          ),
        );
        return;
      }
      if (autoSelectOne && files.length == 1) {
        setState(() {
          selectedProfile = files.single;
          showUnlockPassword = false;
          path.text = files.single.file.path;
          pass.clear();
          error = null;
        });
        return;
      }
      final selected = await showDialog<ProfileFileInfo>(
        context: pageContext,
        builder: (context) => SimpleDialog(
          title: Text(tr('Сохранённые профили', 'Saved profiles')),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              child: Text(
                tr(
                  'Это закрытые хранилища переписки на этом устройстве. Выберите своё по метке и дате изменения, затем введите пароль.',
                  'These profiles hold encrypted chats on this device. Choose yours by its label and modification date, then enter the password.',
                ),
              ),
            ),
            for (final info in files)
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: Text(info.title(ru)),
                subtitle: Text(info.details(context, ru)),
                onTap: () => Navigator.pop(context, info),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('Отмена', 'Cancel')),
            ),
          ],
        ),
      );
      if (mounted && selection == profileSelection && selected != null) {
        setState(() {
          selectedProfile = selected;
          path.text = selected.file.path;
          pass.clear();
          showUnlockPassword = false;
          error = null;
        });
      }
    } catch (_) {
      if (mounted && selection == profileSelection) {
        setState(
          () => error = tr(
            'Не удалось прочитать список профилей. Проверьте доступ к папке или укажите файл вручную.',
            'Could not list profiles. Check folder access or enter the file path manually.',
          ),
        );
      }
    } finally {
      if (mounted && selection == profileSelection) {
        setState(() => choosing = false);
      }
    }
  }

  Future<void> reload({bool follow = false}) async {
    if (profile?['group'] == null) {
      if (mounted) {
        setState(() {
          messages = [];
          queued = 0;
        });
      }
      return;
    }
    final group = profile!['group'];
    final view = chatView;
    final epoch = generation;
    final nearEnd =
        follow ||
        !chatScroll.hasClients ||
        chatScroll.position.extentAfter < 96;
    final previous = messages.isEmpty ? null : messages.last["id"];
    final result = await crypto('timeline', {'group': group, 'limit': 64});
    if (mounted && epoch == generation && view == chatView) {
      peerRevocation = result['peerRevocation'] as Map<String, dynamic>?;
      pinnedMessage = result['pinned'] as Map<String, dynamic>?;
      restoredHistoryGroup = result['hasRestoredHistory'] == true
          ? group as String
          : null;
      olderHistory = result['older'] as Map<String, dynamic>?;
      unseenId = result['unseenThrough'] as String?;
      unseenGroup = group as String;
      setState(() {
        messages = result['messages'] as List<dynamic>;
        queued =
            result['queuedCount'] as int? ??
            messages.where((message) => message['status'] == 'queued').length;
      });
      final changed = messages.isNotEmpty && messages.last['id'] != previous;
      if (changed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              epoch != generation ||
              view != chatView ||
              !chatScroll.hasClients) {
            return;
          }
          if (nearEnd) {
            chatScroll.jumpTo(chatScroll.position.maxScrollExtent);
          }
        });
      }
    }
  }

  Future<void> persistProfile(
    Map<String, dynamic> value, {
    bool sessionOnly = false,
    Set<String>? removedFields,
    bool? notificationPreference,
    NotificationPreferences Function(NotificationPreferences)?
    updateNotificationPolicy,
    bool? backgroundLockPreference,
    bool? autoTranscribe,
    ({String? group, bool dark, String? color})? wallpaper,
    ({String? group, bool dark, int? value})? dimming,
  }) {
    final epoch = generation;
    final write = profileWrites.then((_) async {
      if (epoch != generation || profile == null) throw CryptoFailure();
      if (sessionOnly && value.containsKey('requestId')) {
        final completed = await crypto('refresh_complete', {'response': value});
        if (epoch != generation) throw CryptoFailure();
        profile = completed['profile'] as Map<String, dynamic>;
        return;
      }
      final updated = removedFields != null
          ? ({...profile!, ...value}
              ..removeWhere((key, _) => removedFields.contains(key)))
          : sessionOnly
          ? {...profile!, ...value}
          : {
              ...value,
              for (final key in [
                'accessToken',
                'refreshToken',
                'refreshBinding',
                'deviceId',
                'expiresIn',
              ])
                key: profile![key],
            };
      updated['transcribeOnOpen'] =
          autoTranscribe ?? (profile!['transcribeOnOpen'] == true);
      if (wallpaper != null) {
        updated['chatBackgrounds'] = updateChatBackground(
          profile,
          wallpaper.group,
          wallpaper.dark,
          wallpaper.color,
        );
      } else if (profile!.containsKey('chatBackgrounds')) {
        updated['chatBackgrounds'] = profile!['chatBackgrounds'];
      }
      if (dimming != null) {
        updated['chatDimming'] = updateChatDimming(
          profile,
          dimming.group,
          dimming.dark,
          dimming.value,
        );
      } else if (profile!.containsKey('chatDimming')) {
        updated['chatDimming'] = profile!['chatDimming'];
      }
      // Preserve a newer privacy choice across concurrent profile/session writes.
      if (updateNotificationPolicy != null) {
        updated[NotificationPreferences.key] = updateNotificationPolicy(
          NotificationPreferences.fromProfile(profile),
        ).toJson();
      } else if (profile!.containsKey(NotificationPreferences.key)) {
        updated[NotificationPreferences.key] =
            profile![NotificationPreferences.key];
      }
      updated['desktopNotifications'] =
          notificationPreference ?? (profile!['desktopNotifications'] == true);
      updated['lockWhenHidden'] =
          backgroundLockPreference ?? (profile!['lockWhenHidden'] == true);
      await crypto('profile_put', {'profile': updated});
      if (epoch != generation) throw CryptoFailure();
      final previousGroup = profile?['group'];
      profile = updated;
      if (previousGroup != updated['group']) {
        await restoreDraft(updated['group'] as String?);
      }
    });
    // Preserve the queue after a failed write; this caller still receives the failure.
    profileWrites = write.catchError((_) {});
    return write;
  }

  Future<void> recordDeviceRevocationIntent(String device) async {
    await crypto('record_device_revocation_intent', {
      'actor': profile?['deviceId'],
      'devices': [device],
    });
  }

  Future<void> rememberDeviceRevocations(Iterable<String> devices) async {
    final ids = devices.toSet();
    if (ids.isEmpty) return;
    await crypto('remember_device_revocations', {
      'actor': profile?['deviceId'],
      'devices': ids.toList(),
    });
  }

  RosterRequest _bindRosterRequest() {
    final activeSession = session;
    final activeGeneration = generation;
    final handoff = rosterHandoff;
    void check() {
      if (!mounted ||
          generation != activeGeneration ||
          !identical(session, activeSession)) {
        throw CryptoFailure();
      }
    }

    return (transition) {
      check();
      if (handoff == null) throw StateError('ROSTER_HANDOFF_REQUIRED');
      final body = Map<String, dynamic>.unmodifiable(transition);
      return api(
        '/v1/roster/transitions',
        data: body,
        guard: (write) {
          check();
          handoff.run(body, write);
        },
      );
    };
  }

  Future<dynamic> api(
    String route, {
    Map<String, dynamic>? data,
    String? method,
    Future<void> Function()? beforeWrite,
    WriteGuard? guard,
  }) async {
    final owner = session!;
    final epoch = generation;
    final access = profile?['accessToken'];
    try {
      final result = await owner.request(
        route,
        data: data,
        method: method,
        beforeWrite: beforeWrite,
        guard: guard,
      );
      if (route == '/v1/conversations' &&
          (method == null || method == 'GET') &&
          data == null &&
          result is List) {
        await observeMessageBlocks(owner, epoch, result);
      }
      if (route == '/v1/devices' &&
          (method == null || method == 'GET') &&
          result is List &&
          generation == epoch &&
          identical(owner, session)) {
        final rows = result.whereType<Map>();
        if (rows.any((row) =>
            row['isCurrent'] == true && row['id'] == profile?['deviceId'])) {
          await rememberDeviceRevocations(
            rows.where((row) => row['revoked'] == true)
                .map((row) => row['id'])
                .whereType<String>(),
          );
        }
      }
      return result;
    } on ApiFailure catch (failure) {
      if (failure.status == 401 &&
          mounted &&
          epoch == generation &&
          store != null &&
          profile?['accessToken'] == access &&
          connectionState != 'auth') {
        setState(requireSignIn);
      }
      rethrow;
    }
  }

  void requireSignIn() {
    online = false;
    connectionState = 'auth';
    error = null;
  }

  Future<void> resumeAccount(BuildContext pageContext) async {
    final owner = session;
    if (owner == null || !canReauthenticate(profile!)) return;
    try {
      await api('/v1/users/me');
    } on ApiFailure catch (failure) {
      if (failure.status == 401 &&
          mounted &&
          pageContext.mounted &&
          identical(session, owner)) {
        await signInAgain(pageContext);
      }
    } on IOException {
      // The unlocked local history remains available without a connection.
    } on TimeoutException {
      // A slow connection is not a request for new credentials.
    } catch (_) {
      if (mounted && identical(session, owner)) {
        setState(
          () => error = tr(
            'Не удалось проверить сеанс. Переписка сохранена на устройстве.',
            'Could not check the session. Your chats are saved on this device.',
          ),
        );
      }
    }
  }

  Future<void> signOut() async {
    final owner = session;
    if (owner == null || reauthenticating) return;
    setState(() {
      reauthenticating = true;
      deviceError = null;
    });
    var revoked = false;
    var cleared = false;
    try {
      await owner.request('/v1/auth/logout', method: 'POST');
      if (!mounted || !identical(session, owner)) return;
      revoked = true;
      owner.close();
      await persistProfile(
        {},
        removedFields: {
          'accessToken',
          'refreshToken',
          'expiresIn',
          'refreshBinding',
        },
      );
      cleared = true;
    } catch (_) {
      if (mounted && identical(session, owner) && !revoked) {
        setState(
          () => deviceError = tr(
            'Не удалось завершить сеанс. Проверьте подключение и повторите.',
            'Could not sign out. Check your connection and try again.',
          ),
        );
      }
    } finally {
      if (mounted && identical(session, owner)) {
        if (revoked) {
          lock();
          resumeAccountOnUnlock = true;
          if (!cleared) {
            setState(
              () => error = tr(
                'Сеанс завершён на сервере. Не удалось сохранить выход на устройстве.',
                'The server session ended. Could not save the sign-out on this device.',
              ),
            );
          }
        } else {
          setState(() => reauthenticating = false);
        }
      }
    }
  }

  Future<bool> signInAgain(BuildContext context) async {
    final owner = session;
    final original = profile;
    final epoch = generation;
    if (reauthenticating ||
        owner == null ||
        original == null ||
        !canReauthenticate(original)) {
      return false;
    }
    void checkOwner() {
      if (!mounted ||
          epoch != generation ||
          store == null ||
          !identical(session, owner)) {
        throw CryptoFailure();
      }
    }

    final request = bindLoginRequest(owner.http, owner.endpoint);
    Future<dynamic> requestForOwner(
      String route, {
      Map<String, dynamic>? data,
      String? token,
      String? notFoundCode,
    }) {
      checkOwner();
      return request(
        route,
        data: data,
        token: token,
        notFoundCode: notFoundCode,
      );
    }

    nativePasskeys?.resetAvailability();
    setState(() => reauthenticating = true);
    var signedIn = false;
    Future<void> authenticate(String? password) async {
      checkOwner();
      final saved = Map.of(profile!);
      final identity = await crypto('identity');
      checkOwner();
      Future<Map<String, dynamic>> sign(String payload) {
        checkOwner();
        return crypto('sign', {'payload': payload});
      }

      final tokens = password == null
          ? await nativePasskeys!.login(
              profile: saved,
              identity: identity,
              sign: sign,
            )
          : await reauthenticateDevice(
              profile: saved,
              endpoint: owner.endpoint,
              identity: identity,
              password: password,
              request: requestForOwner,
              sign: sign,
            );
      checkOwner();
      await owner.replaceTokens(tokens);
      checkOwner();
      setState(() {
        sessionInactivity = SessionInactivity(owner.request);
        connectionState = 'offline';
        error = null;
        deviceError = null;
        failures = 0;
      });
      signedIn = true;
    }

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AccountReauthenticationDialog(
          russian: ru,
          legacy: original['credentialVersion'] == 1,
          username: original['username'] as String,
          recover: (dialogContext) async {
            checkOwner();
            await Navigator.of(dialogContext).push<String>(
              MaterialPageRoute(
                builder: (_) => AccountRecoveryPage(
                  endpoint: owner.endpoint,
                  request: requestForOwner,
                  russian: ru,
                  initialUsername: original['username'] as String,
                  fixedUsername: true,
                  credentialVersion: original['credentialVersion'] as int,
                ),
              ),
            );
          },
          confirm: authenticate,
          passkeyAvailable: nativePasskeys?.available,
          passkey: () => authenticate(null),
        ),
      );
    } finally {
      if (mounted && epoch == generation) {
        setState(() => reauthenticating = false);
        if (signedIn && tab == settingsTab) unawaited(loadDevices());
        unawaited(pump());
      }
    }
    return signedIn;
  }

  Future<void> enrollPasskey(BuildContext context, NativePasskeys keys) async {
    final active = session;
    if (active == null ||
        reauthenticating ||
        enrollingPasskey ||
        !trustedProfile) {
      return;
    }
    setState(() => enrollingPasskey = true);
    late final String keyName;
    Future<void> create() async => keys.enroll(
      name: keyName,
      profile: Map.of(profile!),
      identity: await crypto('identity'),
      authenticated: (route, {data, token, notFoundCode}) =>
          active.request(route, data: data),
      sign: (payload) => crypto('sign', {'payload': payload}),
    );
    final messenger = ScaffoldMessenger.of(context);
    try {
      final name = await askPasskeyName(context, russian: ru);
      if (name == null || !mounted || !identical(session, active)) return;
      keyName = name;
      try {
        await create();
      } on ApiFailure catch (failure) {
        if (failure.code != 'REAUTHENTICATION_REQUIRED') rethrow;
        if (!context.mounted ||
            !identical(session, active) ||
            !await signInAgain(context)) {
          return;
        }
        await create();
      }
      if (!mounted || !identical(session, active)) return;
      messenger.showSnackBar(
        SnackBar(content: Text(tr('Ключ доступа добавлен.', 'Passkey added.'))),
      );
    } catch (failure) {
      if (!mounted ||
          !identical(session, active) ||
          failure is PlatformException && failure.code == 'PASSKEY_CANCELLED') {
        return;
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            tr(
              'Не удалось добавить ключ доступа. Проверьте подключение и повторите.',
              'Could not add the passkey. Check your connection and try again.',
            ),
          ),
        ),
      );
    } finally {
      if (mounted && identical(session, active)) {
        setState(() => enrollingPasskey = false);
      }
    }
  }

  List<String> get deliveryGroups {
    final active = profile?['group'];
    final verified = profile?['verifiedChats'];
    return {
      if (active is String) active,
      if (verified is Map) ...verified.keys.whereType<String>(),
      if (profile?['lastDeliveryGroup'] case final String previous) previous,
    }.toList();
  }

  final declinedRoster = <String>{};

  Future<void> approveIncomingRoster(String group, Map change) async {
    final context = navigator.currentContext;
    final epoch = generation;
    final t = change['transition'] as Map;
    if (context == null ||
        !callsForeground ||
        t['group'] != group ||
        (t['action'] != 'add' && t['action'] != 'remove') ||
        declinedRoster.contains(t['id'])) {
      throw CryptoFailure();
    }
    final certificate = Map<String, dynamic>.from(
      change['certificate'] as Map? ?? {},
    );
    final local = await crypto('roster_state', {
      'group': group,
      if (t['action'] == 'remove') 'forRemoval': true,
    });
    String? key;
    if (t['action'] == 'add') {
      final parts = utf8
          .decode(base64Decode(certificate['payload'] as String))
          .split('\n');
      if (parts.length != 8 || parts[2] != t['device']) throw CryptoFailure();
      key = parts[3];
    } else {
      key =
          (local['members'] as List)
                  .where((m) => m['device'] == t['device'])
                  .firstOrNull?['key']
              as String?;
    }
    if (key == null ||
        t['epoch'] != local['epoch'] ||
        epoch != generation ||
        !context.mounted) {
      throw CryptoFailure();
    }
    final entry = (profile?['verifiedChats'] as Map?)?[group] as Map?;
    final label = profile?['group'] == group
        ? profile!['peerName']
        : entry?['name'];
    if (!await confirmRosterChange(
          context,
          group: group,
          adding: t['action'] == 'add',
          chatName: label is String
              ? label
              : tr('Приватный чат', 'Private chat'),
          deviceName: tr('Устройство участника', 'Participant’s device'),
          description:
              "${t['device']}\n${deviceFingerprint(key) ?? key}\n${t['committer']}",
          tr: tr,
        ) ||
        epoch != generation) {
      if (epoch == generation) declinedRoster.add(t['id'] as String);
      throw CryptoFailure();
    }
    await crypto('roster_approve', {
      'group': group,
      'device': t['device'],
      'epoch': t['epoch'],
      'action': t['action'],
      'approver': t['committer'],
      if (t['action'] == 'add') 'transition': t,
      ...certificate,
      'confirmed': true,
    });
  }

  Future<void> pump() async {
    final groups = deliveryGroups;
    if (busy ||
        reauthenticating ||
        connectionState == 'auth' ||
        store == null ||
        !mounted ||
        groups.isEmpty) {
      return;
    }
    final epoch = generation;
    busy = true;
    timer?.cancel();
    var nextDelay = const Duration(seconds: 3);
    try {
      final progress = await delivery!.tick(
        groups.first,
        listedGroups: groups.length > 1 ? groups : const [],
      );
      if (!mounted || epoch != generation) return;
      nextDelay = progress.delay;
      failures = 0;
      online = progress.connected;
      connectionState = online ? 'connected' : 'offline';
      lite = progress.weak || delivery!.receiptError != null;
      if (callsForeground) unawaited(directCall?.poll());
      if (online && profile?['trustConfirmed'] == true) {
        unawaited(attachments?.resume(explicit: false, weak: lite));
      }
      error = progress.heldGroups.contains(profile?['group'])
          ? tr(
              'Некоторые сообщения остались на этом устройстве. Проверьте участников чата перед повторной отправкой.',
              'Some messages are still on this device. Check the chat members before sending them again.',
            )
          : null;
    } catch (failure) {
      if (epoch != generation) return;
      online = false;
      failures++;
      if (failure is StateError &&
          failure.message == 'DIRECTORY_HANDOFF_REQUIRED') {
        connectionState = 'keys';
        error = tr(
          'Не удалось подтвердить устройства собеседника. Сообщение сохранено и будет отправлено после проверки.',
          'Could not verify the contact’s devices. Your message is saved and will be sent after verification.',
        );
      } else if (failure is CryptoFailure) {
        connectionState = 'keys';
        error = tr(
          'Ошибка ключей или хранилища. Событие не подтверждено; проверьте профиль.',
          'Key or storage error. The event was not acknowledged; check this profile.',
        );
      } else if (failure is ApiFailure && failure.status == 401) {
        requireSignIn();
      } else if (failure is ApiFailure &&
          failure.code == 'CONVERSATION_MESSAGES_BLOCKED') {
        connectionState = 'server';
        error = tr(
          'Доставка сообщений в этом чате приостановлена. Очередь сохранена.',
          'Message delivery in this chat is paused. Your queue is saved.',
        );
      } else if (failure is ApiFailure) {
        connectionState = 'server';
        error = tr(
          'Сервер отклонил запрос. Очередь сохранена; повторите соединение.',
          'Server rejected the request. Your queue is saved; reconnect to retry.',
        );
      } else {
        connectionState = 'offline';
        error = tr(
          'Нет связи с сервером. Очередь сохранена.',
          'Cannot reach the server. Your queue is saved.',
        );
      }
    } finally {
      if (epoch == generation) {
        if (store != null && profile != null) {
          try {
            await reload();
          } catch (_) {
            online = false;
            connectionState = 'keys';
            failures++;
            error = tr(
              'Локальное хранилище недоступно. Заблокируйте профиль и откройте его снова.',
              'Local store is unavailable. Lock and reopen this profile.',
            );
          }
        }
        busy = false;
        if (mounted && store != null && deliveryGroups.isNotEmpty) {
          setState(() {});
          if (connectionState != 'auth') {
            final delay = failures == 0
                ? nextDelay
                : Duration(seconds: min(30, 1 << min(failures, 5)));
            timer = Timer(
              delay +
                  Duration(
                    milliseconds: Random().nextInt(
                      delay.inMilliseconds < 1000 ? 100 : 600,
                    ),
                  ),
              () => unawaited(pump()),
            );
          }
        }
      }
    }
  }

  String messageId() {
    final r = Random.secure();
    final b = List.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 15) | 64;
    b[8] = (b[8] & 63) | 128;
    final h = b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<void> send() async {
    final text = composer.text.trim();
    final epoch = generation;
    final group = profile?['group'] as String?;
    final active = drafts;
    if (sending ||
        text.isEmpty ||
        group == null ||
        active == null ||
        !active.readyFor(group) ||
        profile?['trustConfirmed'] != true) {
      return;
    }
    bool persisted = false;
    setState(() {
      sending = true;
      sendError = null;
    });
    try {
      await active.enqueue(group, messageId());
      persisted = true;
      if (epoch != generation || profile?['group'] != group) return;
      unawaited(pump());
      await reload(follow: true);
    } catch (_) {
      if (mounted && epoch == generation && profile?['group'] == group) {
        setState(
          () => sendError = persisted
              ? tr(
                  'Сообщение в очереди. Экран не обновился; откройте профиль снова.',
                  'Message is queued. The view could not refresh; reopen this profile.',
                )
              : tr(
                  'Сообщение не сохранено. Проверьте ключи и повторите отправку.',
                  'Message was not saved. Check your keys and send again.',
                ),
        );
      }
    } finally {
      if (mounted && epoch == generation) setState(() => sending = false);
    }
  }

  Future<void> react(String id, String sender, String emoji) async {
    final epoch = generation;
    final view = chatView;
    final group = profile?['group'] as String?;
    final active = drafts;
    if (sending ||
        group == null ||
        active == null ||
        !active.readyFor(group) ||
        profile?['trustConfirmed'] != true) {
      return;
    }
    var persisted = false;
    setState(() {
      sending = true;
      sendError = null;
    });
    try {
      await active.enqueueReaction(group, messageId(), (
        id: id,
        sender: sender,
        emoji: emoji,
      ));
      persisted = true;
      if (!mounted ||
          generation != epoch ||
          chatView != view ||
          profile?['group'] != group) {
        return;
      }
      unawaited(pump());
      await reload();
    } catch (_) {
      if (mounted &&
          generation == epoch &&
          chatView == view &&
          profile?['group'] == group) {
        setState(
          () => sendError = persisted
              ? tr(
                  'Реакция в очереди. Не удалось обновить экран.',
                  'Reaction is queued. The view could not refresh.',
                )
              : tr(
                  'Реакция не сохранена. Проверьте ключи и повторите.',
                  'Reaction was not saved. Check your keys and retry.',
                ),
        );
      }
    } finally {
      if (mounted && generation == epoch) setState(() => sending = false);
    }
  }

  /// Forwards one stored message into a conversation the user picks.
  ///
  /// Only the source coordinates travel to the core: it re-reads the body from
  /// this device's store, so the forwarded text cannot be edited into a
  /// misquote before it is queued. The destination may be a different group than
  /// the one being read, so this deliberately does not touch the open profile.
  Future<void> forwardMessage(String id, String sender) async {
    final view = chatView;
    final source = profile?['group'] as String?;
    final dialogContext = navigator.currentContext;
    if (dialogContext == null ||
        profile?['trustConfirmed'] != true ||
        sending ||
        source == null) {
      return;
    }
    final verified = profile?['verifiedChats'] as Map?;
    final targets = <({String group, String name})>{
      for (final entry in (verified ?? const {}).entries)
        if (entry.key is String && entry.value is Map)
          if ((entry.value as Map)['name'] is String)
            (
              group: entry.key as String,
              name: (entry.value as Map)['name'] as String,
            ),
    }.toList()..sort((a, b) => a.name.compareTo(b.name));
    if (targets.isEmpty) {
      if (mounted) {
        setState(
          () => sendError = tr(
            'Пересылать пока некуда: подтверждённых чатов нет.',
            'Nothing to forward to yet: no verified chats.',
          ),
        );
      }
      return;
    }
    final choice = await showDialog<({String group, String name})>(
      context: dialogContext,
      builder: (dialog) => SimpleDialog(
        title: Text(tr('Переслать в чат', 'Forward to chat')),
        children: [
          for (final target in targets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, target),
              child: Row(
                children: [
                  PeerAvatar(
                    username: target.name,
                    radius: 14,
                    route: null,
                    fetch: (route, {data}) => api(route, data: data),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      target.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog),
            child: Text(tr('Отмена', 'Cancel')),
          ),
        ],
      ),
    );
    if (choice == null || !mounted || view != chatView) return;
    final epoch = generation;
    setState(() {
      sending = true;
      sendError = null;
    });
    try {
      await crypto('queue', {
        'group': choice.group,
        'id': messageId(),
        'text': '',
        'forwardFrom': {'id': id, 'sender': sender},
      });
      if (!mounted || epoch != generation) return;
      unawaited(pump());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr('Переслано в «${choice.name}»', 'Forwarded to “${choice.name}”'),
            ),
          ),
        );
      }
    } on CryptoFailure {
      if (mounted && epoch == generation) {
        setState(
          () => sendError = tr(
            'Пересылка не сохранена: исходное сообщение недоступно на этом устройстве.',
            'Forward was not saved: the original is unavailable on this device.',
          ),
        );
      }
    } finally {
      if (mounted && epoch == generation) setState(() => sending = false);
    }
  }

  Future<void> changeMessage(
    String id,
    String sender, {
    String? original,
  }) async {
    // This State owns MaterialApp; its context is above localization/navigation.
    final dialogContext = navigator.currentContext;
    if (dialogContext == null) return;
    final epoch = generation;
    final view = chatView;
    final group = profile?['group'] as String?;
    final active = drafts;
    bool available() =>
        mounted &&
        generation == epoch &&
        chatView == view &&
        group != null &&
        profile?['group'] == group &&
        profile?['trustConfirmed'] == true &&
        identical(drafts, active) &&
        active?.readyFor(group) == true &&
        !sending;
    if (!available()) return;

    Future<void> persist(String? replacement) async {
      if (!available()) throw StateError('Conversation is no longer available');
      setState(() {
        sending = true;
        sendError = null;
      });
      try {
        final target = (id: id, sender: sender);
        if (replacement == null) {
          await active!.enqueueDelete(group!, messageId(), target);
        } else {
          await active!.enqueueEdit(group!, messageId(), target, replacement);
        }
        if (!mounted ||
            generation != epoch ||
            chatView != view ||
            profile?['group'] != group) {
          return;
        }
        unawaited(pump());
        try {
          await reload();
        } catch (_) {
          if (mounted &&
              generation == epoch &&
              chatView == view &&
              profile?['group'] == group) {
            setState(
              () => sendError = tr(
                'Изменение в очереди. Не удалось обновить экран.',
                'Change is queued. The view could not refresh.',
              ),
            );
          }
        }
      } finally {
        if (mounted && generation == epoch) setState(() => sending = false);
      }
    }

    if (original != null) {
      await showDialog<void>(
        context: dialogContext,
        builder: (_) =>
            MessageEditDialog(original: original, tr: tr, save: persist),
      );
    } else {
      final confirmed = await showDialog<bool>(
        context: dialogContext,
        builder: (dialog) => AlertDialog(
          title: Text(tr('Удалить сообщение?', 'Delete message?')),
          content: Text(
            tr(
              'Запрос на удаление отправится участникам, когда появится связь. У них могут остаться сохранённые копии.',
              'A deletion request will reach participants when a connection is available. They may retain saved copies.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('Удалить', 'Delete')),
            ),
          ],
        ),
      );
      if (confirmed != true || !available()) return;
      try {
        await persist(null);
      } catch (_) {
        if (mounted &&
            generation == epoch &&
            chatView == view &&
            profile?['group'] == group) {
          setState(
            () => sendError = tr(
              'Запрос на удаление не сохранён. Повторите попытку.',
              'Deletion request was not saved. Retry.',
            ),
          );
        }
      }
    }
  }

  void lock() {
    archiveEvents.add(ArchiveEvent.lock);
    closeInlineMedia();
    generation++;
    unreadChats = 0;
    ownerPhotoRevision = 0;
    directoryLabels.clear();
    declinedRoster.clear();
    navigator.currentState?.popUntil((route) => route.isFirst);
    enrollingPasskey = false;
    savingBackgroundLock = backgroundLockSaveFailed = false;
    desktopNotifications.cancel();
    changingNotifications = notificationSaveFailed = false;
    notificationBackend = null;
    timer?.cancel();
    delivery?.close();
    transport?.close();
    session?.close();
    session = null;
    nativePasskeys = null;
    sessionInactivity = null;
    transport = null;
    http?.close(force: true);
    releaseLocalStore();
    setState(() {
      store = null;
      showLocalUnlock = true;
      profile = null;
      messages = [];
      queued = 0;
      olderHistory = pinnedMessage = peerRevocation = null;
      restoredHistoryGroup = null;
      devices = [];
      composer.clear();
      showUnlockPassword = false;
      pass.clear();
      error = null;
      sendError = null;
      deviceError = null;
      revokingDevice = false;
      labRemovalAvailable = false;
      online = false;
      lite = false;
      busy = false;
      sending = false;
      reauthenticating = false;
      failures = 0;
      connectionState = "offline";
    });
  }

  Future<void> verifyKeys(BuildContext context) async {
    final selected = profile;
    final group = selected?['group'];
    final peer = selected?['peerDevice'];
    final key = selected?['peerKey'];
    if (group is! String || peer is! String || key is! String) return;
    final view = chatView;
    final epoch = generation;
    bool current() =>
        mounted &&
        generation == epoch &&
        chatView == view &&
        profile?['peerDevice'] == peer &&
        profile?['peerKey'] == key &&
        profile?['group'] == group;
    try {
      final me = await crypto('identity');
      if (!context.mounted || !current()) return;
      if (!await compareDeviceKey(
            context,
            me['public_key'] as String,
            key,
            tr,
          ) ||
          !current()) {
        return;
      }
      await crypto('pin', {
        'identity': peer,
        'public_key': key,
        'confirmed': true,
      });
      if (!current()) return;
      await persistProfile({...profile!, 'trustConfirmed': true});
      if (current()) setState(() {});
    } catch (_) {
      if (context.mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                'Не удалось подтвердить ключ. Попробуйте ещё раз.',
                'Key verification failed. Try again.',
              ),
            ),
          ),
        );
      }
    }
  }

  String? unseenId, unseenGroup;
  bool markingSeen = false;

  void markConversationSeen(BuildContext context) {
    final id = unseenId;
    final group = unseenGroup;
    if (markingSeen ||
        id == null ||
        group == null ||
        profile?['group'] != group ||
        tab != 0 ||
        !callsForeground ||
        ModalRoute.of(context)?.isCurrent != true ||
        !chatScroll.hasClients ||
        chatScroll.position.extentAfter > 2) {
      return;
    }
    markingSeen = true;
    unawaited(
      crypto('conversation_seen', {'group': group, 'id': id})
          .then((_) {
            if (unseenGroup == group && unseenId == id) unseenId = null;
          })
          .catchError((_) {})
          .whenComplete(() => markingSeen = false),
    );
  }

  Future<void> leaveConversation() async {
    if (busy || sending || profile?['group'] == null) return;
    timer?.cancel();
    await persistProfile(
      {
        ...profile!,
        if (profile!['trustConfirmed'] == true)
          'lastDeliveryGroup': profile!['group'],
      }..remove('group'),
    );
    if (mounted) {
      setState(() {
        messages = [];
        queued = 0;
      });
      unawaited(pump());
    }
  }

  Future<dynamic> Function(Map<String, dynamic>)? establishRequest() {
    final owner = session;
    final handoff = establishHandoff;
    final epoch = generation;
    if (owner == null || handoff == null) return null;
    void checkOwner() {
      if (!mounted ||
          epoch != generation ||
          !identical(session, owner) ||
          !identical(establishHandoff, handoff)) {
        throw StateError('ESTABLISH_HANDOFF_REQUIRED');
      }
    }

    return (prepared) async {
      checkOwner();
      final body = Map<String, dynamic>.unmodifiable({
        ...prepared,
        if (prepared['binding'] case final Map binding)
          'binding': Map<String, dynamic>.unmodifiable(binding),
      });
      final result = await api(
        '/v1/conversations/establish',
        data: body,
        guard: (write) {
          checkOwner();
          handoff.run(body, write);
        },
      );
      checkOwner();
      return result;
    };
  }

  Widget directory({
    bool contactsOnly = false,
    bool desktopPane = false,
  }) => AccountHub(
    desktopPane: desktopPane,
    key: ValueKey((contactsOnly, profile?['deviceId'])),
    contactsOnly: contactsOnly,
    russian: ru,
    profile: profile!,
    crypto: crypto,
    api: (route, {data}) => api(route, data: data),
    channelApi: session!.request,
    rosterRequest: _bindRosterRequest(),
    establishRequest: establishRequest(),
    onDirectory: updateDirectoryLabels,
    onShowContacts: () => selectTab(contactsTab),
    onUnreadChats: (count) {
      if (mounted && unreadChats != count) setState(() => unreadChats = count);
    },
    onMute: (Platform.isAndroid || Platform.isLinux)
        ? (group, muted) =>
              changeNotificationPolicy((prefs) => prefs.setMute(group, muted))
        : null,
    mediaAttachments: (group) {
      final activeSession = session!;
      final activeGeneration = generation;
      Future<Map<String, dynamic>> command(
        String op,
        Map<String, dynamic> args,
      ) {
        if (activeGeneration != generation ||
            !identical(activeSession, session)) {
          throw CryptoFailure();
        }
        return crypto(op, args);
      }

      return PrivateAttachments(
        group,
        command,
        SessionBlobs(activeSession, group, command),
        () {},
      );
    },
    saveProfile: persistProfile,
    saveChanges: (changes, removed) =>
        persistProfile(changes, removedFields: removed),
    openChat: (group, peer, name, key) async {
      if (profile?['group'] == group &&
          profile?['peerDevice'] == peer &&
          profile?['peerKey'] == key &&
          profile?['trustConfirmed'] == true) {
        if (tab != 0) selectTab(0);
        return;
      }
      if (sending || attachments?.busy == true || directCall?.active == true) {
        throw StateError('Conversation operation in progress');
      }
      await persistProfile({
        ...profile!,
        'group': group,
        'peerDevice': peer,
        'peerName': name,
        'peerKey': key,
        'trustConfirmed': true,
        'verifiedChats': {
          ...?profile!['verifiedChats'] as Map?,
          group: {'device': peer, 'key': key, 'name': name},
        },
      });
      if (mounted && tab != 0) selectTab(0);
      unawaited(refreshPeerLabel());
      await reload();
      if (mounted) setState(() {});
      unawaited(pump());
    },
  );

  Future<void> setChatStyle(String key, Object value) async {
    final epoch = generation;
    try {
      await persistProfile({key: value}, removedFields: {});
      if (mounted && generation == epoch) setState(() {});
    } catch (_) {
      if (mounted && generation == epoch) {
        setState(() => appearanceSaveFailed = true);
      }
    }
  }

  Widget conversationPane(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) markConversationSeen(context);
    });
    final scheme = Theme.of(context).colorScheme;
    final wallpaper = chatBackground(
      profile,
      profile?['group'] as String?,
      scheme.brightness == Brightness.dark,
    );
    final desktop = usesDesktopConversationLayout(context);
    final dark = scheme.brightness == Brightness.dark;
    final dimming = chatDimming(profile, profile?['group'] as String?, dark);
    final background = desktop && dark && wallpaper == 'default'
        ? Color.alphaBlend(
            Colors.black.withValues(alpha: dimming / 100),
            const Color(0xff0e1621),
          )
        : chatBackgroundColor(scheme, wallpaper, dimming: dimming);
    final factor = switch (profile?['chatTextSize']) {
      'larger' => 1.15,
      'largest' => 1.3,
      _ => 1.0,
    };
    return NotificationListener<ScrollEndNotification>(
      onNotification: (_) {
        markConversationSeen(context);
        return false;
      },
      child: ColoredBox(
        color: background,
        child: CustomPaint(
          painter:
              !desktop &&
                  wallpaper == 'default' &&
                  !lite &&
                  !MediaQuery.highContrastOf(context)
              ? ChatContours(scheme.onSurface.withValues(alpha: .055))
              : null,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: ChatTextScaler(
                MediaQuery.textScalerOf(context),
                factor,
              ),
            ),
            child: Builder(builder: chat),
          ),
        ),
      ),
    );
  }

  void selectTab(int value) {
    setState(() => tab = value);
    if (value == settingsTab) unawaited(loadDevices());
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: navigator,
    title: 'SecureMesh',
    debugShowCheckedModeBanner: false,
    themeMode: theme,
    theme: messengerTheme(Brightness.light),
    darkTheme: messengerTheme(Brightness.dark),
    builder: (context, child) => SessionActivityBoundary(
      onActivity: () {
        vaultLifecycle.activity();
        archiveEvents.add(ArchiveEvent.activity);
        if (store != null &&
            connectionState != 'auth' &&
            profile?['trustState'] != 'DEVICE_PENDING_TRUST') {
          unawaited(sessionInactivity?.recordActivity());
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: concealed,
            child: Offstage(offstage: concealed, child: child!),
          ),
          if (concealed)
            ColoredBox(color: Theme.of(context).colorScheme.surface),
        ],
      ),
    ),
    home: Builder(
      builder: (ctx) {
        final width = MediaQuery.sizeOf(ctx).width;
        final inChat = store != null && profile?['group'] != null && tab == 0;
        final desktopSplit = usesDesktopConversationLayout(ctx);
        final wide = desktopSplit || width >= 980;
        final rail = width >= 760 && store != null;
        final compactChat = inChat && !rail;
        final floatingTabs = store != null && !rail && !compactChat;
        final trustedOwner =
            profile?['trustState'] == 'DEVICE_TRUSTED' &&
            (profile?['requiresEnrollment'] != true ||
                profile?['enrollmentVerified'] == true);
        final destinations = [
          (Icons.forum_outlined, Icons.forum, tr('Чаты', 'Chats')),
          (
            Icons.account_circle_outlined,
            Icons.account_circle,
            tr('Контакты', 'Contacts'),
          ),
          (
            Icons.settings_outlined,
            Icons.settings,
            tr('Настройки', 'Settings'),
          ),
          (Icons.person_outline, Icons.person, tr('Профиль', 'Profile')),
        ];
        return PopScope(
          canPop:
              !compactChat && tab == 0 && (store != null || !showLocalUnlock),
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (compactChat) {
              unawaited(leaveConversation());
            } else if (tab != 0) {
              if (tab == settingsTab &&
                  settingsNavigation.currentState?.backToMenu() == true) {
                return;
              }
              selectTab(0);
            } else if (store == null) {
              backToWelcome();
            }
          },
          child: Scaffold(
            extendBody: floatingTabs,
            drawer: desktopSplit && tab == 0 && store != null
                ? Drawer(
                    child: SafeArea(
                      child: ListView(
                        children: [
                          ListTile(
                            title: const Text('SecureMesh'),
                            subtitle: Text('@${profile?['username'] ?? ''}'),
                          ),
                          const Divider(),
                          for (final (index, destination)
                              in destinations.indexed)
                            ListTile(
                              leading: Icon(destination.$1),
                              title: Text(destination.$3),
                              selected: tab == index,
                              onTap: () {
                                Navigator.of(ctx).pop();
                                selectTab(index);
                              },
                            ),
                        ],
                      ),
                    ),
                  )
                : null,
            appBar: store == null
                ? AppBar(
                    title: const Text('SecureMesh'),
                    actions: [
                      TextButton(
                        onPressed: loading
                            ? null
                            : () => changeAppearance(russian: !ru),
                        child: const Text('RU / EN'),
                      ),
                    ],
                  )
                : null,
            body: SafeArea(
              bottom: !floatingTabs,
              child: store == null
                  ? (showLocalUnlock ? unlockScreen(ctx) : welcomeScreen(ctx))
                  : Row(
                      children: [
                        if (rail && !(desktopSplit && tab == 0))
                          NavigationRail(
                            selectedIndex: tab,
                            onDestinationSelected: selectTab,
                            labelType: NavigationRailLabelType.all,
                            destinations: [
                              for (final (icon, active, label) in destinations)
                                NavigationRailDestination(
                                  icon: Icon(icon),
                                  selectedIcon: Icon(active),
                                  label: Text(label),
                                ),
                            ],
                          ),
                        Expanded(
                          child: Column(
                            children: [
                              if (connectionState == 'auth')
                                ListTile(
                                  title: Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      tr(
                                        'Сеанс завершён. Очередь сообщений сохранена.',
                                        'Your session ended. Your message queue is saved.',
                                      ),
                                    ),
                                  ),
                                  trailing: canReauthenticate(profile!)
                                      ? TextButton(
                                          onPressed: reauthenticating
                                              ? null
                                              : () => signInAgain(ctx),
                                          child: Text(
                                            tr('Войти снова', 'Sign in again'),
                                          ),
                                        )
                                      : null,
                                  subtitle: canReauthenticate(profile!)
                                      ? null
                                      : Text(
                                          tr(
                                            'Для повторного входа этому профилю не хватает данных аккаунта.',
                                            'This profile is missing the account details required to sign in again.',
                                          ),
                                        ),
                                ),
                              if (directCall case final PrivateCall current)
                                CallPanel(current, tr),
                              Expanded(
                                child: tab == contactsTab
                                    ? directory(contactsOnly: true)
                                    : tab == profileTab || tab == settingsTab
                                    ? Builder(
                                        builder: (pane) => settings(
                                          pane,
                                          profileTab: tab == profileTab,
                                        ),
                                      )
                                    : wide
                                    ? DesktopChatSplit(
                                        adjustable: desktopSplit,
                                        directory: directory(
                                          desktopPane: desktopSplit,
                                        ),
                                        conversation: inChat
                                            ? conversationPane(ctx)
                                            : Center(
                                                child: Text(
                                                  tr(
                                                    'Выберите переписку',
                                                    'Select a conversation',
                                                  ),
                                                ),
                                              ),
                                        resizeLabel: tr(
                                          'Ширина списка чатов',
                                          'Chat list width',
                                        ),
                                      )
                                    : inChat
                                    ? conversationPane(ctx)
                                    : directory(),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
            bottomNavigationBar: floatingTabs
                ? MessengerTabBar(
                    destinations: destinations,
                    selected: tab,
                    onSelect: selectTab,
                    unreadChats: trustedOwner ? unreadChats : 0,
                    unreadLabel: tr(
                      'Непрочитанные чаты: $unreadChats',
                      'Unread chats: $unreadChats',
                    ),
                    profileAvatar: PeerAvatar(
                      key: ValueKey((session, ownerPhotoRevision)),
                      route: trustedOwner ? '/v1/users/me/photo' : null,
                      fetch: (route, {data}) =>
                          session!.request(route, data: data),
                      username: profile?['username'] as String? ?? '',
                    ),
                  )
                : null,
          ),
        );
      },
    ),
  );
  Widget welcomeScreen(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Icon(
                    Icons.forum_rounded,
                    color: Theme.of(context).colorScheme.onPrimaryContainer,
                    size: 34,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              tr('Добро пожаловать в SecureMesh', 'Welcome to SecureMesh'),
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 8),
            Text(
              tr(
                'Личные сообщения защищены сквозным шифрованием.',
                'Personal messages use end-to-end encryption.',
              ),
            ),
            const SizedBox(height: 24),
            if (hasSavedProfiles) ...[
              FilledButton(
                onPressed: () => openSavedProfile(context, signIn: true),
                child: Text(tr('Открыть сохранённый профиль', 'Open a saved profile')),
              ),
              OutlinedButton(
                onPressed: () => showAccount(context, signIn: true),
                child: Text(tr('Войти в другой аккаунт', 'Sign in to another account')),
              ),
              TextButton(
                onPressed: () => showAccount(context),
                child: Text(tr('Создать аккаунт', 'Create account')),
              ),
            ] else ...[
              FilledButton(
                onPressed: () => showAccount(context),
                child: Text(tr('Создать аккаунт', 'Create account')),
              ),
              OutlinedButton(
                onPressed: () => openSavedProfile(context, signIn: true),
                child: Text(tr('Войти на этом устройстве', 'Sign in on this device')),
              ),
            ],
            TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(tr('Как вернуть доступ', 'Regain access')),
                  content: SingleChildScrollView(
                    child: Text(
                      tr(
                        'Откройте прежний профиль с паролем хранилища. На новом устройстве войдите в аккаунт и подтвердите подключение на доверенном устройстве. История не перенесётся автоматически.\n\nСохранённую копию можно открыть с её паролем только для чтения. Без ключей восстановить переписку через сервер нельзя.',
                        'Open your original profile with its store passphrase. On a new device, sign in and approve linking on a trusted device. History is not transferred automatically.\n\nOpen a saved copy with its passphrase for read-only access. The server cannot recover messages without your keys.',
                      ),
                    ),
                  ),
                  actions: [
                    ProfileArchiveAction(
                      russian: ru,
                      events: archiveEvents.stream,
                    ),
                    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
                      TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          setState(() {
                            showLocalUnlock = true;
                            resumeAccountOnUnlock = true;
                          });
                          unawaited(pickOriginalProfile(context));
                        },
                        child: Text(
                          tr('Открыть исходный файл профиля', 'Open original profile file'),
                        ),
                      ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(tr('Закрыть', 'Close')),
                    ),
                  ],
                ),
              ),
              child: Text(tr('Как вернуть доступ', 'Regain access')),
            ),
            OfficialHelp(russian: ru),
          ],
        ),
      ),
    ),
  );

  Widget unlockScreen(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                Icons.lock_outline,
                size: 40,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 24),
              Text(
                tr('Откройте свой профиль', 'Unlock your profile'),
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 12),
              Text(
                tr(
                  'После сброса пароля аккаунта используйте прежний пароль профиля или настроенную системную разблокировку.',
                  'After an account password reset, use your previous profile passphrase or a system unlock method you already set up.',
                ),
              ),
              const SizedBox(height: 24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.account_circle_outlined),
                title: Text(
                  path.text.isEmpty
                      ? tr('Выбрать профиль', 'Choose a profile')
                      : (selectedProfile?.title(ru) ??
                            File(path.text).uri.pathSegments.last),
                ),
                subtitle: selectedProfile == null
                    ? null
                    : Text(selectedProfile!.details(context, ru)),
                trailing: const Icon(Icons.expand_more),
                onTap: loading || choosing
                    ? null
                    : () => chooseProfile(context),
              ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(
                  tr('Файл профиля', 'Profile file'),
                ),
                children: [
                  ProfileArchiveAction(
                    russian: ru,
                    events: archiveEvents.stream,
                  ),
                  if (Platform.isLinux ||
                      Platform.isWindows ||
                      Platform.isMacOS)
                    TextButton.icon(
                      icon: const Icon(Icons.folder_open_outlined),
                      onPressed: loading || choosing
                          ? null
                          : () => pickOriginalProfile(context),
                      label: Text(
                        tr(
                          'Найти файл профиля на диске',
                          'Browse for the original profile file',
                        ),
                      ),
                    ),
                  TextField(
                    controller: path,
                    onChanged: (_) => setState(() {
                      selectedProfile = null;
                      pass.clear();
                      showUnlockPassword = false;
                      error = null;
                    }),
                    enabled: !loading && !choosing,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: tr('Файл профиля', 'Profile file'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                enabled: !loading && !choosing,
                controller: pass,
                obscureText: !showUnlockPassword,
                enableSuggestions: false,
                autocorrect: false,
                onSubmitted: (_) => unlock(context),
                decoration: InputDecoration(
                  labelText: tr('Пароль хранилища', 'Store passphrase'),
                  suffixIcon: IconButton(
                    tooltip: showUnlockPassword
                        ? tr('Скрыть пароль', 'Hide password')
                        : tr('Показать пароль', 'Show password'),
                    icon: Icon(
                      showUnlockPassword
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                    onPressed: () => setState(
                      () => showUnlockPassword = !showUnlockPassword,
                    ),
                  ),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: loading ? null : () => unlock(context),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    loading
                        ? tr('Открываем…', 'Unlocking…')
                        : tr('Открыть профиль', 'Unlock profile'),
                  ),
                ),
              ),
              if (Platform.isAndroid ||
                  Platform.isIOS ||
                  DesktopProfileKeyring.supported)
                ProfileBiometricActions(
                  desktopKeyring: DesktopProfileKeyring.supported,
                  path: path,
                  disabled: loading || choosing,
                  russian: ru,
                  perform: (action) => unlock(context, biometric: action),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 24),
              TextButton(
                onPressed: loading ? null : backToWelcome,
                child: Text(tr('К выбору способа входа', 'Back to welcome')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  Future<void> chooseAttachment(
    BuildContext context, {
    bool clipboardPhoto = false,
    List<dynamic>? droppedPaths,
  }) async {
    final current = attachments;
    if (current == null || current.busy || profile?['trustConfirmed'] != true) {
      return;
    }
    await current.stageSelection(() async {
      bool active() =>
          context.mounted &&
          identical(attachments, current) &&
          profile?['trustConfirmed'] == true;
      Uint8List? preview;
      final List<XFile> files;
      if (clipboardPhoto) {
        try {
          preview = await readClipboardPhoto();
        } catch (_) {
          if (context.mounted && active()) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  tr(
                    'Не удалось вставить изображение (PNG или JPEG до 4 МиБ).',
                    'Could not paste the image (PNG or JPEG up to 4 MiB).',
                  ),
                ),
              ),
            );
          }
          return null;
        }
        if (!context.mounted || !active()) return null;
        if (preview == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                tr(
                  'В буфере нет поддерживаемого изображения.',
                  'No supported image in the clipboard.',
                ),
              ),
            ),
          );
          return null;
        }
        files = [
          XFile.fromData(
            preview,
            path: 'clipboard-image.png',
            mimeType: 'image/png',
          ),
        ];
      } else if (droppedPaths != null) {
        files = await localDroppedFiles(droppedPaths);
        if (files.isEmpty && context.mounted && active()) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                tr(
                  'Перетащите от одного до восьми локальных файлов.',
                  'Drop one to eight local files.',
                ),
              ),
            ),
          );
        }
      } else {
        files = await openFiles();
      }
      if (files.isEmpty || !active()) return null;
      if (!context.mounted) return null;
      final selection = await showDialog<({List<XFile> files, String caption})>(
        context: context,
        builder: (_) => AttachmentSelection(files, tr, preview: preview),
      );
      return active() ? selection : null;
    });
    if (context.mounted &&
        identical(current, attachments) &&
        current.selectionRemaining > 0 &&
        current.status != null) {
      final count = current.selectionRemaining;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr(
              'Не добавлено файлов в очередь: $count. Выберите их повторно.',
              'Files left out of the queue: $count. Select them again.',
            ),
          ),
        ),
      );
      current.selectionRemaining = 0;
    }
    if (identical(current, attachments) && online && !lite) {
      unawaited(current.resume(explicit: false, weak: false));
    }
  }

  final microphoneButtonKey = GlobalKey();

  Future<void> recordVoice(
    BuildContext context, [
    ValueNotifier<VoiceHold>? hold,
  ]) async {
    final current = attachments;
    if (current == null || current.busy || profile?['trustConfirmed'] != true) {
      return;
    }
    await current.stageMedia('voice', 'voice-note.wav', () async {
      final clip = hold == null
          ? await showDialog<Uint8List>(
              context: context,
              builder: (_) => VoiceDialog(tr),
            )
          : await showHeldVoice(context, tr, hold);
      return identical(attachments, current) &&
              profile?['trustConfirmed'] == true
          ? clip
          : null;
    });
    if (identical(current, attachments) && online && !lite) {
      unawaited(current.resume(explicit: false, weak: false));
    }
  }

  Future<void> captureVideo(BuildContext context) async {
    final current = attachments;
    if (current == null || current.busy || profile?['trustConfirmed'] != true) {
      return;
    }
    await current.stageMedia('video', 'video-message.mp4', () async {
      final clip = await showDialog<Uint8List>(
        context: context,
        builder: (_) => VideoMessageDialog(tr: tr),
      );
      return identical(attachments, current) &&
              profile?['trustConfirmed'] == true
          ? clip
          : null;
    });
    if (identical(attachments, current) && online && !lite) {
      unawaited(current.resume(explicit: false, weak: false));
    }
  }

  Widget attachmentMessage(
    BuildContext context,
    String id,
    Map<String, dynamic> meta,
  ) {
    final name = attachmentName(meta['name'] as String);
    final current = attachments;
    final enabled = current != null && !current.busy;
    final voicePositions = voicePlaybackPositions;
    final group = profile?['group'] as String?;
    final voiceBlob = meta['blobId'] as String?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$name · ${((meta['size'] as int) / 1024).ceil()} KiB'),
        if (meta['caption'] case final String caption)
          MessageMarkup(caption, tr: tr),
        Wrap(
          children: [
            TextButton.icon(
              icon: const Icon(Icons.download_outlined),
              label: Text(
                tr('Сохранить', 'Save'),
                semanticsLabel: tr('Сохранить $name', 'Save $name'),
              ),
              onPressed: enabled
                  ? () => current.download(id, meta, exportAttachment)
                  : null,
            ),
            if (meta['media'] == 'voice' ||
                (supportsVideoMessages && meta['media'] == 'video'))
              TextButton.icon(
                icon: Icon(
                  inlineMedia?.id == id
                      ? Icons.close
                      : Icons.play_circle_outline,
                ),
                label: Text(
                  inlineMedia?.id == id
                      ? tr('Закрыть', 'Close')
                      : meta['media'] == 'voice'
                      ? tr('Прослушать', 'Listen')
                      : tr('Смотреть видео', 'Play video'),
                ),
                onPressed: inlineMedia?.id == id
                    ? closeInlineMedia
                    : !enabled
                    ? null
                    : () {
                        closeInlineMedia();
                        final request = mediaView;
                        unawaited(
                          current.download(id, meta, (_, bytes) async {
                            if (meta['media'] == 'voice') {
                              voiceDuration(bytes);
                            } else if (!isLocalVideo(bytes)) {
                              throw const FormatException();
                            }
                            if (context.mounted &&
                                identical(current, attachments) &&
                                request == mediaView &&
                                callsForeground) {
                              setState(
                                () => inlineMedia = (id: id, bytes: bytes),
                              );
                            }
                            return false;
                          }),
                        );
                      },
              ),
            if (meta['media'] == 'photo')
              TextButton.icon(
                icon: const Icon(Icons.image_outlined),
                label: Text(tr('Посмотреть', 'View')),
                onPressed: enabled
                    ? () => current.download(id, meta, (name, bytes) async {
                        final image = await attachmentPreview(bytes);
                        if (!context.mounted ||
                            !identical(attachments, current)) {
                          image.dispose();
                          return false;
                        }
                        // The dialog's reverse transition may outlive showDialog's result.
                        final route = DialogRoute<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: Text(name),
                            content: RawImage(
                              image: image,
                              fit: BoxFit.contain,
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: Text(tr('Закрыть', 'Close')),
                              ),
                            ],
                          ),
                        );
                        try {
                          await Navigator.of(context).push(route);
                          await route.completed;
                        } finally {
                          image.dispose();
                        }
                        return false;
                      })
                    : null,
              ),
          ],
        ),
        if (inlineMedia case (id: final playing, bytes: final bytes)
            when playing == id)
          if (meta['media'] == 'voice')
            VoicePlayer(
              bytes,
              tr,
              key: ValueKey((group, voiceBlob)),
              transcribeOnOpen: profile?['transcribeOnOpen'] == true,
              resumeAt: group == null || voiceBlob == null
                  ? Duration.zero
                  : voicePositions?.read(group, voiceBlob) ?? Duration.zero,
              onPosition: group == null || voiceBlob == null
                  ? null
                  : (position) =>
                        voicePositions?.save(group, voiceBlob, position),
            )
          else if (supportsVideoMessages && meta['media'] == 'video')
            VideoMessageDialog(
              key: ValueKey(id),
              tr: tr,
              received: bytes,
              inline: true,
              onClose: closeInlineMedia,
            ),
      ],
    );
  }

  Widget attachmentStatus(PrivateAttachments current) {
    final status = current.status;
    final label = switch (status) {
      'size' => tr(
        'Выберите файл размером от 1 байта до 4 МиБ.',
        'Choose a file between 1 byte and 4 MiB.',
      ),
      'failed' => tr(
        'Операция с файлом не удалась. Повторите попытку.',
        'File transfer failed. Try again.',
      ),
      'paused' => tr(
        'Сначала отправляются сообщения. Вложение можно продолжить с сохранённого места.',
        'Messages are sent first. The attachment can resume from its saved position.',
      ),
      'saved' => tr('Файл сохранён', 'File saved'),
      'upload' => tr('Отправка вложения', 'Uploading attachment'),
      'download' => tr('Получение вложения', 'Downloading attachment'),
      _ => '',
    };
    return Column(
      children: [
        if (label.isNotEmpty) Text(label),
        if (current.busy && current.progress != null)
          LinearProgressIndicator(value: current.progress),
        if (current.pending.isNotEmpty)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                tr(
                  'Вложений в очереди: ${current.pending.length}',
                  'Attachments queued: ${current.pending.length}',
                ),
              ),
              TextButton(
                onPressed: current.busy || !online
                    ? null
                    : () => current.resume(explicit: true, weak: lite),
                child: Text(tr('Отправить сейчас', 'Send now')),
              ),
              IconButton(
                tooltip: tr(
                  'Убрать первое вложение из очереди',
                  'Remove first queued attachment',
                ),
                icon: const Icon(Icons.close),
                onPressed: current.busy ? null : current.cancelFirst,
              ),
            ],
          ),
      ],
    );
  }

  Widget chat(BuildContext context) {
    final bySenderAndId = {
      for (final message in messages)
        (message['sender'], message['id']): message,
    };
    String replyPreview(String id, String sender) {
      final original = bySenderAndId[(sender, id)];
      if (original == null) {
        return tr(
          'Исходное сообщение недоступно',
          'Original message unavailable',
        );
      }
      if (original['deleted'] == true) {
        return tr('Сообщение удалено', 'Message deleted');
      }
      return messagePreview(original['text'] as String, tr);
    }

    return chatBody(context, replyPreview, drafts?.reply);
  }

  bool get videoCaptureAvailable =>
      widget.videoCaptureAvailable ?? supportsVideoMessages;

  VoidCallback? videoComposerAction(BuildContext context) =>
      videoCaptureAvailable &&
          attachments?.busy == false &&
          profile?['trustConfirmed'] == true
      ? () => captureVideo(context)
      : null;

  Widget chatBody(
    BuildContext context,
    String Function(String, String) replyPreview,
    ({String id, String sender})? selectedReply,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ConversationHeader(
        peerName: currentPeerLabel,
        avatar: PeerAvatar(
          key: ValueKey(profile!['group']),
          username: currentPeerLabel,
          radius: 19,
          route: currentPeerDetails?.photo,
          fetch: (route, {data}) => api(route, data: data),
        ),
        verified: profile!['trustConfirmed'] == true,
        canCall:
            online &&
            profile?['trustConfirmed'] == true &&
            directCall?.active != true,
        tr: tr,
        onBack: busy || sending ? null : leaveConversation,
        onCall: (video) async {
          final group = profile!['group'] as String;
          final name = profile!['peerName'] as String;
          final view = chatView;
          if (await confirmDirectCall(context, video, name, tr) &&
              context.mounted &&
              view == chatView &&
              profile?['group'] == group) {
            await bindCall(group)?.invite(video);
          }
        },
        onSearch: () {
          final group = profile!['group'] as String;
          final view = chatView;
          final peerName = profile!['peerName'] as String;
          Future<Map<String, dynamic>> searchMessages(
            String query, [
            DateTime? day,
          ]) async {
            if (view != chatView || profile?['group'] != group) {
              throw CryptoFailure();
            }
            final result = await crypto('search_history', {
              'group': group,
              'query': query,
              if (day != null) ...{
                'fromMs': day.millisecondsSinceEpoch,
                'untilMs': DateTime(
                  day.year,
                  day.month,
                  day.day + 1,
                ).millisecondsSinceEpoch,
              },
            });
            if (view != chatView || profile?['group'] != group) {
              throw CryptoFailure();
            }
            return result;
          }

          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => HistorySearch(
                tr: tr,
                peerName: peerName,
                search: (query) => searchMessages(query),
                searchDay: (query, day) => searchMessages(query, day),
              ),
            ),
          );
        },
        onTransfer:
            profile?['trustConfirmed'] == true && supportsLocalProfile(profile!)
            ? () => showLinkedHistory(context)
            : null,
        onSaved: () {
          final epoch = generation;
          final ownProfile = profile!;
          Future<Map<String, dynamic>> local(
            String op,
            Map<String, dynamic> args,
          ) async {
            if (epoch != generation) throw CryptoFailure();
            final result = await crypto(op, args);
            if (epoch != generation) throw CryptoFailure();
            return result;
          }

          Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SavedMessages(
                tr: tr,
                read: (before) => local('favorites_list', {'before': ?before}),
                remove: (entry) async {
                  await local('favorites_set', {
                    'group': entry['group'],
                    'saved': false,
                    'items': [
                      {'id': entry['id'], 'own': entry['own']},
                    ],
                  });
                },
                peerName: (group) {
                  if (group == ownProfile['group']) {
                    return ownProfile['peerName'] as String;
                  }
                  final known = ownProfile['verifiedChats'] as Map?;
                  final entry = known?[group];
                  return entry is Map && entry['name'] is String
                      ? entry['name'] as String
                      : tr('Личный чат', 'Private chat');
                },
              ),
            ),
          );
        },
        onVerify: () => verifyKeys(context),
      ),
      if (!online || lite || queued > 0)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Row(
            children: [
              Icon(
                online ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  online
                      ? (lite
                            ? tr('Слабая сеть', 'Weak connection')
                            : tr('Связь с сервером', 'Connected to server'))
                      : connectionState == 'keys'
                      ? tr('Проверьте ключи', 'Check keys')
                      : connectionState == 'auth'
                      ? tr('Нужен вход', 'Sign in required')
                      : connectionState == 'server'
                      ? tr('Ошибка сервера', 'Server error')
                      : tr('Офлайн', 'Offline'),
                ),
              ),
              if (queued > 0)
                Semantics(
                  liveRegion: true,
                  child: Text(tr('В очереди: $queued', 'Queued: $queued')),
                ),
              IconButton(
                tooltip: tr('Повторить соединение', 'Reconnect'),
                onPressed: () {
                  declinedRoster.clear();
                  unawaited(pump());
                },
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
      if (peerRevocation
          case {
            'group': final String group,
            'sourceEpoch': final int version,
            'count': final int count,
          }
          when profile?['group'] == group)
        PeerRevocationNotice(
          count: count,
          tr: tr,
          onSeen: () async {
            final session = generation, view = chatView;
            try {
              await crypto('roster_notice_seen', {
                'group': group,
                'sourceEpoch': version,
              });
              if (mounted && generation == session && view == chatView) {
                await reload();
              }
            } catch (_) {
              if (context.mounted &&
                  generation == session &&
                  view == chatView) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      tr(
                        'Не удалось сохранить подтверждение. Попробуйте ещё раз.',
                        'Could not save your acknowledgement. Please try again.',
                      ),
                    ),
                  ),
                );
              }
            }
          },
        ),
      if (profile!['trustConfirmed'] != true)
        MaterialBanner(
          content: Text(
            tr(
              'Перед отправкой сравните ключи собеседника.',
              'Compare your contact’s keys before sending.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => verifyKeys(context),
              child: Text(tr('Сравнить ключи', 'Compare keys')),
            ),
          ],
        ),
      if (error != null && connectionState != 'auth')
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      if (profile?['trustConfirmed'] == true &&
          restoredHistoryGroup == profile?['group'] &&
          restoredHistoryGroup != null)
        TextButton.icon(
          icon: const Icon(Icons.history),
          onPressed: () => showLinkedHistory(context, readOnly: true),
          label: Text(
            tr(
              'Ранее · с предыдущего устройства',
              'Earlier · from your previous device',
            ),
          ),
        ),
      Expanded(
        child: messages.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    tr(
                      'Переписка пока пуста. Текст можно поставить в очередь даже без сети.',
                      'No messages yet. You can queue text while offline.',
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ConversationTimeline(
                key: PageStorageKey((generation, profile!['group'])),
                messages: messages,
                scroll: chatScroll,
                replyPreview: replyPreview,
                onCopyToDraft: sending || profile?['trustConfirmed'] != true
                    ? null
                    : (group, text) {
                        if (profile?['group'] != group ||
                            drafts?.readyFor(group) != true) {
                          return;
                        }
                        if (drafts!.copyToEmptyDraft(group, text)) {
                          composerFocus.requestFocus();
                        } else {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                tr(
                                  'В поле сообщения уже есть черновик. Завершите его и попробуйте снова.',
                                  'There is already a draft. Finish it before copying this message.',
                                ),
                              ),
                            ),
                          );
                        }
                      },
                onRetryQueue: () => unawaited(pump()),
                pin: pinnedMessage?['group'] == profile?['group']
                    ? pinnedMessage
                    : null,
                onPin: (item, pinned) async {
                  final group = profile!['group'];
                  await crypto('pin_message_local', {
                    'group': group,
                    'id': item['id'],
                    'own': item['own'],
                    'pinned': pinned,
                  });
                  if (mounted && profile?['group'] == group) await reload();
                },
                onSave: (rows) async {
                  final group = profile!['group'];
                  await crypto('favorites_set', {
                    'group': group,
                    'saved': true,
                    'items': [
                      for (final m in rows) {'id': m['id'], 'own': m['own']},
                    ],
                  });
                },
                onOlder: olderHistory?['group'] == profile?['group']
                    ? () {
                        final group = profile!['group'] as String;
                        final epoch = generation;
                        final view = chatView;
                        final cursor = olderHistory!;
                        final peer = profile!['peerName'] as String;
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => EarlierHistory(
                              initial: cursor,
                              peer: peer,
                              tr: tr,
                              read: (cursor) async {
                                if (generation != epoch ||
                                    view != chatView ||
                                    profile?['group'] != group) {
                                  throw CryptoFailure();
                                }
                                final result = await crypto('history_page', {
                                  'group': group,
                                  'cursor': cursor,
                                });
                                if (generation != epoch ||
                                    view != chatView ||
                                    profile?['group'] != group) {
                                  throw CryptoFailure();
                                }
                                return result;
                              },
                            ),
                          ),
                        );
                      }
                    : null,
                attachment: attachmentMessage,
                onEdit:
                    !sending &&
                        profile?['trustConfirmed'] == true &&
                        drafts?.readyFor(profile?['group'] as String?) == true
                    ? (id, sender, text) =>
                          unawaited(changeMessage(id, sender, original: text))
                    : null,
                onDelete:
                    !sending &&
                        profile?['trustConfirmed'] == true &&
                        drafts?.readyFor(profile?['group'] as String?) == true
                    ? (id, sender) => unawaited(changeMessage(id, sender))
                    : null,
                onReaction:
                    !sending &&
                        profile?['trustConfirmed'] == true &&
                        drafts?.readyFor(profile?['group'] as String?) == true
                    ? (id, sender, emoji) => unawaited(react(id, sender, emoji))
                    : null,
                onReply:
                    !sending &&
                        drafts?.readyFor(profile?['group'] as String?) == true
                    ? (id, sender) {
                        setState(
                          () => drafts!.setReply((id: id, sender: sender)),
                        );
                        composerFocus.requestFocus();
                      }
                    : null,
                onForward: !sending && profile?['trustConfirmed'] == true
                    ? (id, sender) => unawaited(forwardMessage(id, sender))
                    : null,
                senderLabel: senderLabel,
                tr: tr,
              ),
      ),
      if (attachments case final PrivateAttachments current)
        attachmentStatus(current),
      if (selectedReply != null)
        ListTile(
          dense: true,
          leading: const Icon(Icons.reply),
          title: Text(tr('Ответ на сообщение', 'Replying to message')),
          subtitle: Text(
            replyPreview(selectedReply.id, selectedReply.sender),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            tooltip: tr('Отменить ответ', 'Cancel reply'),
            onPressed: sending
                ? null
                : () => setState(() => drafts?.setReply(null)),
            icon: const Icon(Icons.close),
          ),
        ),
      if (sendError != null)
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              sendError!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ),
      DesktopFileDrop(
        onFiles:
            attachments?.busy == false && profile?['trustConfirmed'] == true
            ? (paths) => chooseAttachment(context, droppedPaths: paths)
            : null,
        child: ConversationComposer(
          controller: composer,
          editor: draftLoadFailed
              ? TextButton(
                  onPressed: () => restoreDraft(profile?['group'] as String?),
                  child: Text(
                    tr('Повторить загрузку черновика', 'Retry loading draft'),
                  ),
                )
              : drafts?.readyFor(profile?['group'] as String?) != true
              ? const LinearProgressIndicator()
              : null,
          focusNode: composerFocus,
          tr: tr,
          videoSupported: videoCaptureAvailable,
          onVideo: videoComposerAction(context),
          onFile:
              attachments?.busy == false && profile?['trustConfirmed'] == true
              ? () => chooseAttachment(context)
              : null,
          onPastePhoto:
              clipboardPhotoSupported &&
                  attachments?.busy == false &&
                  profile?['trustConfirmed'] == true
              ? () => chooseAttachment(context, clipboardPhoto: true)
              : null,
          microphoneKey: microphoneButtonKey,
          onVoiceHold:
              attachments?.busy == false && profile?['trustConfirmed'] == true
              ? (hold) => recordVoice(context, hold)
              : null,
          onVoice:
              attachments?.busy == false && profile?['trustConfirmed'] == true
              ? () => recordVoice(context)
              : null,
          onSend:
              profile!['trustConfirmed'] == true &&
                  drafts?.readyFor(profile?['group'] as String?) == true &&
                  !sending
              ? send
              : null,
        ),
      ),
    ],
  );
  Future<void> showLinkedHistory(
    BuildContext context, {
    bool readOnly = false,
  }) async {
    final group = profile!['group'] as String;
    final actor = profile!['deviceId'];
    final account = profile!['userId'];
    final epoch = generation;
    final owner = session;
    void check() {
      if (epoch != generation ||
          owner == null ||
          !identical(session, owner) ||
          profile?['group'] != group ||
          profile?['trustConfirmed'] != true) {
        throw CryptoFailure();
      }
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LinkedHistory(
          vaultLocks: archiveEvents.stream
              .where((event) => event == ArchiveEvent.lock)
              .map<void>((_) {}),
          tr: tr,
          readOnly: readOnly,
          run: (op, input) async {
            check();
            final args = <String, dynamic>{...input, 'group': group};
            if (op != 'list') {
              final self = await api('/v1/users/me') as Map;
              check();
              if (self['userId'] != account ||
                  self['deviceId'] != actor ||
                  self['trustState'] != 'DEVICE_TRUSTED') {
                throw CryptoFailure();
              }
              final devices = await api('/v1/devices') as List;
              check();
              args['activeDevices'] = [
                for (final d in devices)
                  if (d['revoked'] == false &&
                      d['trustState'] == 'DEVICE_TRUSTED')
                    d['id'],
              ];
            }
            return crypto('history_transfer_$op', args);
          },
        ),
      ),
    );
    if (mounted && epoch == generation && profile?['group'] == group) {
      await reload();
    }
  }

  Future<void> loadDevices() async {
    nativePasskeys?.resetAvailability();
    final epoch = generation;
    final request = ++deviceLoad;
    try {
      final result = await api('/v1/devices') as List<dynamic>;
      final self = await api('/v1/users/me') as Map;
      final current = self['deviceId'];
      if (current is! String ||
          current != profile?['deviceId'] ||
          result.where((d) => d['id'] == current).length != 1 ||
          result.any(
            (d) =>
                d.containsKey('isCurrent') &&
                d['isCurrent'] != (d['id'] == current),
          )) {
        throw const FormatException('Inconsistent active device');
      }
      final available = self['labAccountRemoval'] == true;
      if (available &&
          mounted &&
          epoch == generation &&
          profile?['labAccountRemoval'] != true) {
        await persistProfile({...profile!, 'labAccountRemoval': true});
      }
      if (mounted && epoch == generation && request == deviceLoad) {
        setState(() {
          devices = result;
          labRemovalAvailable = available;
          deviceError = null;
        });
      }
    } catch (_) {
      if (mounted && epoch == generation && request == deviceLoad) {
        setState(
          () => deviceError = tr(
            'Не удалось загрузить устройства.',
            'Could not load devices.',
          ),
        );
      }
    }
  }

  Future<int> revokeOthers(Set<String> ids) async {
    final owner = session;
    final epoch = generation;
    final me = profile?['deviceId'];
    if (owner == null ||
        me is! String ||
        revokingDevice ||
        deviceError != null ||
        ids.contains(me)) {
      return -1;
    }
    bool active() =>
        mounted && epoch == generation && identical(session, owner);
    setState(() => revokingDevice = true);
    try {
      final count = await revokeListedDevices(
        ids,
        active: active,
        revoke: (id) async {
          await recordDeviceRevocationIntent(id);
          if (!active()) return;
          await owner.request(
            '/v1/devices/${Uri.encodeComponent(id)}',
            method: 'DELETE',
          );
          if (active()) await rememberDeviceRevocations([id]);
        },
        refresh: () async {
          await loadDevices();
          return active() && deviceError == null ? devices : null;
        },
      );
      return active() ? count : -1;
    } finally {
      if (active()) setState(() => revokingDevice = false);
    }
  }

  Future<void> revokeDevice(String id) async {
    if (revokingDevice || store == null || id == profile?['deviceId']) return;
    final epoch = generation;
    setState(() => revokingDevice = true);
    try {
      await recordDeviceRevocationIntent(id);
      if (!mounted || generation != epoch) return;
      await api('/v1/devices/${Uri.encodeComponent(id)}', method: 'DELETE');
      if (!mounted || generation != epoch) return;
      await rememberDeviceRevocations([id]);
      if (!mounted || generation != epoch) return;
      ++deviceLoad;
      setState(() {
        devices = [
          for (final d in devices)
            if (d['id'] == id) {...d as Map, 'revoked': true} else d,
        ];
        deviceError = null;
      });
      await loadDevices();
    } catch (_) {
      if (mounted && generation == epoch) {
        setState(
          () => deviceError = tr(
            'Отзыв доступа не подтверждён. Обновите список устройств.',
            'Revocation was not confirmed. Refresh the device list.',
          ),
        );
      }
    } finally {
      if (mounted && generation == epoch) {
        setState(() => revokingDevice = false);
      }
    }
  }

  Future<void> setBackgroundLock(bool enabled) async {
    if (savingBackgroundLock || store == null) return;
    final epoch = generation;
    setState(() {
      savingBackgroundLock = true;
      backgroundLockSaveFailed = false;
    });
    try {
      await persistProfile(
        {},
        sessionOnly: true,
        backgroundLockPreference: enabled,
      );
      if (!mounted || epoch != generation) return;
      final state = WidgetsBinding.instance.lifecycleState;
      if (enabled &&
          (state == AppLifecycleState.hidden ||
              state == AppLifecycleState.paused)) {
        lock();
      }
    } catch (_) {
      if (mounted && epoch == generation) {
        setState(() => backgroundLockSaveFailed = true);
      }
    } finally {
      if (mounted && epoch == generation) {
        setState(() => savingBackgroundLock = false);
      }
    }
  }

  Future<void> changeNotificationPolicy(
    NotificationPreferences Function(NotificationPreferences) update,
  ) async {
    final epoch = generation;
    if (changingNotifications || store == null) return;
    desktopNotifications.cancel();
    setState(() {
      changingNotifications = true;
      notificationSaveFailed = false;
    });
    try {
      await persistProfile(
        {},
        sessionOnly: true,
        updateNotificationPolicy: update,
      );
    } catch (_) {
      if (mounted && generation == epoch) notificationSaveFailed = true;
      rethrow;
    } finally {
      if (mounted && generation == epoch) {
        setState(() => changingNotifications = false);
      }
    }
  }

  Future<void> setNotifications(bool enabled) async {
    final epoch = generation;
    if (changingNotifications || store == null) return;
    desktopNotifications.cancel();
    setState(() {
      changingNotifications = true;
      notificationSaveFailed = false;
    });
    try {
      if (Platform.isAndroid &&
          enabled &&
          !await androidNotifications.requestPermission()) {
        if (mounted && generation == epoch) {
          setState(() => notificationBackend = false);
        }
        return;
      }
      if (!mounted || generation != epoch) return;
      await persistProfile(
        {},
        sessionOnly: true,
        notificationPreference: enabled,
      );
      if (generation == epoch && enabled) await desktopNotifications.probe();
    } catch (_) {
      if (mounted && generation == epoch) notificationSaveFailed = true;
    } finally {
      if (mounted && generation == epoch) {
        setState(() => changingNotifications = false);
      }
    }
  }

  Future<void> removeLabAccount(BuildContext context) async {
    final owner = session;
    final device = profile?['deviceId'];
    final file = path.text.trim();
    if (owner == null || device is! String || file.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    final keys = nativePasskeys;
    Future<bool> passkeyAvailable() async {
      if (keys == null || !await keys.removalAvailable) return false;
      try {
        final saved = await owner.request('/v2/auth/passkeys');
        return identical(session, owner) &&
            saved is Map &&
            saved['passkeys'] is List &&
            (saved['passkeys'] as List).isNotEmpty;
      } catch (_) {
        return false;
      }
    }

    Future<bool> confirmedReceipt() async {
      try {
        final receipt = await owner.request(
          '/v1/users/me/removal/receipt/$device',
        );
        return identical(session, owner) &&
            receipt is Map &&
            receipt['removed'] == true &&
            receipt['requestId'] == device;
      } catch (_) {
        return false;
      }
    }

    final receipt = confirmedReceipt();
    final available = passkeyAvailable();
    String? grant;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AccountRemovalDialog(
        russian: ru,
        passkeyAvailable: available,
        removalReceipt: receipt,
        removeWithPasskey: keys == null
            ? null
            : () async {
                if (!identical(session, owner) ||
                    profile?['deviceId'] != device) {
                  throw CryptoFailure();
                }
                grant ??= await keys.confirmRemoval(
                  profile: Map.of(profile!),
                  identity: await crypto('identity'),
                  authenticated: (route, {data, token, notFoundCode}) =>
                      owner.request(route, data: data),
                  sign: (payload) => crypto('sign', {'payload': payload}),
                );
                if (!identical(session, owner) ||
                    profile?['deviceId'] != device) {
                  throw CryptoFailure();
                }
                try {
                  await owner.request(
                    '/v1/users/me/removal',
                    data: {'requestId': device, 'passkeyConfirmation': grant},
                  );
                } on ApiFailure catch (failure) {
                  if (failure.status == 401 || failure.status == 403) {
                    grant = null;
                  }
                  rethrow;
                }
              },
        remove: (password) async {
          final account = profile;
          if (account == null || !identical(session, owner)) {
            throw CryptoFailure();
          }
          final int version = account['credentialVersion'] as int? ?? 1;
          final fields = version == 1
              ? <String, dynamic>{'password': password}
              : await accountCredentialFields(
                  version: version,
                  endpoint: Uri.parse(account['endpoint'] as String),
                  username: account['username'] as String,
                  password: password,
                );
          if (!identical(session, owner) || profile?['deviceId'] != device) {
            throw CryptoFailure();
          }
          await owner.request(
            '/v1/users/me/removal',
            data: {'requestId': device, ...fields},
          );
        },
      ),
    );
    if (confirmed != true || !mounted || !identical(session, owner)) return;
    removingLocal = true;
    lock();
    var localCleanupFailed = false;
    try {
      await closingStore;
      if (Platform.isAndroid ||
          Platform.isIOS ||
          DesktopProfileKeyring.supported) {
        try {
          if (DesktopProfileKeyring.supported) {
            await DesktopProfileKeyring.forget(file);
          } else {
            await profileBiometrics.invokeMethod<void>('forget', {
              'path': file,
              'russian': ru,
            });
          }
        } catch (_) {
          localCleanupFailed = true;
        }
      }
      try {
        await removeLegacyProfileLabel(File(file), await localProfileDirectory());
      } catch (_) {
        localCleanupFailed = true;
      }
      for (final suffix in ['', '-wal', '-shm', '-journal']) {
        final target = File(file + suffix);
        if (await target.exists()) await target.delete();
      }
    } catch (_) {
      localCleanupFailed = true;
    } finally {
      removingLocal = false;
    }
    if (!mounted) return;
    setState(() {
      selectedProfile = null;
      path.clear();
      showUnlockPassword = false;
      showLocalUnlock = false;
    });
    unawaited(checkSavedProfiles());
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          localCleanupFailed
              ? tr(
                  'Аккаунт удалён. Проверьте локальный файл и сохранённый способ входа на этом устройстве.',
                  'Account removed. Check the local profile file and saved unlock method on this device.',
                )
              : tr(
                  'Тестовый аккаунт и локальный профиль удалены.',
                  'Lab account and local profile removed.',
                ),
        ),
      ),
    );
  }

  final settingsNavigation = GlobalKey<SettingsHierarchyState>();
  final appearancePreferences = AppearancePreferences();
  Future<void> appearanceWrites = Future.value();
  bool languageChanged = false, themeChanged = false;
  bool appearanceSaveFailed = false;

  Future<void> restoreAppearance() async {
    try {
      final (mode, russian) = await appearancePreferences.read();
      if (!mounted) return;
      setState(() {
        if (!themeChanged && mode != null) theme = mode;
        if (!languageChanged && russian != null) ru = russian;
      });
    } catch (_) {
      // Platform storage may be unavailable on first startup.
    }
  }

  Future<void> changeAppearance({bool? russian, ThemeMode? mode}) {
    setState(() {
      if (russian != null) {
        ru = russian;
        languageChanged = true;
      }
      if (mode != null) {
        theme = mode;
        themeChanged = true;
      }
      appearanceSaveFailed = false;
    });
    appearanceWrites = appearanceWrites.then((_) async {
      try {
        if (russian != null) await appearancePreferences.saveLanguage(russian);
        if (mode != null) await appearancePreferences.saveTheme(mode);
      } catch (_) {
        if (mounted) setState(() => appearanceSaveFailed = true);
      }
    });
    return appearanceWrites;
  }

  bool get trustedProfile =>
      profile?['trustState'] == 'DEVICE_TRUSTED' &&
      (profile?['requiresEnrollment'] != true ||
          profile?['enrollmentVerified'] == true);

  Widget settings(BuildContext context, {bool profileTab = false}) {
    final ownerSession = session!;
    final trusted = trustedProfile;
    OwnerProfileHeader ownerHeader({required bool expanded}) =>
        OwnerProfileHeader(
          key: ObjectKey(ownerSession),
          api: ownerSession.request,
          username: profile?['username'] as String? ?? '',
          endpoint: profile?['endpoint'] as String? ?? '',
          trusted: trusted,
          russian: ru,
          expanded: expanded,
          onPhotoEdited: () {
            if (mounted && identical(session, ownerSession)) {
              setState(() => ownerPhotoRevision++);
            }
          },
        );
    if (profileTab) {
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              12,
              18,
              12,
              MediaQuery.paddingOf(context).bottom + 18,
            ),
            children: [ownerHeader(expanded: true)],
          ),
        ),
      );
    }
    final modeLabels = {
      ThemeMode.system: tr('Системная', 'System'),
      ThemeMode.light: tr('Светлая', 'Light'),
      ThemeMode.dark: tr('Тёмная', 'Dark'),
    };
    ListTile choice(String label, bool selected, VoidCallback select) =>
        ListTile(
          title: Text(label),
          selected: selected,
          trailing: selected ? const Icon(Icons.check) : null,
          onTap: select,
        );
    final saveError = ListTile(
      title: Text(
        tr(
          'Выбор действует до выхода. Нажмите ещё раз, чтобы сохранить.',
          'This choice applies until you exit. Select it again to save.',
        ),
      ),
    );
    return SettingsHierarchy(
      key: settingsNavigation,
      russian: ru,
      profileHeader: ownerHeader(expanded: false),
      sections: [
        for (final section in SettingsSection.values)
          if ((section != SettingsSection.profile || trusted) &&
              (section != SettingsSection.notifications ||
                  Platform.isLinux ||
                  Platform.isAndroid))
            section,
      ],
      summary: (section) => switch (section) {
        SettingsSection.profile => tr(
          'Имя, фото и сведения о себе',
          'Name, photo and bio',
        ),
        SettingsSection.appearance => modeLabels[theme],
        SettingsSection.language => ru ? 'Русский' : 'English',
        SettingsSection.privacy => tr(
          'Блокировка и доступ',
          'Profile lock and access',
        ),
        SettingsSection.devices => tr('Устройства аккаунта', 'Account devices'),
        SettingsSection.storage => tr('Локальные данные', 'Local data'),
        SettingsSection.notifications => tr(
          'Оповещения и тихие часы',
          'Alerts and quiet hours',
        ),
        SettingsSection.advanced => tr('Помощь и версия', 'Help and version'),
      },
      content: (section) => switch (section) {
        SettingsSection.profile => [ownerHeader(expanded: true)],
        SettingsSection.notifications => [
          SwitchListTile(
            title: Text(
              tr('Уведомления о сообщениях', 'Message notifications'),
            ),
            subtitle: Text(
              notificationSaveFailed
                  ? tr(
                      'Не удалось сохранить настройку. Повторите попытку.',
                      'Could not save this setting. Try again.',
                    )
                  : notificationBackend == false
                  ? tr(
                      'Системные уведомления недоступны.',
                      'System notifications are unavailable.',
                    )
                  : tr(
                      'Пока окно в фоне и профиль открыт. Имя и текст скрыты.',
                      'While the profile is unlocked and the window is in the background. Names and message text stay hidden.',
                    ),
            ),
            value: profile?['desktopNotifications'] == true,
            onChanged: changingNotifications ? null : setNotifications,
          ),
          QuietHoursTile(
            preferences: NotificationPreferences.fromProfile(profile),
            russian: ru,
            onChanged: changingNotifications
                ? null
                : (duration) {
                    final end = duration == Duration.zero
                        ? null
                        : DateTime.now().add(duration);
                    // The settings panel displays notificationSaveFailed on a write error.
                    unawaited(
                      changeNotificationPolicy((prefs) => prefs.quietUntil(end))
                          .catchError((_) {}),
                    );
                  },
          ),
          if (Platform.isAndroid)
            ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: Text(
                tr(
                  'Звук и разрешения в Android',
                  'Android sound and permissions',
                ),
              ),
              onTap: () async {
                try {
                  await androidNotifications.systemSettings();
                } catch (_) {
                  if (mounted) setState(() => notificationSaveFailed = true);
                }
              },
            ),
        ],
        SettingsSection.privacy => [
          ListTile(
            leading: const Icon(Icons.shield_outlined),
            title: Text(
              tr(
                'Режим защиты устройства · Стандартный',
                'Device security mode · Standard',
              ),
            ),
            subtitle: Text(
              tr(
                'Блокировка через 5 минут без действий или через 30 секунд в фоне. Повышенный и максимальный режимы недоступны в этой сборке: аппаратная защита ключей и сроки хранения истории ещё не подтверждены.',
                'Locks after 5 minutes idle or 30 seconds in the background. High and Maximum are unavailable in this build pending verification of hardware key protection and history retention.',
              ),
            ),
          ),
          SwitchListTile(
            title: Text(
              tr(
                'Блокировать при скрытии приложения',
                'Lock when the app is hidden',
              ),
            ),
            subtitle: Text(
              backgroundLockSaveFailed
                  ? tr(
                      'Не удалось сохранить настройку.',
                      'Could not save this setting.',
                    )
                  : tr(
                      'Обмен продолжится после разблокировки профиля.',
                      'Delivery resumes after you unlock your profile.',
                    ),
            ),
            value: profile?['lockWhenHidden'] == true,
            onChanged: savingBackgroundLock ? null : setBackgroundLock,
          ),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: Text(tr('Заблокировать профиль', 'Lock profile')),
            onTap: lock,
          ),
        ],
        SettingsSection.devices => [
          if (profile!['accessToken'] is String)
            ListTile(
              leading: const Icon(Icons.logout),
              title: Text(
                tr(
                  'Выйти из аккаунта на этом устройстве',
                  'Sign out on this device',
                ),
              ),
              onTap: reauthenticating ? null : signOut,
            ),
          if (canReauthenticate(profile!))
            ListTile(
              leading: const Icon(Icons.login),
              title: Text(tr('Войти снова', 'Sign in again')),
              onTap: reauthenticating ? null : () => signInAgain(context),
            ),
          if (nativePasskeys case final NativePasskeys keys
              when trusted && profile?['accessToken'] is String)
            FutureBuilder<bool>(
              future: keys.available,
              builder: (_, state) => state.data == true
                  ? Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.key),
                          title: Text(
                            tr('Добавить ключ доступа', 'Add a passkey'),
                          ),
                          onTap: reauthenticating || enrollingPasskey
                              ? null
                              : () => enrollPasskey(context, keys),
                        ),
                        AccountPasskeyList(
                          key: ObjectKey(session!),
                          session: session!,
                          russian: ru,
                          reauthenticate: () => signInAgain(context),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          if (session case final AccountSession active when trusted)
            SecurityEmailTile(
              key: ObjectKey(active),
              russian: ru,
              request: active.request,
            ),
          if (sessionInactivity case final SessionInactivity policy
              when profile?['trustState'] != 'DEVICE_PENDING_TRUST')
            SessionInactivityTile(
              key: ObjectKey(policy),
              policy: policy,
              russian: ru,
            ),
          if (deviceError != null)
            ListTile(
              title: Text(deviceError!),
              trailing: TextButton(
                onPressed: loadDevices,
                child: Text(tr('Повторить', 'Retry')),
              ),
            ),
          if (deviceError == null && devices.isEmpty)
            ListTile(
              title: Text(tr('Загрузка устройств…', 'Loading devices…')),
            ),
          OtherSessionsAction(
            key: ValueKey(profile!['deviceId']),
            devices: devices,
            current: profile!['deviceId'] as String,
            russian: ru,
            run: revokingDevice || deviceError != null ? null : revokeOthers,
          ),
          for (final d in devices)
            DeviceTile(
              key: ValueKey(d['id']),
              device: d as Map,
              current: d['id'] == profile!['deviceId'],
              russian: ru,
              localOs: d['id'] == profile!['deviceId']
                  ? Platform.operatingSystem
                  : null,
              onRename:
                  d['id'] == profile!['deviceId'] &&
                      d.containsKey('name') &&
                      deviceError == null
                  ? (name) async {
                      await api(
                        '/v1/devices/me/name',
                        method: 'PUT',
                        data: {'name': name},
                      );
                      if (mounted) await loadDevices();
                    }
                  : null,
              onRevoke: revokingDevice || deviceError != null
                  ? null
                  : () => revokeDevice(d['id'] as String),
            ),
        ],
        SettingsSection.storage => [
          ListTile(
            title: Text(tr('Метка на этом устройстве', 'Label on this device')),
            subtitle: unlockedLabel.isEmpty ? null : Text(unlockedLabel),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => editProfileLabel(context),
          ),
          if (labelCleanupPending)
            ListTile(title: Text(tr(
              'Прежняя метка всё ещё хранится вне защищённого профиля.',
              'The previous label is still stored outside your protected profile.',
            ))),
          if (Platform.isLinux)
            SwitchListTile(
              title: Text(
                tr(
                  'Распознавать открытые голосовые',
                  'Transcribe opened voice messages',
                ),
              ),
              subtitle: Text(
                tr(
                  'На этом устройстве, если установлена модель Whisper.',
                  'On this device when a Whisper model is installed.',
                ),
              ),
              value: profile?['transcribeOnOpen'] == true,
              onChanged: (enabled) async {
                final epoch = generation;
                try {
                  await persistProfile(
                    {},
                    removedFields: {},
                    autoTranscribe: enabled,
                  );
                  if (mounted && epoch == generation) setState(() {});
                } catch (_) {
                  if (mounted && epoch == generation) {
                    setState(() => appearanceSaveFailed = true);
                  }
                }
              },
            ),
          if (appearanceSaveFailed) saveError,
          ProfileStorageSize(path: path.text.trim(), russian: ru),
        ],
        SettingsSection.appearance => [
          for (final entry in modeLabels.entries)
            choice(
              entry.value,
              theme == entry.key,
              () => changeAppearance(mode: entry.key),
            ),
          ListTile(
            title: Text(tr('Размер текста в чате', 'Chat text size')),
            subtitle: Wrap(
              spacing: 8,
              children: [
                for (final opt in [
                  ('system', tr('Системный', 'System size')),
                  ('larger', '115%'),
                  ('largest', '130%'),
                ])
                  ChoiceChip(
                    label: Text(opt.$2),
                    selected: (profile?['chatTextSize'] ?? 'system') == opt.$1,
                    onSelected: (_) => setChatStyle('chatTextSize', opt.$1),
                  ),
              ],
            ),
          ),
          ChatBackgroundSettings(
            profile: profile,
            group: profile?['group'] as String?,
            name: profile?['peerName'] as String?,
            tr: tr,
            saveDimming: (group, dark, value) async {
              final epoch = generation;
              try {
                await persistProfile(
                  {},
                  removedFields: {},
                  dimming: (group: group, dark: dark, value: value),
                );
                if (mounted && epoch == generation) setState(() {});
              } catch (_) {
                if (mounted && epoch == generation) {
                  setState(() => appearanceSaveFailed = true);
                }
              }
            },
            save: (group, dark, color) async {
              final epoch = generation;
              try {
                await persistProfile(
                  {},
                  removedFields: {},
                  wallpaper: (group: group, dark: dark, color: color),
                );
                if (mounted && epoch == generation) setState(() {});
              } catch (_) {
                if (mounted && epoch == generation) {
                  setState(() => appearanceSaveFailed = true);
                }
              }
            },
          ),
          if (appearanceSaveFailed) saveError,
        ],
        SettingsSection.language => [
          choice('Русский', ru, () => changeAppearance(russian: true)),
          choice('English', !ru, () => changeAppearance(russian: false)),
          if (appearanceSaveFailed) saveError,
        ],
        SettingsSection.advanced => [
          if (Platform.isAndroid) NearbySupport(russian: ru),
          OfficialHelp(russian: ru),
          if (delivery?.diagnostics.lastFailure case final events?
              when events.isNotEmpty)
            ExpansionTile(
              leading: const Icon(Icons.info_outline),
              title: Text(
                tr('Последняя ошибка доставки', 'Last delivery failure'),
              ),
              subtitle: Text(
                tr(
                  'Локальный журнал до блокировки профиля',
                  'Local history until profile lock',
                ),
              ),
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(events.join('\n')),
                ),
              ],
            ),
          ListTile(
            title: const Text('SecureMesh'),
            subtitle: Text(
              tr(
                'Экспериментальная версия. Независимый аудит безопасности ещё не завершён.',
                'Experimental release. The independent security audit is pending.',
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: Text(tr('Лицензии', 'Licenses')),
            onTap: () => showLicensePage(
              context: context,
              applicationName: 'SecureMesh',
            ),
          ),
          if (trusted &&
              (labRemovalAvailable || profile?['labAccountRemoval'] == true))
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(tr('Удалить тестовый аккаунт', 'Delete lab account')),
              onTap: () => removeLabAccount(context),
            ),
        ],
      },
    );
  }
}

enum _ChatAction { audio, video, search, verify, saved, transfer, back }

class ConversationHeader extends StatelessWidget {
  const ConversationHeader({
    super.key,
    required this.peerName,
    this.avatar,
    required this.verified,
    required this.canCall,
    required this.tr,
    required this.onBack,
    required this.onCall,
    required this.onSearch,
    required this.onVerify,
    this.onSaved,
    this.onTransfer,
  });

  final String peerName;
  final Widget? avatar;
  final bool verified, canCall;
  final String Function(String, String) tr;
  final VoidCallback? onBack, onSaved, onTransfer;
  final ValueChanged<bool> onCall;
  final VoidCallback onSearch, onVerify;

  @override
  Widget build(BuildContext context) {
    final status = verified
        ? tr('Приватный чат · ключи проверены', 'Private chat · keys verified')
        : tr('Приватный чат · OpenMLS', 'Private chat · OpenMLS');
    final audio = tr('Аудиозвонок', 'Audio call');
    final video = tr('Видеозвонок', 'Video call');
    final search = tr('Поиск в переписке', 'Search conversation');
    final verify = tr('Проверить ключи', 'Verify keys');
    final saved = tr('Избранное', 'Saved messages');
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 480;
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final capsule = colors.brightness == Brightness.dark
            ? const Color(0xff202b37)
            : colors.surface;
        final smallStatus = verified
            ? tr('Ключи проверены', 'Keys verified')
            : tr('Проверьте ключи', 'Check keys');
        const radius = BorderRadius.all(Radius.circular(28));
        final desktop = usesDesktopConversationLayout(context);
        final back = tr('Все чаты', 'All chats');
        final menu = PopupMenuButton<_ChatAction>(
          tooltip: tr('Действия чата', 'Chat actions'),
          icon: const Icon(Icons.more_vert),
          itemBuilder: (_) => [
            if (desktop)
              PopupMenuItem(
                enabled: onBack != null,
                value: _ChatAction.back,
                child: Text(back),
              ),
            if (onTransfer != null)
              PopupMenuItem(
                value: _ChatAction.transfer,
                child: Text(tr('Перенос истории', 'History transfer')),
              ),
            if (onSaved != null)
              PopupMenuItem(value: _ChatAction.saved, child: Text(saved)),
            PopupMenuItem(value: _ChatAction.search, child: Text(search)),
            PopupMenuItem(
              value: _ChatAction.audio,
              enabled: canCall,
              child: Text(audio),
            ),
            PopupMenuItem(
              value: _ChatAction.video,
              enabled: canCall,
              child: Text(video),
            ),
            PopupMenuItem(value: _ChatAction.verify, child: Text(verify)),
          ],
          onSelected: (action) {
            switch (action) {
              case _ChatAction.back:
                onBack?.call();
              case _ChatAction.transfer:
                onTransfer?.call();
              case _ChatAction.saved:
                onSaved?.call();
              case _ChatAction.search:
                onSearch();
              case _ChatAction.audio:
                onCall(false);
              case _ChatAction.video:
                onCall(true);
              case _ChatAction.verify:
                onVerify();
            }
          },
        );
        if (desktop) {
          return Material(
            color: colors.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 4, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: '$verify · $peerName',
                      child: InkWell(
                        onTap: onVerify,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 50),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                peerName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  color: colors.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                smallStatus,
                                semanticsLabel: status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                  height: 1.2,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: search,
                    onPressed: onSearch,
                    icon: const Icon(Icons.search_rounded, size: 21),
                  ),
                  IconButton(
                    tooltip: audio,
                    onPressed: canCall ? () => onCall(false) : null,
                    icon: const Icon(Icons.call_outlined, size: 20),
                  ),
                  menu,
                ],
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(6, 5, 6, 4),
          child: Row(
            children: [
              Material(
                color: capsule,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: IconButton(
                  tooltip: tr('Все чаты', 'All chats'),
                  onPressed: onBack,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Material(
                  color: capsule,
                  borderRadius: radius,
                  clipBehavior: Clip.antiAlias,
                  child: Tooltip(
                    message: '$verify · $peerName',
                    child: InkWell(
                      onTap: onVerify,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            3,
                            3,
                            7,
                            3,
                          ),
                          child: Row(
                            children: [
                              ExcludeSemantics(
                                child:
                                    avatar ??
                                    ChatAvatar(name: peerName, radius: 19),
                              ),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      peerName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            color: colors.onSurface,
                                            fontSize: 16,
                                            height: 1.15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    Text(
                                      compact ? smallStatus : status,
                                      semanticsLabel: status,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                            fontSize: 12,
                                            height: 1.2,
                                          ),
                                    ),
                                  ],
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
              const SizedBox(width: 5),
              Material(
                color: capsule,
                borderRadius: radius,
                clipBehavior: Clip.antiAlias,
                child: IconTheme.merge(
                  data: const IconThemeData(size: 21),
                  child: compact
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (constraints.maxWidth >= 360)
                              IconButton(
                                tooltip: audio,
                                iconSize: 21,
                                onPressed: canCall ? () => onCall(false) : null,
                                icon: const Icon(Icons.call_rounded),
                              ),
                            menu,
                          ],
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            PopupMenuButton<bool>(
                              tooltip: tr('Позвонить', 'Call'),
                              icon: const Icon(Icons.call_outlined),
                              enabled: canCall,
                              itemBuilder: (_) => [
                                PopupMenuItem(value: false, child: Text(audio)),
                                PopupMenuItem(value: true, child: Text(video)),
                              ],
                              onSelected: onCall,
                            ),
                            if (onTransfer != null)
                              IconButton(
                                tooltip: tr(
                                  'Перенос истории',
                                  'History transfer',
                                ),
                                onPressed: onTransfer,
                                icon: const Icon(Icons.history),
                              ),
                            if (onSaved != null)
                              IconButton(
                                tooltip: saved,
                                onPressed: onSaved,
                                icon: const Icon(Icons.bookmark_outline),
                              ),
                            IconButton(
                              tooltip: search,
                              icon: const Icon(Icons.search),
                              onPressed: onSearch,
                            ),
                            IconButton(
                              tooltip: verify,
                              icon: const Icon(Icons.key_outlined),
                              onPressed: onVerify,
                            ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
