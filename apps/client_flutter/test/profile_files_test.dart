import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:securemesh_client/profile_files.dart';

void main() {
  late Directory dir;
  late File profile;
  late File label;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sm-profile-list-');
    profile = await File('${dir.path}/0123456789abcdef0123456789abcdef.DB')
        .writeAsBytes(List.filled(128, 7));
    final id = sha256.convert(
      utf8.encode(await profile.resolveSymbolicLinks()),
    );
    label = File('${dir.path}/profile-labels/$id');
    await label.parent.create();
  });
  tearDown(() => dir.delete(recursive: true));

  test('locked picker ignores legacy alias and unrelated files', () async {
    await File('${dir.path}/temporary.db-wal').writeAsString('sidecar');
    await File('${dir.path}/empty.db').create();
    await label.writeAsString('Private label');
    final initial = (await localProfiles(location: dir)).single;
    expect(
      await FileSystemEntity.identical(initial.file.path, profile.path),
      isTrue,
    );
    expect(initial.title(true), contains('012345'));
    expect(await label.readAsString(), 'Private label');
  });

  test(
    'migration retries after failure and deletes only after durable save',
    () async {
      await label.writeAsString('Рабочий 🌱');
      await expectLater(
        migrateLegacyProfileLabel(
          profile,
          dir,
          (_) async => throw StateError('unavailable'),
        ),
        throwsStateError,
      );
      expect(await label.exists(), isTrue);
      String? saved;
      Future<void> save(String value) async => saved = value;
      await migrateLegacyProfileLabel(profile, dir, save);
      expect(saved, 'Рабочий 🌱');
      expect(await label.exists(), isFalse);
      await migrateLegacyProfileLabel(
        profile,
        dir,
        (_) => throw StateError('unexpected'),
      );
      expect(await profile.length(), 128);
    },
  );

  test('rejects invalid legacy input before saving', () async {
    for (final bytes in [
      List.filled(385, 65),
      [255],
      utf8.encode('a\u202eb'),
    ]) {
      await label.writeAsBytes(bytes);
      await expectLater(
        migrateLegacyProfileLabel(
          profile,
          dir,
          (_) => throw StateError('unexpected'),
        ),
        throwsFormatException,
      );
      expect(await label.exists(), isTrue);
    }
  });

  test(
    'removes abandoned staging name without importing unrelated files',
    () async {
      final staging = await label.parent.createTemp('label-');
      final scratch = await File('${staging.path}/name')
          .writeAsString('private residue');
      final unrelated = await File('${staging.path}/keep')
          .writeAsString('unrelated');
      await cleanLegacyLabelScratch(dir);
      expect(await scratch.exists(), isFalse);
      expect(await unrelated.readAsString(), 'unrelated');
    },
  );

  test('discovers profiles in app, downloads and documents folders', () async {
    final app = await Directory.systemTemp.createTemp('sm-profile-app-');
    final downloads = await Directory.systemTemp.createTemp('sm-profile-dl-');
    final documents = await Directory.systemTemp.createTemp('sm-profile-docs-');
    addTearDown(() => app.delete(recursive: true));
    addTearDown(() => downloads.delete(recursive: true));
    addTearDown(() => documents.delete(recursive: true));

    Future<File> write(String dir, String name, List<int> bytes) =>
        File('$dir/$name').writeAsBytes(bytes);
    final appFile = await write(app.path, 'app.db', List.filled(32, 3));
    final downloaded = await write(
      downloads.path,
      'download.DB',
      List.filled(32, 4),
    );
    final document = await write(
      documents.path,
      'document.db',
      List.filled(32, 5),
    );
    final older = DateTime.now().subtract(const Duration(days: 2));
    final newer = DateTime.now().subtract(const Duration(days: 1));
    await appFile.setLastModified(older);
    await downloaded.setLastModified(DateTime.now());
    await document.setLastModified(newer);

    // Ignored entries: wrong suffix, too short, plaintext SQLite, symlink.
    await write(app.path, 'notes.txt', List.filled(32, 1));
    await write(downloads.path, 'short.db', [1, 2, 3]);
    await write(
      documents.path,
      'plain.db',
      [...utf8.encode('SQLite format 3\x00'), ...List.filled(16, 1)],
    );
    if (!Platform.isWindows) {
      await Link('${app.path}/link.db').create(downloaded.path);
    }
    final missing = Directory('${app.path}/missing-dir');

    final found = await localProfiles(
      location: app,
      extraLocations: [
        ProfileSearchLocation(downloads, ProfileOrigin.downloads),
        ProfileSearchLocation(missing, ProfileOrigin.documents),
        ProfileSearchLocation(documents, ProfileOrigin.documents),
      ],
    );
    expect(found.map((p) => p.file.path).toList(), [
      downloaded.path,
      document.path,
      appFile.path,
    ]);
    expect(found[0].origin, ProfileOrigin.downloads);
    expect(found[0].originLabel(true), 'Загрузки');
    expect(found[1].origin, ProfileOrigin.documents);
    expect(found[1].originLabel(false), 'Documents');
    expect(found[2].origin, ProfileOrigin.appStorage);
    expect(found[2].originLabel(true), '');
  });

  test('deduplicates the same directory across app and extra locations', () async {
    final extra = await localProfiles(
      location: dir,
      extraLocations: [ProfileSearchLocation(dir, ProfileOrigin.downloads)],
    );
    expect(extra, hasLength(1));
    expect(extra.single.origin, ProfileOrigin.appStorage);
  });

  test('foreign files do not consume the .db candidate limit', () async {
    final big = await Directory.systemTemp.createTemp('sm-profile-many-');
    addTearDown(() => big.delete(recursive: true));
    for (var i = 0; i < 2001; i++) {
      await File('${big.path}/file-$i.txt').create();
    }
    await File('${big.path}/target.db').writeAsBytes(List.filled(32, 9));
    final found = await localProfiles(
      location: big,
      extraLocations: const [],
    );
    expect(found.map((p) => p.filename), ['target.db']);
  });

  test('ignores a linked labels directory', () async {
    final other = Directory('${dir.path}/other');
    await label.parent.rename(other.path);
    await Link(label.parent.path).create(other.path);
    await label.writeAsString('unrelated');
    await cleanLegacyLabelScratch(dir);
    await expectLater(
      migrateLegacyProfileLabel(
        profile,
        dir,
        (_) => throw StateError('unexpected'),
      ),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      removeLegacyProfileLabel(profile, dir),
      throwsA(isA<FileSystemException>()),
    );
    expect(await label.readAsString(), 'unrelated');
  }, skip: Platform.isWindows);
}
