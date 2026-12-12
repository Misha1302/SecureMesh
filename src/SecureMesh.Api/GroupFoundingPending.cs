using System.Security.Cryptography;
using System.Text.Json;
using Npgsql;
using Microsoft.AspNetCore.Http.Features;
namespace SecureMesh;

public sealed record FoundingProposalInput(byte[] Invitation);
public sealed record FoundingOfferInput(Guid LeaseId,byte[] Payload,byte[] Digest,byte[] TranscriptHash);
public sealed record FoundingPrepareInput(JsonElement Prepared);

/// Separate pending authorization ledger. It cannot grant generic delivery access.
public static class GroupFoundingPending
{
    public static void MapGroupFoundingPending(this WebApplication app)
    {
        app.MapPost("/v1/group-foundings",Create);
        app.MapGet("/v1/group-foundings/{invitation:guid}",Read);
        app.MapPost("/v1/group-foundings/{invitation:guid}/offer",Offer);
        app.MapPost("/v1/group-foundings/{invitation:guid}/lease",Lease);
        app.MapPost("/v1/group-foundings/{invitation:guid}/establish-pending",Establish);
    }
    internal static async Task<byte[]> Load(NpgsqlConnection c,Guid invitation,Actor actor,CancellationToken ct)
    {
        await using var q=Sql.Cmd(c,"""
            SELECT f.transcript FROM group_foundings f JOIN group_founding_members m ON m.invitation=f.invitation
            WHERE f.invitation=$1 AND m.device_id=$2 AND m.user_id=$3
            """,invitation,actor.DeviceId,actor.UserId);
        return await q.ExecuteScalarAsync(ct) as byte[] ?? throw new ApiError(404,"FOUNDING_NOT_FOUND");
    }
    // Account locks use the same canonical order as contact blocking/recovery.
    // They precede invitation, device and KeyPackage locks in every operation.
    internal static async Task LockAudience(NpgsqlConnection c,Actor actor,FoundingInspection f,CancellationToken ct)
    {
        var accounts=f.Devices.Select(d=>d.Account).Distinct().Order().ToArray();
        await using(var q=Sql.Cmd(c,"SELECT id FROM users WHERE id=ANY($1) AND verified ORDER BY id FOR UPDATE",accounts))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {var count=0;while(await r.ReadAsync(ct))count++;if(count!=accounts.Length)throw new ApiError(404,"FOUNDING_AUDIENCE_UNAVAILABLE");}
        await Sql.LockTrustedDeliverySession(c,actor,ct);
        await using(var q=Sql.Cmd(c,"SELECT 1 FROM contact_blocks WHERE owner_id=ANY($1) AND blocked_id=ANY($1) LIMIT 1",accounts))
            if(await q.ExecuteScalarAsync(ct) is not null)throw new ApiError(404,"FOUNDING_AUDIENCE_UNAVAILABLE");
        var expected=f.Devices.ToDictionary(d=>d.Device);
        await using(var q=Sql.Cmd(c,"SELECT id,user_id,public_key FROM devices WHERE user_id=ANY($1) AND trusted AND NOT revoked ORDER BY id FOR SHARE",accounts))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {
            while(await r.ReadAsync(ct))
                if(!expected.Remove(r.GetGuid(0),out var device) || device.Account!=r.GetGuid(1) || !CryptographicOperations.FixedTimeEquals(device.Key,(byte[])r[2]))
                    throw new ApiError(409,"FOUNDING_ROSTER_CHANGED");
        }
        if(expected.Count!=0 || !f.Devices.Any(d=>d.Device==actor.DeviceId && d.Account==actor.UserId))throw new ApiError(409,"FOUNDING_ROSTER_CHANGED");
        await using(var q=Sql.Cmd(c,"SELECT $1::timestamptz>statement_timestamp()",DateTimeOffset.FromUnixTimeSeconds(f.Expires)))
            if(await q.ExecuteScalarAsync(ct) is not true)throw new ApiError(409,"FOUNDING_EXPIRED");
    }
    internal static async Task LockRequest(NpgsqlConnection c,FoundingInspection f,byte[] transcript,CancellationToken ct)
    {
        await using var q=Sql.Cmd(c,"SELECT transcript,creator,group_id FROM group_foundings WHERE invitation=$1 AND expires_at>statement_timestamp() FOR UPDATE",f.Invitation);
        await using var r=await q.ExecuteReaderAsync(ct);
        if(!await r.ReadAsync(ct) || !CryptographicOperations.FixedTimeEquals((byte[])r[0],transcript) || r.GetGuid(1)!=f.Creator || r.GetGuid(2)!=f.Group)
            throw new ApiError(409,"FOUNDING_CHANGED_OR_EXPIRED");
    }
    private static async Task PruneExpired(NpgsqlDataSource db,Actor actor,CancellationToken ct)
    {
        // Bounded maintenance commits separately, before locking the new audience.
        // An old proposal may name entirely different accounts. Acquire that old
        // audience first so account deletion cannot invert offer/founding locks.
        await using var c=await db.OpenConnectionAsync(ct);
        var candidates=new List<Guid>();
        await using(var q=Sql.Cmd(c,"SELECT f.invitation FROM group_foundings f JOIN devices d ON d.id=f.creator WHERE d.user_id=$1 AND f.expires_at<=statement_timestamp() AND NOT EXISTS(SELECT 1 FROM group_activations a WHERE a.invitation=f.invitation) ORDER BY f.expires_at,f.invitation LIMIT 8",actor.UserId))
        await using(var r=await q.ExecuteReaderAsync(ct))while(await r.ReadAsync(ct))candidates.Add(r.GetGuid(0));
        foreach(var invitation in candidates)
        {
            var accounts=new HashSet<Guid>{actor.UserId};
            await using(var q=Sql.Cmd(c,"SELECT user_id FROM group_founding_members WHERE invitation=$1",invitation))
            await using(var r=await q.ExecuteReaderAsync(ct))while(await r.ReadAsync(ct))accounts.Add(r.GetGuid(0));
            await using var tx=await c.BeginTransactionAsync(ct);
            await using(var q=Sql.Cmd(c,"SELECT id FROM users WHERE id=ANY($1) ORDER BY id FOR UPDATE",accounts.ToArray()))
                await q.ExecuteNonQueryAsync(ct);
            await Sql.LockTrustedDeliverySession(c,actor,ct);
            await using(var q=Sql.Cmd(c,"SELECT f.invitation FROM group_foundings f JOIN devices d ON d.id=f.creator WHERE f.invitation=$1 AND d.user_id=$2 AND f.expires_at<=statement_timestamp() AND NOT EXISTS(SELECT 1 FROM group_activations a WHERE a.invitation=f.invitation) FOR UPDATE OF f",invitation,actor.UserId))
                if(await q.ExecuteScalarAsync(ct) is null){await tx.CommitAsync(ct);continue;}
            // Invitations/audiences are immutable. Recheck the set after locks in
            // case a deletion or a different proposal occupied a previously read ID.
            await using(var q=Sql.Cmd(c,"SELECT user_id FROM group_founding_members WHERE invitation=$1",invitation))
            await using(var r=await q.ExecuteReaderAsync(ct))
                while(await r.ReadAsync(ct))if(!accounts.Contains(r.GetGuid(0)))throw new ApiError(409,"FOUNDING_CHANGED_OR_EXPIRED");
            await using(var q=Sql.Cmd(c,"DELETE FROM group_foundings WHERE invitation=$1",invitation))await q.ExecuteNonQueryAsync(ct);
            // FK cascade removes pending offers only; global KeyPackage references
            // and leases remain reserved and cannot return to the DM pool.
            await tx.CommitAsync(ct);
        }
    }
    private static async Task<IResult> Create(FoundingProposalInput input,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        var f=await validator.Inspect(input.Invitation,null,ct);
        if(f.Creator!=actor.DeviceId || f.CreatorAccount!=actor.UserId)throw new ApiError(403,"FOUNDING_CREATOR_REQUIRED");
        await PruneExpired(db,actor,ct);
        await using var c=await db.OpenConnectionAsync(ct);await using var tx=await c.BeginTransactionAsync(ct);
        await LockAudience(c,actor,f,ct);
        await using(var q=Sql.Cmd(c,"SELECT 1 FROM conversations WHERE id=$1 UNION ALL SELECT 1 FROM group_activations WHERE invitation=$2",f.Group,f.Invitation))
            if(await q.ExecuteScalarAsync(ct) is not null)throw new ApiError(409,"FOUNDING_ALREADY_ACTIVE");
        await using(var q=Sql.Cmd(c,"SELECT transcript FROM group_foundings WHERE invitation=$1 OR group_id=$2 FOR UPDATE",f.Invitation,f.Group))
        {
            if(await q.ExecuteScalarAsync(ct) is byte[] old)
            {
                if(!CryptographicOperations.FixedTimeEquals(old,input.Invitation))throw new ApiError(409,"FOUNDING_ID_CONFLICT");
                await tx.CommitAsync(ct);return Results.Ok(new{invitation=f.Invitation,group=f.Group,pending=true,alreadyCommitted=true});
            }
        }
        // A recipient has not consented merely because another account named
        // it in a proposal. Charge proposal storage only to its authenticated owner.
        // Separately pruned expired ledgers do not erase package reservations.
        await using(var q=Sql.Cmd(c,"SELECT count(*) FROM group_foundings f JOIN devices d ON d.id=f.creator WHERE d.user_id=$1 AND NOT EXISTS(SELECT 1 FROM group_activations a WHERE a.invitation=f.invitation)",actor.UserId))
            if((long)(await q.ExecuteScalarAsync(ct))!>=64)throw new ApiError(429,"FOUNDING_LIMIT");
        foreach(var account in f.Devices.Select(d=>d.Account).Distinct().Order())
        {
            if(account==actor.UserId)continue;
            await using(var q=Sql.Cmd(c,"SELECT count(DISTINCT f.invitation) FROM group_foundings f JOIN devices d ON d.id=f.creator JOIN group_founding_members m ON m.invitation=f.invitation WHERE d.user_id=$1 AND m.user_id=$2 AND f.created_at>statement_timestamp()-interval '1 day'",actor.UserId,account))
                if((long)(await q.ExecuteScalarAsync(ct))!>=5)throw new ApiError(429,"FOUNDING_PAIR_LIMIT");
        }
        await using(var q=Sql.Cmd(c,"INSERT INTO group_foundings(invitation,group_id,creator,transcript,digest,transcript_hash,expires_at) VALUES($1,$2,$3,$4,$5,$6,$7)",f.Invitation,f.Group,f.Creator,input.Invitation,f.Digest,f.TranscriptHash,DateTimeOffset.FromUnixTimeSeconds(f.Expires)))
            try{await q.ExecuteNonQueryAsync(ct);}catch(PostgresException e)when(e.SqlState=="23505"){throw new ApiError(409,"FOUNDING_ID_CONFLICT");}
        foreach(var device in f.Devices.OrderBy(d=>d.Device))
        {await using var q=Sql.Cmd(c,"INSERT INTO group_founding_members VALUES($1,$2,$3,$4,$5)",f.Invitation,device.Device,device.Account,device.Key,device.Role);await q.ExecuteNonQueryAsync(ct);}
        await tx.CommitAsync(ct);return Results.Created($"/v1/group-foundings/{f.Invitation}",new{invitation=f.Invitation,group=f.Group,pending=true,alreadyCommitted=false});
    }
    private static async Task<IResult> Read(Guid invitation,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        await using var c=await db.OpenConnectionAsync(ct);var transcript=await Load(c,invitation,actor,ct);
        var f=await validator.Inspect(transcript,null,ct);
        await using var tx=await c.BeginTransactionAsync(ct);await LockAudience(c,actor,f,ct);await LockRequest(c,f,transcript,ct);
        string? prepared;byte[]? hash;
        await using(var q=Sql.Cmd(c,"SELECT prepared,prepared_hash FROM group_foundings WHERE invitation=$1",invitation))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {await r.ReadAsync(ct);prepared=r.IsDBNull(0)?null:r.GetString(0);hash=r.IsDBNull(1)?null:(byte[])r[1];}
        if(prepared is not null)await CompleteOffers(c,f,ct);
        await tx.CommitAsync(ct);
        return Results.Ok(new{invitation,group=f.Group,transcript=Convert.ToBase64String(transcript),pending=true,prepared,preparedHash=hash is null?null:Convert.ToBase64String(hash)});
    }
    private static async Task<IResult> Offer(Guid invitation,FoundingOfferInput input,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator,PublicKeyPackageValidator packages)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        if(input.LeaseId==Guid.Empty || input.Payload is null || input.Digest is null || input.TranscriptHash is null)throw new ApiError(400,"INVALID_LEASE_ID");
        await using var c=await db.OpenConnectionAsync(ct);var transcript=await Load(c,invitation,actor,ct);
        var f=await validator.Inspect(transcript,null,ct);
        if(input.Digest.Length!=32 || input.TranscriptHash.Length!=32 || !CryptographicOperations.FixedTimeEquals(input.Digest,f.Digest) || !CryptographicOperations.FixedTimeEquals(input.TranscriptHash,f.TranscriptHash))throw new ApiError(409,"FOUNDING_CONSENT_BINDING_CHANGED");
        if(f.Creator==actor.DeviceId)throw new ApiError(400,"CREATOR_OFFER_NOT_REQUIRED");
        var own=f.Devices.Single(d=>d.Device==actor.DeviceId);
        var reference=await packages.Validate(input.Payload,actor.DeviceId,own.Key,ct);
        await using var tx=await c.BeginTransactionAsync(ct);await LockAudience(c,actor,f,ct);await LockRequest(c,f,transcript,ct);
        await using(var q=Sql.Cmd(c,"SELECT o.lease_id,o.reference,k.payload,(k.lease_expires_at>statement_timestamp() OR EXISTS(SELECT 1 FROM group_foundings f WHERE f.invitation=o.invitation AND f.established_at IS NOT NULL)) FROM group_founding_offers o JOIN key_packages k ON k.reference=o.reference WHERE o.invitation=$1 AND o.device_id=$2 FOR UPDATE OF k",invitation,actor.DeviceId))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {
            if(await r.ReadAsync(ct))
            {
                if(r.GetGuid(0)!=input.LeaseId || !CryptographicOperations.FixedTimeEquals((byte[])r[1],reference) || !CryptographicOperations.FixedTimeEquals((byte[])r[2],input.Payload) || !r.GetBoolean(3))throw new ApiError(409,"FOUNDING_OFFER_CONFLICT_OR_EXPIRED");
                return Results.Ok(new{reference=Convert.ToBase64String(reference),lease=input.LeaseId,pending=true});
            }
        }
        await using(var q=Sql.Cmd(c,"SELECT count(*) FROM key_packages WHERE device_id=$1",actor.DeviceId))
            if((long)(await q.ExecuteScalarAsync(ct))!>=4096)throw new ApiError(429,"KEYPACKAGE_RESERVATION_LIMIT");
        await using(var q=Sql.Cmd(c,"SELECT count(*) FROM key_packages WHERE device_id=$1 AND expires_at>statement_timestamp()",actor.DeviceId))
            if((long)(await q.ExecuteScalarAsync(ct))!>=64)throw new ApiError(429,"KEYPACKAGE_LIMIT");
        await using(var q=Sql.Cmd(c,"INSERT INTO key_packages(reference,device_id,payload,expires_at,lease_id,leased_by,lease_expires_at) VALUES($1,$2,$3,least($4,statement_timestamp()+interval '1 hour'),$5,$6,least($4,statement_timestamp()+interval '10 minutes'))",reference,actor.DeviceId,input.Payload,DateTimeOffset.FromUnixTimeSeconds(f.Expires),input.LeaseId,f.Creator))
            try{await q.ExecuteNonQueryAsync(ct);}catch(PostgresException e)when(e.SqlState=="23505"){throw new ApiError(409,"FOUNDING_PACKAGE_ALREADY_RESERVED");}
        await using(var q=Sql.Cmd(c,"INSERT INTO group_founding_offers VALUES($1,$2,$3,$4)",invitation,actor.DeviceId,reference,input.LeaseId))await q.ExecuteNonQueryAsync(ct);
        await tx.CommitAsync(ct);return Results.Created($"/v1/group-foundings/{invitation}/offer",new{reference=Convert.ToBase64String(reference),lease=input.LeaseId,pending=true});
    }
    internal static async Task<List<object>> CompleteOffers(NpgsqlConnection c,FoundingInspection f,CancellationToken ct)
    {
        var expected=f.Devices.Where(d=>d.Device!=f.Creator).ToDictionary(d=>d.Device);var rows=new List<object>();
        await using var q=Sql.Cmd(c,"""
            SELECT o.device_id,o.lease_id,o.reference,k.payload,k.leased_by,(k.lease_expires_at>statement_timestamp() OR EXISTS(SELECT 1 FROM group_foundings f WHERE f.invitation=o.invitation AND f.established_at IS NOT NULL)),k.device_id,k.lease_id,k.consumed_by
            FROM group_founding_offers o JOIN key_packages k ON k.reference=o.reference
            WHERE o.invitation=$1 ORDER BY o.device_id FOR UPDATE OF k
            """,f.Invitation);
        await using var r=await q.ExecuteReaderAsync(ct);
        while(await r.ReadAsync(ct))
        {
            var device=r.GetGuid(0);var lease=r.GetGuid(1);var reference=(byte[])r[2];
            if(!expected.Remove(device) || r.GetGuid(4)!=f.Creator || !r.GetBoolean(5) || r.GetGuid(6)!=device || r.GetGuid(7)!=lease || !r.IsDBNull(8))throw new ApiError(409,"FOUNDING_OFFER_INVALID_OR_EXPIRED");
            if(f.Prepared is not null && !f.Leases.Any(l=>l.Device==device && l.Lease==lease && CryptographicOperations.FixedTimeEquals(l.Reference,reference)))throw new ApiError(409,"FOUNDING_LEASE_BINDING_CHANGED");
            rows.Add(new{device,lease,reference=Convert.ToBase64String(reference),keypackage=Convert.ToBase64String((byte[])r[3])});
        }
        if(expected.Count!=0)throw new ApiError(409,"FOUNDING_ALL_DEVICE_OFFERS_REQUIRED");
        return rows;
    }
    private static async Task<IResult> Lease(Guid invitation,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        await using var c=await db.OpenConnectionAsync(ct);var transcript=await Load(c,invitation,actor,ct);var f=await validator.Inspect(transcript,null,ct);
        if(f.Creator!=actor.DeviceId)throw new ApiError(403,"FOUNDING_CREATOR_REQUIRED");
        await using var tx=await c.BeginTransactionAsync(ct);await LockAudience(c,actor,f,ct);await LockRequest(c,f,transcript,ct);
        var rows=await CompleteOffers(c,f,ct);
        await using(var q=Sql.Cmd(c,"UPDATE group_foundings SET leased_at=coalesce(leased_at,statement_timestamp()) WHERE invitation=$1",invitation))await q.ExecuteNonQueryAsync(ct);
        await tx.CommitAsync(ct);return Results.Ok(new{invitation,group=f.Group,digest=Convert.ToBase64String(f.Digest),packages=rows,pending=true});
    }
    private static async Task<IResult> Establish(Guid invitation,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        // Vec<u8> JSON encoding of the bounded MLS Welcome/commit can exceed
        // the ordinary text endpoint budget; enlarge only this authenticated path.
        const long maxBody=512*1024;
        if(ctx.Request.ContentLength>maxBody)throw new ApiError(413,"FOUNDING_INPUT_TOO_LARGE");
        if(!ctx.Request.HasJsonContentType())throw new ApiError(415,"FOUNDING_JSON_REQUIRED");
        var limit=ctx.Features.Get<IHttpMaxRequestBodySizeFeature>();
        if(limit is {IsReadOnly:false})limit.MaxRequestBodySize=maxBody;
        FoundingPrepareInput input;
        try {input=await ctx.Request.ReadFromJsonAsync<FoundingPrepareInput>(cancellationToken:ct) ?? throw new ApiError(400,"INVALID_FOUNDING_INPUT");}
        catch(JsonException){throw new ApiError(400,"INVALID_FOUNDING_INPUT");}
        await using var c=await db.OpenConnectionAsync(ct);var transcript=await Load(c,invitation,actor,ct);var f=await validator.Inspect(transcript,input.Prepared,ct);
        if(f.Creator!=actor.DeviceId)throw new ApiError(403,"FOUNDING_CREATOR_REQUIRED");
        await using var tx=await c.BeginTransactionAsync(ct);await LockAudience(c,actor,f,ct);await LockRequest(c,f,transcript,ct);
        await CompleteOffers(c,f,ct);
        await using(var q=Sql.Cmd(c,"SELECT prepared_hash,leased_at IS NOT NULL FROM group_foundings WHERE invitation=$1",invitation))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {
            await r.ReadAsync(ct);if(!r.GetBoolean(1))throw new ApiError(409,"FOUNDING_BATCH_LEASE_REQUIRED");
            if(!r.IsDBNull(0))
            {
                if(!CryptographicOperations.FixedTimeEquals((byte[])r[0],f.PreparedHash!))throw new ApiError(409,"FOUNDING_ESTABLISHMENT_CONFLICT");
                return Results.Ok(new{invitation,group=f.Group,pending=true,alreadyCommitted=true});
            }
        }
        await using(var q=Sql.Cmd(c,"UPDATE group_foundings SET prepared=$2,prepared_hash=$3,established_at=statement_timestamp() WHERE invitation=$1",invitation,f.Prepared!,f.PreparedHash!))await q.ExecuteNonQueryAsync(ct);
        await tx.CommitAsync(ct);return Results.Created($"/v1/group-foundings/{invitation}",new{invitation,group=f.Group,pending=true,alreadyCommitted=false});
    }
}
