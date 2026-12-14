using System.Security.Cryptography;
using Microsoft.AspNetCore.DataProtection;
using Npgsql;

namespace SecureMesh;

internal sealed class VerificationEmailQueue(
    NpgsqlDataSource db,
    IDataProtectionProvider protection,
    VerificationEmail sender,
    ILogger<VerificationEmailQueue> logger) : BackgroundService
{
    private const int MaxAttempts = 5;
    private readonly IDataProtector protector = protection.CreateProtector("SecureMesh.VerificationEmail.v1");

    // Callers hold the owner row until commit. Observe the queue and cooldown in one
    // snapshot so racing completion cannot leave a gap between the two checks.
    public async Task<bool> PendingOrRecentAsync(NpgsqlConnection connection, Guid user, string purpose,
        CancellationToken ct)
    {
        await using var find = Sql.Cmd(connection, """
            SELECT 1 FROM email_tokens t LEFT JOIN verification_email_queue q ON q.token_hash=t.hash
            WHERE t.user_id=$1 AND t.purpose=$2 AND (
                t.expires_at>statement_timestamp()+interval '25 minutes'
                OR coalesce(CASE WHEN q.attempts=0 THEN q.wait_until END,q.expires_at)>statement_timestamp())
            LIMIT 1
            """, user, purpose);
        return await find.ExecuteScalarAsync(ct) is not null;
    }

    public async Task EnqueueAsync(NpgsqlConnection connection, Guid user, string recipient,
        CancellationToken cancellationToken, string purpose = "verification")
    {
        if (purpose is not ("verification" or "account_recovery"))
            throw new ArgumentOutOfRangeException(nameof(purpose));
        var token = Sql.Token();
        var hash = Sql.Hash(token);
        // The address has passed MailAddress validation and cannot contain a newline.
        var payload = protector.Protect(purpose == "verification"
            ? recipient + "\n" + token
            : recipient + "\n" + token + "\n" + purpose);
        await using var command = Sql.Cmd(connection, """
            WITH created AS (
                INSERT INTO email_tokens(hash,user_id,expires_at,purpose)
                VALUES($1,$2,now()+interval '30 minutes',$3)
                RETURNING hash,expires_at
            )
            INSERT INTO verification_email_queue(token_hash,payload,expires_at,wait_until,next_attempt_at)
            SELECT hash,$4,expires_at,statement_timestamp()+interval '24 hours',statement_timestamp() FROM created
            """, hash, user, purpose, payload);
        await command.ExecuteNonQueryAsync(cancellationToken);
    }

    // The caller holds the account lock and commits the security event and mail together.
    public async Task EnqueueNoticeAsync(NpgsqlConnection c, Guid owner, string purpose, CancellationToken ct)
    {
        if (purpose == SecurityEmail.RecoveryCompleted)
        {
            await using var find = Sql.Cmd(c, "SELECT email FROM users WHERE id=$1 AND verified", owner);
            if (await find.ExecuteScalarAsync(ct) is not string destination)
                throw new InvalidOperationException("Missing verified recovery recipient");
            await WriteNotice(c, owner, destination, purpose, ct);
            return;
        }
        var lastSent = purpose switch {
            SecurityEmail.NewDevice => "device_email_at",
            SecurityEmail.PasskeysChanged => "passkey_email_at",
            SecurityEmail.RefreshReuse => "refresh_reuse_email_at",
            _ => throw new ArgumentOutOfRangeException(nameof(purpose))
        };
        await using var reserve = Sql.Cmd(c, $"""
            UPDATE users SET {lastSent}=statement_timestamp()
            WHERE id=$1 AND verified AND security_email_enabled
              AND ({lastSent} IS NULL OR {lastSent} <= statement_timestamp()-interval '1 hour')
            RETURNING email
            """, owner);
        if (await reserve.ExecuteScalarAsync(ct) is not string recipient) return;
        await WriteNotice(c, owner, recipient, purpose, ct);
    }

    private async Task WriteNotice(NpgsqlConnection c, Guid owner, string recipient, string purpose, CancellationToken ct)
    {
        var payload = protector.Protect(recipient + "\n\n" + purpose);
        bool required = purpose == SecurityEmail.RecoveryCompleted;
        bool newMessage = required || purpose == SecurityEmail.PasskeysChanged;
        // An older worker discards unfamiliar notice payloads. Its due-time query must skip them.
        await using var enqueue = Sql.Cmd(c, """
            INSERT INTO verification_email_queue(token_hash,security_owner,required_notice_owner,payload,expires_at,next_attempt_at,notice_due_at)
            VALUES($1,CASE WHEN NOT $4 THEN $2::uuid END,CASE WHEN $4 THEN $2::uuid END,$3,statement_timestamp()+interval '24 hours',
                CASE WHEN $5 THEN 'infinity'::timestamptz ELSE statement_timestamp() END,
                CASE WHEN $5 THEN statement_timestamp() END)
            """, RandomNumberGenerator.GetBytes(32), owner, payload, required, newMessage);
        await enqueue.ExecuteNonQueryAsync(ct);
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                if (await DeliverNextAsync(stoppingToken)) continue;
            }
            catch (NpgsqlException) when (!stoppingToken.IsCancellationRequested)
            {
                logger.LogWarning("Verification email queue storage unavailable.");
            }

            await Task.Delay(TimeSpan.FromMilliseconds(500), stoppingToken);
        }
    }

    private async Task<bool> DeliverNextAsync(CancellationToken cancellationToken)
    {
        // Reserve one provider attempt in the same statement as the queue lease.
        // The reservation covers failures and process loss so retries also count against the cap.
        await using var claim = db.CreateCommand("""
            WITH candidate AS (
                SELECT token_hash,CASE WHEN attempts=0 THEN wait_until END AS wait_until
                FROM verification_email_queue
                WHERE least(next_attempt_at,notice_due_at) <= now()
                  AND coalesce(CASE WHEN attempts=0 THEN wait_until END,expires_at) > now() AND attempts < $1
                ORDER BY least(next_attempt_at,notice_due_at),token_hash LIMIT 1 FOR UPDATE SKIP LOCKED
            ), eligible AS (
                -- A token may be locked by account deletion or verification. Never
                -- wait on it while holding the queue row, or consume provider quota.
                SELECT token_hash,wait_until FROM candidate c WHERE wait_until IS NULL OR EXISTS (
                    SELECT 1 FROM email_tokens WHERE hash=c.token_hash FOR UPDATE SKIP LOCKED
                )
            ), reservation AS (
                INSERT INTO verification_email_budget AS budget (singleton,hour_started_at,attempts)
                SELECT true,date_trunc('hour',now(),'UTC'),1 FROM eligible
                ON CONFLICT (singleton) DO UPDATE
                SET hour_started_at=excluded.hour_started_at,
                    attempts=CASE WHEN budget.hour_started_at=excluded.hour_started_at
                        THEN budget.attempts+1 ELSE 1 END
                WHERE budget.hour_started_at < excluded.hour_started_at
                    OR (budget.hour_started_at=excluded.hour_started_at AND budget.attempts < $2)
                RETURNING singleton
            ), activated AS (
                -- Only the first lease starts the 30-minute clock. A retry or a
                -- worker crash cannot extend a code already disclosed over SMTP.
                UPDATE email_tokens t SET expires_at=now()+interval '30 minutes'
                FROM eligible e CROSS JOIN reservation
                WHERE e.wait_until IS NOT NULL AND t.hash=e.token_hash
                RETURNING t.hash,t.expires_at
            )
            UPDATE verification_email_queue q
            SET attempts=q.attempts+1,wait_until=NULL,
                expires_at=coalesce(a.expires_at,q.expires_at),
                next_attempt_at=CASE WHEN q.notice_due_at IS NULL THEN now()+interval '30 seconds' ELSE q.next_attempt_at END,
                notice_due_at=CASE WHEN q.notice_due_at IS NOT NULL THEN now()+interval '30 seconds' END
            FROM eligible e LEFT JOIN activated a ON a.hash=e.token_hash CROSS JOIN reservation
            WHERE q.token_hash=e.token_hash AND (e.wait_until IS NULL OR a.hash IS NOT NULL)
            RETURNING q.token_hash,q.payload,q.attempts
            """);
        claim.Parameters.AddWithValue(MaxAttempts);
        claim.Parameters.AddWithValue(sender.MaxAttemptsPerUtcHour);
        (byte[] Hash, string Payload, int Attempt)? claimed = null;
        await using (var result = await claim.ExecuteReaderAsync(cancellationToken))
        {
            if (await result.ReadAsync(cancellationToken))
                claimed = (result.GetFieldValue<byte[]>(0), result.GetString(1), result.GetInt32(2));
        }

        // Release the reader exactly once before another command can lease its connector.
        if (claimed is null)
        {
            await using var cleanup = db.CreateCommand("""
                WITH expired AS (
                    SELECT token_hash FROM verification_email_queue
                    WHERE coalesce(CASE WHEN attempts=0 THEN wait_until END,expires_at) <= now()
                       OR (attempts >= $1 AND least(next_attempt_at,notice_due_at) <= now())
                    LIMIT 100 FOR UPDATE SKIP LOCKED
                )
                DELETE FROM verification_email_queue q USING expired e WHERE q.token_hash=e.token_hash
                """);
            cleanup.Parameters.AddWithValue(MaxAttempts);
            await cleanup.ExecuteNonQueryAsync(cancellationToken);
            return false;
        }

        var (hash, payload, attempt) = claimed.Value;
        try
        {
            var parts = protector.Unprotect(payload).Split('\n');
            if (parts.Length is < 2 or > 3)
                throw new CryptographicException("Invalid email queue payload.");
            var purpose = parts.Length == 2 ? "verification" : parts[2];
            if (purpose is SecurityEmail.NewDevice or SecurityEmail.RefreshReuse or SecurityEmail.PasskeysChanged or SecurityEmail.RecoveryCompleted)
            {
                if (parts[1].Length != 0) throw new CryptographicException("Invalid notice payload.");
            }
            else if (purpose is not ("verification" or "account_recovery"))
                throw new CryptographicException("Invalid email queue payload.");
            await sender.SendAsync(parts[0], parts[1], purpose, cancellationToken);
        }
        catch (ApiError)
        {
            logger.LogWarning("Verification email delivery attempt failed.");
            return true;
        }
        catch (CryptographicException)
        {
            logger.LogWarning("Verification email payload could not be decrypted.");
        }

        await using var complete = db.CreateCommand("""
            DELETE FROM verification_email_queue WHERE token_hash=$1 AND attempts=$2
            """);
        complete.Parameters.AddWithValue(hash);
        complete.Parameters.AddWithValue(attempt);
        await complete.ExecuteNonQueryAsync(cancellationToken);
        return true;
    }
}
