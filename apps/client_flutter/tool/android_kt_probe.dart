// Installed Android test entry point, never selected by the product build.
// Exercises one real FRB/KT library and connection registry without provisioning trust.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:securemesh_client/linux_directory_handoff.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/src/rust/api.dart';

void require(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final result = <String, dynamic>{'platform': Platform.operatingSystem};
  final output = File('${Directory.systemTemp.path}/securemesh-kt-probe.json');
  Directory? scratch;
  NativeClient? store;
  try {
    require(Platform.isAndroid, 'Android runner required');
    final library = nativeCryptoLibrary().ffiDynamicLibrary;
    const symbols = [
      'securemesh_kt_attached_v1',
      'securemesh_kt_freshness_v1',
      'securemesh_kt_handoff_v1',
      'securemesh_kt_group_handoff_v1',
      'securemesh_kt_group_activate_v1',
      'securemesh_standard_handoff_v1',
    ];
    for (final symbol in symbols) {
      require(library.providesSymbol(symbol), 'Missing required native symbol');
    }
    result['symbols'] = symbols;
    await initializeNativeBridge();
    scratch = await Directory.systemTemp.createTemp('kt-probe-');
    final opened = await NativeClient.open(
      path: '${scratch.path}/profile.db',
      passphrase: newUuid(),
    );
    store = opened;
    Future<Map<String, dynamic>> command(Map<String, dynamic> value) async =>
        jsonDecode(await opened.execute(request: jsonEncode(value)))
            as Map<String, dynamic>;
    final device = newUuid();
    await command({'op': 'init', 'identity': device});
    await command({
      'op': 'profile_put',
      'profile': {
        'userId': newUuid(),
        'deviceId': device,
        'trustState': 'DEVICE_TRUSTED',
      },
    });
    final policy = await command({'op': 'dispatch_policy'});
    require(policy['required'] == false, 'Fixture must remain unprovisioned');
    final token = policy['handle'] as String;
    final dm = LinuxDirectoryHandoff.tryOpen(token);
    final group = LinuxDirectoryHandoff.tryOpenGroup(token);
    require(
      dm != null && group != null,
      'FRB and KT must share unlock registry',
    );
    result['sharedRegistryAttached'] = true;
    var writes = 0;
    for (final gate in [dm!, group!]) {
      var denied = false;
      try {
        gate.run({'group': newUuid(), 'id': newUuid()}, () => writes++);
      } on StateError {
        denied = true;
      }
      require(denied && writes == 0, 'Unprovisioned gate wrote bytes');
    }
    var activationDenied = false;
    try {
      group.acceptGroupActivation({});
    } on StateError {
      activationDenied = true;
    }
    require(activationDenied, 'Unprovisioned activation accepted');
    require(
      LinuxDirectoryHandoff.tryOpenGroup(newUuid()) == null,
      'Unknown unlock token attached',
    );
    result['unprovisionedDmDenied'] = true;
    result['unprovisionedGroupDenied'] = true;
    result['activationDenied'] = true;
    result['callbacks'] = writes;
    await command({'op': 'lock'});
    require(
      LinuxDirectoryHandoff.tryOpen(token) == null &&
          LinuxDirectoryHandoff.tryOpenGroup(token) == null,
      'Locked token attached',
    );
    var lockedDenied = false;
    try {
      group.run({'group': newUuid(), 'id': newUuid()}, () => writes++);
    } on StateError {
      lockedDenied = true;
    }
    require(lockedDenied && writes == 0, 'Locked handoff wrote bytes');
    dm.close();
    group.close();
    result['lockedDenied'] = true;
    result['passed'] = true;
  } catch (error) {
    result['passed'] = false;
    result['errorType'] = error.runtimeType.toString();
    result['error'] = error.toString();
  } finally {
    store?.dispose();
    if (scratch != null) await scratch.delete(recursive: true);
    await output.writeAsString(jsonEncode(result));
    // Contains booleans and public symbol names only; never profile secrets.
    // ignore: avoid_print
    print('SECUREMESH_ANDROID_KT_PROBE ${jsonEncode(result)}');
  }
  runApp(const SizedBox.shrink());
}
