using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;
namespace SecureMesh;
[DbContext(typeof(MeshDb))]
[Migration("202612110201_GroupFoundingPending")]
public sealed class GroupFoundingPendingMigration : Migration
{
    protected override void Up(MigrationBuilder m) => m.Sql("""
        CREATE TABLE group_foundings(
          invitation uuid PRIMARY KEY, group_id uuid NOT NULL UNIQUE,
          creator uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE, transcript bytea NOT NULL CHECK(octet_length(transcript) BETWEEN 1 AND 8192),
          digest bytea NOT NULL CHECK(octet_length(digest)=32), transcript_hash bytea NOT NULL CHECK(octet_length(transcript_hash)=32),
          expires_at timestamptz NOT NULL, created_at timestamptz NOT NULL DEFAULT statement_timestamp(),
          leased_at timestamptz, prepared text CHECK(octet_length(prepared)<=393216),
          prepared_hash bytea CHECK(octet_length(prepared_hash)=32), established_at timestamptz,
          CHECK((prepared IS NULL)=(prepared_hash IS NULL)), CHECK((prepared IS NULL)=(established_at IS NULL)));
        CREATE INDEX group_foundings_creator_time ON group_foundings(creator,created_at);
        CREATE TABLE group_founding_members(
          invitation uuid NOT NULL REFERENCES group_foundings(invitation) ON DELETE CASCADE,
          device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE, user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
          signing_key bytea NOT NULL CHECK(octet_length(signing_key)=32), role text NOT NULL CHECK(role IN('owner','admin','member')),
          PRIMARY KEY(invitation,device_id));
        CREATE INDEX group_founding_account_budget ON group_founding_members(user_id,invitation);
        CREATE INDEX group_founding_inbox ON group_founding_members(device_id,invitation);
        CREATE TABLE group_founding_offers(
          invitation uuid NOT NULL REFERENCES group_foundings(invitation) ON DELETE CASCADE,
          device_id uuid NOT NULL REFERENCES devices(id) ON DELETE CASCADE, reference bytea NOT NULL UNIQUE REFERENCES key_packages(reference) ON DELETE CASCADE,
          lease_id uuid NOT NULL UNIQUE, PRIMARY KEY(invitation,device_id),
          FOREIGN KEY(invitation,device_id) REFERENCES group_founding_members(invitation,device_id) ON DELETE CASCADE);
        -- Purge the whole pending audience when account deletion removes any
        -- participating device, including deletion by a previous API binary.
        CREATE FUNCTION purge_group_foundings_for_device() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          DELETE FROM group_foundings WHERE invitation IN
            (SELECT invitation FROM group_founding_members WHERE device_id=OLD.id);
          RETURN OLD;
        END $$;
        CREATE TRIGGER purge_group_foundings_for_device BEFORE DELETE ON devices
          FOR EACH ROW EXECUTE FUNCTION purge_group_foundings_for_device();
        -- No rows are inserted into conversations or members. Pending founding is
        -- not a generic delivery capability, including on an older server binary.
        """);
    protected override void Down(MigrationBuilder m) => throw new NotSupportedException("Preserve pending consent and one-use package reservations.");
}
