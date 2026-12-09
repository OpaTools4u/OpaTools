using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Lab;
using WinProx.Core.Ssh;

namespace WinProx.App.ViewModels;

/// <summary>Assistent: Proxmox VE per SSH auf einem vorhandenen Debian 13 installieren (oder eine Installation fortsetzen).</summary>
public partial class ExistingInstallViewModel : InstallProgressViewModel
{
    private static readonly (LabStep, string)[] StepTitles =
    [
        (LabStep.Prerequisites, "Verbindung und System prüfen"),
        (LabStep.CreateSeed, "Installationsskripte übertragen"),
        (LabStep.ProxmoxKernel, "Update und Proxmox-Kernel, Neustart"),
        (LabStep.ProxmoxInstall, "Proxmox VE installieren"),
        (LabStep.NetworkBridge, "Bridge vmbr0 einrichten, Neustart"),
        (LabStep.WebInterface, "Weboberfläche erreichbar"),
    ];

    private RemoteSystemInfo? _info;

    public ExistingInstallViewModel(Action<ConnectionProfile?, string?> onClose, string? host = null, string? user = null, string? password = null)
        : base(onClose, StepTitles)
    {
        if (host is not null) Host = host;
        if (user is not null) User = user;
        Password = password;
    }

    [ObservableProperty] private string _host = string.Empty;
    [ObservableProperty] private int _sshPort = 22;
    [ObservableProperty] private string _user = "root";
    [ObservableProperty] private string? _password;
    [ObservableProperty] private string? _keyPath;
    [ObservableProperty] private string? _hostname;
    [ObservableProperty] private string? _domain;
    [ObservableProperty] private bool _guestDhcp;
    [ObservableProperty] private LinuxLanguage _language = LinuxLanguage.German;
    public IReadOnlyList<LinuxLanguage> Languages => LinuxLanguage.All;
    [ObservableProperty] private bool _savePassword = true;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(CanStart))] private bool _checkPassed;
    [ObservableProperty] private string? _checkSummary;

    public bool CanStart => CheckPassed && !IsRunning;

    protected override void OnPropertyChanged(System.ComponentModel.PropertyChangedEventArgs e)
    {
        base.OnPropertyChanged(e);
        if (e.PropertyName == nameof(IsRunning)) OnPropertyChanged(nameof(CanStart));
    }

    partial void OnHostChanged(string value)
    {
        CheckPassed = false;
        // Im WinProx-NAT-Netz gibt es keinen DHCP-Server – den stellt dann Proxmox für seine Gäste.
        if (value.Trim().StartsWith("10.77.0.")) GuestDhcp = true;
    }

    partial void OnUserChanged(string value) => CheckPassed = false;

    private SshConnectionInfo Connection() => new()
    {
        Host = Host.Trim(),
        Port = SshPort,
        User = string.IsNullOrWhiteSpace(User) ? "root" : User.Trim(),
        Password = string.IsNullOrEmpty(Password) ? null : Password,
        PrivateKeyPath = string.IsNullOrWhiteSpace(KeyPath) ? null : KeyPath.Trim(),
    };

    [RelayCommand]
    private async Task CheckAsync()
    {
        if (string.IsNullOrWhiteSpace(Host))
        {
            await Dialogs.ErrorAsync("Eingaben prüfen", "Bitte Host oder IP-Adresse des Debian-Servers eingeben.");
            return;
        }
        ResetProgress();
        CheckPassed = false;
        CheckSummary = null;
        var installer = new PveRemoteInstaller(Connection(), new Progress<LabProgress>(OnProgress));
        RemoteSystemInfo? info = null;
        if (!await RunInstallAsync(async ct => info = await installer.CheckAsync(ct), "Prüfung fehlgeschlagen") || info is null) return;
        _info = info;
        foreach (var s in Steps) s.State = s.Step == LabStep.Prerequisites ? (info.Blockers.Count == 0 ? LabStepState.Done : LabStepState.Failed) : LabStepState.Pending;
        if (string.IsNullOrWhiteSpace(Hostname)) Hostname = info.Hostname;
        if (string.IsNullOrWhiteSpace(Domain)) Domain = string.IsNullOrWhiteSpace(info.Domain) ? "winprox.lan" : info.Domain;

        var lines = new List<string>();
        if (info.Blockers.Count > 0)
        {
            lines.Add("✖ Installation nicht möglich:");
            lines.AddRange(info.Blockers.Select(b => "   • " + b));
        }
        else
        {
            lines.Add($"✔ {info.PrettyName} – bereit für Proxmox VE. Adresse danach: {info.Ip} (vmbr0).");
        }
        if (info.Warnings.Count > 0)
        {
            lines.Add("Hinweise:");
            lines.AddRange(info.Warnings.Select(w => "   • " + w));
        }
        CheckSummary = string.Join("\n", lines);
        foreach (var l in lines) AppendLog(l);
        CurrentStatus = info.Blockers.Count == 0 ? "Prüfung erfolgreich – die Installation kann starten." : "Die Prüfung hat Hindernisse gefunden.";
        CheckPassed = info.Blockers.Count == 0;
    }

    [RelayCommand]
    private async Task StartAsync()
    {
        if (_info is null || !CheckPassed) return;
        var host = Hostname?.Trim().ToLowerInvariant();
        if (!string.IsNullOrEmpty(host) && !System.Text.RegularExpressions.Regex.IsMatch(host, @"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$"))
        {
            await Dialogs.ErrorAsync("Eingaben prüfen", "Der Hostname darf nur Kleinbuchstaben, Ziffern und - enthalten.");
            return;
        }
        if (!await Dialogs.ConfirmAsync("Proxmox VE installieren",
                $"WinProx installiert jetzt Proxmox VE auf {Host} ({_info.PrettyName}).\n\n" +
                string.Join("\n", _info.Warnings.Select(w => "• " + w)) +
                "\n\nDauer etwa 15–40 Minuten. Die Pakete lädt der Server selbst aus dem Internet. WinProx muss geöffnet bleiben, um den Fortschritt anzuzeigen – die Installation selbst läuft im Server weiter.",
                "Installieren")) return;

        var env = new PveInstallEnv(PveInstallMode.Existing, host, Domain?.Trim().ToLowerInvariant(), GuestDhcp) { Language = Language };
        var installer = new PveRemoteInstaller(Connection(), new Progress<LabProgress>(OnProgress));
        var targetHost = Host.Trim();
        CheckPassed = false;
        if (await RunInstallAsync(ct => installer.InstallAsync(env, targetHost, ct), "Installation fehlgeschlagen"))
        {
            var isRoot = Connection().User == "root";
            SaveProfile($"{(string.IsNullOrEmpty(host) ? _info.Hostname : host)} ({targetHost})", targetHost, isRoot ? Password : null, SavePassword && isRoot);
            ResultText = $"Fertig! Proxmox VE läuft unter https://{targetHost}:8006\nAnmeldung: Benutzer root, Realm pam, mit dem Linux-Passwort von root." +
                         (isRoot ? string.Empty : "\nHinweis: Falls root noch kein Passwort hat, im Server mit „sudo passwd root“ eines setzen.");
            CurrentStatus = "Installation abgeschlossen.";
            IsFinished = true;
        }
        else
        {
            CheckPassed = true; // nach Korrektur erneut starten = fortsetzen
            CurrentStatus += " Mit „Installation starten“ läuft sie dort weiter, wo sie stehen geblieben ist.";
        }
    }

    [RelayCommand]
    private async Task BrowseKeyAsync()
    {
        var file = await Dialogs.PickFileAsync("Privaten SSH-Schlüssel wählen", null);
        if (file is not null) KeyPath = file;
    }
}
