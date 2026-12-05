namespace SecureMesh;

internal static class Usernames
{
    // Wire format v1 is a bare ASCII handle. The display prefix @ belongs to the client.
    internal static string CanonicalizeV1(string? value, int status, string error)
    {
        if (value is not { Length: >= 3 and <= 32 })
            throw new ApiError(status, error);
        foreach (var character in value)
            if (!char.IsAsciiLetterOrDigit(character) && character != '_')
                throw new ApiError(status, error);
        return value.ToLowerInvariant();
    }
}
