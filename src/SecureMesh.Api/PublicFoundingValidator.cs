using System.Diagnostics;
using System.Text.Json;
namespace SecureMesh;

public sealed record FoundingDevice(Guid Account,Guid Device,byte[] Key,string Role);
public sealed record FoundingLease(Guid Device,Guid Lease,byte[] Reference);
public sealed record FoundingReceiptInspection(Guid Device,string Canonical);
public sealed record FoundingInspection(Guid Invitation,Guid Group,Guid Creator,Guid CreatorAccount,long Expires,
    byte[] Digest,byte[] TranscriptHash,FoundingDevice[] Devices,FoundingLease[] Leases,string? Prepared,byte[]? PreparedHash,FoundingReceiptInspection[] Receipts,string? Activation);

/// Public parser/creator-signature verifier only, never account-root or KT authority.
public sealed class PublicFoundingValidator(IConfiguration configuration)
{
    private readonly SemaphoreSlim slots=new(2);
    public async Task<FoundingInspection> Inspect(byte[] invitation,JsonElement? prepared,CancellationToken ct,JsonElement[]? receipts=null)
    {
        if(invitation is null || invitation.Length is <1 or >8192 || prepared?.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined || prepared?.GetRawText().Length>393216) throw new ApiError(400,"INVALID_FOUNDING_INPUT");
        if(!await slots.WaitAsync(0,ct)) throw new ApiError(429,"FOUNDING_VALIDATOR_BUSY");
        try
        {
            var executable=configuration["FoundingValidator"] ?? Path.GetFullPath("src/key_directory/target/debug/founding_public");
            if(!File.Exists(executable)) throw new ApiError(503,"FOUNDING_VALIDATOR_UNAVAILABLE");
            using var process=new Process{StartInfo=new ProcessStartInfo(executable){UseShellExecute=false,RedirectStandardInput=true,RedirectStandardOutput=true,RedirectStandardError=true}};
            process.StartInfo.Environment.Clear();process.Start();
            using var timeout=CancellationTokenSource.CreateLinkedTokenSource(ct);timeout.CancelAfter(TimeSpan.FromSeconds(5));
            try
            {
                var output=process.StandardOutput.ReadToEndAsync(timeout.Token);
                var errors=process.StandardError.ReadToEndAsync(timeout.Token);
                await process.StandardInput.WriteAsync(JsonSerializer.Serialize(new{invitation=Convert.ToBase64String(invitation),prepared,receipts}).AsMemory(),timeout.Token);
                process.StandardInput.Close();await process.WaitForExitAsync(timeout.Token);
                var raw=await output;await errors;
                if(process.ExitCode!=0 || raw.Length>1024*1024) throw new ApiError(400,"INVALID_FOUNDING_INPUT");
                using var document=JsonDocument.Parse(raw);var r=document.RootElement;
                if(r.GetProperty("verified").GetBoolean()) throw new ApiError(503,"FOUNDING_VALIDATOR_FAILED");
                var devices=r.GetProperty("accounts").EnumerateArray().SelectMany(a=>a.GetProperty("devices").EnumerateArray().Select(d=>new FoundingDevice(a.GetProperty("account").GetGuid(),d.GetProperty("device").GetGuid(),Convert.FromHexString(d.GetProperty("signingKey").GetString()!),a.GetProperty("role").GetString()!))).ToArray();
                var leases=r.TryGetProperty("leases",out var ls)?ls.EnumerateArray().Select(l=>new FoundingLease(l.GetProperty("device").GetGuid(),l.GetProperty("lease").GetGuid(),Convert.FromBase64String(l.GetProperty("reference").GetString()!))).ToArray():[];
                if(prepared is not null && !r.GetProperty("creatorSignatureValid").GetBoolean()) throw new ApiError(400,"INVALID_FOUNDING_SIGNATURE");
                return new(r.GetProperty("invitation").GetGuid(),r.GetProperty("group").GetGuid(),r.GetProperty("inviterDevice").GetGuid(),r.GetProperty("inviterAccount").GetGuid(),r.GetProperty("expires").GetInt64(),Convert.FromBase64String(r.GetProperty("digest").GetString()!),Convert.FromBase64String(r.GetProperty("transcriptHash").GetString()!),devices,leases,r.TryGetProperty("preparedCanonical",out var pc)?pc.GetString():null,r.TryGetProperty("preparedHash",out var ph)?Convert.FromBase64String(ph.GetString()!):null,
                    r.TryGetProperty("receipts",out var rs)?rs.EnumerateArray().Select(x=>new FoundingReceiptInspection(x.GetProperty("device").GetGuid(),x.GetProperty("canonical").GetString()!)).ToArray():[],
                    r.TryGetProperty("activationCanonical",out var ac)?ac.GetString():null);
            }
            catch(OperationCanceledException){throw new ApiError(503,"FOUNDING_VALIDATOR_TIMEOUT");}
            finally {if(!process.HasExited){process.Kill(entireProcessTree:true);await process.WaitForExitAsync(CancellationToken.None);}}
        }
        finally {slots.Release();}
    }
}
