using System.Globalization;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using Npgsql;

namespace SecureMesh;

public static class PublicChannelPages
{
    private static readonly Regex Slug = new("^[a-z0-9_]{3,32}\\z", RegexOptions.CultureInvariant);
    private const string ContentSecurityPolicy =
        "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
    private const string ServerReadingNote =
        "Сервер видит текст каналов: сквозного шифрования в каналах нет.";

    private const string Style = """
        body{margin:0;background:#f5f6f8;color:#14181f;font-family:system-ui,-apple-system,"Segoe UI",sans-serif;line-height:1.5}
        main{max-width:46rem;margin:0 auto;padding:1.5rem 1rem 3rem}
        h1{font-size:1.6rem;line-height:1.2;margin:0 0 .5rem}
        a{color:#1552c4}
        .handle{color:#4a5568;margin:0 0 1rem}
        .note{background:#fff8e1;border-left:.25rem solid #e0a800;padding:.6rem .8rem;margin:1rem 0}
        ul.catalog{list-style:none;padding:0;margin:1rem 0}
        ul.catalog li{padding:.45rem 0;border-bottom:1px solid #e1e5ea}
        article.post{background:#fff;border:1px solid #e1e5ea;border-radius:.4rem;padding:.8rem 1rem;margin:1rem 0}
        article.post p{margin:0 0 .5rem;white-space:pre-wrap;overflow-wrap:anywhere}
        article.post time{color:#4a5568;font-size:.85rem}
        .empty{color:#4a5568}
        nav{margin-top:1.5rem}
        """;

    private const string NotFoundDocument = """
        <!DOCTYPE html>
        <html lang="ru">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex">
        <title>Канал не найден — SecureMesh</title>
        <style>
        body{margin:0;background:#f5f6f8;color:#14181f;font-family:system-ui,-apple-system,"Segoe UI",sans-serif;line-height:1.5}
        main{max-width:46rem;margin:0 auto;padding:1.5rem 1rem 3rem}
        h1{font-size:1.6rem;line-height:1.2;margin:0 0 .5rem}
        a{color:#1552c4}
        </style>
        </head>
        <body>
        <main>
        <h1>Канал не найден</h1>
        <p>Такого открытого канала нет.</p>
        <p><a href="/public/channels">Публичные каналы</a></p>
        </main>
        </body>
        </html>
        """;

    private const string BadRequestDocument = """
        <!DOCTYPE html>
        <html lang="ru">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="robots" content="noindex">
        <title>Некорректный адрес — SecureMesh</title>
        <style>
        body{margin:0;background:#f5f6f8;color:#14181f;font-family:system-ui,-apple-system,"Segoe UI",sans-serif;line-height:1.5}
        main{max-width:46rem;margin:0 auto;padding:1.5rem 1rem 3rem}
        h1{font-size:1.6rem;line-height:1.2;margin:0 0 .5rem}
        a{color:#1552c4}
        </style>
        </head>
        <body>
        <main>
        <h1>Некорректный адрес</h1>
        <p>Адрес канала должен состоять из 3–32 строчных латинских букв, цифр или подчёркиваний.</p>
        <p><a href="/public/channels">Публичные каналы</a></p>
        </main>
        </body>
        </html>
        """;

    public static void MapPublicChannelPages(this WebApplication app, IConfiguration configuration)
    {
        var configuredOrigin = configuration["PublicOrigin"];
        if (!string.IsNullOrEmpty(configuredOrigin))
        {
            if (!Uri.TryCreate(configuredOrigin, UriKind.Absolute, out var origin) ||
                origin.Scheme != Uri.UriSchemeHttps || origin.HostNameType == UriHostNameType.Unknown ||
                origin.UserInfo.Length != 0 || configuredOrigin != origin.GetLeftPart(UriPartial.Authority))
                throw new InvalidOperationException("PublicOrigin must be one exact HTTPS origin.");
        }
        else configuredOrigin = null;

        app.MapGet("/robots.txt", (HttpContext ctx) =>
        {
            var origin = Origin(ctx, configuredOrigin);
            var body = string.Join('\n',
            [
                "User-agent: *",
                "Allow: /public/",
                "Disallow: /v1/",
                "Disallow: /v2/",
                "Disallow: /app/",
                "Disallow: /health/",
                $"Sitemap: {origin}/sitemap.xml",
            ]) + "\n";
            return Results.Content(body, "text/plain; charset=utf-8", statusCode: 200);
        });

        app.MapGet("/sitemap.xml", async (HttpContext ctx, NpgsqlDataSource db) =>
        {
            var origin = Origin(ctx, configuredOrigin);
            await using var c = await db.OpenConnectionAsync(ctx.RequestAborted);
            await using var cmd = Sql.Cmd(c, """
                SELECT c.slug, max(p.published_at)
                FROM channel_catalog c
                LEFT JOIN public_channel_posts p ON p.channel_id=c.id AND p.body IS NOT NULL
                WHERE NOT c.invite_only
                GROUP BY c.id, c.slug
                ORDER BY c.slug, c.id LIMIT 5000
                """);
            await using var r = await cmd.ExecuteReaderAsync(ctx.RequestAborted);
            var xml = new StringBuilder();
            xml.Append("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n");
            xml.Append("<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n");
            xml.Append("<url><loc>").Append(XmlEncode(origin)).Append("/public/channels</loc></url>\n");
            while (await r.ReadAsync(ctx.RequestAborted))
            {
                xml.Append("<url><loc>").Append(XmlEncode(origin)).Append("/public/channels/")
                    .Append(XmlEncode(r.GetString(0))).Append("</loc>");
                if (!r.IsDBNull(1))
                    xml.Append("<lastmod>").Append(IsoTime(r.GetDateTime(1))).Append("</lastmod>");
                xml.Append("</url>\n");
            }
            xml.Append("</urlset>\n");
            return Results.Content(xml.ToString(), "application/xml; charset=utf-8", statusCode: 200);
        });

        app.MapGet("/public/channels", async (HttpContext ctx, NpgsqlDataSource db) =>
        {
            SecurityHeaders(ctx);
            await using var c = await db.OpenConnectionAsync(ctx.RequestAborted);
            await using var cmd = Sql.Cmd(c, """
                SELECT slug, title FROM channel_catalog WHERE NOT invite_only ORDER BY slug, id LIMIT 500
                """);
            await using var r = await cmd.ExecuteReaderAsync(ctx.RequestAborted);
            var items = new StringBuilder();
            while (await r.ReadAsync(ctx.RequestAborted))
            {
                var slug = WebUtility.HtmlEncode(r.GetString(0));
                var title = WebUtility.HtmlEncode(r.GetString(1));
                items.Append("<li><a href=\"/public/channels/").Append(slug).Append("\">")
                    .Append(title).Append("</a></li>\n");
            }
            var body = new StringBuilder();
            body.Append("<h1>Публичные каналы SecureMesh</h1>\n");
            body.Append("<p class=\"note\">").Append(WebUtility.HtmlEncode(ServerReadingNote)).Append("</p>\n");
            if (items.Length != 0) body.Append("<ul class=\"catalog\">\n").Append(items).Append("</ul>\n");
            body.Append("<nav><a href=\"/app/channels.html\">Браузерная версия каналов</a></nav>\n");
            return Results.Content(
                Document("Публичные каналы SecureMesh", "Открытые публичные каналы SecureMesh", body.ToString()),
                "text/html; charset=utf-8", statusCode: 200);
        });

        app.MapGet("/public/channels/{slug}", async (string slug, HttpContext ctx, NpgsqlDataSource db) =>
        {
            SecurityHeaders(ctx);
            if (!Slug.IsMatch(slug))
                return Html(BadRequestDocument, 400);
            await using var c = await db.OpenConnectionAsync(ctx.RequestAborted);
            await using var cmd = Sql.Cmd(c,
                "SELECT slug, title FROM channel_catalog WHERE slug=$1 AND NOT invite_only LIMIT 1", slug);
            string foundSlug, title;
            await using (var r = await cmd.ExecuteReaderAsync(ctx.RequestAborted))
            {
                if (!await r.ReadAsync(ctx.RequestAborted))
                    return Html(NotFoundDocument, 404);
                foundSlug = r.GetString(0);
                title = r.GetString(1);
            }
            var foundSlugHtml = WebUtility.HtmlEncode(foundSlug);
            var titleHtml = WebUtility.HtmlEncode(title);
            await using var postsCmd = Sql.Cmd(c, """
                SELECT body, published_at FROM public_channel_posts
                WHERE channel_id=(SELECT id FROM channel_catalog WHERE slug=$1 AND NOT invite_only)
                  AND body IS NOT NULL ORDER BY seq DESC LIMIT 20
                """, foundSlug);
            await using var posts = await postsCmd.ExecuteReaderAsync(ctx.RequestAborted);
            var list = new StringBuilder();
            while (await posts.ReadAsync(ctx.RequestAborted))
            {
                list.Append("<article class=\"post\"><p>").Append(WebUtility.HtmlEncode(posts.GetString(0)))
                    .Append("</p><time datetime=\"").Append(IsoTime(posts.GetDateTime(1))).Append("\">")
                    .Append(IsoTime(posts.GetDateTime(1))).Append("</time></article>\n");
            }
            var body = new StringBuilder();
            body.Append("<h1>").Append(titleHtml).Append("</h1>\n");
            body.Append("<p class=\"handle\">@").Append(foundSlugHtml).Append("</p>\n");
            body.Append("<p class=\"note\">").Append(WebUtility.HtmlEncode(ServerReadingNote)).Append("</p>\n");
            if (list.Length == 0)
                body.Append("<p class=\"empty\">Пока нет публикаций</p>\n");
            else
                body.Append(list);
            body.Append("<nav><a href=\"/app/channels.html#/c/").Append(foundSlugHtml)
                .Append("\">Браузерная версия канала</a> · <a href=\"/public/channels\">Все публичные каналы</a></nav>\n");
            var document = Document($"{title} — SecureMesh", $"Публичный канал @{foundSlug}", body.ToString());
            return Html(document, 200);
        });
    }

    private static string Origin(HttpContext ctx, string? configuredOrigin) =>
        configuredOrigin ?? $"{ctx.Request.Scheme}://{ctx.Request.Host}";

    private static string IsoTime(DateTime value) =>
        value.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);

    private static string XmlEncode(string value) => value
        .Replace("&", "&amp;", StringComparison.Ordinal)
        .Replace("<", "&lt;", StringComparison.Ordinal)
        .Replace(">", "&gt;", StringComparison.Ordinal);

    private static void SecurityHeaders(HttpContext ctx)
    {
        ctx.Response.Headers["Content-Security-Policy"] = ContentSecurityPolicy;
        ctx.Response.Headers["Referrer-Policy"] = "no-referrer";
    }

    private static IResult Html(string document, int statusCode) =>
        Results.Content(document, "text/html; charset=utf-8", statusCode: statusCode);

    private static string Document(string title, string description, string body) => $$"""
        <!DOCTYPE html>
        <html lang="ru">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>{{WebUtility.HtmlEncode(title)}}</title>
        <meta name="description" content="{{WebUtility.HtmlEncode(description)}}">
        <style>
        {{Style}}
        </style>
        </head>
        <body>
        <main>
        {{body}}</main>
        </body>
        </html>
        """;
}
