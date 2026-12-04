# Nearby v1 sealed wire and Android connected adapter

The existing diagnostic remains independent. Sealed text uses the same fixed-size hello, request and response frames as the local Nearby handshake, with a separate MLS exporter label for sealed mode. Group context and selection stay local. Once the sender authenticates the peer and rechecks the exact queued envelope, the core signs the envelope binding and seals the envelope and proof under a separate, attempt-scoped AES-256-GCM key. The attempt consumes that key for one outgoing packet.

The opaque packet is a one-byte version (`1`), a fresh 12-byte nonce, and ciphertext with a 16-byte tag. The authenticated plaintext starts with a two-byte big-endian JSON length followed by the envelope and its proof and zero padding. The packet occupies one of 512, 1024, 2048 or 4096 bytes. Messages that cannot fit remain in the ordinary queue. Each ATT write carries a two-byte big-endian total and a two-byte big-endian offset, then up to 16 payload bytes. The connected adapter bounds the transaction to 4096 bytes and 60 seconds. It permits one write at a time and discards malformed sequences.

Run the core and framing regressions from the repository root.

```sh
cargo test --locked --manifest-path src/crypto_core/Cargo.toml --test nearby_peer
python3 -m unittest discover -s tests/android -p test_nearby_frames.py
```

To exercise the connected Android adapter, install a debug-signed SecureMesh APK and the test instrument on two disposable API 35 emulators using the same virtual Bluetooth environment. Enable Bluetooth and grant the test app's Nearby permissions. Disable Wi-Fi and mobile data on both. Build the instrument with `bash tests/android/nearby_wire/build.sh`. Launch the peripheral and central tests on the respective ADB devices, with the peripheral started first.

```sh
adb -s "$server_serial" shell am instrument -w -e role server \
  local.securemesh.wire.test/com.example.securemesh_client.NearbyWireInstrumentation
adb -s "$client_serial" shell am instrument -w -e role client \
  local.securemesh.wire.test/com.example.securemesh_client.NearbyWireInstrumentation
```

The instrument checks one 512-byte fixture across the connected Android GATT operations. The Rust test checks encryption, authentication, and ingress against two independent SQLCipher profiles. An ATT response confirms a transport write. Product activation requires connecting the authenticated Rust attempt to the radio ownership and write lifecycle, with admission at the actual Android handoff.

On 4 December 2026 both API 35 x86_64 virtual guests returned `outcome=ok` and Android `RESULT_OK` (`INSTRUMENTATION_CODE: -1`). Both reported Bluetooth enabled and Wi-Fi and mobile data disabled. The central completed all 32 acknowledged writes and the peripheral recovered all 512 bytes exactly. The fixture exercised Android GATT independently from the Rust authentication test.

## Joined MLS and GATT integration

With both debug applications and the current instrument installed, run the bridge test using the two ADB serials.

```sh
SECUREMESH_TEST_ANDROID_AIR_CLIENT="$client_serial" \
SECUREMESH_TEST_ANDROID_AIR_SERVER="$server_serial" \
bash tests/android/nearby_wire/run_air.sh
```

The host runs two independent native SQLCipher profiles and uses ADB to connect each one to its own Android instrument. The handshake nonce, signed challenge, peer signature, and sealed packet cross the connected GATT link. The test validates the bytes at each guest, then has the receiving profile authenticate and decrypt the packet and record one timeline event. It also checks that a corrupted packet and a replay fail, and that the sender's pending queue and receiver's server cursor retain their previous state.

On 4 December 2026 the joined test passed in 21.07 seconds. The API 35 x86_64 virtual guests exchanged all three handshake frames and one 1024-byte sealed packet. Both instruments returned Android `RESULT_OK`. Wi-Fi and mobile data were disabled on both guests. An initial run timed out during central setup after an Android process crash before GATT readiness. The successful run used the target application context directly in bridge mode.

The test calls a dedicated instrumentation service. The production path needs a profile-bound connection owner and a synchronous handoff interface to recheck trust, block revision, and the exact queued envelope before submitting each fragment. The existing asynchronous Flutter platform channel leaves a gap between the Rust check and admission of a GATT write. Device receipts need their own protected return path. The sender retains its regular outbox for server journal reconciliation.
