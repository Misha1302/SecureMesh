# Platform inventory — read-only qualification review

Observed 11 December 2026. No app installation, app launch, profile access or emulator
mutation was performed. No platform is newly qualified by this inventory.

## Candidate identity and CI scope

Workflow API `headSha` is `d5f89787b63055036c0d47c3ddf757e8188b5f89`.
The iOS and desktop job checkout logs show **build commit**
`6c008f903a66fec941156cc853bef37f955c7c24`, the synthetic merge of d5f8978 into
c998072. GitHub commit metadata reports tree
`9136308f9045565c3126cd8ff9d7bb553cffd40b`, identical to local
`git rev-parse d5f8978^{tree}`. Thus the tracked source trees match, but the commit
identities must not be conflated. The synthetic merge object is not present locally;
`git cat-file -t` exited 128. No fetch was performed.

| Platform | Historical successful job / actual scope | What is not established |
|---|---|---|
| Android | [47532428545](https://github.com/Misha1302/SecureMesh/actions/runs/47532428545): release-mode APK with ephemeral CI certificate; API35 emulator startup/biometric fixture; API28 emulator ↔ Linux files/text; API35 synthetic camera/audio media workflow | Production signing, physical four-platform acceptance, installed reactions on the new candidate, physical mesh, complete background behavior |
| iOS | [47532428626](https://github.com/Misha1302/SecureMesh/actions/runs/47532428626): macos-26; native arm64 library; `flutter build ios --release --no-codesign`; IPA inspection; fresh iPhone simulator profile isolation/biometric fallback | Signed install on a physical iPhone, production provisioning, complete messaging/push/reaction journeys |
| Windows | [47532428559](https://github.com/Misha1302/SecureMesh/actions/runs/47532428559): windows-2022; Credential Manager native fixture; Flutter tests; release bundle; Dart FFI; disposable vault/archive hosted tests; responsive main-window open/close | Full installed multi-user messaging/reaction acceptance, physical endpoint qualification, production installer/signature |
| Linux | Same desktop run: ubuntu-24.04; release bundle; real packaged GUI profile-lock fixture; WSS/HTTPS directory verifier; Dart FFI; hosted vault/archive tests | Complete current-candidate journeys, a newly signed installer, physical-platform security acceptance |

[PLATFORM_CI_ARTIFACTS.json](PLATFORM_CI_ARTIFACTS.json) records eight artifact metadata
entries, sizes, expiry and provider digest where supplied. The artifacts were listed,
not downloaded or independently hashed; provider metadata is not signature validation.
Retained iOS artifacts are `iphone-alpha` and `ios-profile-unlock-simulator`;
desktop artifacts are `securemesh-windows-candidate` and `securemesh-linux-candidate`;
Android includes `securemesh-android-ephemeral-test-key` and interop evidence.

## Local runner availability

- SDK: `/home/micodiy/Android/Sdk`.
- `platform-tools/adb devices -l`: exit 0, **no connected devices**.
- `emulator -list-avds`: `seos35`, `seos-updater-production-proof`. These belong to
  unrelated work and must not be reused, wiped or stopped.
- Installed system images: `android-28;default;x86_64` and
  `android-35;google_apis;x86_64` (API35 image revision 9).
- Emulator: 37.1.11.0, build 15917651. `/dev/kvm` exists with read/write permissions.
- Flutter launchers exist under the original and cycle worktree `.local/flutter/bin`.
  They were found by path, not assumed available on PATH.
- There is **no currently running isolated SecureMesh Android runner** and no attached
  physical Android device. Available SDK/KVM/image resources permit creation of a new
  isolated runner. No local macOS/Xcode or Windows runner was established in this review.

## Concrete continuation commands — NOT EXECUTED

Use the integration worktree and a new local AVD. These commands create only the
named test fixture; do not substitute the unrelated existing AVD names. Verify port
5580/5581 is unused first and choose another even port if occupied.

```sh
export ANDROID_HOME=/home/micodiy/Android/Sdk
export ANDROID_AVD_HOME="$PWD/.local/android-avds"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
mkdir -p "$ANDROID_AVD_HOME"
printf 'no\n' | avdmanager create avd --name securemesh_mass_launch_35 \
  --package 'system-images;android-35;google_apis;x86_64' \
  --path "$ANDROID_AVD_HOME/securemesh_mass_launch_35.avd"
emulator -avd securemesh_mass_launch_35 -port 5580 -no-window -noaudio \
  -gpu swiftshader_indirect -writable-system -no-snapshot -no-boot-anim
```

Run the emulator as an owned long-running process and retain its PID. On another
terminal select it explicitly before any test and confirm `ro.kernel.qemu=1`:

```sh
export ANDROID_SERIAL=emulator-5580
adb -s "$ANDROID_SERIAL" wait-for-device
adb -s "$ANDROID_SERIAL" shell getprop ro.kernel.qemu
adb -s "$ANDROID_SERIAL" shell getprop ro.build.version.sdk
```

Build the **integrated** source using the documented Android build procedure and
retain candidate SHA, APK hash, embedded library hash and test-signing identity.
Do not reuse the historical APK to qualify new reactions. Preparation requires
`RUNNER_TEMP/android-candidate/app-release.apk` and the isolated integration API/DB.
`tests/android/prepare-emulator.sh 35` creates a lab CA, mutates that disposable
emulator's trust store and installs the APK: run only after verifying the selected
new runner and matching package. It must not be run on an existing user emulator.

Current executable regression entrypoints, once prepared:

```sh
bash tests/android/prepare-emulator.sh 35
xvfb-run -a -s '-screen 0 1280x800x24' dbus-run-session -- \
  .local/venv/bin/python tests/android/interop.py files
.local/venv/bin/python tests/integration/public_channels.py
```

Set `APK_SOURCE_SHA`, `APK_SOURCE_RUN`, `RUNNER_TEMP` and the documented library/API
fixture environment explicitly. The files scenario uses fixed localhost TLS port
5090 and creates synthetic accounts. Coordinate this port with integration tests.
It clears the app profile on completion. The public-channels test exercises hosted
Flutter/API reactions, **not installed Android private-message reactions**.

At this baseline `interop.py` supports only `files` and `video`. There is no existing
installed private-reaction command to truthfully offer. After integrating the new
reaction code, extend this owned fixture with an explicit reaction scenario that:

1. Sends a unique text from one fresh native profile to the installed APK.
2. Uses the actual Android message action to add/change/remove a reaction.
3. Verifies the other client observes authenticated state for that message ID.
4. Restarts the installed client and repeats verification without duplicates.
5. Repeats with offline enqueue/reconnect and revoked/untrusted sender negatives.

Bind evidence to the newly built APK and library. Until that scenario exists and
runs, widget/API test success must not be reported as installed-client acceptance.
This inventory did not install test instrumentation or launch any existing app.

## Dossier checker adversarial review — internal self-review

The new checker deliberately keeps all launch flags false and delegates AT/V2/V3
checks to existing implementations. The original six tests cover false-to-true flags, omitted
checks, changed requirement hashes, rewritten exit status and unrelated baseline.
This is useful consistency checking, not independent human/security audit.

Three trust limits were reviewed; source-state gaps were then corrected:

1. SHA-256 values and observed stdout are self-recorded. Re-executing the local
   scripts establishes consistency with those scripts, not trusted provenance,
   independent execution or signed binaries. A contributor who controls both the
   checker and report can change both; no attestation authority is present.
2. The original snapshot hashed requirement/gate inputs only. The revised checker
   additionally hashes every tracked non-report file and captures Git dirty status,
   visible untracked paths and gitlink index IDs. An uncommitted tracked application
   edit now invalidates it. This still does not prove which binary is running.
3. New untracked files are now recorded as paths, so adding an untracked requirement
   invalidates a prior snapshot. Their bytes are not qualified until tracked; ignored
   build/cache files are intentionally outside this manifest. Referenced historical
   evidence is only verified to the degree
   the existing canonical gate verifies it, not independently re-executed here.

Implemented correction: source state and explicit
`consistency_is_qualification=false` are now mandatory fields. Nine tests pass,
including a real temporary Git repository with an uncommitted application edit and
an untracked requirement. Keep build provenance in its own artifact receipt. Do not silently equate `--check` exit 0 with G0/G4,
AUTOMATED_ACCEPTANCE_PASS, SECURITY_QUALIFIED or PUBLIC_LAUNCH_READY.

## Read-only command receipts

Observed commands (no mutations to SDK/AVDs/profiles):

- `gh run view 47532428626 --json headSha,status,conclusion,jobs`: exit 0.
- `gh run view 47532428559 --json jobs`: exit 0.
- `gh api .../actions/runs/{47532428559,47532428626,47532428545}/artifacts`: exit 0.
- `gh run view 47532428626 --log` and `47532428559 --log`: checkout evidence above;
  filtered shell pipeline later exited 1 because no reaction-specific filename
  existed, not because the GitHub request failed.
- `gh api .../git/commits/6c008f903a66fec941156cc853bef37f955c7c24`: exit 0.
- `git rev-parse d5f8978^{tree}`: exit 0; `git cat-file -t 6c008f9...`: exit 128.
- Explicit SDK `adb devices -l`, `emulator -list-avds`, `emulator -version`: exit 0.

No new runtime/platform PASS is asserted. `PRODUCTION_APPROVED=false`.
