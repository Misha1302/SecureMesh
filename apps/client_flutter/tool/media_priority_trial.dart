import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:securemesh_client/attachment_transport.dart';
import 'package:securemesh_client/delivery_client.dart';
import 'package:securemesh_client/local_client.dart';
import 'package:securemesh_client/session.dart';

/// Uses the production chunk uploader, durable store and foreground delivery
/// cycle. No hook pauses an in-flight PUT or makes extra network capacity.
Future<Map<String, dynamic>> measureMediaPriority(
  String group,
  List<AccountSession> sessions,
  List<NativeDelivery> pumps,
  List<CryptoCommand> crypto,
) async {
  final clocks = Stopwatch()..start();
  final upload = SessionBlobs(sessions[0], group, crypto[0]);
  final download = SessionBlobs(sessions[1], group, crypto[1]);
  final fileId = newUuid();
  final random = Random(7);
  final file = List<int>.generate(128 * 1024, (_) => random.nextInt(256));
  final media = {'group': group, 'id': fileId};
  final firstText = newUuid(), rekey = newUuid(), afterRekey = newUuid();
  var acknowledgedBytes = 0, deferrals = 0, resumeOffset = 0;
  final firstPart = Completer<void>();
  try {
    final staged = await crypto[0]('attachment_prepare', {
      ...media,
      'name': 'priority.bin',
      'media': 'file',
      'data': base64Encode(file),
    });
    final blob = staged['blobId'] as String;
    final sealed = base64Decode(
      (await crypto[0]('attachment_ciphertext', media))['ciphertext'] as String,
    );
    void progress(double fraction) {
      acknowledgedBytes = (fraction * sealed.length).round();
      if (acknowledgedBytes > 0 && !firstPart.isCompleted) firstPart.complete();
    }

    Future<void> put() async {
      try {
        await upload.put(blob, sealed, progress);
      } on AttachmentDeferredForMessages {
        deferrals++;
      }
    }

    final competing = put();
    // A transfer error before the first part must propagate to the caller.
    await Future.any([firstPart.future, competing]);
    if (acknowledgedBytes != SessionBlobs.block) {
      throw StateError('Expected first committed upload chunk');
    }
    final start = clocks.elapsedMilliseconds;
    final first = await crypto[0]('queue', {
      'group': group,
      'id': firstText,
      'text': 'Priority before rekey',
    });
    final stagedEpoch = first['epoch'] as int;
    await crypto[0]('stage_rekey', {'group': group, 'id': rekey});
    int? firstReceived, epochQueued;
    final reverse = newUuid();
    var reverseOffered = false;
    int? foregroundBytes;
    Future<void> tick() async {
      await Future.wait([for (final pump in pumps) pump.tick(group)]);
    }

    Future<bool> received(int client, String id, String text) async {
      final rows =
          (await crypto[client]('history', {'group': group}))['events'] as List;
      return rows
              .where((row) => row['id'] == id && row['text'] == text)
              .length ==
          1;
    }

    Future<bool> delivered(int client, Set<String> ids) async {
      final rows =
          (await crypto[client]('timeline', {'group': group}))['messages']
              as List;
      return rows
              .where(
                (row) =>
                    ids.contains(row['id']) &&
                    row['status'] == 'device_confirmed',
              )
              .length ==
          ids.length;
    }

    for (;;) {
      if (clocks.elapsedMilliseconds - start >= 180000) {
        throw TimeoutException('Foreground did not drain');
      }
      await tick();
      if (firstReceived == null &&
          await received(1, firstText, 'Priority before rekey')) {
        firstReceived = clocks.elapsedMilliseconds - start;
      }
      if (epochQueued == null &&
          (await crypto[0]('outbox_pending'))['pending'] == false) {
        final next = await crypto[0]('queue', {
          'group': group,
          'id': afterRekey,
          'text': 'Priority after rekey',
        });
        epochQueued = next['epoch'] as int;
        if (epochQueued != stagedEpoch + 1) {
          throw StateError('Post-commit epoch was not used');
        }
      }
      if (!reverseOffered &&
          await received(1, afterRekey, 'Priority after rekey')) {
        await crypto[1]('queue', {
          'group': group,
          'id': reverse,
          'text': 'Receiver reply',
        });
        reverseOffered = true;
      }
      // The reply needs a processed ACK from the device doing the upload.
      if (reverseOffered &&
          await received(0, reverse, 'Receiver reply') &&
          await delivered(0, {firstText, afterRekey}) &&
          await delivered(1, {reverse})) {
        foregroundBytes = acknowledgedBytes;
        break;
      }
    }
    final foregroundMs = clocks.elapsedMilliseconds - start;
    if (firstReceived == null || foregroundBytes >= sealed.length) {
      throw StateError(
        'Media completed before foreground message, epoch and peer receipts',
      );
    }
    final checkpoint = await sessions[0].request(
      '/v1/conversations/$group/blobs/$blob/parts',
    ) as Map;
    final serverOffset = checkpoint['offset'] as int;
    if (checkpoint['complete'] != false ||
        checkpoint['digest'] != sha256.convert(sealed).toString() ||
        serverOffset < foregroundBytes ||
        serverOffset >= sealed.length) {
      throw StateError(
        'Server did not retain an incomplete upload after the foreground receipts',
      );
    }
    await competing;
    if (acknowledgedBytes < sealed.length) {
      resumeOffset = acknowledgedBytes;
      var firstProgress = true;
      await upload.put(blob, sealed, (fraction) {
        if (firstProgress &&
            (fraction * sealed.length).round() != resumeOffset) {
          throw StateError('Media resume offset differs from confirmed prefix');
        }
        firstProgress = false;
        progress(fraction);
      });
    }
    await crypto[0]('attachment_queue', media);
    final deadline = clocks.elapsed + const Duration(minutes: 2);
    while (true) {
      if (clocks.elapsed > deadline) {
        throw TimeoutException('Recipient attachment metadata missing');
      }
      await tick();
      final events =
          (await crypto[1]('history', {'group': group}))['events'] as List;
      if (events.any((row) => row['id'] == fileId)) break;
    }
    final bytes = await download.get(fileId, blob, sealed.length, (_) {});
    final opened = await crypto[1]('attachment_open', {
      ...media,
      'ciphertext': base64Encode(bytes),
    });
    if (sha256.convert(base64Decode(opened['data'] as String)) !=
        sha256.convert(file)) {
      throw StateError('Recipient plaintext digest differs');
    }
    return {
      'outcome': 'PASS',
      'expected_server_ids': [firstText, rekey, afterRekey, reverse, fileId],
      'file_bytes': file.length,
      'sealed_bytes': sealed.length,
      'upload_bytes_before_offer': SessionBlobs.block,
      'upload_bytes_at_foreground_completion': foregroundBytes,
      'server_bytes_after_foreground_receipts': serverOffset,
      'upload_deferrals': deferrals,
      'resume_offset': resumeOffset,
      'first_decrypt_ms': firstReceived,
      'foreground_with_rekey_and_peer_receipts_ms': foregroundMs,
      'verified_epoch': epochQueued,
      'recipient_file_sha256': sha256.convert(file).toString(),
      'total_ms': clocks.elapsedMilliseconds,
    };
  } finally {
    upload.close();
    download.close();
  }
}
