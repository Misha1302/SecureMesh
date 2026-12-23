using Microsoft.EntityFrameworkCore;
using Npgsql;
using SecureMesh;
using System.Threading.RateLimiting;
using Microsoft.AspNetCore.DataProtection;

if (args is ["--healthcheck"])
{
    Environment.ExitCode = await ProductionHosting.Healthcheck();
    return;
}

var builder = WebApplication.CreateBuilder(args);
if (!builder.Environment.IsDevelopment() && !builder.Environment.IsProduction())
    throw new InvalidOperationException("Choose Development or explicitly configured Production.");
var production = builder.Environment.IsProduction() ? new ProductionHosting(builder) : null;
builder.WebHost.ConfigureKestrel(o => o.Limits.MaxRequestBodySize = 131072);
builder.Logging.ClearProviders();
builder.Logging.AddJsonConsole();
// Request scopes carry raw paths, including user handles on contact routes.
builder.Services.PostConfigure<Microsoft.Extensions.Logging.Console.JsonConsoleFormatterOptions>(
    options => options.IncludeScopes = false);
builder.Logging.AddFilter("Microsoft.AspNetCore", LogLevel.Warning);
builder.Logging.AddFilter("Microsoft.EntityFrameworkCore", LogLevel.Warning);
var connection = production?.ConnectionString ?? builder.Configuration.GetConnectionString("Database")
    ?? throw new InvalidOperationException("ConnectionStrings__Database required");
builder.Services.AddDbContext<MeshDb>(o => o.UseNpgsql(connection));
builder.Services.AddSingleton(NpgsqlDataSource.Create(connection));
var stateDirectory=builder.Configuration["StateDirectory"] ?? Path.Combine(Directory.GetCurrentDirectory(),".local");
var protection = builder.Services.AddDataProtection()
    .PersistKeysToFileSystem(new DirectoryInfo(Path.Combine(stateDirectory, "cursor-keys")));
if (builder.Configuration["DataProtection:ApplicationDiscriminator"] is string discriminator)
{
    if (string.IsNullOrWhiteSpace(discriminator))
        throw new InvalidOperationException("DataProtection:ApplicationDiscriminator must be nonempty when configured.");
    protection.SetApplicationName(discriminator);
}
builder.Services.AddSingleton(new VerificationEmail(builder.Configuration));
builder.Services.AddSingleton<VerificationEmailQueue>();
builder.Services.AddHostedService(services => services.GetRequiredService<VerificationEmailQueue>());
builder.Services.AddSingleton<Delivery>();
builder.Services.AddSingleton<PublicKeyPackageValidator>();
builder.Services.AddSingleton(new CallRelay(builder.Configuration));
builder.Services.AddSingleton<PublicFoundingValidator>();
builder.Services.AddRateLimiter(o =>
{
    o.RejectionStatusCode=429;
    o.OnRejected = (context, _) =>
    {
        if (context.Lease.TryGetMetadata(MetadataName.RetryAfter, out var delay))
            context.HttpContext.Response.Headers.RetryAfter = Math.Max(1, (int)Math.Ceiling(delay.TotalSeconds))
                .ToString(System.Globalization.CultureInfo.InvariantCulture);
        else
            context.HttpContext.Response.Headers.RetryAfter = "1";
        return ValueTask.CompletedTask;
    };
    var perClient = PartitionedRateLimiter.Create<HttpContext,string>(ctx=>RateLimitPartition.GetTokenBucketLimiter(
        ctx.Connection.RemoteIpAddress?.ToString() ?? "unknown",_=>new TokenBucketRateLimiterOptions {TokenLimit=120,TokensPerPeriod=60,ReplenishmentPeriod=TimeSpan.FromSeconds(10),QueueLimit=0,AutoReplenishment=true}));
    // Each concurrent Argon2 derivation uses 64 MiB in addition to the API heap.
    var authConcurrency = PartitionedRateLimiter.Create<HttpContext,string>(ctx =>
        ctx.Request.Path.StartsWithSegments("/v1/auth") || ctx.Request.Path.StartsWithSegments("/v2/auth")
            ? RateLimitPartition.GetConcurrencyLimiter("auth", _ => new ConcurrencyLimiterOptions
            {
                PermitLimit = 3, QueueLimit = 24, QueueProcessingOrder = QueueProcessingOrder.OldestFirst
            })
            : RateLimitPartition.GetNoLimiter("other"));
    o.GlobalLimiter = PartitionedRateLimiter.CreateChained(perClient, authConcurrency);
});
var browserOrigin = builder.Configuration["BrowserClientOrigin"];
if (browserOrigin is not null)
{
    if (!Uri.TryCreate(browserOrigin, UriKind.Absolute, out var origin) ||
        origin.Scheme != Uri.UriSchemeHttps || origin.HostNameType == UriHostNameType.Unknown ||
        origin.UserInfo.Length != 0 || browserOrigin != origin.GetLeftPart(UriPartial.Authority))
        throw new InvalidOperationException("BrowserClientOrigin must be one exact HTTPS origin.");
    builder.Services.AddCors(options =>
    {
        options.AddPolicy("BrowserClient", policy => policy
            .WithOrigins(browserOrigin).WithMethods("GET", "POST", "PUT")
            .WithHeaders("Content-Type", "Authorization"));
        options.AddPolicy("BrowserContactUnblock", policy => policy
            .WithOrigins(browserOrigin).WithMethods("DELETE")
            .WithHeaders("Authorization"));
    });
}
var app = builder.Build();
production?.UseIngress(app);
using (var scope = app.Services.CreateScope())
    await scope.ServiceProvider.GetRequiredService<MeshDb>().Database.MigrateAsync();
app.Use(async(ctx,next)=>
{
    ctx.Response.Headers["X-Content-Type-Options"]="nosniff";
    ctx.Response.Headers["Cache-Control"]="no-store";
    try {await next(ctx);}
    catch(ApiError e) {ctx.Response.StatusCode=e.Status; await ctx.Response.WriteAsJsonAsync(new {code=e.Code});}
    catch(Exception e) when(e is FormatException or ArgumentException or BadHttpRequestException)
    {ctx.Response.StatusCode=400; await ctx.Response.WriteAsJsonAsync(new {code="INVALID_REQUEST"});}
    catch (NpgsqlException error)
    {
        // Database exception messages can contain SQL, identifiers or request values.
        app.Logger.LogWarning("Storage operation failed ({Type}, SQLSTATE {State}, transient {Transient}).",
            error.GetType().Name, error.SqlState ?? "unavailable", error.IsTransient);
        ctx.Response.StatusCode = StatusCodes.Status503ServiceUnavailable;
        await ctx.Response.WriteAsJsonAsync(new {code = "STORAGE_UNAVAILABLE"});
    }
    catch (Exception error) when (production is not null && !ctx.RequestAborted.IsCancellationRequested)
    {
        app.Logger.LogError("Unhandled request error ({Type}).", error.GetType().Name);
        if (ctx.Response.HasStarted) { ctx.Abort(); return; }
        ctx.Response.StatusCode = StatusCodes.Status500InternalServerError;
        await ctx.Response.WriteAsJsonAsync(new {code = "INTERNAL_ERROR"});
    }
});
if (browserOrigin is not null) app.UseCors("BrowserClient");
app.UseRateLimiter();
app.MapIdentity();
Passkeys.Map(app);
app.MapSessionInactivity();
app.MapAccountRemoval();
app.MapProfilePhotos();
app.MapProfileText();
app.MapConversationMessageBlocks();
app.MapPublicChannels();
app.MapPublicChannelPages(builder.Configuration);
app.MapPrivateBlobs();
app.MapDeviceTrust();
app.MapSecurityEmail();
app.MapRoster();
app.MapMlsDirectory();
app.MapGroupFoundingPending();
app.MapGroupFoundingActivation();
Delivery.MapDelivery(app);
app.MapStream();
CallRelay.Map(app);
app.MapGet("/health/live", () => Results.Ok(new { status = "live", productionApproved = false }));
app.MapGet("/health/ready", async (NpgsqlDataSource db) =>
{
    try { await using var cmd = db.CreateCommand("SELECT 1"); await cmd.ExecuteScalarAsync(); return Results.Ok(new { status = "ready" }); }
    catch (NpgsqlException) { return Results.StatusCode(503); }
});
app.Run();
