using System.Net;
using Microsoft.AspNetCore.HttpOverrides;
using Npgsql;

namespace SecureMesh;

internal sealed class ProductionHosting
{
    private readonly IPAddress proxy;
    public string ConnectionString { get; }

    public ProductionHosting(WebApplicationBuilder builder)
    {
        var config = builder.Configuration;
        if (!IPAddress.TryParse(config["Production:TrustedProxy"], out var parsed) ||
            parsed.Equals(IPAddress.Any) || parsed.Equals(IPAddress.IPv6Any))
            throw new InvalidOperationException("Set Production:TrustedProxy to one ingress address.");
        proxy = parsed;
        if (Uri.CheckHostName(config["AllowedHosts"]) == UriHostNameType.Unknown ||
            string.IsNullOrWhiteSpace(config["AllowedHosts"]))
            throw new InvalidOperationException("Production requires one explicit AllowedHosts value.");
        if (string.IsNullOrEmpty(config["BrowserClientOrigin"]))
            throw new InvalidOperationException("Production requires an HTTPS BrowserClientOrigin.");
        if (config.GetValue<bool>("ForwardedHeaders_Enabled") ||
            Environment.GetEnvironmentVariable("ASPNETCORE_FORWARDEDHEADERS_ENABLED")?.Equals("true", StringComparison.OrdinalIgnoreCase) == true)
            throw new InvalidOperationException("Use only the configured SecureMesh ingress.");
        if (config.GetValue<bool>("EnableLegacyConversationBootstrap") || config.GetValue<bool>("EnableLabAccountRemoval"))
            throw new InvalidOperationException("Lab authentication options cannot be enabled in Production.");
        if (config["VerificationEmail:Provider"] != "Resend" ||
            !Path.IsPathFullyQualified(config["VerificationEmail:ApiKeyFile"] ?? ""))
            throw new InvalidOperationException("Production requires the Resend sender and its mounted secret.");
        if (!Path.IsPathFullyQualified(config["StateDirectory"] ?? "") ||
            !Directory.Exists(config["StateDirectory"]) ||
            string.IsNullOrWhiteSpace(config["DataProtection:ApplicationDiscriminator"]))
            throw new InvalidOperationException("Production requires mounted persistent state and a stable application discriminator.");
        var validator = config["KeyPackageValidator"];
        if (validator is null || !Path.IsPathFullyQualified(validator) || !File.Exists(validator) ||
            (!OperatingSystem.IsWindows() && (File.GetUnixFileMode(validator) & (UnixFileMode.UserExecute |
                UnixFileMode.GroupExecute | UnixFileMode.OtherExecute)) == 0))
            throw new InvalidOperationException("Production requires the native KeyPackage validator.");
        var secretPath = config["ConnectionStrings:DatabaseFile"];
        if (secretPath is null || !Path.IsPathFullyQualified(secretPath) || config.GetConnectionString("Database") is not null)
            throw new InvalidOperationException("Mount the database connection in ConnectionStrings:DatabaseFile.");
        if (!OperatingSystem.IsWindows())
        {
            foreach (var file in new[] { secretPath, config["VerificationEmail:ApiKeyFile"]! })
            {
                if ((File.GetUnixFileMode(file) & (UnixFileMode.OtherRead | UnixFileMode.OtherWrite | UnixFileMode.GroupWrite)) != 0)
                    throw new InvalidOperationException("Mount database and mail secrets with restricted read permissions.");
            }
            if ((File.GetUnixFileMode(config["StateDirectory"]!) & (UnixFileMode.OtherRead | UnixFileMode.OtherExecute |
                UnixFileMode.OtherWrite | UnixFileMode.GroupWrite)) != 0)
                throw new InvalidOperationException("Restrict access to the persisted server key directory.");
        }
        ConnectionString = File.ReadAllText(secretPath).Trim();
        var db = new NpgsqlConnectionStringBuilder(ConnectionString);
        if (string.IsNullOrEmpty(db.Password) || string.IsNullOrEmpty(db.Database) || string.IsNullOrEmpty(db.Host) ||
            db.IncludeErrorDetail || db.LogParameters)
            throw new InvalidOperationException("Invalid production database settings.");
        builder.Services.Configure<ForwardedHeadersOptions>(options =>
        {
            options.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
            options.KnownIPNetworks.Clear();
            options.KnownProxies.Clear();
            options.KnownProxies.Add(proxy);
            options.ForwardLimit = 1;
            options.RequireHeaderSymmetry = true;
        });
    }

    public void UseIngress(WebApplication app)
    {
        app.Use(async (ctx, next) =>
        {
            if (ctx.Request.Path == "/health/live" || ctx.Request.Path == "/health/ready")
            {
                await next();
                return;
            }
            if (ctx.Connection.RemoteIpAddress?.MapToIPv6().Equals(proxy.MapToIPv6()) != true ||
                ctx.Request.Headers["X-Forwarded-Proto"].ToString() != "https" ||
                !IPAddress.TryParse(ctx.Request.Headers["X-Forwarded-For"].ToString(), out _))
            {
                ctx.Response.StatusCode = StatusCodes.Status403Forbidden;
                return;
            }
            await next();
        });
        app.UseForwardedHeaders();
    }

    public static async Task<int> Healthcheck()
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, "http://127.0.0.1:8080/health/ready");
        request.Headers.Host = Environment.GetEnvironmentVariable("AllowedHosts");
        using var client = new HttpClient(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromSeconds(4) };
        try
        {
            using var response = await client.SendAsync(request);
            return response.IsSuccessStatusCode ? 0 : 1;
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException) { return 1; }
    }
}
