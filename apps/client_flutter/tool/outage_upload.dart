import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:securemesh_client/attachment_transport.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/session.dart';
import 'package:securemesh_client/transport.dart';

/// Exercise the production resumable uploader on the text sender's shaped link.
class OutageUpload {
  OutageUpload(this.session, this.crypto, this.group);
  final AccountSession session;
  final CryptoCommand crypto;
  final String group;
  final firstPart = Completer<void>();
  late final uploader = SessionBlobs(session, group, crypto);
  late String blob;
  late Uint8List sealed;
  int acknowledged = 0, attempts = 0, deferrals = 0;
  final resumeOffsets = <int>[];

  Future<void> run(Directory control, int seed) async {
    final random = Random(seed);
    final media = {'group': group, 'id': newUuid()};
    final data = List<int>.generate(192 * 1024, (_) => random.nextInt(256));
    blob =
        (await crypto('attachment_prepare', {
              ...media,
              'name': 'outage.bin',
              'media': 'file',
              'data': base64Encode(data),
            }))['blobId']
            as String;
    sealed = base64Decode(
      (await crypto('attachment_ciphertext', media))['ciphertext'] as String,
    );
    File('${control.path}/upload-blob').writeAsStringSync(blob);
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(minutes: 4)) {
      attempts++;
      var firstProgress = true;
      try {
        await uploader.put(blob, sealed, (fraction) {
          acknowledged = (fraction * sealed.length).round();
          if (firstProgress && attempts > 1) resumeOffsets.add(acknowledged);
          firstProgress = false;
          if (acknowledged > 0 && !firstPart.isCompleted) firstPart.complete();
        });
        return;
      } on AttachmentDeferredForMessages {
        deferrals++;
      } on IOException {
        // The outstanding chunk can lose its response in the blackout.
      } on TimeoutException {
        // Resume from the server's confirmed prefix on the next attempt.
      } on ApiFailure catch (error) {
        if (error.status != 503) rethrow;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw TimeoutException('Interrupted upload did not finish');
  }

  Map<String, dynamic> evidence(int bytesAtDelivery) => {
    'blob_id': blob,
    'sealed_bytes': sealed.length,
    'ciphertext_sha256': sha256.convert(sealed).toString(),
    'bytes_at_text_delivery': bytesAtDelivery,
    'attempts': attempts,
    'deferrals': deferrals,
    'resume_offsets': resumeOffsets,
  };
}
