namespace WinProx.Core.Api;

/// <summary>Verbindungsdaten für einen Proxmox-VE-Server.</summary>
public sealed class PveConnectionInfo
{
    public string Host { get; set; } = string.Empty;
    public int Port { get; set; } = 8006;
    public string User { get; set; } = "root";
    public string Realm { get; set; } = "pam";
    public string? Password { get; set; }
    public string? Otp { get; set; }

    /// <summary>Token-Name (z. B. "winprox"), wenn statt Passwort ein API-Token genutzt wird.</summary>
    public string? ApiTokenId { get; set; }
    public string? ApiTokenSecret { get; set; }

    public bool AcceptInvalidCertificate { get; set; } = true;
    public string? TrustedFingerprint { get; set; }

    public bool UsesApiToken => !string.IsNullOrWhiteSpace(ApiTokenId) && !string.IsNullOrWhiteSpace(ApiTokenSecret);

    public string FullUserId => User.Contains('@') ? User : $"{User}@{Realm}";

    /// <summary>URL der Proxmox-Weboberfläche (z. B. für die noVNC-Konsole).</summary>
    public string WebUrl => $"https://{Host}:{Port}/";
}
