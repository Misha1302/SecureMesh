# Native account recovery

Open **Sign in on this device**, select the HTTPS server used by the account, and choose **Forgot account password?**. Enter the account username and email, or choose **I already have a code** with the account username. Paste the code from the email and choose a new password.

The native client uses the same v2 credential derivation as registration and sign-in, bound to the selected HTTPS origin and normalized username. It sends only the derived credential, username and one-time code when completing recovery. The password reset returns to sign-in without opening, creating or rekeying a local profile.

To use an existing profile, go back and unlock it with its original local store passphrase. Use **Sign in again** with the new account password. A fresh profile on a second device still requires approval from an existing trusted device. The reset restores account authentication only. To read old chat text after losing the original device, use a previously saved recovery copy and its separate key.

The disposable integration test `tests/integration/native_account_recovery.py` uses the native Flutter onboarding screen, Rust credential derivation, local TLS, PostgreSQL and Mailpit. It checks the original SQLCipher file and profile directory, rejection of the old password and session, successful existing-device sign-in, and pending trust on a new device. Set `SECUREMESH_TEST_FLUTTER` if Flutter is unavailable on PATH.

## Prepare a text recovery copy

In a verified chat on a trusted Standard device, open **History transfer** and choose **Back up with a separate key**. Store the generated key separately, confirm that you have saved it, and save the encrypted document. Each copy has a different key. The copy contains this device’s synced ordinary text from the selected chat. Attachments, replies, queued messages and earlier linked-device imports are excluded. Export stops if the chat contains unsupported retention or mutation events or the file would exceed the 4 MiB mobile export limit.

After losing your devices, open **Regain access → View saved history** on a fresh installation. Pick the saved document and enter its recovery key. The reader works offline. It shows the conversation as of the selected copy and neither enrolls a device nor changes current chats. To resume live messaging, complete account sign-in and device trust separately. A recovery key opens only the copy it was generated for. An account login, password reset or passkey cannot replace a missing recovery key.
