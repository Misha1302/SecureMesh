using System.Globalization;
using System.Net.Mail;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Npgsql;
using NSec.Cryptography;

namespace SecureMesh;

public sealed record Registration(string Username, string Email, string? Password = null, string? Credential = null, string? DisplayName = null, bool BootstrapOnly = false);
public sealed record Verification(string Token);
public sealed record AccountRecoveryRequest(string Email);
public sealed record AccountRecoveryCompletion(string Token, string? Password = null, string? Credential = null, string? Username = null);
public sealed record VerificationResend(string Username, string? Password = null, string? Credential = null);
public sealed record Challenge(string Username, Guid DeviceId);
public sealed record Login(string Username, Guid DeviceId, string PublicKey, Guid ChallengeId, string Signature, string? ClientOs = null, string? Password = null, string? Credential = null, Guid? ExpectedUserId = null, string? ExpectedTrustState = null, bool DeviceBoundRefresh = false);
public sealed record Refresh(string Token);
public sealed record SessionTokens(string AccessToken, string RefreshToken, int ExpiresIn, Guid DeviceId, string TrustState, string RefreshBinding);
public static class Identity
{
    internal static readonly string DummyPhc = Passwords.Hash(Sql.Token()).GetAwaiter().GetResult();
    public static void MapIdentity(this WebApplication app)
    {
        app.MapDeviceNames();
        app.MapDeviceRefresh();
        foreach (var version in new[] {1, 2})
            app.MapPost($"/v{version}/auth/register", (Registration input, NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken ct) =>
                Register(input, version, false, db, email, ct));
        if (app.Configuration["Passkeys:Origin"] is not null)
            app.MapPost("/v2/auth/passkeys/register", (Registration input, NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken ct) =>
                Register(input, 2, true, db, email, ct));

        async Task<IResult> Register(Registration input, int version, bool bootstrapOnly, NpgsqlDataSource db,
            VerificationEmailQueue email, CancellationToken cancellationToken)
        {
            // The dedicated path cannot be misinterpreted as a permanent password signup by older workers.
            if (input.BootstrapOnly && !bootstrapOnly) throw new ApiError(400, "BOOTSTRAP_UNAVAILABLE");
            var secret = Passwords.Input(version, input.Password, input.Credential) ?? throw new ApiError(400, "INVALID_REGISTRATION");
            var display = version == 2 ? DisplayNames.Normalize(input.DisplayName) : "";
            var username = Usernames.CanonicalizeV1(input.Username, 400, "INVALID_REGISTRATION");
            if (input.Email is not { Length: <= 254 } || (version == 1 && new StringInfo(secret).LengthInTextElements < 16) || (version == 2 && display.Length == 0) || !MailAddress.TryCreate(input.Email, out var mail) || mail.Address != input.Email)
                throw new ApiError(400, "INVALID_REGISTRATION");
            // Spend one password derivation on either path. Only an exact pending signup can
            // retry delivery; never change its address, account type, password or display name.
            var address = input.Email.ToLowerInvariant();
            await using (var lookup = db.CreateCommand("""
                SELECT password_hash FROM users WHERE username=$1 AND email=$2 AND NOT verified
                """))
            {
                lookup.Parameters.AddWithValue(username);
                lookup.Parameters.AddWithValue(address);
                if (await lookup.ExecuteScalarAsync(cancellationToken) is string stored)
                {
                    if (await Passwords.VerifyVersion(version, secret, stored, DummyPhc)
                        && stored.StartsWith(Passwords.BootstrapMarker, StringComparison.Ordinal) == bootstrapOnly)
                        return await RetryVerification(username, stored, address, db, email, cancellationToken);
                    return Results.Accepted();
                }
            }
            var phc = (bootstrapOnly ? Passwords.BootstrapMarker : Passwords.Marker(version)) + await Passwords.Hash(secret);
            var user = Guid.NewGuid();
            await using var c = await db.OpenConnectionAsync(cancellationToken);
            await using var tx = await c.BeginTransactionAsync(cancellationToken);
            await using var insert = Sql.Cmd(c, """
                INSERT INTO users(id,username,email,password_hash,display_name)
                VALUES($1,$2,$3,$4,NULLIF($5,'')) ON CONFLICT DO NOTHING
                """, user, username, address, phc, display);
            if (await insert.ExecuteNonQueryAsync(cancellationToken) == 0)
                return Results.Accepted();

            await email.EnqueueAsync(c, user, input.Email, cancellationToken);
            await tx.CommitAsync(cancellationToken);
            return Results.Accepted();
        }
        foreach (var version in new[] {1, 2})
            app.MapPost($"/v{version}/auth/resend-verification", async (VerificationResend input, NpgsqlDataSource db,
                VerificationEmailQueue email, CancellationToken cancellationToken) =>
            {
                var username = Usernames.CanonicalizeV1(input.Username, 400, "INVALID_REGISTRATION");
                var secret = Passwords.Input(version, input.Password, input.Credential);
                if (secret is null)
                    throw new ApiError(400, "INVALID_REGISTRATION");
                string? phc;
                await using (var lookup = db.CreateCommand("SELECT password_hash FROM users WHERE username=$1"))
                {
                    lookup.Parameters.AddWithValue(username);
                    phc = await lookup.ExecuteScalarAsync(cancellationToken) as string;
                }
                if (!await Passwords.VerifyVersion(version, secret, phc ?? DummyPhc, DummyPhc) || phc is null)
                    return Results.Accepted();

                return await RetryVerification(username, phc, null, db, email, cancellationToken);
            });

        static async Task<IResult> RetryVerification(string username, string phc, string? expectedAddress,
            NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken cancellationToken)
        {
            await using var c = await db.OpenConnectionAsync(cancellationToken);
            await using var tx = await c.BeginTransactionAsync(cancellationToken);
            await using var owner = Sql.Cmd(c, """
                SELECT id,email FROM users WHERE username=$1 AND password_hash=$2 AND NOT verified FOR UPDATE
                """, username, phc);
            Guid user;
            string recipient;
            await using (var row = await owner.ExecuteReaderAsync(cancellationToken))
            {
                if (!await row.ReadAsync(cancellationToken)) return Results.Accepted();
                user = row.GetGuid(0);
                recipient = row.GetString(1);
            }

            if (expectedAddress is not null && recipient != expectedAddress)
                return Results.Accepted();
            if (await email.PendingOrRecentAsync(c, user, "verification", cancellationToken))
                return Results.Accepted();
            // Require at most five explicit resends in each account's 24-hour window.
            await using var budget = Sql.Cmd(c, """
                UPDATE users SET
                    verification_resends=CASE WHEN verification_resend_window > statement_timestamp()-interval '24 hours'
                        THEN verification_resends+1 ELSE 1 END,
                    verification_resend_window=CASE WHEN verification_resend_window > statement_timestamp()-interval '24 hours'
                        THEN verification_resend_window ELSE statement_timestamp() END
                WHERE id=$1 AND (verification_resend_window IS NULL
                    OR verification_resend_window <= statement_timestamp()-interval '24 hours' OR verification_resends < 5)
                """, user);
            if (await budget.ExecuteNonQueryAsync(cancellationToken) == 0)
                return Results.Accepted();

            await using var invalidate = Sql.Cmd(c, "DELETE FROM email_tokens WHERE user_id=$1 AND purpose='verification'", user);
            await invalidate.ExecuteNonQueryAsync(cancellationToken);
            await email.EnqueueAsync(c, user, recipient, cancellationToken);
            await tx.CommitAsync(cancellationToken);
            return Results.Accepted();
        }

        app.MapPost("/v1/auth/verify-email", async (Verification input, NpgsqlDataSource db, CancellationToken cancellationToken) =>
        {
            await using var c = await db.OpenConnectionAsync(cancellationToken);
            await using var tx = await c.BeginTransactionAsync(cancellationToken);
            var hash = Sql.Hash(input.Token);
            // Lock the account before touching tokens, matching the resend path.
            await using var owner = Sql.Cmd(c, """
                SELECT u.id FROM users u JOIN email_tokens t ON t.user_id=u.id
                WHERE t.hash=$1 AND t.purpose='verification' AND NOT u.verified FOR UPDATE OF u,t
                """, hash);
            if (await owner.ExecuteScalarAsync(cancellationToken) is not Guid user)
                throw new ApiError(400, "INVALID_TOKEN");
            await using var verify = Sql.Cmd(c, """
                UPDATE users SET verified=true WHERE id=$1 AND EXISTS (
                    SELECT 1 FROM email_tokens WHERE hash=$2 AND user_id=$1
                      AND purpose='verification' AND expires_at>statement_timestamp()
                )
                """, user, hash);
            if (await verify.ExecuteNonQueryAsync(cancellationToken) != 1) throw new ApiError(400, "INVALID_TOKEN");
            await using var consume = Sql.Cmd(c, "DELETE FROM email_tokens WHERE user_id=$1 AND purpose='verification'", user);
            await consume.ExecuteNonQueryAsync(cancellationToken);
            await tx.CommitAsync(cancellationToken);
            return Results.NoContent();
        });

        app.MapPost("/v1/auth/recovery/request", async (AccountRecoveryRequest input,
            NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken cancellationToken) =>
        {
            // Keep the response indistinguishable for absent, unverified and rate-limited accounts.
            if (input.Email is null || input.Email.Length > 254 ||
                !MailAddress.TryCreate(input.Email, out var address) || address.Address != input.Email)
                return Results.Accepted();
            await using var c = await db.OpenConnectionAsync(cancellationToken);
            await using var tx = await c.BeginTransactionAsync(cancellationToken);
            Guid user;
            string recipient;
            await using (var owner = Sql.Cmd(c, "SELECT id,email FROM users WHERE email=$1 AND verified FOR UPDATE", input.Email.ToLowerInvariant()))
            await using (var row = await owner.ExecuteReaderAsync(cancellationToken))
            {
                if (!await row.ReadAsync(cancellationToken)) return Results.Accepted();
                user = row.GetGuid(0);
                recipient = row.GetString(1);
            }

            // One message per five minutes, at most five requests in the rolling day.
            if (await email.PendingOrRecentAsync(c, user, "account_recovery", cancellationToken))
                return Results.Accepted();
            await using (var budget = Sql.Cmd(c, """
                UPDATE users SET
                    recovery_requests=CASE WHEN recovery_window>statement_timestamp()-interval '24 hours'
                        THEN recovery_requests+1 ELSE 1 END,
                    recovery_window=CASE WHEN recovery_window>statement_timestamp()-interval '24 hours'
                        THEN recovery_window ELSE statement_timestamp() END
                WHERE id=$1 AND (recovery_window IS NULL
                    OR recovery_window<=statement_timestamp()-interval '24 hours' OR recovery_requests<5)
                """, user))
                if (await budget.ExecuteNonQueryAsync(cancellationToken) != 1)
                    return Results.Accepted();
            await email.EnqueueAsync(c, user, recipient, cancellationToken, "account_recovery");
            await tx.CommitAsync(cancellationToken);
            return Results.Accepted();
        });

        foreach (var version in new[] { 1, 2 })
            app.MapPost($"/v{version}/auth/recovery/complete", (AccountRecoveryCompletion input,
                NpgsqlDataSource db, VerificationEmailQueue email, CancellationToken cancellationToken) => CompleteRecovery(input, db, email, version, cancellationToken));

        async Task<IResult> CompleteRecovery(AccountRecoveryCompletion input, NpgsqlDataSource db, VerificationEmailQueue email,
            int version, CancellationToken cancellationToken)
        {
            var secret = Passwords.Input(version, input.Password, input.Credential);
            var username = Usernames.CanonicalizeV1(input.Username, 400, "INVALID_RECOVERY");
            if (secret is null || input.Token is null ||
                !Regex.IsMatch(input.Token, "^[a-f0-9]{64}$") ||
                (version == 1 && new StringInfo(secret).LengthInTextElements < 16))
                throw new ApiError(400, "INVALID_RECOVERY");
            var tokenHash = Sql.Hash(input.Token);
            Guid user;
            string originalHash;
            await using (var lookup = db.CreateCommand("""
                SELECT u.id,u.password_hash FROM users u
                JOIN email_tokens t ON t.user_id=u.id
                WHERE t.hash=$1 AND t.purpose='account_recovery' AND t.expires_at>statement_timestamp()
                  AND u.verified AND u.username=$2
                """))
            {
                lookup.Parameters.AddWithValue(tokenHash);
                lookup.Parameters.AddWithValue(username);
                await using var row = await lookup.ExecuteReaderAsync(cancellationToken);
                if (!await row.ReadAsync(cancellationToken)) throw new ApiError(400, "INVALID_RECOVERY");
                user = row.GetGuid(0);
                originalHash = row.GetString(1);
            }
            if (originalHash.StartsWith("sm2$", StringComparison.Ordinal) != (version == 2))
                throw new ApiError(400, "INVALID_RECOVERY");
            var newHash = Passwords.Marker(version) + await Passwords.Hash(secret);

            await using var c = await db.OpenConnectionAsync(cancellationToken);
            await using var tx = await c.BeginTransactionAsync(cancellationToken);
            await using (var owner = Sql.Cmd(c, "SELECT id FROM users WHERE id=$1 FOR UPDATE", user))
                await owner.ExecuteScalarAsync(cancellationToken);
            await using (var current = Sql.Cmd(c, """
                SELECT 1 FROM users u JOIN email_tokens t ON t.user_id=u.id
                WHERE u.id=$1 AND u.username=$2 AND u.verified AND t.hash=$3
                  AND t.purpose='account_recovery' AND t.expires_at>statement_timestamp()
                  AND (u.password_hash LIKE 'sm2$%')=$4
                FOR UPDATE OF t
                """, user, username, tokenHash, version == 2))
                if (await current.ExecuteScalarAsync(cancellationToken) is null)
                    throw new ApiError(400, "INVALID_RECOVERY");

            await using (var update = Sql.Cmd(c, "UPDATE users SET password_hash=$1 WHERE id=$2", newHash, user))
                if (await update.ExecuteNonQueryAsync(cancellationToken) != 1)
                    throw new ApiError(400, "INVALID_RECOVERY");
            // Revoke bearer grants and one-time proofs before returning. Device trust and MLS keys are untouched.
            await using (var revoke = Sql.Cmd(c, """
                UPDATE sessions SET revoked=true
                WHERE device_id IN (SELECT id FROM devices WHERE user_id=$1)
                """, user))
                await revoke.ExecuteNonQueryAsync(cancellationToken);
            await using (var challenges = Sql.Cmd(c, "DELETE FROM auth_challenges WHERE username=$1", username))
                await challenges.ExecuteNonQueryAsync(cancellationToken);
            await using (var enrollments = Sql.Cmd(c, "DELETE FROM device_enrollments WHERE user_id=$1 AND activated_at IS NULL", user))
                await enrollments.ExecuteNonQueryAsync(cancellationToken);
            await using (var tokens = Sql.Cmd(c, "DELETE FROM email_tokens WHERE user_id=$1", user))
                await tokens.ExecuteNonQueryAsync(cancellationToken);
            await email.EnqueueNoticeAsync(c, user, SecurityEmail.RecoveryCompleted, cancellationToken);
            await tx.CommitAsync(cancellationToken);
            return Results.NoContent();
        }
        app.MapPost("/v1/auth/challenge", async (Challenge input, NpgsqlDataSource db) =>
        {
            var username = Usernames.CanonicalizeV1(input.Username, 400, "INVALID_CHALLENGE");
            if (input.DeviceId == Guid.Empty) throw new ApiError(400,"INVALID_CHALLENGE");
            var id=Guid.NewGuid();
            var payload=Encoding.UTF8.GetBytes($"SecureMesh/device/v1\n{id:D}\n{input.DeviceId:D}\n{username}\n{Sql.Token()}");
            await using var c=await db.OpenConnectionAsync();
            await using var cmd=Sql.Cmd(c,"""
                WITH owner AS (SELECT id FROM users WHERE username=$2 FOR SHARE)
                INSERT INTO auth_challenges SELECT $1,$2,$3,$4,now()+interval '2 minutes' FROM owner
                """,id,username,input.DeviceId,payload);
            await cmd.ExecuteNonQueryAsync();
            return Results.Ok(new { challengeId=id, payload=Convert.ToBase64String(payload) });
        });
        foreach (var version in new[] {1, 2})
        {
            app.MapPost($"/v{version}/auth/login", (Login input, NpgsqlDataSource db) => SignIn(input, db, version, existingDeviceOnly: false));
            app.MapPost($"/v{version}/auth/reauthenticate", (Login input, NpgsqlDataSource db) => SignIn(input, db, version, existingDeviceOnly: true));
        }
        async Task<IResult> SignIn(Login input, NpgsqlDataSource db, int version, bool existingDeviceOnly)
        {
            if (existingDeviceOnly && (input.ExpectedUserId is null || input.ExpectedUserId == Guid.Empty ||
                input.ExpectedTrustState is not ("DEVICE_TRUSTED" or "DEVICE_PENDING_TRUST")))
                throw new ApiError(400, "INVALID_REAUTHENTICATION");
            var username = Usernames.CanonicalizeV1(input.Username, 401, "INVALID_CREDENTIALS");
            var secret = Passwords.Input(version, input.Password, input.Credential) ?? throw new ApiError(401,"INVALID_CREDENTIALS");
            await using var c=await db.OpenConnectionAsync();
            Guid user=Guid.Empty; string phc=DummyPhc; bool verified=false;
            await using(var cmd=Sql.Cmd(c,"SELECT id,password_hash,verified FROM users WHERE username=$1",username))
            await using(var r=await cmd.ExecuteReaderAsync())
                if(await r.ReadAsync()) { user=r.GetGuid(0); phc=r.GetString(1); verified=r.GetBoolean(2); }
            if(!await Passwords.VerifyVersion(version,secret,phc,DummyPhc) || user==Guid.Empty || !verified) throw new ApiError(401,"INVALID_CREDENTIALS");
            await using var tx=await c.BeginTransactionAsync();
            if (existingDeviceOnly && input.ExpectedUserId != user) throw new ApiError(403, "REAUTHENTICATION_MISMATCH");
            // Serialize device enrollment for the account; concurrent first-login cannot enroll hidden devices.
            await using(var cmd=Sql.Cmd(c,"SELECT id FROM users WHERE id=$1 AND username=$2 AND verified AND password_hash=$3 FOR UPDATE",user,username,phc))
                if(await cmd.ExecuteScalarAsync() is null) throw new ApiError(401,"INVALID_CREDENTIALS");
            if (phc.StartsWith(Passwords.BootstrapMarker, StringComparison.Ordinal))
            {
                // A resumable signup belongs to its first device. Another device uses account recovery.
                await using var other = Sql.Cmd(c, "SELECT 1 FROM devices WHERE user_id=$1 AND id<>$2 LIMIT 1", user, input.DeviceId);
                if (await other.ExecuteScalarAsync() is not null) throw new ApiError(401, "INVALID_CREDENTIALS");
            }
            byte[] payload;
            await using(var cmd=Sql.Cmd(c,"DELETE FROM auth_challenges WHERE id=$1 AND username=$2 AND device_id=$3 AND expires_at>statement_timestamp() RETURNING payload",input.ChallengeId,username,input.DeviceId))
                payload=await cmd.ExecuteScalarAsync() as byte[] ?? throw new ApiError(401,"DEVICE_PROOF_REQUIRED");
            var result = await FinishDeviceSignIn(c, user, input, payload, existingDeviceOnly, allowFirstTrust: true);
            await tx.CommitAsync();
            return Results.Ok(result);
        }
        app.MapPost("/v1/auth/refresh", async (Refresh input,NpgsqlDataSource db,VerificationEmailQueue emails,CancellationToken cancellationToken) =>
        {
            await using var c=await db.OpenConnectionAsync(); await using var tx=await c.BeginTransactionAsync();
            Guid id,device,family; bool used,revoked;
            var refreshHash = Sql.Hash(input.Token);
            Guid owner;
            await using (var lookup = Sql.Cmd(c, "SELECT d.user_id FROM sessions s JOIN devices d ON d.id=s.device_id WHERE s.refresh_hash=$1", refreshHash))
                owner = await lookup.ExecuteScalarAsync() as Guid? ?? throw new ApiError(401, "INVALID_REFRESH");
            await using (var account = Sql.Cmd(c, "SELECT id FROM users WHERE id=$1 FOR UPDATE", owner))
                if (await account.ExecuteScalarAsync() is null) throw new ApiError(401, "INVALID_REFRESH");
            await using(var cmd=Sql.Cmd(c,"SELECT id,device_id,family,used,revoked,device_bound_refresh FROM sessions WHERE refresh_hash=$1 AND refresh_expires_at>statement_timestamp() FOR UPDATE",refreshHash))
            await using(var r=await cmd.ExecuteReaderAsync())
            {
                if(!await r.ReadAsync()) throw new ApiError(401,"INVALID_REFRESH");
                if(r.GetBoolean(5)) throw new ApiError(401,"DEVICE_PROOF_REQUIRED");
                id=r.GetGuid(0); device=r.GetGuid(1); family=r.GetGuid(2); used=r.GetBoolean(3); revoked=r.GetBoolean(4);
            }
            if(used || revoked)
            {
                await using var revoke=Sql.Cmd(c,"UPDATE sessions SET revoked=true WHERE family=$1 AND NOT revoked",family);
                var newlyRevoked = await revoke.ExecuteNonQueryAsync();
                if (used && newlyRevoked > 0)
                    await emails.EnqueueNoticeAsync(c, owner, SecurityEmail.RefreshReuse, cancellationToken);
                await tx.CommitAsync(); throw new ApiError(401,"REFRESH_REUSE");
            }
            await using(var cmd=Sql.Cmd(c,"SELECT id FROM devices WHERE id=$1 AND user_id=$2 AND NOT revoked FOR UPDATE",device,owner))
                if(await cmd.ExecuteScalarAsync() is null) throw new ApiError(401,"DEVICE_REVOKED");
            await using(var cmd=Sql.Cmd(c,"""
                UPDATE sessions SET used=true WHERE id=$1 AND refresh_expires_at>statement_timestamp()
                  AND session_idle_active(last_interactive_at,idle_timeout_days)
                """,id))
                if(await cmd.ExecuteNonQueryAsync()!=1) throw new ApiError(401,"INVALID_REFRESH");
            var result=await NewSession(c,device,family,id); await tx.CommitAsync(); return Results.Ok(result);
        });
        app.MapPost("/v1/auth/logout",async(HttpContext ctx,NpgsqlDataSource db)=>
        {
            var actor = await Sql.Authenticate(ctx, db, false);
            var ct = ctx.RequestAborted;
            await using var c = await db.OpenConnectionAsync(ct);
            await using var tx = await c.BeginTransactionAsync(ct);
            // Refresh first locks this account. Revoke any successor created before logout obtained the lock.
            await using (var owner = Sql.Cmd(c, "SELECT id FROM users WHERE id=$1 FOR UPDATE", actor.UserId))
                await owner.ExecuteScalarAsync(ct);
            await using var revoke = Sql.Cmd(c, """
                UPDATE sessions SET revoked=true
                WHERE family=(SELECT family FROM sessions WHERE id=$1 AND device_id=$2) AND NOT revoked
                """, actor.SessionId, actor.DeviceId);
            await revoke.ExecuteNonQueryAsync(ct);
            await tx.CommitAsync(ct);
            return Results.NoContent();
        });
        app.MapGet("/v1/users/me",async(HttpContext ctx,NpgsqlDataSource db)=>
        {
            var actor = await Sql.Authenticate(ctx, db, false);
            await using var c = await db.OpenConnectionAsync();
            await using var cmd = Sql.Cmd(c, "SELECT display_name FROM users WHERE id=$1", actor.UserId);
            await using var user = await cmd.ExecuteReaderAsync();
            if (!await user.ReadAsync()) throw new ApiError(401,"AUTH_REQUIRED");
            var name = user.IsDBNull(0) ? null : user.GetString(0);
            var labAccountRemoval = actor.Trusted && AccountRemoval.Enabled(app);
            return Results.Ok(new { userId=actor.UserId, deviceId=actor.DeviceId,
                trustState=actor.Trusted ? "DEVICE_TRUSTED" : "DEVICE_PENDING_TRUST", displayName=name, labAccountRemoval });
        });
        app.MapPut("/v1/users/me/display-name", async (DisplayNameUpdate input, HttpContext ctx, NpgsqlDataSource db) =>
        {
            var actor = await Sql.Authenticate(ctx, db);
            var name = DisplayNames.Normalize(input.DisplayName);
            await using var c = await db.OpenConnectionAsync();
            await using var cmd = Sql.Cmd(c, """
                UPDATE users u SET display_name=NULLIF($1,'')
                FROM devices d JOIN sessions s ON s.device_id=d.id
                WHERE u.id=$2 AND d.user_id=u.id AND d.id=$3 AND d.trusted AND NOT d.revoked
                  AND s.id=$4 AND NOT s.revoked AND NOT s.used AND s.expires_at>now()
                  AND session_idle_active(s.last_interactive_at,s.idle_timeout_days)
                """, name, actor.UserId, actor.DeviceId, actor.SessionId);
            if (await cmd.ExecuteNonQueryAsync() != 1) throw new ApiError(401, "AUTH_REQUIRED");
            return Results.Ok(new { displayName = name.Length == 0 ? null : name });
        });
        app.MapGet("/v1/devices",async(HttpContext ctx,NpgsqlDataSource db)=>
        {
            var a=await Sql.Authenticate(ctx,db); await using var c=await db.OpenConnectionAsync();
            await using var cmd=Sql.Cmd(c,"""
                SELECT d.id,d.public_key,d.revoked,d.trusted,d.created_at,d.last_login_at,d.client_os,d.device_name,
                    NOT d.revoked AND EXISTS(SELECT 1 FROM sessions s WHERE s.device_id=d.id
                      AND NOT s.used AND NOT s.revoked AND s.refresh_expires_at>now()
                      AND session_idle_active(s.last_interactive_at,s.idle_timeout_days)),
                    (SELECT e.id FROM device_enrollments e WHERE e.device_id=d.id AND e.user_id=$1
                      AND d.trusted AND NOT d.revoked AND e.approver_id=$2 AND e.activated_at IS NOT NULL
                      AND e.activation_signature IS NOT NULL AND e.expires_at>statement_timestamp()
                      ORDER BY e.activated_at DESC,e.id LIMIT 1)
                FROM devices d WHERE d.user_id=$1 ORDER BY (d.id=$2) DESC,d.created_at,d.id
                """,a.UserId,a.DeviceId);
            await using var r=await cmd.ExecuteReaderAsync(); var devices=new List<object>();
            while(await r.ReadAsync()) devices.Add(new {
                id=r.GetGuid(0),publicKey=Convert.ToBase64String((byte[])r[1]),revoked=r.GetBoolean(2),
                trustState=r.GetBoolean(3)?"DEVICE_TRUSTED":"DEVICE_PENDING_TRUST",
                isCurrent=r.GetGuid(0)==a.DeviceId,createdAt=r.GetDateTime(4),
                lastLoginAt=r.IsDBNull(5)?(DateTime?)null:r.GetDateTime(5),
                clientOs=r.IsDBNull(6)?null:r.GetString(6),name=r.IsDBNull(7)?null:r.GetString(7),
                hasRefreshableSession=r.GetBoolean(8),rosterEnrollmentId=r.IsDBNull(9)?(Guid?)null:r.GetGuid(9)
            });
            return Results.Ok(devices);
        });
        app.MapDelete("/v1/devices/{id:guid}",async(Guid id,HttpContext ctx,NpgsqlDataSource db)=>
        {
            var a=await Sql.Authenticate(ctx,db); await using var c=await db.OpenConnectionAsync();
            await using var tx=await c.BeginTransactionAsync();
            await Sql.LockTrustedProfileOwner(c,a,ctx.RequestAborted);
            await using var cmd=Sql.Cmd(c,"UPDATE devices SET revoked=true WHERE id=$1 AND user_id=$2",id,a.UserId);
            if(await cmd.ExecuteNonQueryAsync()!=1) throw new ApiError(404,"DEVICE_NOT_FOUND");
            await tx.CommitAsync(); return Results.NoContent();
        });
    }
    // The caller holds the account row lock and owns the transaction containing the account proof.
    internal static async Task<SessionTokens> FinishDeviceSignIn(NpgsqlConnection c, Guid user,
        Login input, byte[] payload, bool existingDeviceOnly, bool allowFirstTrust, Guid? passkeyId = null)
    {
        var publicKey=Convert.FromBase64String(input.PublicKey);
        var key=PublicKey.Import(SignatureAlgorithm.Ed25519,publicKey,KeyBlobFormat.RawPublicKey);
        if(!SignatureAlgorithm.Ed25519.Verify(key,payload,Convert.FromBase64String(input.Signature))) throw new ApiError(401,"DEVICE_PROOF_REQUIRED");
        byte[]? existing=null; Guid owner=Guid.Empty; bool revoked=false, trusted=false;
        await using(var cmd=Sql.Cmd(c,"SELECT user_id,public_key,revoked,trusted FROM devices WHERE id=$1 FOR UPDATE",input.DeviceId))
        await using(var r=await cmd.ExecuteReaderAsync())
            if(await r.ReadAsync()) { owner=r.GetGuid(0); existing=(byte[])r[1]; revoked=r.GetBoolean(2); trusted=r.GetBoolean(3); }
        if(existing is not null && (owner!=user || revoked || !CryptographicOperations.FixedTimeEquals(existing,publicKey))) throw new ApiError(403,"DEVICE_KEY_CHANGED");
        if(existingDeviceOnly && input.ExpectedTrustState != (trusted ? "DEVICE_TRUSTED" : "DEVICE_PENDING_TRUST"))
            throw new ApiError(403,"REAUTHENTICATION_MISMATCH");
        if(existing is null)
        {
            if(existingDeviceOnly) throw new ApiError(403, "REAUTHENTICATION_MISMATCH");
            await using var retired=Sql.Cmd(c,"SELECT 1 FROM device_identifiers WHERE id=$1",input.DeviceId);
            if(await retired.ExecuteScalarAsync() is not null) throw new ApiError(403,"DEVICE_KEY_CHANGED");
            // The account row lock serializes new device registrations, including passkey sign-in.
            // A revoked device keeps its signing key bound to its original ID.
            await using var devices = Sql.Cmd(c, """
                SELECT count(*), count(*) FILTER (WHERE NOT revoked), count(*) FILTER (WHERE public_key=$2)
                FROM devices WHERE user_id=$1
                """, user, publicKey);
            bool first;
            await using (var counts = await devices.ExecuteReaderAsync())
            {
                await counts.ReadAsync();
                if (counts.GetInt64(2) != 0) throw new ApiError(403, "DEVICE_KEY_CHANGED");
                if (counts.GetInt64(1) >= 20) throw new ApiError(429, "DEVICE_LIMIT");
                first = allowFirstTrust && counts.GetInt64(0) == 0;
            }
            await using var insert=Sql.Cmd(c,"INSERT INTO devices(id,user_id,public_key,trusted) VALUES($1,$2,$3,$4)",input.DeviceId,user,publicKey,first);
            await insert.ExecuteNonQueryAsync();
        }
        // OS is a bounded client assertion. Preserve the previous observation on legacy login.
        var os = input.ClientOs is "android" or "ios" or "linux" or "windows" or "macos" ? input.ClientOs : "";
        await using(var details=Sql.Cmd(c,"UPDATE devices SET last_login_at=now(),client_os=coalesce(NULLIF($1,''),client_os) WHERE id=$2",os,input.DeviceId))
            await details.ExecuteNonQueryAsync();
        return await NewSession(c,input.DeviceId,Guid.NewGuid(), deviceBound: input.DeviceBoundRefresh, passkeyId: passkeyId);
    }
    internal static async Task<SessionTokens> NewSession(NpgsqlConnection c,Guid device,Guid family,Guid? previousSession=null,bool deviceBound=false, Guid? passkeyId=null)
    {
        var access=Sql.Token(); var refresh=Sql.Token();
        await using var cmd=Sql.Cmd(c,"""
            INSERT INTO sessions(id,family,device_id,access_hash,refresh_hash,expires_at,refresh_expires_at,
                                 last_interactive_at,idle_timeout_days,device_bound_refresh,strong_auth_at,passkey_id)
            SELECT $1,$2,$3,$4,$5,now()+interval '15 minutes',now()+interval '30 days',
                coalesce(s.last_interactive_at,statement_timestamp()),
                CASE WHEN s.id IS NULL THEN 7 ELSE s.idle_timeout_days END,$7,
                CASE WHEN s.id IS NULL THEN statement_timestamp() ELSE s.strong_auth_at END, coalesce($8::uuid,s.passkey_id)
            FROM (SELECT $6::uuid AS id) previous LEFT JOIN sessions s ON s.id=previous.id
            """,Guid.NewGuid(),family,device,Sql.Hash(access),deviceBound ? DeviceRefresh.BoundHash(refresh) : Sql.Hash(refresh),(object?)previousSession ?? DBNull.Value,deviceBound,(object?)passkeyId ?? DBNull.Value);
        await cmd.ExecuteNonQueryAsync();
        await using var state=Sql.Cmd(c,"SELECT trusted FROM devices WHERE id=$1",device);
        var trusted=(bool)(await state.ExecuteScalarAsync())!;
        return new SessionTokens(access,refresh,900,device,trusted?"DEVICE_TRUSTED":"DEVICE_PENDING_TRUST",deviceBound?"device-signature-v1":"bearer-rotation-v1");
    }
}
