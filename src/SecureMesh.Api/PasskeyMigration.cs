using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612020002_AccountPasskeys")]
public sealed class PasskeyMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        ALTER TABLE sessions ADD COLUMN strong_auth_at timestamptz;
        CREATE TABLE account_passkeys (
            id uuid PRIMARY KEY,
            user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            credential_id bytea UNIQUE NOT NULL CHECK(octet_length(credential_id) BETWEEN 1 AND 1023),
            public_key bytea NOT NULL,
            name text NOT NULL CHECK(length(name) BETWEEN 1 AND 64),
            sign_count bigint NOT NULL CHECK(sign_count BETWEEN 0 AND 4294967295),
            created_at timestamptz NOT NULL DEFAULT statement_timestamp()
        );
        CREATE INDEX account_passkeys_owner ON account_passkeys(user_id);
        ALTER TABLE sessions ADD COLUMN passkey_id uuid REFERENCES account_passkeys(id) ON DELETE SET NULL;
        CREATE INDEX sessions_passkey ON sessions(passkey_id) WHERE passkey_id IS NOT NULL;
        CREATE TABLE spent_passkey_challenges (
            challenge_hash bytea PRIMARY KEY CHECK(octet_length(challenge_hash)=32),
            expires_at timestamptz NOT NULL
        );
        CREATE INDEX spent_passkeys_expiry ON spent_passkey_challenges(expires_at);
        """);

    protected override void Down(MigrationBuilder migrationBuilder) =>
        throw new NotSupportedException("Preserve registered account credentials during binary rollback.");
}
