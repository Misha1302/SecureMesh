using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612040001_DeviceReceipt")]
public sealed class DeviceReceiptMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        ALTER TABLE cursors ADD COLUMN device_proof bytea
            CHECK (device_proof IS NULL OR octet_length(device_proof)=89);
        """);

    protected override void Down(MigrationBuilder migrationBuilder) =>
        migrationBuilder.Sql("ALTER TABLE cursors DROP COLUMN device_proof;");
}
