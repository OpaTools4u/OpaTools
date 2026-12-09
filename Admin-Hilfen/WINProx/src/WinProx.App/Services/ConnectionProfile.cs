using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using WinProx.Core.Api;
using WinProx.Core.Ssh;

namespace WinProx.App.Services;

/// <summary>Gespeicherte Verbindung. Passwörter nur verschlüsselt (Windows-DPAPI, an den Windows-Benutzer gebunden).</summary>
public sealed class ConnectionProfile
{
    public string Name { get; set; } = string.Empty;
    public string Host { get; set; } = string.Empty;
    public int Port { get; set; } = 8006;
    public string User { get; set; } = "root";
    public string Realm { get; set; } = "pam";
    public string? ApiTokenId { get; set; }
    public bool AcceptInvalidCertificate { get; set; } = true;
    public string? TrustedFingerprint { get; set; }
    public string? ProtectedPassword { get; set; }
    public string? ProtectedTokenSecret { get; set; }

    public int SshPort { get; set; } = 22;
    public string SshUser { get; set; } = "root";
    public string? SshKeyPath { get; set; }
    /// <summary>Gemerkte SSH-Host-Keys je Host (SHA256-Fingerprint).</summary>
    public Dictionary<string, string> SshHostKeys { get; set; } = [];

    public override string ToString() => string.IsNullOrWhiteSpace(Name) ? Host : Name;

    public PveConnectionInfo ToPve(string? password, string? tokenSecret, string? otp) => new()
    {
        Host = Host.Trim(),
        Port = Port,
        User = User.Trim(),
        Realm = Realm,
        Password = password,
        Otp = otp,
        ApiTokenId = string.IsNullOrWhiteSpace(ApiTokenId) ? null : ApiTokenId.Trim(),
        ApiTokenSecret = tokenSecret,
        AcceptInvalidCertificate = AcceptInvalidCertificate,
        TrustedFingerprint = TrustedFingerprint,
    };

    public SshConnectionInfo ToSsh(string host, string? password) => new()
    {
        Host = host,
        Port = SshPort,
        User = SshUser,
        Password = password,
        PrivateKeyPath = string.IsNullOrWhiteSpace(SshKeyPath) ? null : SshKeyPath,
        TrustedHostKey = SshHostKeys.GetValueOrDefault(host),
    };
}

public static class ProfileStore
{
    private static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "WinProx");
    private static readonly string FilePath = Path.Combine(Dir, "profiles.json");
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };

    public static List<ConnectionProfile> Load()
    {
        try
        {
            return File.Exists(FilePath)
                ? JsonSerializer.Deserialize<List<ConnectionProfile>>(File.ReadAllText(FilePath)) ?? []
                : [];
        }
        catch
        {
            return [];
        }
    }

    public static void Save(IEnumerable<ConnectionProfile> profiles)
    {
        Directory.CreateDirectory(Dir);
        File.WriteAllText(FilePath, JsonSerializer.Serialize(profiles.ToList(), Options));
    }

    public static bool CanProtect => OperatingSystem.IsWindows();

    public static string? Protect(string? plain)
    {
        if (string.IsNullOrEmpty(plain) || !OperatingSystem.IsWindows()) return null;
        return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(plain), null, DataProtectionScope.CurrentUser));
    }

    public static string? Unprotect(string? cipher)
    {
        if (string.IsNullOrEmpty(cipher) || !OperatingSystem.IsWindows()) return null;
        try
        {
            return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(cipher), null, DataProtectionScope.CurrentUser));
        }
        catch
        {
            return null;
        }
    }
}
