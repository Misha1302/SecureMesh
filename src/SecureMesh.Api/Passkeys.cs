using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Fido2NetLib;
using Fido2NetLib.Objects;
using Microsoft.AspNetCore.DataProtection;
using Npgsql;
using NSec.Cryptography;

namespace SecureMesh;

internal sealed class Passkeys
{
    internal sealed record Enrollment(string ChallengeId, string Proof, AuthenticatorAttestationRawResponse Credential, string? Name = null);
    internal sealed record LoginStart(string Username, Guid DeviceId, string PublicKey, Guid? ExpectedUserId = null,
        string? ExpectedTrustState = null, bool DeviceBoundRefresh = false);
    internal sealed record Assertion(string ChallengeId, string Proof, AuthenticatorAssertionRawResponse Credential);
    private sealed record LoginTicket(LoginStart Device, Guid User, byte[] PasswordRevision, string Options);
    private readonly HashSet<string> allowedOrigins;
    private readonly Fido2 fido;
    private readonly IDataProtector tickets;
    private static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(3);

    private Passkeys(string origin, string[] androidOrigins, IDataProtectionProvider protection)
    {
        if (!Uri.TryCreate(origin, UriKind.Absolute, out var uri) || uri.Scheme != "https" ||
            uri.UserInfo.Length != 0 || origin != uri.GetLeftPart(UriPartial.Authority) ||
            uri.HostNameType != UriHostNameType.Dns)
            throw new InvalidOperationException("Passkeys:Origin requires one exact HTTPS DNS origin.");
        allowedOrigins = new HashSet<string>(StringComparer.Ordinal) { origin };
        foreach (var signer in androidOrigins)
        {
            // Canonical unpadded base64url of exactly 32 bytes (SHA-256).
            if (!Regex.IsMatch(signer, @"\Aandroid:apk-key-hash:[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]\z"))
                throw new InvalidOperationException("Passkeys:AndroidOrigins requires exact APK SHA-256 signing origins.");
            allowedOrigins.Add(signer);
        }
        fido = new Fido2(new Fido2Configuration { ChallengeSize = 32, RPID = uri.IdnHost, RPName = "SecureMesh", Origins = allowedOrigins });
        tickets = protection.CreateProtector("SecureMesh.AccountPasskeys.v1", origin);
    }

    private static byte[] DeviceStatement(string purpose, byte[] challenge) =>
        Encoding.UTF8.GetBytes($"securemesh/passkey/{purpose}/1/{Convert.ToBase64String(challenge)}");

    private void CheckClientContext(byte[]? clientData)
    {
        if (clientData is null || clientData.Length is 0 or > 8192) throw Invalid();
        JsonDocument parsed;
        try { parsed = JsonDocument.Parse(clientData); }
        catch (JsonException) { throw Invalid(); }
        using var json = parsed;
        var root = json.RootElement;
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("origin", out var signedOrigin) ||
            signedOrigin.ValueKind != JsonValueKind.String || !allowedOrigins.Contains(signedOrigin.GetString()!) || root.TryGetProperty("topOrigin", out _) ||
            (root.TryGetProperty("crossOrigin", out var cross) && cross.ValueKind != JsonValueKind.False))
            throw Invalid();
    }

    private static ApiError Invalid() => new(400, "INVALID_PASSKEY");
    private static string Open(ITimeLimitedDataProtector protector, string ticket, out DateTimeOffset expires)
    {
        if (string.IsNullOrEmpty(ticket) || ticket.Length > 16384) throw Invalid();
        try { return protector.Unprotect(ticket, out expires); }
        catch (CryptographicException) { throw new ApiError(401, "INVALID_PASSKEY_CHALLENGE"); }
    }

    private static async Task Spend(NpgsqlConnection c, byte[] challenge, DateTimeOffset expires, CancellationToken ct)
    {
        await using var cleanup = Sql.Cmd(c, "DELETE FROM spent_passkey_challenges WHERE expires_at<=statement_timestamp()");
        await cleanup.ExecuteNonQueryAsync(ct);
        await using var write = Sql.Cmd(c, """
            INSERT INTO spent_passkey_challenges SELECT $1,$2::timestamptz WHERE $2>statement_timestamp()
            ON CONFLICT DO NOTHING
            """, SHA256.HashData(challenge), expires.UtcDateTime);
        if (await write.ExecuteNonQueryAsync(ct) != 1) throw new ApiError(401, "INVALID_PASSKEY_CHALLENGE");
    }

    private static async Task RequireRecent(NpgsqlConnection c, Actor actor, CancellationToken ct)
    {
        await Sql.LockTrustedProfileOwner(c, actor, ct);
        await using var cmd = Sql.Cmd(c, """
            SELECT 1 FROM sessions WHERE id=$1 AND strong_auth_at>statement_timestamp()-interval '5 minutes'
            """, actor.SessionId);
        if (await cmd.ExecuteScalarAsync(ct) is null) throw new ApiError(403, "REAUTHENTICATION_REQUIRED");
    }

    private ITimeLimitedDataProtector EnrollmentTickets(Actor actor) =>
        tickets.CreateProtector("enroll", actor.UserId.ToString(), actor.DeviceId.ToString(), actor.SessionId.ToString()).ToTimeLimitedDataProtector();

    private async Task<IResult> EnrollmentOptions(HttpContext ctx, NpgsqlDataSource db, CancellationToken ct)
    {
        var actor = await Sql.Authenticate(ctx, db);
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await RequireRecent(c, actor, ct);
        var excluded = new List<PublicKeyCredentialDescriptor>();
        await using (var cmd = Sql.Cmd(c, "SELECT credential_id FROM account_passkeys WHERE user_id=$1", actor.UserId))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) excluded.Add(new((byte[])r[0]));
        if (excluded.Count >= 10) throw new ApiError(409, "PASSKEY_LIMIT");
        Fido2User user;
        await using (var account = Sql.Cmd(c, "SELECT username,coalesce(display_name, username) FROM users WHERE id=$1", actor.UserId))
        await using (var r = await account.ExecuteReaderAsync(ct)) {
            if (!await r.ReadAsync(ct)) throw Invalid();
            user = new Fido2User { Id = actor.UserId.ToByteArray(), Name = r.GetString(0), DisplayName = r.GetString(1) };
        }
        var options = fido.RequestNewCredential(new RequestNewCredentialParams {
            User = user,
            ExcludeCredentials = excluded,
            AuthenticatorSelection = new AuthenticatorSelection { ResidentKey = ResidentKeyRequirement.Required, UserVerification = UserVerificationRequirement.Required },
            AttestationPreference = AttestationConveyancePreference.None
        });
        var challengeId = EnrollmentTickets(actor).Protect(options.ToJson(), Lifetime);
        await tx.CommitAsync(ct);
        return Results.Ok(new { challengeId, publicKey = options });
    }

    private async Task<IResult> Enroll(Enrollment input, HttpContext ctx, NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken ct)
    {
        var actor = await Sql.Authenticate(ctx, db);
        var name = input.Name?.Trim() ?? "Passkey";
        if (name.Length is 0 or > 64 || name.Any(char.IsControl) || input.Credential?.Response is null ||
            input.Credential.RawId is not { Length: > 0 and <= 1023 }) throw Invalid();
        CheckClientContext(input.Credential.Response.ClientDataJson);
        var options = CredentialCreateOptions.FromJson(Open(EnrollmentTickets(actor), input.ChallengeId, out var expires));
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await RequireRecent(c, actor, ct);
        await using var device = Sql.Cmd(c, "SELECT public_key FROM devices WHERE id=$1", actor.DeviceId);
        var key = PublicKey.Import(SignatureAlgorithm.Ed25519, (byte[])(await device.ExecuteScalarAsync(ct))!, KeyBlobFormat.RawPublicKey);
        if (!SignatureAlgorithm.Ed25519.Verify(key, DeviceStatement("enroll", options.Challenge), Convert.FromBase64String(input.Proof)))
            throw new ApiError(401, "DEVICE_PROOF_REQUIRED");
        await using var quota = Sql.Cmd(c, "SELECT count(*) FROM account_passkeys WHERE user_id=$1", actor.UserId);
        if ((long)(await quota.ExecuteScalarAsync(ct))! >= 10) throw new ApiError(409, "PASSKEY_LIMIT");
        RegisteredPublicKeyCredential result;
        try {
            result = await fido.MakeNewCredentialAsync(new MakeNewCredentialParams {
                AttestationResponse = input.Credential, OriginalOptions = options,
                IsCredentialIdUniqueToUserCallback = async (args, token) => {
                    await using var query = Sql.Cmd(c, "SELECT 1 FROM account_passkeys WHERE credential_id=$1", args.CredentialId);
                    return await query.ExecuteScalarAsync(token) is null;
                }
            }, ct);
        } catch (Fido2VerificationException) { throw Invalid(); }
        await Spend(c, options.Challenge, expires, ct);
        await using var insert = Sql.Cmd(c, """
            INSERT INTO account_passkeys(id,user_id,credential_id,public_key,name,sign_count) VALUES($1,$2,$3,$4,$5,$6)
            ON CONFLICT DO NOTHING
            """, Guid.NewGuid(), actor.UserId, result.Id, result.PublicKey, name, (long)result.SignCount);
        if (await insert.ExecuteNonQueryAsync(ct) != 1) throw new ApiError(409, "PASSKEY_EXISTS");
        await email.EnqueueNoticeAsync(c, actor.UserId, SecurityEmail.PasskeysChanged, ct);
        await tx.CommitAsync(ct);
        return Results.NoContent();
    }

    private ITimeLimitedDataProtector LoginTickets() => tickets.CreateProtector("login").ToTimeLimitedDataProtector();

    private async Task<IResult> LoginOptions(LoginStart input, NpgsqlDataSource db, CancellationToken ct)
    {
        input = input with { Username = Usernames.CanonicalizeV1(input.Username, 400, "INVALID_PASSKEY") };
        if (input.DeviceId == Guid.Empty ||
            input.PublicKey is not { Length: 44 } || Convert.FromBase64String(input.PublicKey).Length != 32 ||
            (input.ExpectedUserId.HasValue != (input.ExpectedTrustState is not null)) || input.ExpectedUserId == Guid.Empty ||
            input.ExpectedTrustState is not (null or "DEVICE_TRUSTED" or "DEVICE_PENDING_TRUST")) throw Invalid();
        // An unknown account gets the same discoverable request and sealed, fixed-width IDs.
        Guid user = Guid.NewGuid();
        byte[] passwordRevision = RandomNumberGenerator.GetBytes(32);
        await using var q = db.CreateCommand("SELECT id,sha256(convert_to(password_hash,'UTF8')) FROM users WHERE username=$1 AND verified");
        q.Parameters.AddWithValue(input.Username);
        await using (var row = await q.ExecuteReaderAsync(ct))
            if (await row.ReadAsync(ct)) { user = row.GetGuid(0); passwordRevision = (byte[])row[1]; }
        var options = fido.GetAssertionOptions(new GetAssertionOptionsParams { UserVerification = UserVerificationRequirement.Required });
        var challengeId = LoginTickets().Protect(JsonSerializer.Serialize(new LoginTicket(input, user, passwordRevision, options.ToJson())), Lifetime);
        return Results.Ok(new { challengeId, publicKey = options });
    }

    private async Task<IResult> LoginFinish(Assertion input, NpgsqlDataSource db, CancellationToken ct)
    {
        if (input.Credential?.Response is null || input.Credential.RawId is not { Length: > 0 and <= 1023 }) throw Invalid();
        CheckClientContext(input.Credential.Response.ClientDataJson);
        var t = JsonSerializer.Deserialize<LoginTicket>(Open(LoginTickets(), input.ChallengeId, out var expires))!;
        var options = AssertionOptions.FromJson(t.Options);
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await using var owner = Sql.Cmd(c, "SELECT id FROM users WHERE id=$1 AND username=$2 AND verified AND sha256(convert_to(password_hash,'UTF8'))=$3 FOR UPDATE",
            t.User, t.Device.Username, t.PasswordRevision);
        if (await owner.ExecuteScalarAsync(ct) is null || (t.Device.ExpectedUserId.HasValue && t.Device.ExpectedUserId != t.User))
            throw new ApiError(401, "INVALID_PASSKEY");
        var passkeyId = await VerifyAssertion(c, t.User, input, options, expires, ct);
        var login = new Login(t.Device.Username, t.Device.DeviceId, t.Device.PublicKey, Guid.Empty, input.Proof,
            ExpectedUserId: t.Device.ExpectedUserId, ExpectedTrustState: t.Device.ExpectedTrustState, DeviceBoundRefresh: t.Device.DeviceBoundRefresh);
        var session = await Identity.FinishDeviceSignIn(c, t.User, login, DeviceStatement("login", options.Challenge),
            existingDeviceOnly: t.Device.ExpectedUserId.HasValue, allowFirstTrust: false, passkeyId: passkeyId);
        await tx.CommitAsync(ct);
        return Results.Ok(session);
    }

    private async Task<Guid> VerifyAssertion(NpgsqlConnection c, Guid user, Assertion input, AssertionOptions options, DateTimeOffset expires, CancellationToken ct)
    {
        var handle = user.ToByteArray();
        // An assertion scoped to the logged-in user and an explicit allow-list
        // may omit its user handle. Discoverable login must identify its owner.
        var suppliedHandle = input.Credential.Response.UserHandle;
        if (suppliedHandle is null ? options.AllowCredentials.Count == 0 : !suppliedHandle.AsSpan().SequenceEqual(handle))
            throw new ApiError(401, "INVALID_PASSKEY");
        Guid passkeyId; byte[] key; uint counter;
        await using (var find = Sql.Cmd(c, "SELECT id,public_key,sign_count FROM account_passkeys WHERE user_id=$1 AND credential_id=$2 FOR UPDATE", user, input.Credential.RawId))
        await using (var row = await find.ExecuteReaderAsync(ct)) {
            if (!await row.ReadAsync(ct)) throw new ApiError(401, "INVALID_PASSKEY");
            passkeyId = row.GetGuid(0); key = (byte[])row[1]; counter = checked((uint)row.GetInt64(2));
        }
        VerifyAssertionResult result;
        try {
            result = await fido.MakeAssertionAsync(new MakeAssertionParams {
                OriginalOptions = options, AssertionResponse = input.Credential, StoredPublicKey = key, StoredSignatureCounter = counter,
                IsUserHandleOwnerOfCredentialIdCallback = (args, _) => Task.FromResult(args.UserHandle.AsSpan().SequenceEqual(handle))
            }, ct);
        } catch (Fido2VerificationException) { throw new ApiError(401, "INVALID_PASSKEY"); }
        await Spend(c, options.Challenge, expires, ct);
        await using var update = Sql.Cmd(c, "UPDATE account_passkeys SET sign_count=$1 WHERE id=$2", (long)result.SignCount, passkeyId);
        await update.ExecuteNonQueryAsync(ct);
        return passkeyId;
    }

    private ITimeLimitedDataProtector RemovalTickets(Actor actor, Guid requestId) =>
        tickets.CreateProtector("remove-account", actor.UserId.ToString(), actor.DeviceId.ToString(), actor.SessionId.ToString(), requestId.ToString()).ToTimeLimitedDataProtector();

    private sealed record RemovalIntent(Guid RequestId);
    private sealed record RemovalAssertion(Guid RequestId, string ChallengeId, string Proof, AuthenticatorAssertionRawResponse Credential);

    private async Task<IResult> RemovalOptions(RemovalIntent intent, HttpContext ctx, NpgsqlDataSource db, CancellationToken ct)
    {
        if (intent.RequestId == Guid.Empty) throw Invalid();
        var actor = await Sql.Authenticate(ctx, db);
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await Sql.LockTrustedProfileOwner(c, actor, ct);
        var allowed = new List<PublicKeyCredentialDescriptor>();
        await using (var cmd = Sql.Cmd(c, "SELECT credential_id FROM account_passkeys WHERE user_id=$1", actor.UserId))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) allowed.Add(new((byte[])r[0]));
        if (allowed.Count == 0) throw new ApiError(404, "PASSKEY_NOT_FOUND");
        var options = fido.GetAssertionOptions(new GetAssertionOptionsParams { AllowedCredentials = allowed, UserVerification = UserVerificationRequirement.Required });
        await tx.CommitAsync(ct);
        return Results.Ok(new { challengeId = RemovalTickets(actor, intent.RequestId).Protect(options.ToJson(), Lifetime), publicKey = options });
    }

    private async Task<IResult> RemovalFinish(RemovalAssertion input, HttpContext ctx, NpgsqlDataSource db, IDataProtectionProvider protection, CancellationToken ct)
    {
        var actor = await Sql.Authenticate(ctx, db);
        if (input.Credential?.Response is null || input.Credential.RawId is not { Length: > 0 and <= 1023 }) throw Invalid();
        CheckClientContext(input.Credential.Response.ClientDataJson);
        var options = AssertionOptions.FromJson(Open(RemovalTickets(actor, input.RequestId), input.ChallengeId, out var expires));
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await Sql.LockTrustedProfileOwner(c, actor, ct);
        await using var device = Sql.Cmd(c, "SELECT public_key FROM devices WHERE id=$1", actor.DeviceId);
        var key = PublicKey.Import(SignatureAlgorithm.Ed25519, (byte[])(await device.ExecuteScalarAsync(ct))!, KeyBlobFormat.RawPublicKey);
        if (!SignatureAlgorithm.Ed25519.Verify(key, DeviceStatement("remove-account", options.Challenge), Convert.FromBase64String(input.Proof)))
            throw new ApiError(401, "DEVICE_PROOF_REQUIRED");
        var passkey = await VerifyAssertion(c, actor.UserId, new(input.ChallengeId,input.Proof,input.Credential), options, expires, ct);
        await tx.CommitAsync(ct);
        return Results.Ok(new { confirmation = AccountRemoval.Grant(protection, actor, input.RequestId).Protect(passkey.ToString(), expires) });
    }

    private static async Task<IResult> List(HttpContext ctx, NpgsqlDataSource db, CancellationToken ct)
    {
        var actor = await Sql.Authenticate(ctx, db);
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await Sql.LockTrustedProfileOwner(c, actor, ct);
        var passkeys = new List<object>();
        await using (var cmd = Sql.Cmd(c, "SELECT id,name,created_at FROM account_passkeys WHERE user_id=$1 ORDER BY created_at,id", actor.UserId))
        await using (var r = await cmd.ExecuteReaderAsync(ct))
            while (await r.ReadAsync(ct)) passkeys.Add(new { id = r.GetGuid(0), name = r.GetString(1), createdAt = r.GetDateTime(2) });
        await tx.CommitAsync(ct);
        return Results.Ok(new { passkeys });
    }

    private static async Task<IResult> Revoke(Guid id, HttpContext ctx, NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken ct)
    {
        var actor = await Sql.Authenticate(ctx, db);
        await using var c = await db.OpenConnectionAsync(ct);
        await using var tx = await c.BeginTransactionAsync(ct);
        await RequireRecent(c, actor, ct);
        await using var revoke = Sql.Cmd(c, """
            UPDATE sessions SET revoked=true WHERE NOT revoked AND family IN (
                SELECT s.family FROM sessions s JOIN account_passkeys p ON p.id=s.passkey_id
                WHERE p.id=$1 AND p.user_id=$2)
            """, id, actor.UserId);
        await revoke.ExecuteNonQueryAsync(ct);
        await using var remove = Sql.Cmd(c, "DELETE FROM account_passkeys WHERE id=$1 AND user_id=$2", id, actor.UserId);
        if (await remove.ExecuteNonQueryAsync(ct) != 1) throw new ApiError(404, "PASSKEY_NOT_FOUND");
        await email.EnqueueNoticeAsync(c, actor.UserId, SecurityEmail.PasskeysChanged, ct);
        await tx.CommitAsync(ct);
        return Results.NoContent();
    }

    internal static void Map(WebApplication app)
    {
        const string prefix = "/v2/auth/passkeys";
        var origin = app.Configuration["Passkeys:Origin"];
        var androidOrigins = app.Configuration.GetSection("Passkeys:AndroidOrigins").Get<string[]>() ?? [];
        if (origin is null && androidOrigins.Length != 0)
            throw new InvalidOperationException("Android passkeys require the HTTPS relying party origin.");
        var accountRemoval = origin is not null && AccountRemoval.Enabled(app);
        var rpId = origin is null ? null : new Uri(origin).IdnHost;
        app.MapGet(prefix + "/capabilities", () => Results.Ok(new { enabled = origin is not null, bootstrapOnlyRegistration = origin is not null, accountRemoval, origin, rpId, androidOrigins }));
        if (origin is null) return;
        var api = new Passkeys(origin, androidOrigins, app.Services.GetRequiredService<IDataProtectionProvider>());
        app.MapPost(prefix + "/enroll/options", api.EnrollmentOptions);
        app.MapPost(prefix + "/enroll/finish", api.Enroll);
        app.MapPost(prefix + "/login/options", api.LoginOptions);
        app.MapPost(prefix + "/login/finish", api.LoginFinish);
        if (accountRemoval) {
            app.MapPost(prefix + "/remove-account/options", api.RemovalOptions);
            app.MapPost(prefix + "/remove-account/finish", api.RemovalFinish);
        }
        app.MapGet(prefix, List);
        var remove = app.MapDelete(prefix + "/{id:guid}", Revoke);
        if (app.Configuration["BrowserClientOrigin"] is not null) remove.RequireCors("BrowserContactUnblock");
    }
}
