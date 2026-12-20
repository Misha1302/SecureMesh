# Interrupted account sign-in

Status: local Linux component, not device/history recovery. PRODUCTION_APPROVED=false.

The account form uses `AccountSetup` in `apps/client_flutter/lib/account_setup.dart`; the journal operations live in `src/crypto_core/src/onboarding.rs`. These extend the existing OpenMLS/SQLCipher store and HTTPS APIs. There is no new key derivation, encryption primitive, server recovery key or plaintext fallback.

## Durable sequence

1. Before a login request, one SQLCipher transaction creates the independent OpenMLS signing identity, its own pin and a versioned setup journal. The journal binds the random device ID, canonical HTTPS origin, username and registration provenance. It contains neither account password nor store passphrase.
2. Before signing, the native controller checks the challenge's device-authentication purpose, challenge ID, device ID, username, nonce format and payload bound. A server-controlled arbitrary message is not signed as a login proof. Before the login POST, an encrypted `loginUncertain` flag is committed. A lost reply or process death therefore cannot silently replace potentially registered keys. A conclusive rejection of the first attempt may release an unused draft so the form can correct credentials. A rejection after an earlier ambiguous attempt preserves the identity and binding.
3. A successful login response is immediately allowlisted and saved in SQLCipher before fetching `/v1/users/me`. Device ID, trust-state names and token/expiry bounds are checked. The access/refresh tokens are encrypted with the existing store, including its WAL.
4. The authenticated account response must bind to the same device. Profile creation and journal deletion share one transaction. Death before COMMIT retains the draft; death after COMMIT leaves a usable completed profile. An error after completing the profile can retry the UI handoff without another login.

An accepted login whose response never became durable can create another server session on retry, using the **same device and key**. This is not exactly-once session issuance. A durably saved valid session resumes without another login. A 401 clears only the draft session and asks for the account password; it retains the identity, origin and username. No automatic refresh-token rotation is attempted in the setup flow.

## Returning to a trusted native device

When saved profiles are found, the start screen shows profile cards with a **Sign in** button for each; **Open a saved profile** opens the profile picker. Choose **Sign in on this device** when no profiles have been discovered to sign in to an account. When the application directory contains several profiles, select the one you want. Unlock it with its existing local passphrase or a previously configured system credential. If the account session has expired, the app offers a configured passkey or the account password and proves possession of the signing key in that profile. **Forgot your account password?** opens recovery for its saved account and server. An email code resets the account password. The original local unlock method still opens the encrypted history.

Signing out in Settings revokes the server session, clears the session credentials and locks the local profile. Returning to the same profile retains its identity and queued messages. **Connect a new device** starts enrollment with a separate identity. A new device on an existing account requires approval.

## Native flow

On the unlock screen, the folder action lists saved `.db` profiles from the application profile directory and, on desktop, from Downloads and Documents (or only the explicitly configured local development directory when SECUREMESH_PROFILE_DIRECTORY is set). The locked picker shows file information. Edit your local label after unlock in Settings → Data and storage. The app saves the label in SQLCipher. On first unlock of an older profile it copies the existing label into that vault, then removes the original label file. Older backups can still contain that file. Desktop clients also support browsing to the original profile file.

Unlock the chosen file with its original store passphrase. A prepared or authenticated setup journal opens **Continue sign-in**. The server/username binding is read-only. A prepared draft asks for the account password; a cached valid session offers **Finish signing in** without asking again. Expiration explains that the account password is needed with the same device keys. A wrong store passphrase fails closed. Back preserves the encrypted file.

Private-data access still follows the existing pending-device rules. Resuming does not approve a device, insert an MLS leaf, import another device's keys, transfer history, recover a forgotten passphrase or restore lost-all-devices access. Interruptions of registration/email verification before journal creation are outside this component. OS keyring, QR camera and full onboarding recovery remain separate roadmap work.

Completed legacy profiles remain usable. An older incomplete file without this journal is not automatically converted or assigned a new identity; it needs a separate explicit migration/recovery path. The new flow prevents this gap for sign-ins prepared with the journal.

## Executed evidence

`make onboarding-recovery` runs the production Dart controller, actual OpenMLS/SQLCipher, local TLS API and PostgreSQL. An owned test-only TLS proxy delays real responses after server commit. Actual owned Dart process groups receive SIGKILL. The scenario checks lost login replies, a later incorrect password, saved and expired sessions, same-key continuity, foreign-session/account denial, abort before local COMMIT, restart after COMMIT, wrong local passphrase and pending-device API denial. Additional negative responses change the real challenge's purpose, ID, device or username; the controller must reject them before signing or sending a login POST, with zero issued sessions.

Successful first run after the fixture correction: `reports/evidence/v2-onboarding-recovery-chunked-fix.txt` and `v2-onboarding-recovery.json`. The first overlapping registration exceeded the existing 10-second fixture timeout; an isolated unchanged registration returned 202 in 1.927 seconds. The next failure exposed a test proxy that failed to decode Dart's real chunked POST body and forwarded an empty body; API correctly returned `INVALID_REQUEST`. The proxy now decodes a bounded body. All failed runs are retained. No timeout, authorization assertion or crypto gate was relaxed.

Actual native GUI qualification and the latest aggregate result are recorded in `reports/ONBOARDING_RESUME_REPORT.md` after execution. Broader acceptance matrices remain incomplete; dependency advisories and independent audit still block production.

## Choosing the account server

Unconfigured native clients ask for the HTTPS origin supplied by the operator. A distributor can compile in a default, for example `flutter build linux --release --dart-define=SECUREMESH_API_ORIGIN=https://chat.example.org`. For the signed Android helper, set the environment variable `SECUREMESH_API_ORIGIN` before running the script. Desktop launch environments can override the compiled default with that variable. For a local TLS fixture set it to the fixture origin explicitly. A configured origin is shown before credentials are submitted and can be changed before registering or signing in. The selected origin stays fixed through email verification and subsequent sign-in. Reopening an interrupted encrypted profile uses its saved server.

Registration on the included API requires an email address. The verification code expires after 30 minutes. Local test mail goes to Mailpit when configured. External SMTP requires an operator-configured sender. The username, account password, email address and verification code are sent only after the relevant submit action using the normal certificate-validating HTTPS client.

## Optional Android biometric unlock

On Android 11 or later, choose an existing profile on the unlock screen, enter its store passphrase and tap **Enable biometrics for this profile**. Confirm the Android system prompt. Subsequent openings can use **Unlock with biometrics**. **Forget biometric unlock** removes the local wrapping key and its encrypted envelope while preserving the profile database. The original passphrase remains a recovery method. Keep it separately.

Enrollment requires a strong enrolled biometric and a hardware-backed AndroidKeyStore key that enforces user authentication in secure hardware. One nonexportable AES-256-GCM key is created per canonical profile path. Encryption and each decryption require the system to authorize that exact Cipher operation. The encrypted payload includes the device UUID and SQLCipher passphrase. The key alias binds the path as authenticated data, and after decryption the app checks the UUID against the opened encrypted profile before starting its account session. Only the envelope and IV are written to the no-backup directory. The store passphrase exists in app memory during unlock. Enabling and forgetting do not replace SQLCipher or MLS keys or upload data. A rooted device, a compromised OS or an unlocked app process is outside this guarantee.

Adding a biometric, resetting the screen lock, moving the encrypted profile or reinstalling the application can invalidate the saved unlock. If biometrics are unavailable for a remembered profile or its Android Keystore alias has disappeared, the unlock screen offers manual recovery and removal of that local binding. Use the manual passphrase, forget the old entry, and enroll again on eligible hardware. An unsupported OS, absent strong biometric, software-only keystore, rejected or cancelled prompt must leave manual unlock available. Android enrollment and unlock do not restore a lost passphrase or messages on another device.

The API 35 instrumented scenario exercises the no-biometric fallback and deletion isolation for two synthetic profile paths. Flutter tests cover stale status responses and action visibility. A positive hardware release requires a physical Android device with an enrolled Class 3 biometric and secure-hardware authentication enforcement. Verify consent, lock and reopen, cancellation, fingerprint enrollment invalidation, and manual recovery there. Reference: [Android Keystore](https://developer.android.com/privacy-and-security/keystore), [BiometricPrompt](https://developer.android.com/identity/sign-in/biometric-auth).

## Optional biometric unlock on iPhone

Choose an existing profile, enter its store passphrase and tap **Enable biometrics for this profile**. Confirm Face ID or Touch ID in the system prompt. Subsequent biometric openings use a fresh authentication context. **Forget biometric unlock** removes the profile's local wrapping key and encrypted envelope. Manual unlock with the original store passphrase remains available.

The wrapping key is a random 256-bit key in the app's non-synchronizing Keychain. Its access control requires the current biometric enrollment set and a device passcode, using `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`. The app writes only an AES-GCM envelope containing the passphrase and device UUID to a file protected with complete file protection and excluded from backup. The canonical in-container relative database path is bound as authenticated data. After decryption the client opens the SQLCipher profile and checks its device UUID before starting the account session. The wrapper grants access to this app process following successful authentication. An already-unlocked or compromised app process is outside its guarantees. The mechanism does not transfer MLS keys, recover a lost passphrase or provide iCloud unlock.

Changing the enrolled biometric set, removing the device passcode, deleting the app or moving a database can make the saved unlock unusable. If a remembered profile is selected while iOS cannot authenticate with biometrics, the unlock screen offers manual recovery and removal of that local binding. Use the manual passphrase, forget the old entry and enroll again on the intended device. Cancelling the system prompt or backgrounding the app during authentication leaves the profile locked.

The unsigned iPhone build and simulator tests are separate CI jobs. The simulator covers unavailable biometrics and cross-profile stale-envelope isolation. A physical passcode-protected iPhone with enrolled Face ID or Touch ID is needed to verify successful enrollment, lock/reopen, background cancellation, enrollment invalidation and manual recovery. Sources: [Keychain accessibility](https://developer.apple.com/documentation/security/ksecattraccessiblewhenpasscodesetthisdeviceonly), [current biometric enrollment](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/biometrycurrentset).

## Optional Linux desktop keyring unlock

On Linux, open a profile, enter its store passphrase and choose **Save passphrase in keyring**. SecureMesh first opens the SQLCipher database and reads its device ID. On subsequent launches **Unlock with keyring** retrieves the saved credential from the desktop Secret Service. SecureMesh checks the device ID inside the decrypted database before starting the session. **Remove passphrase from keyring** removes the matching entry and verifies its removal. The original passphrase still opens the database.

This option uses the desktop session bus, an accessible default Secret Service collection, and the system executables `/usr/bin/secret-tool` and `/usr/bin/gdbus`. An unavailable backend leaves manual unlock available. Registration requires an unlocked default collection. The stored secret contains the passphrase, the device ID and the hash of the canonical database path. The utility receives the secret on standard input. The item's public attributes are an application identifier and the path hash. Moving a database changes the lookup hash. Remove the credential before moving the file, or remove its entry in the desktop keyring manager afterwards.

The desktop keyring's own storage policy, unlock state and access controls determine which local programs can read an entry. An unlocked session may release it without any additional user authentication. A strong desktop login and a protected keyring matter for this option. The user can retain manual unlock instead. The keyring provides local convenience on the existing device. Account recovery and adding trusted devices still use their existing procedures.

The Linux integration test in `apps/client_flutter/tool/linux_keyring_smoke.dart` runs against a disposable, unlocked GNOME Keyring on a private session bus. It creates two real SQLCipher databases, checks independent registration, reopens the first profile with its saved credential, removes its entry and confirms manual opening and access to the second profile.

## Optional Windows Credential Manager unlock

Choose **Save passphrase in keyring** while manually opening a profile. SecureMesh saves the device UUID and store passphrase as a Windows generic credential for the current user on this computer. The payload uses current-user DPAPI and binds decryption to the SHA-256 hash of the canonical profile path. The app rechecks the UUID against the opened SQLCipher database before starting the account session. **Remove passphrase from keyring** removes the selected credential. A moved profile and an unavailable credential store can be opened with the original passphrase.

Windows may release credentials to applications running under the same signed-in user. This convenience option requires trust in the local session. A Windows Hello gesture is not required. The desktop CI job builds a native smoke test that saves and opens two disposable credentials with the Windows APIs, removes the first and verifies access to the second. [Credential Manager](https://learn.microsoft.com/en-us/windows/win32/api/wincred/nf-wincred-credwritew) and [DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata).

## Interrupted native session rotation

The native login requests a device-bound session. Before rotating an expired access token, the SQLCipher store records a request ID, the configured origin and a device signature over the request ID, device ID and refresh-token digest. A restarted client submits the same request. PostgreSQL commits the successor and its encrypted receipt together. A successful local transaction saves the tokens and clears the journal.

The API protects receipts with a purpose-specific protector in the existing backup key ring. A receipt can be recovered for one day while the successor remains usable and the device and family remain active. Replaying a receipt preserves the access and inactivity deadlines. Pending devices retain their existing restrictions. After the recovery window, the client can use the existing same-device sign-in flow.

Older clients continue to rotate bearer sessions. A signed rotation upgrades an older native session. Device-bound tokens use a separate database lookup hash so previous API versions cannot process them through the bearer endpoint during rolling upgrades. Deploy an API supporting signed refresh before switching native clients. Verify the cross-process crash and restart case with `tests/integration/native_session.py`.

## Passkey-first native registration

When the signed app is associated with the saved HTTPS origin and the service supports retirement of a temporary signup credential, registration offers a passkey. The user chooses a passphrase to unlock local chats. Password-based registration remains available. The passkey flow submits a separate, random 256-bit bootstrap to the passkey-only registration route. The local unlock passphrase stays on the device.

Before registering, the client stores the bootstrap, username, email, display name and registration stage with the original device identity in SQLCipher. Verification and enrollment can resume after the app closes. A lost email-verification reply can be confirmed by a successful device-signed login with the bootstrap. Before submitting the first passkey, the client records the authenticated account ID. If the enrollment reply is lost, it proves possession of the passkey for that account, device and trust level. The server retires the bootstrap in the enrollment transaction. A successful local transaction saves the bound session and removes the registration journal.

The hosted scenario in `tests/integration/native_passkeys.py` opens the actual Flutter controls and uses a Chromium CTAP2 authenticator, HTTPS API, PostgreSQL, Mailpit and SQLCipher. It tests cancellation, lost replies and re-entry after termination of the original bearer session. Signed physical mobile credentials are a separate release gate.
