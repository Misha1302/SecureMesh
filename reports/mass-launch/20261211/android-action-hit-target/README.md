# Reacted Android message bubble hit area — actual defect and correction

PRODUCTION_APPROVED=false. Emulator/debug evidence only.

Candidate APK source2c1d8ff, SHA256ce161565512ae360887f1fdfde95161a8e7fc8e9020a09a8055d7ad54393f38f, was built successfully in238s and its installed base.apk hash matched.251 tracked product files remained unchanged during compilation. The Android x86_64 native library was actually compiled from the candidate sources; its packaged hash and kernel hash are in pre-hit-apk-provenance.json. API source1c2ba83 additionally contains the separate health authorization fix; source differences are explicit. The first corrected semantics regression passed22 tests.

The unmodified installed actions journey now queued text and a Fire reaction which the separate native peer decrypted, retaining the composer draft. It then failed waiting for the Edit action after tapping the reacted message. A second run added only read-only failure observations and identical gestures/timeouts; it reproduced the same failure. Both are failures, not passes.

The saved accessibility tree reports a clickable reacted bubble at[328,1427][1059,1631]. Its centre693,1529 is empty space between text, reaction chip and timestamp. The menu GestureDetector used deferToChild, so that visible/clickable area did not accept the tap. The menu remained closed. This is a product hit-area defect, not permission to move the test tap onto a conveniently working subcontrol.

Strengthened Android widget regression adds the reaction to the rendered model, verifies the menu closes, then taps the entire bubble's centre and requires Edit in the root semantics tree. It fails on unchanged product source (exit1, missing Edit; hit-test warning retained). Setting the existing menu GestureDetector to HitTestBehavior.opaque makes the full message area accept taps. The same test plus mutation/timeline regressions passes22 tests (exit0), including short-history placement, resizing and scroll behaviour. Child reaction buttons retain their own actions.

Commands from the isolated Android worktree:

```bash
(cd apps/client_flutter && flutter test --no-pub test/conversation_android_menu_test.dart)
(cd apps/client_flutter && flutter test --no-pub test/conversation_android_menu_test.dart test/conversation_mutation_actions_test.dart test/conversation_timeline_test.dart)
.local/venv/bin/python -u tests/android/interop.py actions --port 51911
```

The installed journey after this hit-area correction is pending a new APK build and rerun. Earlier APK success for text/reaction does not establish edit/delete success. FLAG_SECURE remains enabled. No physical-device, signed-release, offline-restart or production qualification is claimed.
