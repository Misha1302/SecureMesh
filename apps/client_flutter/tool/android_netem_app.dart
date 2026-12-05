import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'network_trial.dart' as trial;

/// Debug APK entry point for the two-profile, shaped-network Android trial.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final support = await getApplicationSupportDirectory();
  final root = Directory('${support.path}/securemesh-netem');
  try {
    await trial.runNetworkTrial(
      File('${root.path}/fixture.json'),
      warm: () async {
        File('${root.path}/ready').createSync();
        final deadline = Stopwatch()..start();
        while (!File('${root.path}/run').existsSync()) {
          if (deadline.elapsed > const Duration(minutes: 2)) {
            throw StateError('Host did not configure the network');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      },
    );
    File('${root.path}/finished').createSync();
  } catch (error, stack) {
    // Expose diagnostics only to the fixture through this debug app's sandbox.
    File('${root.path}/failed').writeAsStringSync('$error\n$stack');
  }
}
