using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;
namespace SecureMesh;
[DbContext(typeof(MeshDb))]
[Migration("202612110202_GroupFoundingActivation")]
public sealed class GroupFoundingActivationMigration : Migration
{
    protected override void Up(MigrationBuilder m)=>m.Sql("""
        CREATE TABLE group_founding_receipts(
          invitation uuid NOT NULL REFERENCES group_foundings ON DELETE CASCADE,
          device_id uuid NOT NULL REFERENCES devices ON DELETE CASCADE,
          receipt text NOT NULL CHECK(octet_length(receipt) BETWEEN 1 AND 2048),
          PRIMARY KEY(invitation,device_id),
          FOREIGN KEY(invitation,device_id) REFERENCES group_founding_members ON DELETE CASCADE);
        CREATE TABLE group_activations(
          group_id uuid PRIMARY KEY REFERENCES conversations ON DELETE CASCADE,
          invitation uuid NOT NULL UNIQUE, creator uuid NOT NULL,
          prepared_hash bytea NOT NULL CHECK(octet_length(prepared_hash)=32),
          certificate text NOT NULL CHECK(octet_length(certificate) BETWEEN 1 AND 524288),
          accounts uuid[] NOT NULL CHECK(cardinality(accounts) BETWEEN 3 AND 16),
          device_count integer NOT NULL CHECK(device_count BETWEEN 3 AND 64),
          created_at timestamptz NOT NULL DEFAULT statement_timestamp());
        CREATE TABLE group_active_members(
          group_id uuid NOT NULL REFERENCES group_activations ON DELETE CASCADE,
          device_id uuid NOT NULL REFERENCES devices ON DELETE CASCADE,
          account_id uuid NOT NULL REFERENCES users ON DELETE CASCADE,
          signing_key bytea NOT NULL CHECK(octet_length(signing_key)=32),
          role text NOT NULL CHECK(role IN('owner','admin','member')),
          PRIMARY KEY(group_id,device_id));
        CREATE INDEX group_active_device ON group_active_members(device_id,group_id);
        CREATE OR REPLACE VIEW conversation_devices AS
          SELECT conversation_id,device_id,0::bigint AS join_seq FROM members
          UNION ALL SELECT conversation_id,device_id,join_seq FROM conversation_links
          UNION ALL SELECT group_id AS conversation_id,device_id,0::bigint AS join_seq FROM group_active_members;
        CREATE FUNCTION guard_activated_group_message() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF EXISTS(SELECT 1 FROM group_activations WHERE group_id=NEW.conversation_id)
             AND (current_setting('securemesh.group_dispatch',true) IS DISTINCT FROM NEW.conversation_id::text
                  OR NEW.kind<>1 OR NEW.epoch<>1
                  OR NOT EXISTS(SELECT 1 FROM group_active_members WHERE group_id=NEW.conversation_id AND device_id=NEW.device_id))
          THEN RAISE EXCEPTION 'group text authorization required' USING ERRCODE='23514'; END IF;
          RETURN NEW;
        END $$;
        CREATE TRIGGER protect_activated_group_message BEFORE INSERT ON messages
          FOR EACH ROW EXECUTE FUNCTION guard_activated_group_message();
        CREATE FUNCTION deny_legacy_group_membership() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF EXISTS(SELECT 1 FROM group_activations WHERE group_id=NEW.conversation_id)
          THEN RAISE EXCEPTION 'group membership evolution unsupported' USING ERRCODE='23514'; END IF;
          RETURN NEW;
        END $$;
        CREATE TRIGGER protect_group_base_members BEFORE INSERT OR UPDATE ON members
          FOR EACH ROW EXECUTE FUNCTION deny_legacy_group_membership();
        CREATE TRIGGER protect_group_linked_members BEFORE INSERT OR UPDATE ON conversation_links
          FOR EACH ROW EXECUTE FUNCTION deny_legacy_group_membership();
        CREATE TRIGGER protect_group_roster_changes BEFORE INSERT OR UPDATE ON roster_changes
          FOR EACH ROW EXECUTE FUNCTION deny_legacy_group_membership();
        CREATE FUNCTION deny_legacy_group_epoch() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF NEW.epoch<>1 AND EXISTS(SELECT 1 FROM group_activations WHERE group_id=NEW.id)
          THEN RAISE EXCEPTION 'group epoch evolution unsupported' USING ERRCODE='23514'; END IF;
          RETURN NEW;
        END $$;
        CREATE TRIGGER protect_group_epoch BEFORE UPDATE OF epoch ON conversations
          FOR EACH ROW EXECUTE FUNCTION deny_legacy_group_epoch();
        """);
    protected override void Down(MigrationBuilder m)=>throw new NotSupportedException("Retain activation and rollback barriers.");
}
