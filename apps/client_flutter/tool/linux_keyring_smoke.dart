import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:securemesh_client/linux_profile_keyring.dart';
import 'package:securemesh_client/src/rust/api.dart';
import 'package:securemesh_client/src/rust/frb_generated.dart';

void check(bool value, String step) {
  if (!value) throw StateError(step);
}

Future<Map> op(NativeClient client, String name, [Map args = const {}]) async =>
    jsonDecode(await client.execute(request: jsonEncode({'op': name, ...args})))
        as Map;

Future<void> interruptedEnrollment(
  String path,
  String device,
  String pass,
  String step,
) async {
  final child = await Process.start(Platform.resolvedExecutable, [
    Platform.script.toFilePath(),
    step,
    path,
    device,
  ]);
  child.stdin.writeln(jsonEncode(pass));
  await child.stdin.close();
  final error = child.stderr.transform(utf8.decoder).join();
  final output = child.stdout.drain<void>();
  final code = await child.exitCode.timeout(
    const Duration(seconds: 45),
    onTimeout: () {
      child.kill(ProcessSignal.sigkill);
      throw StateError('worker timeout');
    },
  );
  await output;
  check(
    code == -ProcessSignal.sigkill.signalNumber,
    'worker exit $code: ${await error}',
  );
}

Future<void> main(List<String> args) async {
  if (Platform.environment['SECUREMESH_ISOLATED_KEYRING'] != '1') {
    throw StateError(
      'Use an isolated dbus-run-session and disposable keyring.',
    );
  }
  await RustLib.init(
    externalLibrary: ExternalLibrary.open(
      Platform.environment['SECUREMESH_CRYPTO_LIB']!,
    ),
  );
  if (args.isNotEmpty) {
    final [step, path, device] = args;
    final pass = jsonDecode(stdin.readLineSync()!) as String;
    final store = await NativeClient.open(path: path, passphrase: pass);
    check((await op(store, 'profile'))['deviceId'] == device, 'worker profile');
    if (step == 'after-store') {
      await LinuxProfileKeyring.enable(path, device, pass);
    }
    Process.killPid(pid, ProcessSignal.sigkill);
    await Future<void>.delayed(const Duration(seconds: 10));
    throw StateError('worker survived SIGKILL');
  }
  final directory = await Directory.systemTemp.createTemp(
    'securemesh-keyring-',
  );
  final a = '${directory.path}/first.DB', b = '${directory.path}/second.db';
  final random = Random.secure();
  final pass = base64Encode(List.generate(32, (_) => random.nextInt(256)));
  const first = '11c13356-bd4a-43cb-b368-b5ef7540af8b';
  const second = '2c1e7f69-2438-4ddb-8a10-88e41fba2632';
  try {
    for (final (path, device) in [(a, first), (b, second)]) {
      final db = await NativeClient.open(path: path, passphrase: pass);
      try {
        await db.execute(
          request: jsonEncode({'op': 'init', 'identity': device}),
        );
        await db.execute(
          request: jsonEncode({
            'op': 'profile_put',
            'profile': {'deviceId': device},
          }),
        );
      } finally {
        db.dispose();
      }
      check(await LinuxProfileKeyring.status(path) == 'available', 'fresh');
      if (path == b) await LinuxProfileKeyring.enable(path, device, pass);
    }
    const group = 'bdd98359-a330-4eaf-82bf-9917f85caff5';
    final alice = await NativeClient.open(path: a, passphrase: pass);
    final bob = await NativeClient.open(path: b, passphrase: pass);
    late final Map pending;
    try {
      for (final (client, other, id) in [
        (alice, bob, second),
        (bob, alice, first),
      ]) {
        await op(client, 'pin', {
          'identity': id,
          'public_key': (await op(other, 'identity'))['public_key'],
          'confirmed': true,
        });
      }
      await op(alice, 'create', {'group': group});
      final add = await op(alice, 'add', {
        'group': group,
        'keypackage': (await op(bob, 'keypackage'))['keypackage'],
      });
      await op(bob, 'join', {'group': group, 'welcome': add['welcome']});
      final received = await op(bob, 'queue', {
        'group': group,
        'id': 'ce468707-d141-4bf8-aeba-444829ee8e19',
        'text': 'existing history',
      });
      await op(alice, 'ingest', {...received, 'seq': 1, 'sender': second});
      pending = await op(alice, 'queue', {
        'group': group,
        'id': '6215670b-029a-48b4-a497-1699086e4b46',
        'text': 'queued offline',
      });
    } finally {
      alice.dispose();
      bob.dispose();
    }
    await interruptedEnrollment(a, first, pass, 'before-store');
    check(
      await LinuxProfileKeyring.status(a) == 'available',
      'before persistence',
    );
    await interruptedEnrollment(a, first, pass, 'after-store');
    check(
      await LinuxProfileKeyring.status(a) == 'enrolled',
      'after persistence',
    );
    // Hold the same kernel lock in another process through a crash. Neither
    // mutation may race an active writer or lose the previously saved item.
    final otherWriter = await Process.start('/usr/bin/flock', [
      '--exclusive',
      '--no-fork',
      directory.path,
      '/bin/sh',
      '-c',
      'echo locked; read answer',
    ]);
    try {
      final ready = await otherWriter.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 5));
      check(ready == 'locked', 'competing writer ready');
      for (final mutation in [
        () => LinuxProfileKeyring.enable(a, second, pass),
        () => LinuxProfileKeyring.forget(a),
      ]) {
        var denied = false;
        try {
          await mutation();
        } on StateError {
          denied = true;
        }
        check(denied, 'active keyring mutation excluded');
      }
      check(
        (await LinuxProfileKeyring.unlock(a))['deviceId'] == first,
        'competing writes preserved credential',
      );
    } finally {
      otherWriter.kill(ProcessSignal.sigkill);
      await otherWriter.exitCode;
      await otherWriter.stdin.close();
    }
    await LinuxProfileKeyring.enable(a, first, pass);
    for (final (device, secret) in [
      (second, pass),
      (first, '${pass}changed'),
    ]) {
      var denied = false;
      try {
        await LinuxProfileKeyring.enable(a, device, secret);
      } on StateError {
        denied = true;
      }
      check(denied, 'mismatched enrollment');
    }
    final wrapped = await LinuxProfileKeyring.unlock(a);
    final db = await NativeClient.open(
      path: a,
      passphrase: wrapped['passphrase']!,
    );
    try {
      final timeline =
          (await op(db, 'timeline', {'group': group}))['messages'] as List;
      check(
        timeline.length == 2 &&
            timeline.any((m) => m['text'] == 'existing history'),
        'history restored',
      );
      final outbox = (await op(db, 'outbox'))['messages'] as List;
      check(
        jsonEncode(outbox.single) == jsonEncode(pending),
        'immutable queued envelope',
      );
      final profile = await op(db, 'profile');
      check(
        profile['deviceId'] == wrapped['deviceId'] &&
            wrapped['deviceId'] == first,
        'bound profile',
      );
    } finally {
      db.dispose();
    }
    await LinuxProfileKeyring.forget(a);
    check(await LinuxProfileKeyring.status(a) == 'available', 'removed');
    check(
      (await LinuxProfileKeyring.unlock(b))['deviceId'] == second,
      'other profile preserved',
    );
    await LinuxProfileKeyring.forget(b);
    final manual = await NativeClient.open(path: a, passphrase: pass);
    try {
      check(
        jsonDecode(
              await manual.execute(request: '{"op":"profile"}'),
            )['deviceId'] ==
            first,
        'manual',
      );
    } finally {
      manual.dispose();
    }
    stdout.writeln(
      'PASS: SIGKILL before and after Secret Service enrollment, identical retry, binding conflicts, SQLCipher history and queued ciphertext, independent removal and manual unlock.',
    );
  } finally {
    await directory.delete(recursive: true);
    RustLib.dispose();
  }
}
