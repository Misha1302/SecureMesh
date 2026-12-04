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

Use two disposable API 35 emulators on the same virtual Bluetooth simulator. Install the same debug app on both with Nearby devices permission still undecided. Unlock a separate test profile on each and choose English. Open Settings → Advanced → Nearby connections. Keep both apps in the foreground with “Start Bluetooth check” visible. Turn off Wi-Fi and mobile data on each guest, ensure mobile data is disabled in Settings and turn on Bluetooth. The script checks the OS network and Bluetooth state. Run the isolated trials one at a time so the other app remains silent. With `adb` on PATH, substitute the serials from `adb devices`.

```sh
python3 tests/android/nearby_probe.py emulator-5580
python3 tests/android/nearby_probe.py emulator-5582
python3 tests/android/nearby_probe.py emulator-5580 --peer emulator-5582
python3 tests/android/nearby_probe.py emulator-5580 --background
```

All four invocations completed successfully. The system screenshot of the protected app contained only the status and navigation bars. The UI assertions use the installed app’s Android accessibility tree. Physical radio range, identity verification, GATT data transfer, encrypted message delivery, recipient acknowledgements and scheduled background exchange remain open under NET-T01.
