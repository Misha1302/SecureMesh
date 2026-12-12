using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612040002_CanonicalUsername")]
public sealed class CanonicalUsernameMigration : Migration
{
    // Keep the existing unique index and immutable account IDs. Any noncanonical
    // legacy row requires explicit reconciliation before this upgrade can proceed.
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        ALTER TABLE users ADD CONSTRAINT users_username_v1 CHECK (
            octet_length(username) BETWEEN 3 AND 32
            AND username COLLATE "C" !~ '[^a-z0-9_]'
        );
        """);

    protected override void Down(MigrationBuilder migrationBuilder) =>
        migrationBuilder.Sql("ALTER TABLE users DROP CONSTRAINT users_username_v1;");
}
