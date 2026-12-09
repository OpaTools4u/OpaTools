using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.Core.Ssh;

namespace WinProx.App.ViewModels;

/// <summary>Interaktive SSH-Shell auf dem Proxmox-Host.</summary>
public partial class SshConsoleViewModel : ViewModelBase, IDisposable
{
    private const int MaxChars = 200_000;
    private readonly SessionViewModel _session;
    private readonly Func<Task<string>> _resolveHost;
    private string _host = "Node";
    private readonly StringBuilder _buffer = new();
    private SshService? _ssh;

    public SshConsoleViewModel(SessionViewModel session, Func<Task<string>> resolveHost)
    {
        _session = session;
        _resolveHost = resolveHost;
        _password = session.DefaultSshPassword;
        _user = session.Profile.SshUser;
    }

    [ObservableProperty] private string _user;
    [ObservableProperty] private string? _password;
    [ObservableProperty] private string _output = string.Empty;
    [ObservableProperty] private string _input = string.Empty;
    [ObservableProperty] private bool _isConnected;

    public string Target => $"{User}@{_host}:{_session.Profile.SshPort}";

    /// <summary>Häufige Befehle für die Host-Verwaltung.</summary>
    public string[] QuickCommands { get; } =
    [
        "pveversion -v",
        "df -h",
        "free -h",
        "zpool status",
        "lsblk",
        "ip -br a",
        "systemctl --failed",
        "journalctl -p err -b --no-pager | tail -50",
        "apt update && apt -y full-upgrade",
        "pvecm status",
        "qm list",
        "pct list",
    ];

    [RelayCommand]
    private Task ConnectAsync() => RunAsync(async () =>
    {
        _ssh?.Dispose();
        _session.Profile.SshUser = User;
        _host = await _resolveHost();
        OnPropertyChanged(nameof(Target));
        var info = _session.CreateSshInfo(_host, Password);
        _ssh = new SshService(info);
        _ssh.ShellOutput += Append;
        try
        {
            await _ssh.ConnectAsync();
        }
        finally
        {
            if (_ssh.SeenHostKeyFingerprint is { } fp && _ssh.IsConnected) _session.RememberSshHostKey(_host, fp);
        }
        _ssh.OpenShell();
        IsConnected = true;
        Append($"[Verbunden mit {Target}, Host-Key SHA256:{_ssh.SeenHostKeyFingerprint}]\n");
    }, "SSH-Verbindung fehlgeschlagen");

    [RelayCommand]
    private void Disconnect()
    {
        _ssh?.Dispose();
        _ssh = null;
        IsConnected = false;
        Append("\n[Verbindung getrennt]\n");
    }

    [RelayCommand]
    private void Send()
    {
        if (_ssh is null || !IsConnected) return;
        try
        {
            _ssh.SendToShell(Input);
            Input = string.Empty;
        }
        catch (Exception ex)
        {
            Append($"\n[Fehler: {ex.Message}]\n");
            IsConnected = false;
        }
    }

    [RelayCommand]
    private void RunQuick(string command)
    {
        Input = command;
        Send();
    }

    [RelayCommand]
    private void Interrupt() => _ssh?.SendInterrupt();

    [RelayCommand]
    private void Clear()
    {
        _buffer.Clear();
        Output = string.Empty;
    }

    private void Append(string text)
    {
        Dispatcher.UIThread.Post(() =>
        {
            _buffer.Append(text);
            if (_buffer.Length > MaxChars) _buffer.Remove(0, _buffer.Length - MaxChars);
            Output = _buffer.ToString();
        });
    }

    public void Dispose() => _ssh?.Dispose();
}
