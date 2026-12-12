# Android nearby connection capabilities

On 2026-12-04 the API 35 x86_64 emulator ran the installed debug APK with SHA-256 `9f9e8f97f04f1c7e83c21d53f5f8a696ab3cc0e612b38901e3e81592f63302ec`. A disposable encrypted local profile was unlocked in the standard client. From Chats, the tester opened Settings → Advanced → Nearby connections, checked the accessibility tree and closed the dialog. The test required no running messaging server.

| Android feature | PackageManager declaration | Installed UI |
| --- | --- | --- |
| Bluetooth LE | Present | Supported |
| Wi-Fi Direct | Present | Supported |
| Wi-Fi Aware | Absent | Unsupported |

To repeat on an emulator, install the x86_64 debug APK, unlock an English-language test profile, open Settings → Advanced, and run `python3 tests/android/nearby_support.py` with that emulator selected via `ANDROID_SERIAL` and `adb` on PATH. The test reads the device's own feature declarations, checks their corresponding rows and closes the dialog. The widget regression additionally exercises a missing declaration and deferral of the platform query until the user taps.

This records a platform-capability check for NET-02, NET-03 and NET-09. Android declares support independently of radio power, permissions and peer availability. Physical BLE and Wi-Fi discovery, peer authentication, nearby message delivery, range, throughput, iOS interoperability and all NET radio acceptance gates still require separate evidence.

## Foreground discovery between two Android clients

On 4 December 2026 two separate Android 35 Google APIs x86_64 emulators ran the debug APK containing Flutter change `d255ab7` and Android change `ae2af21`. The APK SHA-256 was `bc6a94710f4ae8d93ceeca8b69018c386e96858af1e4b34fd1fd8208ef60cee6`. Each emulator had a separate synthetic SQLCipher profile and device key. The emulators shared the Android Emulator 37.1.11 virtual Bluetooth radio. Before and after the probes both Android guests reported Bluetooth ON, disabled Wi-Fi, mobile data disabled and no active default network.

| Installed app trial | Observed result |
|---|---|
| Run on each emulator separately, with the other client idle | Denying the OS request produced the permission guidance. Granting it on retry led to a completed probe with no matching signal. Both clients could start another probe and stop it manually. |
| Run simultaneously | Both screens reported “Compatible Bluetooth signal detected. The sender is unverified.” The Android scan counters on each guest showed 3 starts, 3 stops and 99 results. Multiple observations are expected for a repeated advertisement from a single peer. |
| Press HOME during a fourth scan | Android recorded the new active scan and stopped it after 243 ms. The resulting counter was 4 starts and 4 stops. The ordinary timeout was 10 seconds. |

### Reproduction

Use two disposable API 35 emulators on the same virtual Bluetooth simulator. Install the same debug app on both with Nearby devices permission still undecided. Unlock a separate test profile on each and choose English. Open Settings → Advanced → Nearby connections. Keep both apps in the foreground with “Start Bluetooth check” visible. Turn off Wi-Fi and mobile data on each guest, ensure mobile data is disabled in Settings and turn on Bluetooth. The script checks the OS network and Bluetooth state. Run the isolated trials one at a time so the other app remains silent. For this discovery-only build, use the test runner at `33b934a`. With `adb` on PATH, substitute the serials from `adb devices`.

```sh
python3 tests/android/nearby_probe.py emulator-5580
python3 tests/android/nearby_probe.py emulator-5582
python3 tests/android/nearby_probe.py emulator-5580 --peer emulator-5582
python3 tests/android/nearby_probe.py emulator-5580 --background
```

All four invocations completed successfully. The system screenshot of the protected app contained only the status and navigation bars. The UI assertions use the installed app’s Android accessibility tree. Physical radio range, identity verification, GATT data transfer, encrypted message delivery, recipient acknowledgements and scheduled background exchange remain open under NET-T01.

## Foreground diagnostic GATT transfer

On 4 December 2026 the same two independent API 35 Android guests ran the foreground probe from commit `80158af`. The updated x86_64 debug APK had SHA-256 `2d1c9616369ef707b320c719b4ed6f80077df155200fdbd6f23868ac50f718bf`. The test read the installed Flutter screen and the Android Bluetooth service on each emulator. Wi-Fi and mobile data were disabled and neither guest had an active default network. ADB remained available for observing and driving the UI.

| Setup | Observed outcome |
|---|---|
| Updated client, second app idle | The updated client completed the check with “No compatible signal detected.” |
| Updated client and previous advertisement-only APK (`bc6a947…60cee6`) probing together | Each client reported a compatible signal with an unverified sender. Neither reported a completed data exchange. Android recorded one new completed scan per client. |
| Both clients updated, overlapping ten-second sessions | Both screens reported “Test data exchanged in both directions. The peer’s identity is unverified.” The test required a new completed Android scan per client. |
| Stop the updated probe manually | The app reported “Check stopped.” Android recorded the matching scan stop and removed the app from the registered Bluetooth roles. |
| Reverse the order of starting the updated clients | Both reported another successful exchange. The Android counters advanced on both guests, excluding a stale result from the prior run. |
| Press HOME during an updated probe | The test observed an active scan and a registered GATT server before HOME. Android then removed the app’s Bluetooth registrations and recorded the scan stop before the eight-second test deadline, ahead of the ten-second session timeout. |
| Reset Nearby permission on the second emulator and run its isolated trial | Android denial displayed the permission guidance. Grant on retry completed with no peer. A subsequent probe stopped on request. |

To reproduce, use the app and emulator preparation above with Nearby permission granted on both guests. For the compatibility check keep the previous APK on the second guest. Upgrade that guest to the updated APK and return to the same settings screen before running the remaining commands.

```sh
python3 tests/android/nearby_probe.py emulator-5580 --advertise-only-peer emulator-5582
# Upgrade the second guest and reopen Nearby connections here.
python3 tests/android/nearby_probe.py emulator-5580 --peer emulator-5582
python3 tests/android/nearby_probe.py emulator-5582 --peer emulator-5580
python3 tests/android/nearby_probe.py emulator-5580 --background
```

The foreground protocol reads a fresh 16-byte challenge and writes back the first 16 bytes of its SHA-256 digest. These public diagnostic values carry no chat data. NET-T01 still requires authenticated encrypted message delivery between physical devices, receipt handling and radio performance evidence.

## Minimum-MTU diagnostic writes on two installed Android clients

On 4 December 2026 two API 35 Google APIs x86_64 emulators used the debug
APK built from `c97c02167a95107e9d253e80bb8d066a85665fdb`. Its SHA-256 was
`4c5db9827a886c4413f6328c17214a3459015c858609be5e0106c185a033f3bb`.
Flutter 3.50.0, Rust 1.100.0 and Android Emulator 37.1.11 were used.
`flutter build apk --debug --target-platform android-x64 --no-pub` exited 0.
The default Rust 1.93.1 install rejected locked dependencies on this host.
Both guests had Bluetooth enabled, Wi-Fi disabled, mobile_data=0, and no
active default IP network. ADB was the external test driver.

A debug-signed instrumentation APK (SHA-256
`ddc82c6faca3fa39b3e24cb9edb3e820ceb726257f6301a14ed0eca3b5dae5f2`)
started each installed MainActivity. It invoked that Activity's existing
foreground NearbyProbe following a synchronized local trigger. Both app
callbacks returned `exchanged`, both instrumentations returned
`INSTRUMENTATION_CODE: -1` (Android RESULT_OK). The virtual HCI captures
show the same fresh challenge from the perspectives of the two guests.
The response was exactly its SHA-512 digest, split across four writes with
offsets 0, 19, 38 and 57. Each write had its own ATT Write Response.

The raw PCAP excerpts retain original packet bytes and timestamps of the ATT
challenge, response fragments and write acknowledgements. Discovery, device
addresses and other traffic are omitted. Run from the repository root:

```sh
python3 tests/android/nearby_capture.py reports/evidence/nearby-gatt-frames/radio-a-att.pcap
python3 tests/android/nearby_capture.py reports/evidence/nearby-gatt-frames/radio-b-att.pcap
```

Each command exited 0 and found one distinct complete challenge. SHA-256
for radio-a is `d6ade6c4c2dc5a1858f8939d5222c479865665b5fb97839013b5fd70e3e20df7`,
and for radio-b is `3c75b731b01f994c6ecfcd811b18d0f15707e255a05794df6e4a0f5f9dd8a49b`.
Regression tests reject a changed digest, mixed attribute, missing fragment
or missing acknowledgement. The idle capture before the trial returned exit 1.

To repeat, boot two disposable API 35 emulators on the same virtual radio
with `-netsim-args --pcap`. Install the debug APK on both. Use the existing
permission trial or grant this test installation its three Nearby permissions.
Disable Wi-Fi and mobile data on each. Build the instrument with
`bash tests/android/nearby_radio/build.sh`, install its printed APK on both,
and remove any old test-specific cache/nearby-radio-lab-ready and
cache/nearby-radio-lab-go files with `adb shell run-as com.example.securemesh_client`.
Run the following command on each guest in parallel (using ANDROID_SERIAL):

```sh
adb shell am instrument -w local.securemesh.radio.test/.Runner
```

Once both guests have created cache/nearby-radio-lab-ready, issue the
following on both guests concurrently:

```sh
adb shell run-as com.example.securemesh_client touch cache/nearby-radio-lab-go
```

Check both instrumentation results and run the packet checks on both netsim
Bluetooth captures. Remove the test instrument and stop both guests.

The ordinary settings-screen test on this build could not complete its
setup. Android SystemUI reported an ANR and the input dispatcher dropped
taps on a window marked NOT_VISIBLE. This run covers the existing Activity
and GATT adapter from its probe entry point. User navigation, physical
radio operation, authentication, private-message delivery and receipts
remain open for NET-T01.

### Native direct text and journal reconciliation

On Linux, two NativeClient instances opened separate SQLCipher stores, pinned their peers and joined real MLS groups. The sender selects one persisted text, checks it against the current dispatch window, and checks it again after verifying the peer response. The text exchange uses a separate MLS exporter label from the diagnostic exchange. A provisioned directory currently requires additional evidence and holds this path closed.

The receiver checks the peer, group, epoch and decrypted logical ID. Receipt stores one timeline event and its authenticated envelope digest in a single transaction. Its server cursor remains at zero until regular sync. The test exercises direct-first and journal-first ordering, a mismatched ID, conflicting sender, repeated ciphertext, a reopened store, and a queue row settled during the handshake. Run `cargo test --manifest-path src/crypto_core/Cargo.toml --locked --test nearby_peer`. The existing Android probe still carries diagnostic frames. Physical devices were unavailable on 4 December. NET-T01 remains open.

A separate regression exercised a self-update after two texts had already arrived directly. Refresh produced new MLS ciphertext under the same logical IDs. Before the fix, normal journal ingestion stopped at the first replacement. After the fix, both journal-first and direct-first replacement paths authenticated the current MLS sender and the complete original application payload, advancing the cursor to 5 with four chat entries. Presenting the other valid ciphertext under the wrong ID was rejected at cursor 3; both correct messages subsequently reconciled. This comparison is limited to contiguous same-membership updates.

Under FR-M10 a received change to an existing account message block applies on that device. The native conversation list uses its existing authenticated refresh to deliver the block state and revision. The two-device Rust test exercises stale, conflicting and malformed observations, reopening the encrypted store and a change during the handshake. The final sender proof binds the selected logical ID and exact ciphertext to both device keys and the current exchange. The check rejected substitution of another valid ciphertext from the same sender and a proof from a previous exchange. The UI has no separate pause control. Propagation over DTN, physical radios and the platform handoff remain open.
