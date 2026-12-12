using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612020003_AccountNotices")]
public sealed class AccountNoticeMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        ALTER TABLE users ADD COLUMN passkey_email_at timestamptz;
        ALTER TABLE verification_email_queue
            ADD COLUMN required_notice_owner uuid REFERENCES users(id) ON DELETE CASCADE,
            ADD COLUMN notice_due_at timestamptz,
            ADD CHECK (required_notice_owner IS NULL OR (security_owner IS NULL AND notice_due_at IS NOT NULL)),
            ADD CHECK (notice_due_at IS NULL OR (next_attempt_at='infinity' AND
                (security_owner IS NOT NULL OR required_notice_owner IS NOT NULL)));
        ALTER TABLE verification_email_queue ALTER COLUMN credential_hash SET EXPRESSION AS
            (CASE WHEN security_owner IS NULL AND required_notice_owner IS NULL THEN token_hash END);
        CREATE INDEX verification_email_effective_due ON verification_email_queue(least(next_attempt_at,notice_due_at));
        """);

    protected override void Down(MigrationBuilder migrationBuilder) =>
        throw new NotSupportedException("Preserve queued account notifications during binary rollback.");
}
