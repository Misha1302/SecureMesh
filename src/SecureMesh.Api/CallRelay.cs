using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;
using Npgsql;

namespace SecureMesh;

[DbContext(typeof(MeshDb))]
[Migration("202612110001_CallRelayBudget")]
public sealed class CallRelayBudgetMigration : Migration
{
    protected override void Up(MigrationBuilder migrationBuilder) => migrationBuilder.Sql("""
        CREATE TABLE call_relay_budgets (
            user_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
            window_start timestamptz NOT NULL,
            issued integer NOT NULL CHECK (issued BETWEEN 1 AND 12)
        );
        """);
    protected override void Down(MigrationBuilder migrationBuilder) =>
        throw new NotSupportedException("Retain issuance budgets across rollback.");
}

/// Operator-owned coturn REST credentials, never private media/signaling keys.
public sealed class CallRelay
{
    private readonly string[] urls;
    private readonly byte[]? secret;
    public const int LifetimeSeconds = 1800;

    public CallRelay(IConfiguration config)
    {
        urls = config.GetSection("CallRelay:Urls").Get<string[]>() ?? [];
        var file = config["CallRelay:SecretFile"];
        if (urls.Length == 0 && file is null) return;
        if (urls.Length is < 1 or > 2 || urls.Distinct(StringComparer.Ordinal).Count() != urls.Length ||
            urls.Any(url => url.Length > 256 || !Regex.IsMatch(url,
                @"\Aturns?:([a-zA-Z0-9][a-zA-Z0-9.-]*|\[[0-9a-fA-F:]+\]):([1-9][0-9]{0,4})\?transport=(udp|tcp)\z", RegexOptions.CultureInvariant) ||
                !ValidPort(url) || (url.StartsWith("turns:", StringComparison.Ordinal) && !url.EndsWith("transport=tcp", StringComparison.Ordinal))) ||
            string.IsNullOrEmpty(file))
            throw new InvalidOperationException("Invalid call relay configuration.");
        // A bounded operator-owned secret file is required. Never log its path/bytes.
        try
        {
            var info = new FileInfo(file);
            if (info.Length is < 32 or > 256) throw new InvalidOperationException("Invalid call relay secret.");
            secret = File.ReadAllBytes(file);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new InvalidOperationException("Invalid call relay secret.");
        }
        if (secret.Length is < 32 or > 256 || secret.Any(value => value is < 33 or > 126))
            throw new InvalidOperationException("Invalid call relay secret.");
    }

    private static bool ValidPort(string url)
    {
        var end = url.IndexOf('?');
        return int.TryParse(url.AsSpan(url.LastIndexOf(':', end) + 1, end - url.LastIndexOf(':', end) - 1), out var port) && port <= 65535;
    }

    public static void Map(WebApplication app)
    {
        app.MapPost("/v1/conversations/{group:guid}/call-relay", async (Guid group, HttpContext ctx, NpgsqlDataSource db, CallRelay relay) =>
        {
            var actor = await Sql.Authenticate(ctx, db);
            var ct = ctx.RequestAborted;
            await using var c = await db.OpenConnectionAsync(ct);
            await using var tx = await c.BeginTransactionAsync(ct);
            await Sql.LockTrustedProfileOwner(c, actor, ct);
            await using (var conversation = Sql.Cmd(c, "SELECT account_removed FROM conversations WHERE id=$1 FOR SHARE", group))
            {
                var removed = await conversation.ExecuteScalarAsync(ct);
                if (removed is null) throw new ApiError(403, "MEMBERSHIP_REQUIRED");
                await Sql.DeliveryFloor(c, group, actor.DeviceId);
                if (removed is not false) throw new ApiError(409, "CONVERSATION_READ_ONLY");
            }
            await Delivery.RequireWritableRoster(c, group, ct);
            if (relay.secret is null) throw new ApiError(503, "CALL_RELAY_UNAVAILABLE");
            // Durable per-account budget, serialized with revocation and across API replicas.
            await using (var budget = Sql.Cmd(c, """
                INSERT INTO call_relay_budgets VALUES($1,statement_timestamp(),1)
                ON CONFLICT(user_id) DO UPDATE SET
                    window_start=CASE WHEN call_relay_budgets.window_start<=statement_timestamp()-interval '5 minutes'
                        THEN statement_timestamp() ELSE call_relay_budgets.window_start END,
                    issued=CASE WHEN call_relay_budgets.window_start<=statement_timestamp()-interval '5 minutes'
                        THEN 1 ELSE call_relay_budgets.issued+1 END
                WHERE call_relay_budgets.window_start<=statement_timestamp()-interval '5 minutes' OR call_relay_budgets.issued<12
                RETURNING issued
                """, actor.UserId))
                if (await budget.ExecuteScalarAsync(ct) is null) throw new ApiError(429, "CALL_RELAY_LIMIT");
            var expiresAt = DateTimeOffset.UtcNow.ToUnixTimeSeconds() + LifetimeSeconds;
            var username = $"{expiresAt}:{Convert.ToHexString(RandomNumberGenerator.GetBytes(16)).ToLowerInvariant()}";
            var credential = Convert.ToBase64String(HMACSHA1.HashData(relay.secret, Encoding.UTF8.GetBytes(username)));
            await tx.CommitAsync(ct);
            return Results.Ok(new { version = 1, policy = "relay", expiresAt,
                iceServers = new[] { new { urls = relay.urls, username, credential } } });
        });
    }
}
