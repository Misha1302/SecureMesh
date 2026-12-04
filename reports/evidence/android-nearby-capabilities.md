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
