# Android message-action evidence preparation

Status: PREPARED, installed journey NOT_RUN. PRODUCTION_APPROVED=false.

The `actions` phase of `tests/android/interop.py` reuses the established disposable Android emulator, synthetic accounts, verified TLS fixture and two real SQLCipher/OpenMLS profiles. It sends a fresh message through the installed UI, keeps an unrelated composer draft, adds a reaction, edits the original, confirms deletion with the saved-copy limitation, and requires the separate native peer to decrypt each projection. It checks draft retention after each action and records APK SHA-256, source commit, emulator API and individual outcomes only after completion. This is Android-to-native-core interoperability, not a Linux installed UI journey. Offline restart, physical-device and release qualification are not claimed.

`tests/android/message_actions.py` and its four harness tests are new. The harness tests prove delayed peer projection is awaited, duplicate projection fails, the delete title/disabled button cannot substitute for confirmation, and an expired wait cannot report success. They do not prove the installed UI works. Existing `files` and `video` phases remain available. `SECUREMESH_TEST_APK` permits an explicitly selected debug candidate without renaming it to a release APK; set `APK_BUILD_MODE=debug` in that case.

## Observed local prerequisites

Read-only inventory on 2026-12-11:

- Android SDK `/home/micodiy/Android/Sdk`: platform 36, Build Tools 36.0.0, NDK 28.2.13676358 present; API28 default x86_64 and API35 google_apis x86_64 system images present.
- `cargo ndk --version`: 4.1.2. Installed Rust targets include aarch64-linux-android, armv7-linux-androideabi and x86_64-linux-android.
- JDK21 `/usr/lib/jvm/java-21-openjdk` exists. Default `java -version` is 25.0.5; explicitly select JDK21 as CI does.
- Gradle9.5.0-all distribution cached under `/home/micodiy/.gradle/wrapper/dists`; default `~/.gradle/caches` absent. Android Maven/Gradle dependency completeness is unproven and first build may download dependencies. Never substitute a stale APK after a build failure.
- Existing release script builds all three ABIs and requires distribution signing variables. Current local UI evidence can instead use the debug x86_64 path with no production signing credential. It is not a distributable release candidate.
- No AVD created or started by this task; no existing `seos` AVD touched. Coordinate CPU/RAM before boot/build while the root GPRS qualification run is active.

## Reproduction commands after integration

Run in the integration checkout, after its mutation/core/dialog changes are committed. Parent owns existing Compose/DB services; do not launch a second shared stack. These commands are preparation, not execution receipts.

```bash
cd /home/micodiy/SecureMesh/.local/mass-launch
export ANDROID_HOME=/home/micodiy/Android/Sdk
export JAVA_HOME=/usr/lib/jvm/java-21-openjdk
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PWD/.local/flutter/bin:$PATH"
export PUB_CACHE="$PWD/.local/pub-cache"
export TMPDIR="$PWD/.local/tmp"
export CARGO_BUILD_JOBS=2
export RUNNER_TEMP="$PWD/.local/android-actions"
export ANDROID_AVD_HOME="$RUNNER_TEMP/avd"
mkdir -p "$TMPDIR" "$RUNNER_TEMP" "$ANDROID_AVD_HOME"
```

Build the real native FFI via the existing Gradle `buildDebugCrypto` dependency; use an isolated Gradle home to avoid changing another project's cache/policy. The project default JVM heap is8G: override its JVM property and workers for this loaded host.

```bash
export GRADLE_USER_HOME="$RUNNER_TEMP/gradle"
mkdir -p "$GRADLE_USER_HOME"
printf '%s\n' 'org.gradle.jvmargs=-Xmx2G -XX:MaxMetaspaceSize=768m' 'org.gradle.workers.max=2' > "$GRADLE_USER_HOME/gradle.properties"
(cd apps/client_flutter && flutter pub get --offline --enforce-lockfile && flutter build apk --debug --no-pub --target-platform android-x64)
export SECUREMESH_TEST_APK="$PWD/apps/client_flutter/build/app/outputs/flutter-apk/app-debug.apk"
export APK_BUILD_MODE=debug
export APK_SOURCE_SHA="$(git rev-parse HEAD)"
export APK_SOURCE_RUN=local-mass-launch-actions
sha256sum "$SECUREMESH_TEST_APK"
```

A fresh Gradle home may need network downloads even though the default home has the wrapper distribution. Do not copy unknown caches blindly. Record build exit code, source dirtiness and APK hash before installing.

Create only this dedicated AVD; choose a free even port and keep the returned serial fixed. API28 rootable image matches the existing temporary-CA provisioning logic.

```bash
printf 'no\n' | avdmanager create avd --name securemesh_mass_launch_actions --package 'system-images;android-28;default;x86_64' --path "$ANDROID_AVD_HOME/securemesh_mass_launch_actions.avd"
emulator -avd securemesh_mass_launch_actions -port 5586 -no-window -no-audio -no-snapshot -wipe-data -writable-system -memory 2048 -cores 2 -gpu swiftshader_indirect > "$RUNNER_TEMP/emulator.log" 2>&1 &
SECUREMESH_EMULATOR_PID=$!
export ANDROID_SERIAL=emulator-5586
adb -s "$ANDROID_SERIAL" wait-for-device
```

Before provisioning, require `sys.boot_completed=1` with a bounded wait, `ro.kernel.qemu=1`, and emulator console name `securemesh_mass_launch_actions`. `emulator-serial.sh` rejects a physical device but by itself does not distinguish another emulator; the explicit private serial and AVD-name check are necessary here.

```bash
bash tests/android/prepare-emulator.sh 28
.local/venv/bin/python tests/android/interop.py actions
```

`delivery.Server` owns its private API child and uses the root's configured local services. Do not run simultaneously with another test holding port5090; its lock must be respected. The scenario clears only the dedicated emulator's synthetic app profile in `finally`. Shut down only this AVD (`adb -s emulator-5586 emu kill` after verifying its name) and wait for the captured child PID. Preserve `RUNNER_TEMP/android-interop-evidence/message-actions/interop.json`, build logs and source identity. A failed stage leaves installed journey NOT_PASS; harness unit tests cannot replace it.

## Executed preparation checks

In `/home/micodiy/SecureMesh/.local/mass-launch-dossier`:

- `TMPDIR=/home/micodiy/SecureMesh/.local/mass-launch-dossier/.local/tmp python3 -m unittest discover -s tests/android -p test_message_actions.py -v`: exit0,4 harness tests passed.
- `TMPDIR=/home/micodiy/SecureMesh/.local/mass-launch-dossier/.local/tmp python3 -m unittest discover -s tests/android`: exit0,24 tests passed in7.873s, including Android emulator guard and Java frame tests.
- `python3 -m py_compile tests/android/message_actions.py tests/android/interop.py`, `bash -n tests/android/prepare-emulator.sh`, `git diff --check`: exit0.
- APK build, emulator creation/boot, TLS provisioning and installed `actions` scenario: NOT_RUN in this preparation task.
