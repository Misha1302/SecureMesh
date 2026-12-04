# Android nearby connection capabilities

On 2026-12-04 the API 35 x86_64 emulator ran the installed debug APK with SHA-256 `9f9e8f97f04f1c7e83c21d53f5f8a696ab3cc0e612b38901e3e81592f63302ec`. A disposable encrypted local profile was unlocked in the standard client. From Chats, the tester opened Settings → Advanced → Nearby connections, checked the accessibility tree and closed the dialog. The test required no running messaging server.

| Android feature | PackageManager declaration | Installed UI |
| --- | --- | --- |
| Bluetooth LE | Present | Supported |
| Wi-Fi Direct | Present | Supported |
| Wi-Fi Aware | Absent | Unsupported |

To repeat on an emulator, install the x86_64 debug APK, unlock an English-language test profile, open Settings → Advanced, and run `python3 tests/android/nearby_support.py` with that emulator selected via `ANDROID_SERIAL` and `adb` on PATH. The test reads the device's own feature declarations, checks their corresponding rows and closes the dialog. The widget regression additionally exercises a missing declaration and deferral of the platform query until the user taps.

This records a platform-capability check for NET-02, NET-03 and NET-09. Android declares support independently of radio power, permissions and peer availability. Physical BLE and Wi-Fi discovery, peer authentication, nearby message delivery, range, throughput, iOS interoperability and all NET radio acceptance gates still require separate evidence.
