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
  final messageId = newUuid();
  late String blob, plaintextDigest, recipientDigest;
  late Uint8List sealed;
  int acknowledged = 0, attempts = 0, deferrals = 0;
  final resumeOffsets = <int>[];

  Future<void> run(Directory control, int seed) async {
    final random = Random(seed);
    final media = {'group': group, 'id': messageId};
    final data = List<int>.generate(192 * 1024, (_) => random.nextInt(256));
    plaintextDigest = sha256.convert(data).toString();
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

  Future<void> deliverAndOpen(
    AccountSession recipient,
    CryptoCommand recipientCrypto,
    List<NativeDelivery> pumps,
    int previousSequence,
  ) async {
    final metadata = {'group': group, 'id': messageId};
    await crypto('attachment_queue', metadata);
    final deadline = Stopwatch()..start();
    while (true) {
      if (deadline.elapsed > const Duration(minutes: 2)) {
        throw TimeoutException('Recovered attachment metadata did not arrive');
      }
      await Future.wait([for (final pump in pumps) pump.tick(group)]);
      final events =
          (await recipientCrypto('history', {'group': group}))['events']
              as List;
      final matches = events.where((event) => event['id'] == messageId);
      final senderCursor = await crypto('cursor', {'group': group});
      final peerCursor = await recipientCrypto('cursor', {'group': group});
      if (matches.length == 1 &&
          matches.single['attachment']['blobId'] == blob &&
          senderCursor['seq'] == previousSequence + 1 &&
          peerCursor['seq'] == previousSequence + 1 &&
          (await crypto('outbox'))['messages'].isEmpty == true) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final download = SessionBlobs(recipient, group, recipientCrypto);
    try {
      final ciphertext = await download.get(
        messageId,
        blob,
        sealed.length,
        (_) {},
      );
      final opened = await recipientCrypto('attachment_open', {
        ...metadata,
        'ciphertext': base64Encode(ciphertext),
      });
      final plaintext = base64Decode(opened['data'] as String);
      recipientDigest = sha256.convert(plaintext).toString();
      if (plaintext.length != 192 * 1024 ||
          recipientDigest != plaintextDigest) {
        throw StateError('Recovered attachment plaintext differs');
      }
    } finally {
      download.close();
    }
  }

  Map<String, dynamic> evidence(int bytesAtDelivery) => {
    'message_id': messageId,
    'blob_id': blob,
    'sender_plaintext_sha256': plaintextDigest,
    'recipient_plaintext_sha256': recipientDigest,
    'sealed_bytes': sealed.length,
    'ciphertext_sha256': sha256.convert(sealed).toString(),
    'bytes_at_text_delivery': bytesAtDelivery,
    'attempts': attempts,
    'deferrals': deferrals,
    'resume_offsets': resumeOffsets,
  };
}
