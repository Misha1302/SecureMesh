#:property PublishAot=false
// Ephemeral peer for the pinned OpenMLS lab. Only public keys and signatures cross stdin/stdout.
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

var fromRust = Encoding.UTF8.GetBytes("SecureMesh lab ML-DSA / Rust sender");
var fromPlatform = Encoding.UTF8.GetBytes("SecureMesh lab ML-DSA / platform sender");
var requests = JsonSerializer.Deserialize<Request[]>(Console.In.ReadToEnd())
    ?? throw new InvalidDataException("Missing requests");
var replies = new List<Reply>();
foreach (var request in requests)
{
    var algorithm = request.Level switch
    {
        44 => MLDsaAlgorithm.MLDsa44,
        65 => MLDsaAlgorithm.MLDsa65,
        87 => MLDsaAlgorithm.MLDsa87,
        _ => throw new InvalidDataException("Unknown ML-DSA level"),
    };
    using var peer = MLDsa.ImportMLDsaPublicKey(algorithm, request.Public);
    if (!peer.VerifyData(fromRust, request.Signature, Array.Empty<byte>()) || peer.VerifyData(fromPlatform, request.Signature, Array.Empty<byte>()))
        throw new CryptographicException("Rust signature check failed");
    using var own = MLDsa.GenerateKey(algorithm);
    replies.Add(new Reply(request.Level, own.ExportMLDsaPublicKey(), own.SignData(fromPlatform, Array.Empty<byte>())));
}
Console.WriteLine("SIGNATURE_RESULT " + JsonSerializer.Serialize(replies));

record Request(int Level, byte[] Public, byte[] Signature);
record Reply(int Level, byte[] Public, byte[] Signature);
