import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

Future<Directory> localProfileDirectory() async {
  final location = Platform.environment['SECUREMESH_PROFILE_DIRECTORY'];
  if (Platform.isIOS && location == null) {
    const channel = MethodChannel('securemesh/profile-storage');
    final path = await channel.invokeMethod<String>('directory');
    if (path == null || path.isEmpty) {
      throw StateError('PROFILE_STORAGE_UNAVAILABLE');
    }
    return Directory(path);
  }
  return location == null
      ? getApplicationSupportDirectory()
      : Directory(location);
}

enum ProfileOrigin { appStorage, downloads, documents }

class ProfileSearchLocation {
  const ProfileSearchLocation(this.directory, this.origin);
  final Directory directory;
  final ProfileOrigin origin;
}

class ProfileFileInfo {
  const ProfileFileInfo(
    this.file,
    this.modified,
    this.bytes, {
    this.origin = ProfileOrigin.appStorage,
  });
  final File file;
  final DateTime modified;
  final int bytes;
  final ProfileOrigin origin;
  String get filename => file.uri.pathSegments.last;

  String originLabel(bool ru) => switch (origin) {
    ProfileOrigin.appStorage => '',
    ProfileOrigin.downloads => ru ? 'Загрузки' : 'Downloads',
    ProfileOrigin.documents => ru ? 'Документы' : 'Documents',
  };

  String title(bool ru) {
    final stem = filename.replaceFirst(
      RegExp(r'\.db$', caseSensitive: false),
      '',
    );
    if (RegExp(r'^[a-f0-9-]{30,}$', caseSensitive: false).hasMatch(stem)) {
      return ru
          ? 'Личный профиль · ${stem.substring(0, 6)}'
          : 'Personal profile · ${stem.substring(0, 6)}';
    }
    return stem.replaceAll(
      RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'),
      '�',
    );
  }

  String details(BuildContext context, bool ru) {
    final locale = MaterialLocalizations.of(context);
    final date = locale.formatMediumDate(modified.toLocal());
    final time = locale.formatTimeOfDay(
      TimeOfDay.fromDateTime(modified.toLocal()),
    );
    final base =
        '${ru ? "Изменён" : "Modified"} $date, $time · ${(bytes / 1024).ceil()} ${ru ? "КиБ" : "KiB"}';
    final where = originLabel(ru);
    return where.isEmpty ? base : '$base · $where';
  }
}

const _sqlitePlaintextHeader = 'SQLite format 3\x00';

Future<ProfileFileInfo?> inspectProfile(
  File file, {
  ProfileOrigin origin = ProfileOrigin.appStorage,
}) async {
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file || stat.size < 16) return null;
  final handle = await file.open();
  try {
    final header = await handle.read(16);
    if (String.fromCharCodes(header) == _sqlitePlaintextHeader) return null;
  } finally {
    await handle.close();
  }
  return ProfileFileInfo(file, stat.modified, stat.size, origin: origin);
}

Future<List<ProfileSearchLocation>> extraProfileDirectories() async {
  if (!Platform.isLinux && !Platform.isWindows && !Platform.isMacOS) {
    return const [];
  }
  if (Platform.environment['SECUREMESH_PROFILE_DIRECTORY'] != null) {
    return const [];
  }
  final result = <ProfileSearchLocation>[];
  try {
    final dir = await getDownloadsDirectory();
    if (dir != null && await dir.exists()) {
      result.add(ProfileSearchLocation(dir, ProfileOrigin.downloads));
    }
  } catch (_) {
    /* An unavailable standard folder does not hide the others. */
  }
  try {
    final dir = await getApplicationDocumentsDirectory();
    if (await dir.exists()) {
      result.add(ProfileSearchLocation(dir, ProfileOrigin.documents));
    }
  } catch (_) {
    /* An unavailable standard folder does not hide the others. */
  }
  return result;
}

bool validProfileLabel(String value) =>
    utf8.encode(value).length <= 384 &&
    !RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]').hasMatch(value);

// Older clients saved a user-entered label outside the vault. Open it only
// after unlock. A crash after the insert retries without replacing a later edit.
Future<File?> _legacyLabel(File profile, Directory directory) async {
  final parent = Directory('${directory.path}/profile-labels');
  final type = await FileSystemEntity.type(parent.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.directory) {
    throw const FileSystemException('Invalid legacy label directory');
  }
  final canonical = await profile.resolveSymbolicLinks();
  final id = sha256.convert(utf8.encode(canonical)).toString();
  final label = File('${parent.path}/$id');
  final labelType = await FileSystemEntity.type(label.path, followLinks: false);
  if (labelType == FileSystemEntityType.notFound) return null;
  if (labelType != FileSystemEntityType.file) {
    throw const FileSystemException('Invalid legacy label file');
  }
  return label;
}

// Interrupted writes from the old picker can leave a second copy, without a
// profile identifier. Remove only its known scratch file, never import it.
Future<void> cleanLegacyLabelScratch(Directory directory) async {
  final parent = Directory('${directory.path}/profile-labels');
  if (await FileSystemEntity.type(parent.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return;
  }
  await for (final entry in parent.list(followLinks: false)) {
    if (entry is! Directory ||
        !RegExp(r'^label-[a-zA-Z0-9]+$')
            .hasMatch(entry.uri.pathSegments.where((s) => s.isNotEmpty).last)) {
      continue;
    }
    final scratch = File('${entry.path}/name');
    final type = await FileSystemEntity.type(scratch.path, followLinks: false);
    if (type == FileSystemEntityType.file) await scratch.delete();
    if (await entry.list(followLinks: false).isEmpty) await entry.delete();
  }
}

Future<void> migrateLegacyProfileLabel(
  File profile,
  Directory directory,
  Future<void> Function(String) saveIfAbsent,
) async {
  final label = await _legacyLabel(profile, directory);
  if (label == null) return;
  final handle = await label.open();
  late final String value;
  try {
    final bytes = await handle.read(385);
    if (bytes.length > 384) {
      throw const FormatException('Invalid profile label');
    }
    value = utf8.decode(bytes).trim();
    if (!validProfileLabel(value)) {
      throw const FormatException('Invalid profile label');
    }
  } finally {
    await handle.close();
  }
  await saveIfAbsent(value);
  await label.delete();
}

Future<void> removeLegacyProfileLabel(File profile, Directory directory) async {
  final label = await _legacyLabel(profile, directory);
  if (label != null) await label.delete();
}

Future<List<ProfileFileInfo>> localProfiles({
  Directory? location,
  List<ProfileSearchLocation>? extraLocations,
}) async {
  final directory = location ?? await localProfileDirectory();
  final extras =
      extraLocations ??
      (location == null
          ? await extraProfileDirectories()
          : const <ProfileSearchLocation>[]);
  final profiles = <ProfileFileInfo>[];
  final seen = <String>{};
  final scanned = <String>{};
  Future<void> scan(Directory target, ProfileOrigin origin) async {
    try {
      if (!await target.exists()) return;
      String realDir;
      try {
        realDir = await target.resolveSymbolicLinks();
      } catch (_) {
        realDir = target.absolute.path;
      }
      if (!scanned.add(realDir)) return;
      var count = 0;
      await for (final entry in target.list(followLinks: false)) {
        if (entry is! File || !entry.path.toLowerCase().endsWith('.db')) {
          continue;
        }
        if (count++ >= 2000) break;
        final name = entry.uri.pathSegments.last;
        if (!seen.add('$realDir/$name')) continue;
        try {
          final info = await inspectProfile(entry, origin: origin);
          if (info != null) profiles.add(info);
        } on FileSystemException {
          /* A removed file does not hide the others. */
        }
      }
    } on FileSystemException {
      /* An unreadable directory does not hide the others. */
    }
  }

  await scan(directory, ProfileOrigin.appStorage);
  for (final extra in extras) {
    await scan(extra.directory, extra.origin);
  }
  profiles.sort((a, b) {
    final order = b.modified.compareTo(a.modified);
    return order == 0 ? a.file.path.compareTo(b.file.path) : order;
  });
  return profiles;
}
