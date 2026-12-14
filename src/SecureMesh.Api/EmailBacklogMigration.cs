using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612150001_EmailBacklog")]
public sealed class EmailBacklogMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        ALTER TABLE verification_email_queue ADD COLUMN wait_until timestamptz,
            ADD CONSTRAINT email_initial_wait CHECK (
                wait_until IS NULL OR credential_hash IS NOT NULL
            );

        -- Previous recovery requests could queue several codes. Keep the oldest live
        -- unattempted job. Never invalidate a code that may have left this server.
        WITH ranked AS (
            SELECT t.hash, row_number() OVER (
                PARTITION BY t.user_id,t.purpose ORDER BY q.next_attempt_at,q.token_hash
            ) AS position
            FROM verification_email_queue q JOIN email_tokens t ON t.hash=q.credential_hash
            WHERE q.attempts=0 AND q.expires_at>now() AND t.expires_at>now()
        )
        DELETE FROM email_tokens t USING ranked r WHERE t.hash=r.hash AND r.position>1;

        UPDATE verification_email_queue q SET wait_until=q.next_attempt_at+interval '24 hours'
        FROM email_tokens t WHERE t.hash=q.credential_hash AND q.attempts=0
            AND q.expires_at>now() AND t.expires_at>now();
        -- Older workers increment attempts without clearing wait_until. Once leased,
        -- only the original credential expiry matters, even after binary rollback.
        CREATE INDEX verification_email_expiry ON verification_email_queue
            (coalesce(CASE WHEN attempts=0 THEN wait_until END,expires_at));
        CREATE INDEX verification_email_attempted ON verification_email_queue(attempts) WHERE attempts>0;
        """);

    protected override void Down(MigrationBuilder migrationBuilder) =>
        throw new NotSupportedException("Preserve queued verification requests during rollback.");
}
