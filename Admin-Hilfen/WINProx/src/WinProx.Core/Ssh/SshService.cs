using System.Text;
using System.Text.RegularExpressions;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace WinProx.Core.Ssh;

public sealed class SshConnectionInfo
{
    public string Host { get; set; } = string.Empty;
    public int Port { get; set; } = 22;
    public string User { get; set; } = "root";
    public string? Password { get; set; }
    public string? PrivateKeyPath { get; set; }
    public string? PrivateKeyPassphrase { get; set; }

    /// <summary>Erwarteter SHA-256-Fingerprint des Host-Keys (Base64, wie bei OpenSSH). Leer = beim ersten Mal übernehmen.</summary>
    public string? TrustedHostKey { get; set; }
}

public sealed record SshCommandResult(int ExitStatus, string Output, string Error)
{
    public bool Success => ExitStatus == 0;
}

/// <summary>
/// Verwaltet den Linux-Host per SSH (SSH.NET): Einzelbefehle und eine interaktive Shell.
/// Alle Befehle laufen auf dem Proxmox-Server.
/// </summary>
public sealed partial class SshService : IDisposable
{
    private readonly SshConnectionInfo _info;
    private SshClient? _client;
    private ShellStream? _shell;

    public SshService(SshConnectionInfo info) => _info = info;

    public string? SeenHostKeyFingerprint { get; private set; }
    public bool IsConnected => _client?.IsConnected == true;

    /// <summary>Text, der von der interaktiven Shell ankommt (ohne ANSI-Steuerzeichen).</summary>
    public event Action<string>? ShellOutput;

    public Task ConnectAsync(CancellationToken ct = default) => Task.Run(() =>
    {
        var methods = new List<AuthenticationMethod>();
        if (!string.IsNullOrWhiteSpace(_info.PrivateKeyPath))
        {
            var key = string.IsNullOrEmpty(_info.PrivateKeyPassphrase)
                ? new PrivateKeyFile(_info.PrivateKeyPath)
                : new PrivateKeyFile(_info.PrivateKeyPath, _info.PrivateKeyPassphrase);
            methods.Add(new PrivateKeyAuthenticationMethod(_info.User, key));
        }
        if (!string.IsNullOrEmpty(_info.Password))
        {
            methods.Add(new PasswordAuthenticationMethod(_info.User, _info.Password));
            var kbd = new KeyboardInteractiveAuthenticationMethod(_info.User);
            kbd.AuthenticationPrompt += (_, e) =>
            {
                foreach (var p in e.Prompts) p.Response = _info.Password;
            };
            methods.Add(kbd);
        }
        if (methods.Count == 0) throw new InvalidOperationException("Kein Passwort und kein Schlüssel für SSH angegeben.");

        var conn = new ConnectionInfo(_info.Host, _info.Port, _info.User, methods.ToArray()) { Timeout = TimeSpan.FromSeconds(15) };
        _client = new SshClient(conn);
        _client.HostKeyReceived += (_, e) =>
        {
            SeenHostKeyFingerprint = e.FingerPrintSHA256;
            e.CanTrust = string.IsNullOrWhiteSpace(_info.TrustedHostKey) || e.FingerPrintSHA256 == _info.TrustedHostKey;
        };
        _client.KeepAliveInterval = TimeSpan.FromSeconds(30);
        try
        {
            _client.Connect();
        }
        catch (SshConnectionException) when (SeenHostKeyFingerprint is not null && SeenHostKeyFingerprint != _info.TrustedHostKey && !string.IsNullOrWhiteSpace(_info.TrustedHostKey))
        {
            throw new InvalidOperationException($"SSH-Host-Key hat sich geändert! Erwartet {_info.TrustedHostKey}, erhalten {SeenHostKeyFingerprint}.");
        }
    }, ct);

    /// <summary>Führt einen einzelnen Befehl auf dem Server aus.</summary>
    public Task<SshCommandResult> RunAsync(string command, TimeSpan? timeout = null, CancellationToken ct = default) => Task.Run(() =>
    {
        EnsureConnected();
        using var cmd = _client!.CreateCommand(command);
        cmd.CommandTimeout = timeout ?? TimeSpan.FromMinutes(10);
        using var reg = ct.Register(() => { try { cmd.CancelAsync(); } catch { } });
        var output = cmd.Execute();
        return new SshCommandResult(cmd.ExitStatus ?? -1, output, cmd.Error);
    }, ct);

    /// <summary>Führt einen Befehl aus und schreibt <paramref name="input"/> auf seine Standardeingabe (z. B. ein sudo-Passwort).</summary>
    public Task<SshCommandResult> RunWithInputAsync(string command, string input, TimeSpan? timeout = null, CancellationToken ct = default) => Task.Run(() =>
    {
        EnsureConnected();
        using var cmd = _client!.CreateCommand(command);
        cmd.CommandTimeout = timeout ?? TimeSpan.FromMinutes(10);
        using var reg = ct.Register(() => { try { cmd.CancelAsync(); } catch { } });
        var ar = cmd.BeginExecute();
        using (var stdin = cmd.CreateInputStream())
        {
            var bytes = System.Text.Encoding.UTF8.GetBytes(input);
            stdin.Write(bytes, 0, bytes.Length);
        }
        var output = cmd.EndExecute(ar);
        return new SshCommandResult(cmd.ExitStatus ?? -1, output, cmd.Error);
    }, ct);

    /// <summary>Öffnet eine interaktive Shell. Ausgaben kommen über <see cref="ShellOutput"/>.</summary>
    public void OpenShell(uint columns = 160, uint rows = 48)
    {
        EnsureConnected();
        _shell?.Dispose();
        _shell = _client!.CreateShellStream("xterm", columns, rows, 0, 0, 64 * 1024);
        _shell.DataReceived += (_, e) => ShellOutput?.Invoke(StripAnsi(Encoding.UTF8.GetString(e.Data)));
    }

    public void SendToShell(string line)
    {
        if (_shell is null) throw new InvalidOperationException("Shell ist nicht geöffnet.");
        _shell.WriteLine(line);
        _shell.Flush();
    }

    /// <summary>Sendet Strg+C an die Shell.</summary>
    public void SendInterrupt()
    {
        _shell?.Write("\x03");
        _shell?.Flush();
    }

    private void EnsureConnected()
    {
        if (_client?.IsConnected != true) throw new InvalidOperationException("SSH ist nicht verbunden.");
    }

    [GeneratedRegex(@"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\-_])")]
    private static partial Regex AnsiRegex();

    public static string StripAnsi(string s) => AnsiRegex().Replace(s, string.Empty).Replace("\r\n", "\n").Replace("\r", string.Empty);

    public void Dispose()
    {
        _shell?.Dispose();
        if (_client?.IsConnected == true) _client.Disconnect();
        _client?.Dispose();
    }
}
