using System.Collections.ObjectModel;
using System.Net.NetworkInformation;
using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Lab;

namespace WinProx.App.ViewModels;

/// <summary>Assistent: Proxmox-VE-Testserver in Hyper-V vollautomatisch installieren.</summary>
public partial class LabSetupViewModel : InstallProgressViewModel
{
    private LabOptions? _lastOptions;
    private string? _lastIp;

    public LabSetupViewModel(Action<ConnectionProfile?, string?> onClose) : base(onClose, StepTitles)
    {

        HyperVInstalled = LabInstaller.IsHyperVInstalled;
        IsWindows = OperatingSystem.IsWindows();
        var ramGb = GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / 1024d / 1024 / 1024;
        HostInfo = $"Dieser PC: {Environment.ProcessorCount} logische CPUs, {ramGb:0} GB RAM";
        MemoryGb = ramGb >= 24 ? 8 : ramGb >= 12 ? 6 : 4;
        CpuCount = Math.Clamp(Environment.ProcessorCount / 2, 2, 8);

        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces()
                     .Where(n => n.OperationalStatus == OperationalStatus.Up
                                 && n.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.GigabitEthernet
                                 && !n.Name.StartsWith("vEthernet", StringComparison.OrdinalIgnoreCase)
                                 && !n.Description.Contains("Hyper-V", StringComparison.OrdinalIgnoreCase)
                                 && !n.Description.Contains("Virtual", StringComparison.OrdinalIgnoreCase)))
            Adapters.Add(nic.Name);
        ExternalAdapter = Adapters.FirstOrDefault();
        ReloadSources();
    }

    /// <summary>Eintrag in der Auswahl „Installationsquelle“.</summary>
    public sealed record SourceItem(string Title, string Detail, LocalImage? Image)
    {
        public override string ToString() => Title;
    }

    public ObservableCollection<SourceItem> Sources { get; } = [];

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(SourceDetail), nameof(IsManualSource))]
    private SourceItem? _selectedSource;

    public string? SourceDetail => SelectedSource?.Detail;
    public bool IsManualSource => SelectedSource?.Image?.Kind == ImageKind.InstallerIso;

    private const string AutoDetail = "Lädt beim ersten Mal das aktuelle Debian-13-Cloud-Image (ca. 3 GB) in die Image-Bibliothek und verwendet es danach immer wieder. Die Installation läuft vollautomatisch.";

    private void ReloadSources()
    {
        var keep = SelectedSource?.Image?.Path;
        Sources.Clear();
        Sources.Add(new SourceItem("Debian 13 – aktuelle Version (automatisch)", AutoDetail, null));
        List<LocalImage> images;
        try
        {
            images = new ImageLibrary(Path.Combine(BaseFolder.Trim(), "_cache")).Load();
        }
        catch (Exception)
        {
            images = [];
        }
        foreach (var img in images.Where(LabSource.IsUsable).DistinctBy(i => Path.GetFullPath(i.Path)))
        {
            var file = Path.GetFileName(img.Path);
            var (title, detail) = img.Kind switch
            {
                ImageKind.CloudImage => ($"Bibliothek: {img.Name} ({img.SourceFile ?? file})",
                    $"Vorhandenes Image ohne erneuten Download: {img.Path}. Die Installation läuft vollautomatisch."),
                ImageKind.Disk => ($"Eigene Festplatte: {file}",
                    $"{img.Path} wird kopiert (das Original bleibt unverändert). Die Platte muss ein Debian 13 (amd64) mit cloud-init enthalten – z. B. ein Debian-Cloud-Image –, dann läuft die Installation vollautomatisch."),
                _ when LabSource.LooksLikeProxmoxIso(img) => ($"Proxmox-ISO: {file}",
                    $"Die VM startet den offiziellen Proxmox-Installer ({img.Path}). Sie installieren in der Hyper-V-Konsole von Hand; WinProx zeigt die einzutragenden Werte, wartet auf die Weboberfläche und richtet danach Paketquellen, DHCP für Gäste und Sprache ein."),
                _ => ($"ISO: {file}",
                    $"Die VM startet von {img.Path}; Sie installieren in der Hyper-V-Konsole von Hand. Bei einem Debian 13 danach „Proxmox auf vorhandenem Debian“ verwenden."),
            };
            Sources.Add(new SourceItem(title, detail, img));
        }
        SelectedSource = Sources.FirstOrDefault(s => keep is not null && s.Image?.Path == keep) ?? Sources[0];
    }

    partial void OnBaseFolderChanged(string value) => ReloadSources();

    partial void OnSelectedSourceChanged(SourceItem? value) => SetSteps(TitlesFor(value?.Image));

    [RelayCommand]
    private async Task PickSourceFileAsync()
    {
        var file = await Dialogs.PickFileAsync("ISO oder virtuelle Festplatte wählen", ["*.iso", "*.vhd", "*.vhdx"], "ISO / VHD / VHDX");
        if (file is null) return;
        try
        {
            var image = new ImageLibrary(Path.Combine(BaseFolder.Trim(), "_cache")).AddCustom(file);
            ReloadSources();
            SelectedSource = Sources.FirstOrDefault(s => s.Image?.Path == image.Path) ?? SelectedSource;
        }
        catch (Exception ex)
        {
            await Dialogs.ErrorAsync("Datei hinzufügen", ex.Message);
        }
    }

    private (LabStep, string)[] TitlesFor(LocalImage? image)
    {
        if (image is null) return StepTitles;
        if (image.Kind != ImageKind.InstallerIso)
            return StepTitles.Select(t => t.Item1 == LabStep.DownloadImage ? (t.Item1, "Image aus der Bibliothek verwenden") : t).ToArray();
        var list = new List<(LabStep, string)>
        {
            (LabStep.Prerequisites, "Voraussetzungen prüfen"),
            (LabStep.DownloadImage, "ISO aus der Bibliothek verwenden"),
            (LabStep.HyperV, "Hyper-V: Netzwerk und VM anlegen (Admin), Konsole öffnen"),
        };
        if (LabSource.LooksLikeProxmoxIso(image) && IsNat)
        {
            list.Add((LabStep.DebianSetup, "Proxmox in der Hyper-V-Konsole installieren (von Hand)"));
            list.Add((LabStep.ProxmoxInstall, "Paketquellen, DHCP für Gäste und Sprache einrichten"));
            list.Add((LabStep.WebInterface, "Weboberfläche erreichbar"));
        }
        else
        {
            list.Add((LabStep.DebianSetup, "Installation in der Hyper-V-Konsole (von Hand)"));
        }
        return list.ToArray();
    }

    partial void OnIsNatChanged(bool value)
    {
        if (!IsRunning) SetSteps(TitlesFor(SelectedSource?.Image));
    }

    private static readonly (LabStep, string)[] StepTitles =
    [
        (LabStep.Prerequisites, "Voraussetzungen prüfen"),
        (LabStep.DownloadImage, "Debian 13 (minimal) herunterladen"),
        (LabStep.CreateSeed, "Automatische Konfiguration erstellen"),
        (LabStep.HyperV, "Hyper-V: Netzwerk und VM anlegen (Admin)"),
        (LabStep.DebianSetup, "Debian richtet sich ein"),
        (LabStep.ProxmoxKernel, "Proxmox-Kernel installieren, Neustart"),
        (LabStep.ProxmoxInstall, "Proxmox VE installieren"),
        (LabStep.NetworkBridge, "Bridge vmbr0 einrichten, Neustart"),
        (LabStep.WebInterface, "Weboberfläche erreichbar"),
    ];

    public ObservableCollection<string> Adapters { get; } = [];
    public string HostInfo { get; }
    public bool IsWindows { get; }

    [ObservableProperty] private bool _hyperVInstalled;
    [ObservableProperty] private LinuxLanguage _language = LinuxLanguage.German;
    public IReadOnlyList<LinuxLanguage> Languages => LinuxLanguage.All;
    [ObservableProperty] private string _vmName = "WinProx-PVE";
    [ObservableProperty] private string _hostname = "pve-lab";
    [ObservableProperty] private int _cpuCount;
    [ObservableProperty] private int _memoryGb;
    [ObservableProperty] private int _diskGb = 128;
    [ObservableProperty] private string _baseFolder = OperatingSystem.IsWindows() ? @"C:\WinProx-Lab" : Path.Combine(Path.GetTempPath(), "WinProx-Lab");
    [ObservableProperty] private string? _rootPassword;
    [ObservableProperty] private string? _rootPassword2;
    [ObservableProperty] private bool _savePassword = true;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(IsExternal))] private bool _isNat = true;
    [ObservableProperty] private string _natNetwork = "10.77.0";
    [ObservableProperty] private string? _externalAdapter;


    public bool IsExternal => !IsNat;

    [RelayCommand]
    private async Task EnableHyperVAsync()
    {
        await RunAsync(async () =>
        {
            await LabInstaller.EnableHyperVAsync();
            await Dialogs.ConfirmAsync("Hyper-V aktiviert", "Hyper-V wurde aktiviert. Bitte Windows jetzt neu starten und WinProx danach wieder öffnen.", "OK");
        }, "Hyper-V aktivieren");
    }

    [RelayCommand]
    private async Task StartAsync()
    {
        if (RootPassword != RootPassword2)
        {
            await Dialogs.ErrorAsync("Eingaben prüfen", "Die beiden Passwörter stimmen nicht überein.");
            return;
        }
        var o = new LabOptions
        {
            VmName = VmName.Trim(),
            Hostname = Hostname.Trim().ToLowerInvariant(),
            CpuCount = CpuCount,
            MemoryGb = MemoryGb,
            DiskGb = DiskGb,
            BaseFolder = BaseFolder.Trim(),
            RootPassword = RootPassword ?? string.Empty,
            NetworkMode = IsNat ? LabNetworkMode.Nat : LabNetworkMode.External,
            NatNetwork = NatNetwork.Trim(),
            ExternalAdapter = ExternalAdapter,
            Language = Language,
            SourceImage = SelectedSource?.Image,
        };
        if (o.Validate() is { } err)
        {
            await Dialogs.ErrorAsync("Eingaben prüfen", err);
            return;
        }
        string confirm;
        if (o.IsManualIso)
        {
            confirm = $"WinProx legt jetzt in Hyper-V die VM „{o.VmName}“ an, legt {Path.GetFileName(o.SourceImage!.Path)} ein und öffnet die Konsole. Die Installation machen Sie dort selbst:\n\n" +
                      string.Join("\n", LabInstaller.ManualIsoHints(o).Select(h => "• " + h)) +
                      "\n\nDie Werte stehen auch im Protokoll rechts. Windows fragt einmal nach Administratorrechten (für Hyper-V)." +
                      (o.IsProxmoxIso && o.NetworkMode == LabNetworkMode.Nat ? "\nWinProx wartet, bis die Weboberfläche antwortet, und richtet danach Paketquellen, DHCP für Gäste und Sprache ein." : string.Empty);
        }
        else
        {
            confirm = $"WinProx legt jetzt in Hyper-V die VM „{o.VmName}“ an und installiert darin Proxmox VE.\n\n" +
                      (o.SourceImage is null
                          ? "• Download: ca. 3 GB Debian-Image (nur beim ersten Mal, danach aus der Image-Bibliothek); die Proxmox-Pakete lädt der Server selbst.\n"
                          : $"• Image: {o.SourceImage.DisplayName} (kein Download); die Proxmox-Pakete lädt der Server selbst.\n") +
                      "• Dauer: etwa 20–40 Minuten, je nach Internet und PC.\n" +
                      "• Windows fragt einmal nach Administratorrechten (für Hyper-V).\n" +
                      (o.NetworkMode == LabNetworkMode.External ? "• Beim Anlegen eines externen vSwitches ist die Netzwerkverbindung des PCs kurz unterbrochen.\n" : string.Empty) +
                      "\nWinProx muss bis zum Ende geöffnet bleiben, um den Fortschritt anzuzeigen.";
        }
        if (!await Dialogs.ConfirmAsync("Installation starten", confirm, "Starten")) return;

        SetSteps(TitlesFor(o.SourceImage));
        ResetProgress();
        _lastOptions = o;
        _lastIp = null;
        var installer = new LabInstaller(o, new Progress<LabProgress>(OnProgress));
        string? ip = null;
        var ok = await RunInstallAsync(async ct =>
        {
            try
            {
                ip = await installer.RunAsync(ct);
            }
            finally
            {
                _lastIp = installer.ServerIp;
            }
        }, "Installation fehlgeschlagen");
        if (ok && ip is not null) Finish(o, ip);
        else if (ok) FinishManual(o);
    }

    protected override void OnFailed(Exception ex) => CanResume = _lastIp is not null && ex is LabInstallException or TimeoutException;

    /// <summary>Überträgt die (korrigierten) Skripte erneut in die schon angelegte VM und setzt die Installation fort.</summary>
    protected override async Task ResumeCoreAsync()
    {
        if (_lastOptions is null || _lastIp is null) return;
        var o = _lastOptions;
        var ip = _lastIp;
        CanResume = false;
        var resumeFrom = o.IsManualIso ? LabStep.ProxmoxInstall : LabStep.DebianSetup;
        foreach (var s in Steps.Where(s => s.Step < resumeFrom)) s.State = LabStepState.Done;
        AppendLog("");
        AppendLog("===== Installation wird fortgesetzt =====");
        var installer = new LabInstaller(o, new Progress<LabProgress>(OnProgress));
        string? result = null;
        if (await RunInstallAsync(async ct => result = await installer.ResumeAsync(ip, ct), "Fortsetzen fehlgeschlagen") && result is not null)
            Finish(o, result);
        else
            CanResume = true;
    }

    private void Finish(LabOptions o, string ip)
    {
        SaveProfile($"{o.VmName} (Hyper-V)", ip, o.RootPassword, SavePassword);
        ResultText = $"Fertig! Proxmox VE läuft in Hyper-V unter https://{ip}:8006\nAnmeldung: root / Ihr Passwort, Realm pam. Das Verbindungsprofil „{o.VmName} (Hyper-V)“ wurde gespeichert.";
        CurrentStatus = "Installation abgeschlossen.";
        IsFinished = true;
    }

    private void FinishManual(LabOptions o)
    {
        var debian = !o.IsProxmoxIso;
        ResultText = $"Die VM „{o.VmName}“ läuft, die Hyper-V-Konsole ist offen. Bitte dort die Installation abschließen (die Werte stehen im Protokoll).\n" +
                     (debian
                         ? "Danach auf der Anmeldeseite „Proxmox auf vorhandenem Debian“ wählen und die Adresse des neuen Systems eintragen."
                         : "Nach dem Neustart zeigt die Konsole die Adresse https://…:8006 – damit auf der Anmeldeseite verbinden (root, Ihr Passwort, Realm pam).");
        CurrentStatus = "VM angelegt – Installation in der Konsole.";
        IsFinished = true;
    }

    [RelayCommand]
    private void OpenFolder()
    {
        if (Directory.Exists(BaseFolder)) SessionViewModel.OpenUrl(BaseFolder);
    }
}
