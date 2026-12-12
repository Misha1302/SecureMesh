# Android installed message actions — local evidence

PRODUCTION_APPROVED=false. Emulator/debug evidence only; no physical-device, signed-release, independent-audit or full-product qualification.

## Installed artifacts and negative results

Dedicated `securemesh_mass_launch_actions`, API28 x86_64, serial `emulator-5586`, 1536MB RAM/2 cores. API51911 and private temporary DB isolate the scenario from the normal API5090 suite. Fresh synthetic accounts, independently pinned real MLS devices, SQLCipher profiles and a separate native peer are used by `tests/android/interop.py actions --port 51911`.

- Initial APK SHA256 `12187a147a4a6a1dc96ec2f8996105a3c8a4964fef674f58ec9001dc133199b7`; build exit0,1533s. This artifact predates mutation/draft/Nearby fixes and the dialog-context fix.
- Corrected APK SHA256 `ca3fd3f6e5721d96eef3983a14ad8f4c58a0c2b3813922279e34af711d38a8b8`; build exit0,72.7s. Provenance captured248 actual tracked product-file hashes before and after compilation with no differences. Source was `5407fede5049da882d9b96c02e8b89d1e0d51b64` plus the then-uncommitted `native.dart` dialog fix; this is explicitly not a clean-commit artifact. The complete source-hash provenance is archived in `android-corrected-pre-accessibility-apk.json`.
- Corrected separate native CLI SHA256 `7ef61a8f558ed4e7d8c62367f064bb5aaa293459f57ffc76aa6a21575cfba65b` was copied to an isolated directory before the journey, preventing another build from replacing it mid-test.

Both installed APKs successfully queued UI text which the separate native peer decrypted. The action journey then failed locating the Fire reaction. Stable bounds, a real API28 emulator finger tap and a long press did not expose menu nodes in Android accessibility. Read-only Flutter widget inspection nevertheless showed the open MenuPanel, EmojiReactions and MenuItemButtons. These are failed action journeys, not passes. Integration logs `android-actions-prefix.log`, `android-actions-stable-bounds.log`, `android-actions-corrected-finger.log`, and `android-actions-corrected-longpress-retry.log` retain the failures. The stable-bounds run included an extra diagnostic timestamp tap and is not clean automation.

Some separate starts returned Activity `Status: timeout` before entering the journey (`android-actions-corrected-longpress.log`, `android-actions-corrected-menu-semantics.log`). They are startup failures, not reaction failures. A direct attempt to execute a non-executable local runner returned126; subsequent runs explicitly used bash.

`MainActivity` keeps FLAG_SECURE enabled. Android screencap returned exit0 with zero bytes; no screenshot was captured, hashed as valid evidence, or used to claim a visual pass. The harness now records this precise unavailable condition.

## Reproduced accessibility defect and correction

A widget-only menu finder originally passed, so it was insufficient. The strengthened Android-theme test retains a composer draft, opens the full menu, enables semantics and requires Fire and Edit in the **root semantics tree** before tapping Fire and verifying the untouched draft. On unchanged source, the visible menu had detached semantics nodes and failed the root-tree assertion. Inserting a semantics boundary between `_MessageBackdrop`'s shade portal and its nested MenuAnchor preserves both traversal identities without changing layout or removing the shade.

Test command: `flutter test --no-pub test/conversation_android_menu_test.dart`, with workspace TMPDIR and the integration Flutter/PUB_CACHE paths. Baseline RED and corrected GREEN receipts (the final test-only cleanup and non-deprecated root-owner lookup await a rerun after the isolated network window) are adjacent `android-menu-semantics-red.log` and `android-menu-semantics-green.log`. The combined Android-menu, mutation-actions and timeline regression run passed22 tests, including short-history bottom placement and narrow/resized layouts.

The dedicated emulator was stopped after verifying its AVD name, releasing its resources for an isolated network diagnostic window. At that checkpoint, installed Android action verification after this accessibility correction remained pending. Earlier installed binaries do not contain this correction and cannot establish reaction/edit/delete success.

## Follow-up after the semantics correction

The reacted-bubble centre exposed a second actual hit-area defect, now fixed in a7eaa1c with a failing-then-passing widget regression. The corrected debug APK72c888ef… completed the ordinary installed Android UI reaction/edit/cancel/delete journey with real peer decryption and retained draft (exit0,81s). One preceding corrected-candidate startup/unlock timeout remains recorded and unresolved. Full artifact/source hashes, failures, successful assertions and scope limits are in [android-action-hit-target/README.md](android-action-hit-target/README.md). This supersedes the earlier “installed actions pending” status for that scoped emulator journey only; PRODUCTION_APPROVED=false.
