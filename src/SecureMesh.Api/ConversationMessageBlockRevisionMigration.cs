using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612040003_ConversationMessageBlockRevision")]
public sealed class ConversationMessageBlockRevisionMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        ALTER TABLE conversations ADD COLUMN message_block_revision bigint NOT NULL DEFAULT 0;

        CREATE FUNCTION track_conversation_message_block_revision() RETURNS trigger
        LANGUAGE plpgsql AS $$
        DECLARE
            target uuid := coalesce(NEW.conversation_id, OLD.conversation_id);
            owner uuid := coalesce(NEW.owner_id, OLD.owner_id);
        BEGIN
            -- Block mutations already hold the conversation gate. Advance only
            -- at the first block or last unblock, when aggregate state changes.
            UPDATE conversations SET message_block_revision=message_block_revision+1
            WHERE id=target AND NOT EXISTS (
                SELECT 1 FROM conversation_message_blocks WHERE conversation_id=target AND owner_id<>owner
            );
            RETURN NULL;
        END;
        $$;

        CREATE TRIGGER conversation_message_block_revision
        AFTER INSERT OR DELETE ON conversation_message_blocks
        FOR EACH ROW EXECUTE FUNCTION track_conversation_message_block_revision();
        """);

    protected override void Down(MigrationBuilder migrationBuilder) =>
        throw new NotSupportedException("Preserve conversation block ordering across process restarts.");
}
