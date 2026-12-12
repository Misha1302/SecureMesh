# Android cold profile-entry follow-up — not qualified

PRODUCTION_APPROVED=false. Frozen debug APK72c888ef4b42b117ce707a1d05703ee8bb7d8f2bd79b5a16655dbf6528658dff, product sourcea7eaa1c, remains unchanged. This work modifies only the Android test harness. The prior successful ordinary message-action journey remains archived separately; the earlier profile-entry failure is not erased.

## Harness input guard

`type_field` formerly injected the private value immediately after its tap. Two negative/order tests failed on that implementation. A preliminary password-kind-only barrier passed those tests, but review identified that another focused same-kind editor could satisfy it. A new two-editor negative control failed on that preliminary barrier.

The final helper captures the requested EditText before tapping: stable resource ID when present, otherwise an unambiguous initial snapshot identity and index. After the tap it rereads the tree, requires the same editor count, and requires focus on that same resource ID/index and password kind. IME movement may change bounds without changing the target. Ambiguous/replaced targets, changed counts and unavailable focus fail before injecting the private input. This helper is currently used only by the profile-passphrase fixture. It does not claim to identify arbitrary dynamically reordered forms without stable semantic IDs.

`python3 -m unittest discover -s tests/android -p test_android_ui.py -v`: final exit0,7 tests. The retained RED receipts cover input before focus, absent focus and the wrong same-kind editor. Existing argument-redaction/no-repeat and fresh-snapshot tests remain green. No product timeout, APK source, gesture type, FLAG_SECURE setting or launch acceptance assertion was changed. The actual historical profile-entry timeout had no saved failure UI; its cause remains unknown. These unit results do not prove that failure was a focus race.

## Actual cold trials

All attempts used the private API51911, emulator5586 / `securemesh_mass_launch_actions`, Android28 x86_64, freshly wiped emulator data and fresh synthetic accounts with real SQLCipher/OpenMLS profiles. Every started test verified the installed APK hash and required emulator uptime<=180s. Each trial retained the original `am start -W` acceptance requirement and normal60s UI waits.

The preliminary series had one actual launch failure before focus, followed by two NOT_STARTED attempts: the safe serial-in-use guard saw the just-stopped emulator's retiring ADB transport. The orchestrator was corrected to wait at most15s for that known transport to disappear after its own process exits. No unrelated emulator or process was killed. This was an orchestration correction, not an app retry hidden inside a passing test.

The complete strict-target series returned overall exit1:

| Trial | Boot ID | Result | Observation |
|---|---|---|---|
|1|0d403ed4-ce63-4f19-ad15-aad13c5c44af|FAIL|Activity launch did not report Status:ok; focus barrier was not reached.|
|2|5518eae5-a43a-4a22-8b51-ebf015889bd0|FAIL|ADB shell launch timed out; focus barrier was not reached.|
|3|e771dc0c-5aa8-487a-857d-a3c8b11293bc|PASS, scoped|Fresh verified SQLCipher profile opened. Actual target index0/count1 was observed focused=true/password=true before input. Fixture elapsed41.20s.|

Raw receipts include working harness hashes, exact frozen APK identity and test exit codes. The tested script is preserved as tested-cold-unlock-source.py because its diagnostic failure handler was subsequently corrected: a failed UI dump now records unavailability instead of replacing the primary failure. That diagnostics-only change passed Python syntax validation; it was not followed by another cold series. The strict input helper is unchanged from the actual series.

In the preliminary failed launch, the saved redacted UI already displayed the welcome screen and Open saved profile after the launch rejection. The strict series' first two failure dumps themselves returned empty XML; both primary exceptions remain in the original logs. The exact raw activity status was not recorded, so do not infer a specific `Status: timeout` value from the first rejection.

The shared host was under substantial pressure during the strict series. Before/after PSI snapshots are preserved in strict-series.json; after trial2, memory full avg60=27.80% and IO full avg60=34.97%. These concurrent observations are a confounder, not proof of the failure's cause. No hardware/production, reliable cold-start or resolved-product-defect claim is supported by FAIL/FAIL/PASS. Do not repeat only until green or promote this to platform approval.

All three owned emulator processes exited0, their ADB transports disappeared, and the fixture cleaned its API/database/profile. Shared Compose services were left for the parent task.

## Reproduction

Use the SDK/JDK/private AVD environment already documented in the Android action report and the frozen APK above. The preserved orchestrator performs actual wipe-data cold boots and CA provisioning before invoking:

```bash
.local/venv/bin/python -u tests/android/cold_unlock.py \
  --port 51911 \
  --expected-apk-sha256 72c888ef4b42b117ce707a1d05703ee8bb7d8f2bd79b5a16655dbf6528658dff \
  --output /absolute/path/to/isolated/run-evidence
```

A future uncontended or physical-device qualification must preserve this failed history and record its own build/environment, rather than relabelling these measurements.
