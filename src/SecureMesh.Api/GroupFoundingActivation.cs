using System.Security.Cryptography;
using System.Text.Json;
using Npgsql;
namespace SecureMesh;
public sealed record FoundingJoinInput(JsonElement Receipt);

/// Epoch-one text activation only. No DM membership or legacy roster grant is changed.
public static class GroupFoundingActivation
{
    public static void MapGroupFoundingActivation(this WebApplication app)
    {
        app.MapPost("/v1/group-foundings/{invitation:guid}/join-receipt",Receipt);
        app.MapPost("/v1/group-foundings/{invitation:guid}/activate",Activate);
        app.MapGet("/v1/group-foundings/{invitation:guid}/activation",ReadActivation);
    }
    private static async Task<(Guid Group,Guid Creator,string Certificate)?> Existing(NpgsqlConnection c,Guid invitation,CancellationToken ct)
    {
        await using var q=Sql.Cmd(c,"SELECT group_id,creator,certificate FROM group_activations WHERE invitation=$1",invitation);
        await using var r=await q.ExecuteReaderAsync(ct);
        return await r.ReadAsync(ct)?(r.GetGuid(0),r.GetGuid(1),r.GetString(2)):null;
    }
    private static IResult Reply(Guid group,string certificate,bool replay)=>Results.Ok(new{group,active=true,alreadyCommitted=replay,certificate=JsonSerializer.Deserialize<JsonElement>(certificate)});

    // Called before the conversation lock. Every member account is locked so a
    // newly enrolled device cannot race the exact audience check. The marker is
    // a rollback barrier for old API binaries, not a cryptographic capability.
    internal static async Task<bool> LockForDelivery(NpgsqlConnection c,Actor actor,Guid group,CancellationToken ct,bool markWrite=true)
    {
        Guid[] accounts;int count;
        await using(var q=Sql.Cmd(c,"SELECT accounts,device_count FROM group_activations WHERE group_id=$1",group))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {if(!await r.ReadAsync(ct))return false;accounts=r.GetFieldValue<Guid[]>(0);count=r.GetInt32(1);}
        if(!accounts.Contains(actor.UserId))throw new ApiError(403,"MEMBERSHIP_REQUIRED");
        await using(var q=Sql.Cmd(c,"SELECT id FROM users WHERE id=ANY($1) ORDER BY id FOR SHARE",accounts))
        await using(var r=await q.ExecuteReaderAsync(ct))
        {int found=0;while(await r.ReadAsync(ct))found++;if(found!=accounts.Length)throw new ApiError(409,"GROUP_ROSTER_CHANGED");}
        await Sql.LockTrustedDeliverySession(c,actor,ct);
        var expected=new Dictionary<Guid,(Guid Account,byte[] Key)>();
        await using(var q=Sql.Cmd(c,"SELECT device_id,account_id,signing_key FROM group_active_members WHERE group_id=$1",group))
        await using(var r=await q.ExecuteReaderAsync(ct))
            while(await r.ReadAsync(ct))expected.Add(r.GetGuid(0),(r.GetGuid(1),(byte[])r[2]));
        if(expected.Count!=count || !expected.ContainsKey(actor.DeviceId))throw new ApiError(409,"GROUP_ROSTER_CHANGED");
        await using(var q=Sql.Cmd(c,"SELECT id,user_id,public_key FROM devices WHERE user_id=ANY($1) AND trusted AND NOT revoked ORDER BY id FOR SHARE",accounts))
        await using(var r=await q.ExecuteReaderAsync(ct))
            while(await r.ReadAsync(ct))
                if(!expected.Remove(r.GetGuid(0),out var member) || member.Account!=r.GetGuid(1) || !CryptographicOperations.FixedTimeEquals(member.Key,(byte[])r[2]))throw new ApiError(409,"GROUP_ROSTER_CHANGED");
        if(expected.Count!=0)throw new ApiError(409,"GROUP_ROSTER_CHANGED");
        if(markWrite){await using var q=Sql.Cmd(c,"SELECT set_config('securemesh.group_dispatch',$1,true)",group.ToString("D"));await q.ExecuteScalarAsync(ct);}
        return true;
    }
    private static async Task CheckActiveRead(NpgsqlConnection c,Actor actor,Guid group,CancellationToken ct)
    {
        if(!await LockForDelivery(c,actor,group,ct,false))throw new ApiError(404,"GROUP_ACTIVATION_NOT_FOUND");
        await using var q=Sql.Cmd(c,"SELECT account_removed FROM conversations WHERE id=$1 FOR SHARE",group);
        if(await q.ExecuteScalarAsync(ct) is not false)throw new ApiError(409,"CONVERSATION_READ_ONLY");
    }
    private static async Task<IResult> ReadActivation(Guid invitation,HttpContext ctx,NpgsqlDataSource db)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        await using var c=await db.OpenConnectionAsync(ct);await using var tx=await c.BeginTransactionAsync(ct);
        var existing=await Existing(c,invitation,ct) ?? throw new ApiError(404,"GROUP_ACTIVATION_NOT_FOUND");
        await CheckActiveRead(c,actor,existing.Group,ct);await tx.CommitAsync(ct);
        return Reply(existing.Group,existing.Certificate,true);
    }
    private static async Task<string> Prepared(NpgsqlConnection c,Guid invitation,CancellationToken ct)
    {
        await using var q=Sql.Cmd(c,"SELECT prepared FROM group_foundings WHERE invitation=$1",invitation);
        return await q.ExecuteScalarAsync(ct) as string ?? throw new ApiError(409,"FOUNDING_PREPARED_REQUIRED");
    }
    private static async Task<IResult> Receipt(Guid invitation,FoundingJoinInput input,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        await using var c=await db.OpenConnectionAsync(ct);
        if(await Existing(c,invitation,ct) is {} active)
        {
            await using var replay=await c.BeginTransactionAsync(ct);await CheckActiveRead(c,actor,active.Group,ct);
            using var certificate=JsonDocument.Parse(active.Certificate);
            var own=certificate.RootElement.GetProperty("receipts").EnumerateArray().Single(r=>r.GetProperty("device").GetGuid()==actor.DeviceId);
            if(!JsonElement.DeepEquals(own,input.Receipt))throw new ApiError(409,"FOUNDING_RECEIPT_CONFLICT");
            await replay.CommitAsync(ct);return Reply(active.Group,active.Certificate,true);
        }
        var transcript=await GroupFoundingPending.Load(c,invitation,actor,ct);
        var prepared=await Prepared(c,invitation,ct);
        using var document=JsonDocument.Parse(prepared);
        var inspected=await validator.Inspect(transcript,document.RootElement,ct,[input.Receipt]);
        if(inspected.Receipts.Length!=1 || inspected.Receipts[0].Device!=actor.DeviceId)throw new ApiError(403,"OWN_JOIN_RECEIPT_REQUIRED");
        await using var tx=await c.BeginTransactionAsync(ct);
        await GroupFoundingPending.LockAudience(c,actor,inspected,ct);
        await GroupFoundingPending.LockRequest(c,inspected,transcript,ct);
        if(await Prepared(c,invitation,ct)!=prepared)throw new ApiError(409,"FOUNDING_ESTABLISHMENT_CONFLICT");
        var receipt=inspected.Receipts[0].Canonical;
        await using(var q=Sql.Cmd(c,"INSERT INTO group_founding_receipts VALUES($1,$2,$3) ON CONFLICT(invitation,device_id) DO UPDATE SET receipt=excluded.receipt WHERE group_founding_receipts.receipt=excluded.receipt RETURNING device_id",invitation,actor.DeviceId,receipt))
            if(await q.ExecuteScalarAsync(ct) is null)throw new ApiError(409,"FOUNDING_RECEIPT_CONFLICT");
        await tx.CommitAsync(ct);return Results.Ok(new{accepted=true,active=false});
    }
    private static async Task<IResult> Activate(Guid invitation,HttpContext ctx,NpgsqlDataSource db,PublicFoundingValidator validator)
    {
        var actor=await Sql.Authenticate(ctx,db);var ct=ctx.RequestAborted;
        await using var c=await db.OpenConnectionAsync(ct);
        if(await Existing(c,invitation,ct) is {} active)
        {
            if(active.Creator!=actor.DeviceId)throw new ApiError(403,"FOUNDING_CREATOR_REQUIRED");
            await using var replay=await c.BeginTransactionAsync(ct);await CheckActiveRead(c,actor,active.Group,ct);await replay.CommitAsync(ct);
            return Reply(active.Group,active.Certificate,true);
        }
        var transcript=await GroupFoundingPending.Load(c,invitation,actor,ct);
        var prepared=await Prepared(c,invitation,ct);using var document=JsonDocument.Parse(prepared);
        var receipts=new List<JsonElement>();
        await using(var q=Sql.Cmd(c,"SELECT receipt FROM group_founding_receipts WHERE invitation=$1 ORDER BY device_id",invitation))
        await using(var r=await q.ExecuteReaderAsync(ct))while(await r.ReadAsync(ct))receipts.Add(JsonSerializer.Deserialize<JsonElement>(r.GetString(0)));
        var f=await validator.Inspect(transcript,document.RootElement,ct,receipts.ToArray());
        if(f.Creator!=actor.DeviceId)throw new ApiError(403,"FOUNDING_CREATOR_REQUIRED");
        if(f.Activation is null)throw new ApiError(409,"ALL_GROUP_JOIN_RECEIPTS_REQUIRED");
        await using var tx=await c.BeginTransactionAsync(ct);
        await GroupFoundingPending.LockAudience(c,actor,f,ct);await GroupFoundingPending.LockRequest(c,f,transcript,ct);
        if(await Prepared(c,invitation,ct)!=prepared)throw new ApiError(409,"FOUNDING_ESTABLISHMENT_CONFLICT");
        await GroupFoundingPending.CompleteOffers(c,f,ct);
        // Another exact activation may have won while this request waited for accounts.
        if(await Existing(c,invitation,ct) is {} won)
        {
            if(won.Certificate!=f.Activation)throw new ApiError(409,"GROUP_ACTIVATION_CONFLICT");
            await tx.CommitAsync(ct);return Reply(won.Group,won.Certificate,true);
        }
        await using(var q=Sql.Cmd(c,"INSERT INTO conversations(id,epoch) VALUES($1,1)",f.Group))
            try{await q.ExecuteNonQueryAsync(ct);}catch(PostgresException e)when(e.SqlState=="23505"){throw new ApiError(409,"CONVERSATION_EXISTS");}
        await using(var q=Sql.Cmd(c,"INSERT INTO group_activations(group_id,invitation,creator,prepared_hash,certificate,accounts,device_count) VALUES($1,$2,$3,$4,$5,$6,$7)",f.Group,invitation,f.Creator,f.PreparedHash!,f.Activation,f.Devices.Select(d=>d.Account).Distinct().ToArray(),f.Devices.Length))await q.ExecuteNonQueryAsync(ct);
        foreach(var device in f.Devices)
        {await using var q=Sql.Cmd(c,"INSERT INTO group_active_members VALUES($1,$2,$3,$4,$5)",f.Group,device.Device,device.Account,device.Key,device.Role);await q.ExecuteNonQueryAsync(ct);}
        await tx.CommitAsync(ct);return Reply(f.Group,f.Activation,false);
    }
}
