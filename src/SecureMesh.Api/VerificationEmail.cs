using System.Net;
using System.Net.Mail;

namespace SecureMesh;

internal sealed class VerificationEmail
{
    private readonly string sender = "no-reply@securemesh.test";
    private readonly NetworkCredential? credentials;
    private readonly int mailpitPort;
    public int MaxAttemptsPerUtcHour { get; }

    public VerificationEmail(IConfiguration configuration)
    {
        MaxAttemptsPerUtcHour = configuration.GetValue("VerificationEmail:MaxAttemptsPerUtcHour", 60);
        if (MaxAttemptsPerUtcHour < 1)
            throw new InvalidOperationException("VerificationEmail:MaxAttemptsPerUtcHour must be positive.");

        var provider = configuration["VerificationEmail:Provider"];
        if (provider is null or "Mailpit")
        {
            mailpitPort = configuration.GetValue("VerificationEmail:MailpitPort", 51028);
            if (mailpitPort is < 1 or > 65535)
                throw new InvalidOperationException("VerificationEmail:MailpitPort must be a valid port.");
            return;
        }
        if (provider != "Resend")
            throw new InvalidOperationException("Unknown verification email provider.");

        var from = configuration["VerificationEmail:From"];
        if (!MailAddress.TryCreate(from, out var address) || address.Address != from)
            throw new InvalidOperationException("VerificationEmail:From requires a sender address on a verified Resend domain.");
        var path = configuration["VerificationEmail:ApiKeyFile"];
        if (string.IsNullOrWhiteSpace(path))
            throw new InvalidOperationException("VerificationEmail:ApiKeyFile is required for Resend.");
        var key = File.ReadAllText(path).Trim();
        if (string.IsNullOrWhiteSpace(key))
            throw new InvalidOperationException("The Resend API key file is empty.");
        sender = address.Address;
        credentials = new NetworkCredential("resend", key);
    }

    public async Task SendAsync(string recipient, string token, string purpose, CancellationToken cancellationToken)
    {
        var subject = purpose switch
        {
            "verification" => "SecureMesh verification",
            "account_recovery" => "SecureMesh account recovery",
            SecurityEmail.RecoveryCompleted => "SecureMesh: доступ к аккаунту восстановлен",
            SecurityEmail.PasskeysChanged => "SecureMesh: изменены ключи входа",
            SecurityEmail.NewDevice => "SecureMesh: подключено устройство",
            SecurityEmail.RefreshReuse => "SecureMesh: проверьте сеансы",
            _ => throw new InvalidOperationException("Unknown email purpose."),
        };
        using var smtp = credentials is null
            ? new SmtpClient("127.0.0.1", mailpitPort)
            : new SmtpClient("smtp.resend.com", 587) { EnableSsl = true, Credentials = credentials };
        var body = purpose switch
        {
            SecurityEmail.RecoveryCompleted => "Доступ к аккаунту восстановлен. Предыдущие сеансы завершены. Если это сделали не вы, откройте SecureMesh на своём устройстве и проверьте способы входа.",
            SecurityEmail.PasskeysChanged => "Список ключей входа изменился. Если это сделали не вы, откройте SecureMesh и проверьте ключи входа и активные сеансы.",
            SecurityEmail.NewDevice => "Новое устройство завершило подтверждение и стало доверенным. Если вы не подключали устройство, откройте SecureMesh и проверьте список устройств.",
            SecurityEmail.RefreshReuse => "Повторно использован уже заменённый ключ обновления сеанса. Связанные сеансы отозваны. Откройте SecureMesh и проверьте список устройств. Если действие вам незнакомо, смените пароль.",
            _ => token
        };
        using var message = new MailMessage(sender, recipient, subject, body);
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromSeconds(15));
        try
        {
            await smtp.SendMailAsync(message, timeout.Token);
        }
        catch (SmtpException)
        {
            throw new ApiError(503, "EMAIL_DELIVERY_UNAVAILABLE");
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new ApiError(503, "EMAIL_DELIVERY_UNAVAILABLE");
        }
    }
}
