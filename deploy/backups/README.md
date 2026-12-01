# Local recovery checks

Run each suite from the project root after bootstrapping SecureMesh. The fixtures use synthetic users and content.

| Command | Scope |
| --- | --- |
| `.local/venv/bin/python tests/integration/restore_v2.py` | Creates a fresh source database and restore target, runs PostgreSQL custom-format dump and restore, and starts the API against the restored database. Checks migrations, retained identity and login, decryption and delivery receipts with the recipient's original SQLCipher profile, profile-text visibility and contact blocks, restricted channel access, post/comment contents, the pinned publication and its revision, and idempotent retries. |
| `tests/integration/channel_pin_rollout.py` | Restores a live pinned publication and its revision, then runs the pre-pin API against the restored database to verify that deletion still clears the pin. See [artifact arguments](../README.md#channel-pin-rollback). |
| `.local/venv/bin/python tests/integration/replacement_host_restore.py` | Install the pinned recovery tool with `bash scripts/install-age.sh` first. Opens an encrypted database/key-ring bundle, resumes an old cursor, decrypts private media, and checks retries and rollback before writes. Also rejects a wrong recipient and a damaged backup before applying SQL, then recovers a post-cutover write into a third cluster. Pass `--source-api /path/to/previous/SecureMesh.Api.dll` to test the previous trusted build in both directions. |
| `.local/venv/bin/python tests/integration/private_blobs.py` | Restores database-backed encrypted attachment bytes and their MLS envelope. The original recipient downloads, authenticates and decrypts the restored content. |
| `.local/venv/bin/python tests/integration/recovery.py` | Temporarily stops the project's test PostgreSQL service before a message is committed, restarts it and checks previously acknowledged data. Run this disruptive suite only on a dedicated test stack. |

## Cold replacement procedure

1. Close writes and quiesce all API instances and background mail workers. Record the cut-over point, API build, migrations, TLS identity and effective ASP.NET Core Data Protection application discriminator. With the default WebApplicationBuilder on Linux the discriminator is the normalized absolute content root including the final slash. Preserve the exact string from the installation being recovered.
2. Export a consistent PostgreSQL custom-format dump to private scratch space. It includes encrypted blob bytes, MLS envelopes and delivery state, as well as readable account and public-channel data. Seal that dump, all Data Protection key and revocation XML files, and the exact application discriminator into one recipient-encrypted archive. Run the commands below with a restricted OS account on encrypted scratch storage, enough free space for the dump and uncompressed tar, and an independently verified public recovery recipient. Keep its private identity in a separate recovery vault. Clear plaintext staging according to the host's storage policy.

   ```sh
   umask 077
   bash scripts/install-age.sh
   export TMPDIR="$PRIVATE_SCRATCH"
   pg_dump --dbname="$SOURCE_SERVICE" --format=custom --file="$TMPDIR/database.dump"
   python3 scripts/recovery_bundle.py seal --dump "$TMPDIR/database.dump" \
     --ring "$STATE_DIRECTORY/cursor-keys" --discriminator "$ORIGINAL_DISCRIMINATOR" \
     --recipient "$RECOVERY_RECIPIENT" --output "$BACKUP_VOLUME/snapshot.age"
   ```

3. On the trusted restore host, verify the approved backup identifier and its digest against an independently authenticated operator record. Anyone with the public recipient can create a new archive; age authenticates the ciphertext during decryption. Keep traffic fenced. Open into a fresh directory, then apply to a new empty database and new service state. A failed `open` stops the sequence before SQL or key installation. Run these commands in one shell with error handling enabled. If staging or database restore fails, leave traffic fenced and restart with fresh destinations.

   ```sh
   set -eu
   umask 077
   export TMPDIR="$PRIVATE_SCRATCH"
   bash scripts/install-age.sh
   python3 scripts/recovery_bundle.py open --bundle "$BACKUP_VOLUME/snapshot.age" \
     --identity "$RECOVERY_VAULT/identity" --destination "$TMPDIR/verified"
   pg_restore --dbname="$FRESH_SERVICE" --single-transaction --no-owner "$TMPDIR/verified/database.dump"
   mkdir -m 700 "$NEW_STATE_DIRECTORY"
   cp -R "$TMPDIR/verified/cursor-keys" "$NEW_STATE_DIRECTORY/cursor-keys"
   ```

4. Assign the recovered ring to the API service identity with restricted permissions. Supply the archived UTF-8 discriminator verbatim to `DataProtection__ApplicationDiscriminator` before starting the replacement. Preserve distinct keys and discriminators for each installation security domain. Provision trusted TLS identity, API/mail configuration, credentials and any external key-wrapping keys through their own protected recovery mechanisms. The local client retains its SQLCipher identity.
5. Check migrations and use an original synthetic recipient to resume a pre-cutover cursor, confirm the next durable envelope, verify private attachment decryption and retry an acknowledged message. Until all writers are admitted, keep the old source fenced and preserve its snapshot. Return to it only if the replacement has accepted no new application writes and validation traffic introduced no required state.
6. After the replacement admits **any** write, keep the old source fenced. A rollback of routing to its snapshot can lose acknowledged changes. Preserve the current replacement intact. For a cold recovery, quiesce all writers again, take a **new** bundle from it, restore into another fresh target and validate through the newest accepted writes before switching traffic. Keep only one writer at cutover. If the current state cannot be recovered, hold the switch and reconcile against a separately verified recovery point with the owner. Never overwrite either surviving copy to resolve a divergence.

Linux tooling uses the official age v1.3.2 release binaries and pins the download SHA-256 for amd64/arm64. The installer uses a private local cache. New identities for a drill can be generated with `.local/age-v1.3.2/age-keygen -o "$RECOVERY_VAULT/identity"` and their public recipient read with `age-keygen -y` from the same directory. [Upstream release](https://github.com/FiloSottile/age/releases/tag/v1.3.2)

The drill uses three disposable PostgreSQL instances and separate install/state directories on one Linux host. It checks cold snapshots at their recorded boundaries. Off-site loss, retention, PITR, production RPO/RTO, device backups and independent audit have separate qualification requirements.
