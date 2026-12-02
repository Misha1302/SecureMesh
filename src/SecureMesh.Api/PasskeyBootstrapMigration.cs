using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612020004_PasskeyBootstrap")]
public sealed class PasskeyBootstrapMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        CREATE FUNCTION retire_passkey_bootstrap() RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
            -- All API versions insert credentials here. Retirement rolls back with a failed enrollment.
            UPDATE users SET password_hash='sm2$passkey-only$' || NEW.id::text
            WHERE id=NEW.user_id AND starts_with(password_hash, 'sm2$bootstrap$');
            RETURN NEW;
        END
        $$;
        CREATE TRIGGER retire_bootstrap_on_passkey AFTER INSERT ON account_passkeys
        FOR EACH ROW EXECUTE FUNCTION retire_passkey_bootstrap();
        """);

    protected override void Down(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        DROP TRIGGER retire_bootstrap_on_passkey ON account_passkeys;
        DROP FUNCTION retire_passkey_bootstrap();
        """);
}
