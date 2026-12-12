# DirectMedia lease lifecycle regression (2026-12-11)

Base: dbdd8b5. Test-only change; production DirectMedia and relay lease source unchanged.

The three new Flutter tests execute the real DirectMedia and flutter_webrtc Dart implementations with native method/event channels mocked. They check audio and video independently: no texture/ICE/capture while credentials are pending; relay-only peer configuration; live capture before the deadline; exactly one failed callback at the bounded deadline; every captured audio/video track stopped, stream disposed before peer close, peer disposed, and video renderer disposed. Repeated close/elapsed deadlines do not duplicate disposal. Explicit close ends the widget test before the deadline: Flutter's pending-timer invariant checks cancellation, not merely suppression of the callback by a closed flag.

The Timer scheduler is advanced by testWidgets. CallRelayLease's receipt Stopwatch remains real; no production clock injection or refactor was added. Event subscription cancellation requires bounded async event turns to drain.

Actual checks, run from apps/client_flutter with the existing isolated Flutter SDK and PUB_CACHE:

```
flutter test --no-pub test/call_media_lifecycle_test.dart test/call_relay_test.dart test/private_call_test.dart
```

Final GREEN: exit 0, 8 tests passed (3 new + 5 existing). Raw: turn-lifecycle-green.log.

Mutation controls, restored before final GREEN:

* Remove only `unawaited(close());` from the production lease deadline callback; same lifecycle suite exits 1, both expiry tests fail because no capture tracks are released; explicit-close test passes. Raw: turn-lifecycle-red.log.
* Remove only `_leaseDeadline?.cancel();` from close; `flutter test --no-pub test/call_media_lifecycle_test.dart --plain-name 'explicit close cancels'` exits 1 on pending Timer invariant. Raw: turn-lifecycle-cancel-red.log.

Harness bring-up initially failed because the fake RTP response lacked required `rtcp.reducedSize`, then because native event cancellations had not drained before assertions. Those were harness failures, not product defects or RED evidence. Only the two deliberate mutations above are claimed as RED controls.

Limits: these are mocked native boundary tests, not physical capture, OS suspend/resume, TURN server allocation/Refresh expiry, network/roaming or independent audit qualification. Physical resource release and suspended-app enforcement remain open. No hard server-side 30-minute session termination claim follows from these tests.

PRODUCTION_APPROVED=false
