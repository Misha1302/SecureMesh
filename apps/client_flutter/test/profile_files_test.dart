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
