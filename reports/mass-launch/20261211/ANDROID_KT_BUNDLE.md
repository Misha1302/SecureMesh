# Android combined native core and KT bridge

Source `abba0a37b39f48c1bd46926aec67680a73fde221`, based on `1f08f6f`. This qualifies native bundle availability and fail-closed dispatch on one Android x86_64 emulator, plus the existing ordinary DM action journey. PRODUCTION_APPROVED=false. Full Android KT positive dispatch, group formation/UI, physical devices, arm64/arm32 runtime, distribution signing and PQ-first qualification remain NOT_RUN/unapproved.

## Change

Android Gradle now builds key_directory's cdylib, which links the native core, in its own Cargo graph/target. Both crates' sources/manifests/locks and the AKD vendor sources are tracked inputs. cargo-ndk stages its output; every requested ABI must contain an ELF before the completed directory is atomically renamed into jniLibs. Failed builds cannot reuse an old packaged core-only library. The APK contains exactly one SecureMesh library, named `libsecuremesh_crypto.so`.

The existing KT C ABI is now compiled for Android as well as Linux. Dart's existing LinuxDirectoryHandoff class retains its name and explicit separate DM/group symbols, but resolves the same `nativeCryptoLibrary().ffiDynamicLibrary` used by FRB. Unsupported OS, missing symbols and unavailable/locked handles fail closed. No DM/group trust, admission or dispatch rule was relaxed; no group UI was enabled.

`tool/android_kt_probe.dart` is a separate test entry point, not the product entry point. It opens a real native SQLCipher profile through FRB and checks the same process-local connection registry through the KT ABI. An unprovisioned test profile must not authorize either KT dispatcher or activation.

## Actual artifacts

| Artifact | SHA-256 |
|---|---|
| Product debug APK, installed and exercised | `9d351d9b2ce1a90f5b409100f19e10e8c6d92c44a767d4ef46ad319ecc3caf7a` |
| Separate installed probe debug APK | `ae0e5aa14625012b4d8d89bc9e6e4f1cb1467d908165965ef7db4c96e310c253` |
| Identical packaged/stripped x86_64 combined library in both APKs | `e558169de13dc19e0367871b36f129c00e827cd15ebfefc042b6bc2af6e62f23` |
| Native staged library before Android packaging strip | `38a5cb00632c23414cf6084589619a3af7c29efea4abee6e39a91443460ce5d6` |

Artifacts are retained locally under `.local/android-kt/` in the `mass-launch-android-kt` worktree. Public certificate verification passed APK signature scheme v2 with Android Debug certificate; this is not distribution signing.

The earlier frozen `72c888ef...` APK was inspected read-only: its x86_64 library exposes the ordinary standard handoff but lacks all five KT symbols. That is static ELF gap evidence, not a new baseline runtime trial. Its old artifact and reports were not replaced.

## Actual commands and outcomes

- Offline locked Flutter dependencies and targeted Dart analysis: exit 0, no analyzer issues.
- Fresh isolated NDK 28.2.13676358 x86_64/API24 release-native build: exit 0, 10m09s, Cargo jobs=1. Probe APK build: exit 0, 821.539s. Product APK incremental build: exit 0, 35.078s; cargo-ndk actually ran again, native build 0.48s.
- All 460 tracked Flutter/core/key_directory input hashes remained unchanged across each APK build. Exact source manifests, commands and toolchain are archived in `android-kt-bundle/`.
- ELF verification: all five KT exports, standard handoff and FRB exports present; only one SecureMesh library packaged. Probe/product embedded native hashes match exactly. Both installed base.apk hashes were pulled and compared with their host artifacts.
- Actual emulator-5586, Android API28, dedicated AVD: probe PASS. FRB handle attaches through both KT gates, proving shared registry rather than merely symbol presence. Unprovisioned DM/group writes and activation reject, unknown token rejects, locked handle rejects; callback count remains zero.
- Normal product APK reinstalled, then ordinary `tests/android/interop.py actions --port 51911`: exit 0, 76.672s. Android UI text, Fire reaction, edit and deletion were decrypted by an independent real native peer; deletion cancellation and unrelated composer draft survived. Own API ready in 2.1s.
- Peer CLI was copied with before/after hash equality from the actual source-151b0cc release build. Its crypto_core source tree equals this build's core tree; it is a separate Linux binary, not claimed to be the Android binary. Own API was restored/built from this worktree, exit 0; receipts include its DLL hash.

FLAG_SECURE remains enabled. The ordinary action harness reported `finalScreenshotCaptured=false`, `empty_capture_on_secure_window`; no empty-file screenshot hash is claimed. No offline-restart qualification is inferred from this action run.

## Retained collector failure

The first orchestration attempt exited 1 because its receipt reader assumed Android `Directory.systemTemp` was `cache`; this Flutter runtime uses `code_cache`. The actual installed probe had already completed successfully. Its genuine JSON was read from code_cache and retained alongside the failed collector receipt and original script in `android-kt-bundle/collector-path-failure/`.

Only the collector path was corrected. APK bytes, product source, test assertions, gestures and timeouts were unchanged. The next orchestration run passed the probe and normal product action journey. This is a harness path correction, not an app bug fix or an excuse to suppress a startup failure.

## Cleanup and limits

The owned emulator exited 0, own API51911 stopped, synthetic fixture database was cleaned up, and the task's private Gradle daemon was stopped before device tests. Final checks confirm emulator5586 absent and port51911 closed. Unrelated emulators/services were not touched. Host memory pressure varied during compilation; no timing/performance or hardware claim is made from these runs.

No Android positive witnessed KT/group dispatch has been executed here. The next separate qualification needs actual provisioned independent roots/checkpoints/witness evidence, complete formation/adoption and guarded transport on Android; merely exporting the functions does not satisfy those gates.
