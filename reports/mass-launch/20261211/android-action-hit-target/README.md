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

## Installed corrected candidate: scoped PASS

Clean sourcea7eaa1ce523ce008b6b12f6aada8a953ca335213 was rebuilt in62s, exit0, with251 tracked product-file hashes unchanged. APK SHA25672c888ef4b42b117ce707a1d05703ee8bb7d8f2bd79b5a16655dbf6528658dff matched the installed base.apk hash on emulator5586. Packaged native x86_64 SHA256a83f7f509fc2f0e0d4b8b61d381d27ca8c12bed591809fa0de8a7dde99e2cf99 is unchanged; Dart kernel SHA25640ef8039f5518450fc87a4b48c52f89e12e242d61425f6380ef6fb316f70209d includes the hit-area correction. The immutable Linux peer CLI SHA2567ef61a8f558ed4e7d8c62367f064bb5aaa293459f57ffc76aa6a21575cfba65b matches the previously built e736a38 core; the candidate's crypto git tree is identical. Own HTTPS API was compiled at1c2ba83, whose API sources are unchanged in the APK candidate; its DLL hash is in the manifest.

The first run on this corrected APK timed out waiting for Private chat after profile unlock, before actions began. Its cause is **unresolved**; retain corrected-startup-failure.log. A potential harness focus race in type_field has not been proven or changed. A subsequent run with read-only diagnostic wrappers passed the complete journey (no altered input gestures, timeouts or assertions). Finally, the ordinary unmodified `interop.py actions --port 51911` passed exit0 in81s. These are repeated executions of one candidate, not independent platform qualifications. Do not erase the preceding startup failure or infer reliable cold startup from the later pass.

Both successful executions used fresh synthetic accounts and separate real SQLCipher/OpenMLS profiles. Actual installed UI text, Fire reaction, edit and participant deletion were decrypted by the separate native peer. Cancelling deletion preserved the message; the unrelated composer draft survived all actions. The final ordinary-run JSON and command receipt record these assertions individually.

FLAG_SECURE stayed enabled. Screencap returned no PNG bytes; the harness records `finalScreenshotCaptured=false` and `empty_capture_on_secure_window`. No visual screenshot pass is claimed. `apksigner verify --verbose --print-certs` exited0 and confirms an **Android Debug** certificate and v2 signature, not a distribution signature. The old generic provisioner log called the candidate a “release APK”; its log label and interop docstring have now been corrected to avoid that false implication. That wording-only change occurred after the successful journey.

The initial emulator was incorrectly launched in the background of a short-lived tool shell; it exited before the installed-hash preflight. This infrastructure attempt did not start an app journey. Subsequent runs kept the emulator in its own foreground session. The private Gradle daemon was stopped before the final emulator boot. At completion, the dedicated AVD name was verified and only emulator5586 was stopped; test API/database/profile cleanup completed normally. No unrelated processes or services were stopped.

Local artifact: `/home/micodiy/SecureMesh/.local/mass-launch-android-final/.local/android-final/app-debug-accessibility.apk`. The previous candidate remains `app-debug-pre-hit.apk` beside it. Both are local debug artifacts. Physical-device, distribution, offline-restart, full Android/cold-start and production qualification remain open. PRODUCTION_APPROVED=false.
