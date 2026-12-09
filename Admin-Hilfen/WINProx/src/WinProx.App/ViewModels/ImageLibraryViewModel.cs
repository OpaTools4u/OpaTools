using System.Collections.ObjectModel;
using System.Text;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Lab;

namespace WinProx.App.ViewModels;

/// <summary>Linux-Images verwalten (herunterladen, eigene Dateien) und daraus eigene Hyper-V-VMs erstellen.</summary>
public partial class ImageLibraryViewModel : ViewModelBase
{
    private readonly Action _onClose;
    private readonly Action<string, string, string>? _onInstallProxmox;
    private readonly StringBuilder _log = new();
    private CancellationTokenSource? _cts;

    public ImageLibraryViewModel(Action onClose, Action<string, string, string>? onInstallProxmox = null)
    {
        _onClose = onClose;
        _onInstallProxmox = onInstallProxmox;
        foreach (var e in ImageLibrary.Catalog) Catalog.Add(new CatalogItem(e));
        HyperVInstalled = LabInstaller.IsHyperVInstalled;
        Reload();
    }

    public ObservableCollection<CatalogItem> Catalog { get; } = [];
    public ObservableCollection<LocalImage> Images { get; } = [];
    public string[] NetworkModes { get; } = ["Default Switch (Windows-NAT mit DHCP)", "WinProx-NAT (feste Adresse, wie der Proxmox-Testserver)", "Extern (Heimnetz, Adresse vom Router)"];

    [ObservableProperty] private bool _hyperVInstalled;
    [ObservableProperty] private string _libraryFolder = OperatingSystem.IsWindows() ? @"C:\WinProx-Lab\_cache" : Path.Combine(Path.GetTempPath(), "WinProx-Lab", "_cache");
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(IsCloud), nameof(IsIso), nameof(HasImage), nameof(ImageHint))] private LocalImage? _selectedImage;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(CanEdit))] private bool _isWorking;
    [ObservableProperty] private string? _status;
    [ObservableProperty] private string _logText = string.Empty;
    [ObservableProperty] private string? _resultText;
    [ObservableProperty] private bool _canInstallProxmox;

    // Neue VM
    [ObservableProperty] private string _vmName = "Linux-VM-1";
    [ObservableProperty] private int _cpuCount = 2;
    [ObservableProperty] private int _memoryGb = 2;
    [ObservableProperty] private int _diskGb = 32;
    [ObservableProperty] private bool _dynamicMemory = true;
    [ObservableProperty] private bool _nested;
    [ObservableProperty] private bool _secureBoot = true;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(IsNatMode), nameof(NeedsStaticIp))] private int _networkMode;
    [ObservableProperty] private string _staticIp = "10.77.0.10";
    [ObservableProperty] private string _hostname = "linux-vm-1";
    [ObservableProperty] private string _userName = "admin";
    [ObservableProperty] private string? _password;
    [ObservableProperty] private string? _password2;
    [ObservableProperty] private string? _sshKey;
    [ObservableProperty] private LinuxLanguage _language = LinuxLanguage.German;
    public IReadOnlyList<LinuxLanguage> Languages => LinuxLanguage.All;

    public bool CanEdit => !IsWorking;
    public bool HasImage => SelectedImage is not null;
    public bool IsCloud => SelectedImage?.Kind == ImageKind.CloudImage;
    public bool IsIso => SelectedImage?.Kind == ImageKind.InstallerIso;
    public bool IsNatMode => NetworkMode == 1;
    public bool NeedsStaticIp => IsNatMode && IsCloud;
    public string VmBaseFolder => Path.GetDirectoryName(LibraryFolder.TrimEnd('\\', '/')) ?? LibraryFolder;

    public string? ImageHint => SelectedImage?.Kind switch
    {
        ImageKind.CloudImage => "Cloud-Image: Die VM ist nach 1–2 Minuten fertig eingerichtet (Benutzer mit sudo, SSH, Netzwerk). Die Festplatte wird auf die gewählte Größe vergrößert.",
        ImageKind.InstallerIso => "Installations-ISO: Die VM startet den Installer, die Konsole öffnet sich. Nach der Installation startet die VM automatisch von der Festplatte. Im WinProx-NAT-Netz die Adresse im Installer von Hand eintragen (Gateway x.x.x.1, DNS 1.1.1.1).",
        ImageKind.Disk => "Eigene Festplatte: Für die VM wird eine Kopie angelegt, das Original bleibt unverändert.",
        _ => null,
    };

    partial void OnSelectedImageChanged(LocalImage? value)
    {
        if (value is null) return;
        if (value.Kind == ImageKind.InstallerIso && value.CatalogId == "proxmox-ve-iso")
        {
            Nested = true;
            DynamicMemory = false;
            MemoryGb = Math.Max(MemoryGb, 4);
            DiskGb = Math.Max(DiskGb, 64);
        }
    }

    partial void OnVmNameChanged(string value)
    {
        var host = new string(value.ToLowerInvariant().Select(c => char.IsAsciiLetterOrDigit(c) ? c : '-').ToArray()).Trim('-');
        if (host.Length > 0) Hostname = host.Length > 63 ? host[..63] : host;
    }

    partial void OnLibraryFolderChanged(string value) => Reload();

    private ImageLibrary Library => new(LibraryFolder.Trim());

    private void Reload()
    {
        var selected = SelectedImage?.Path;
        Images.Clear();
        List<LocalImage> all;
        try { all = Library.Load(); } catch { all = []; }
        foreach (var i in all) Images.Add(i);
        foreach (var c in Catalog)
        {
            var have = all.Where(i => i.CatalogId == c.Entry.Id).OrderByDescending(i => i.Added).FirstOrDefault();
            c.LocalStatus = have is null ? "nicht in der Bibliothek" : $"vorhanden: {have.SourceFile} ({WinProx.Core.Format.Bytes(have.Size)})";
            c.IsAvailable = have is not null;
        }
        SelectedImage = Images.FirstOrDefault(i => i.Path == selected) ?? Images.FirstOrDefault();
    }

    private void AppendLog(string line)
    {
        _log.AppendLine(line);
        if (_log.Length > 100_000) _log.Remove(0, _log.Length - 100_000);
        LogText = _log.ToString();
    }

    [RelayCommand]
    private async Task DownloadAsync(CatalogItem item)
    {
        if (IsWorking) return;
        IsWorking = true;
        item.IsDownloading = true;
        _cts = new CancellationTokenSource();
        var folder = LibraryFolder.Trim();
        try
        {
            AppendLog($"» {item.Entry.Name}");
            var image = await Task.Run(() => new ImageLibrary(folder).EnsureAsync(item.Entry.Id, (text, pct) => Dispatcher.UIThread.Post(() =>
            {
                Status = text;
                item.Percent = (pct ?? 0) * 100;
                item.HasPercent = pct is > 0 and < 1;
                if (!text.StartsWith("Lade ")) AppendLog(text);
            }), _cts.Token));
            Reload();
            SelectedImage = Images.FirstOrDefault(i => i.Path == image.Path) ?? SelectedImage;
            Status = $"{item.Entry.Name} ist bereit.";
        }
        catch (OperationCanceledException)
        {
            Status = "Download abgebrochen.";
        }
        catch (Exception ex)
        {
            Status = "Fehler: " + ex.Message;
            AppendLog("FEHLER: " + ex.Message);
            await Dialogs.ErrorAsync("Download fehlgeschlagen", ex.Message);
        }
        finally
        {
            item.IsDownloading = false;
            item.HasPercent = false;
            IsWorking = false;
        }
    }

    [RelayCommand]
    private void CancelWork() => _cts?.Cancel();

    [RelayCommand]
    private async Task AddCustomAsync()
    {
        var file = await Dialogs.PickFileAsync("ISO oder virtuelle Festplatte wählen", ["*.iso", "*.vhd", "*.vhdx"], "ISO / VHD / VHDX");
        if (file is null) return;
        try
        {
            var image = Library.AddCustom(file);
            Reload();
            SelectedImage = Images.FirstOrDefault(i => i.Path == image.Path);
        }
        catch (Exception ex)
        {
            await Dialogs.ErrorAsync("Datei hinzufügen", ex.Message);
        }
    }

    [RelayCommand]
    private async Task RemoveAsync()
    {
        if (SelectedImage is not { } image) return;
        var own = image.CatalogId == "custom";
        if (!await Dialogs.ConfirmAsync("Aus der Bibliothek entfernen",
                own ? $"„{image.Name}“ aus der Liste entfernen? Die Datei {image.Path} bleibt erhalten."
                    : $"„{image.DisplayName}“ löschen? Die Datei ({WinProx.Core.Format.Bytes(image.Size)}) wird entfernt; bestehende VMs sind nicht betroffen (sie haben eine eigene Kopie). Eine ISO, die noch in einer VM eingelegt ist, fehlt dieser VM danach.",
                own ? "Entfernen" : "Löschen", danger: !own)) return;
        try
        {
            Library.Remove(image);
        }
        catch (Exception ex)
        {
            await Dialogs.ErrorAsync("Entfernen", ex.Message);
        }
        Reload();
    }

    [RelayCommand]
    private void OpenFolder()
    {
        Directory.CreateDirectory(LibraryFolder);
        SessionViewModel.OpenUrl(LibraryFolder);
    }

    [RelayCommand]
    private void Refresh() => Reload();

    [RelayCommand]
    private async Task CreateVmAsync()
    {
        if (SelectedImage is not { } image)
        {
            await Dialogs.ErrorAsync("Neue VM", "Bitte zuerst ein Image wählen (oder herunterladen).");
            return;
        }
        GuestCloudOptions? cloud = null;
        if (image.Kind == ImageKind.CloudImage)
        {
            if (Password != Password2)
            {
                await Dialogs.ErrorAsync("Eingaben prüfen", "Die beiden Passwörter stimmen nicht überein.");
                return;
            }
            cloud = new GuestCloudOptions
            {
                Hostname = Hostname.Trim().ToLowerInvariant(),
                UserName = UserName.Trim(),
                Password = Password ?? string.Empty,
                SshPublicKey = SshKey,
                Language = Language,
                StaticIp = NeedsStaticIp ? StaticIp.Trim() : null,
                Gateway = NeedsStaticIp ? string.Join('.', StaticIp.Trim().Split('.').Take(3)) + ".1" : null,
            };
            if (cloud.Validate() is { } err)
            {
                await Dialogs.ErrorAsync("Eingaben prüfen", err);
                return;
            }
        }
        if (HyperVVmSpec.ValidateName(VmName.Trim()) is { } nameErr)
        {
            await Dialogs.ErrorAsync("Eingaben prüfen", nameErr);
            return;
        }

        var spec = new HyperVVmSpec
        {
            VmName = VmName.Trim(),
            VmFolder = Path.Combine(VmBaseFolder, VmName.Trim()),
            CpuCount = CpuCount,
            MemoryGb = MemoryGb,
            DynamicMemory = DynamicMemory,
            DiskGb = DiskGb,
            SwitchMode = NetworkMode switch { 1 => VmSwitchMode.WinProxNat, 2 => VmSwitchMode.External, _ => VmSwitchMode.DefaultSwitch },
            NatNetwork = NeedsStaticIp ? string.Join('.', StaticIp.Trim().Split('.').Take(3)) : "10.77.0",
            NestedVirtualization = Nested,
            MacAddressSpoofing = Nested,
            SecureBoot = SecureBoot,
        };

        IsWorking = true;
        ResultText = null;
        CanInstallProxmox = false;
        _cts = new CancellationTokenSource();
        AppendLog($"===== Neue VM „{spec.VmName}“ aus {image.DisplayName} =====");
        Status = "Bitte die Windows-Abfrage (Administratorrechte) bestätigen …";
        try
        {
            var ip = await Task.Run(() => HyperVVmCreator.CreateAsync(spec, image, cloud,
                line => Dispatcher.UIThread.Post(() => { AppendLog(line); if (line.StartsWith("» ")) Status = line[2..]; }), _cts.Token));
            var sb = new StringBuilder($"Die VM „{spec.VmName}“ läuft in Hyper-V.");
            if (cloud is not null)
            {
                sb.Append(ip is null
                    ? $"\nDie IP-Adresse steht im Hyper-V-Manager (Registerkarte Netzwerk), sobald die VM sie meldet. Anmeldung: {cloud.UserName} / Ihr Passwort."
                    : $"\nAnmelden per SSH: ssh {cloud.UserName}@{ip}  (Passwort wie eingegeben, sudo erlaubt).");
                if (image.CanHostProxmox && ip is not null)
                {
                    sb.Append("\nAuf dieser Debian-13-VM lässt sich direkt Proxmox VE installieren.");
                    CanInstallProxmox = _onInstallProxmox is not null;
                    _lastVm = (ip, cloud.UserName, cloud.Password);
                }
            }
            else if (image.Kind == ImageKind.InstallerIso)
            {
                sb.Append("\nDie Konsole (Hyper-V-Verbindung) ist geöffnet – dort die Installation durchführen. Falls nicht: im Hyper-V-Manager doppelt auf die VM klicken.");
            }
            ResultText = sb.ToString();
            Status = "VM erstellt.";
        }
        catch (OperationCanceledException)
        {
            Status = "Abgebrochen.";
        }
        catch (Exception ex)
        {
            Status = "Fehler: " + ex.Message;
            AppendLog("FEHLER: " + ex.Message);
            await Dialogs.ErrorAsync("VM erstellen fehlgeschlagen", ex.Message);
        }
        finally
        {
            IsWorking = false;
        }
    }

    private (string Ip, string User, string Password)? _lastVm;

    [RelayCommand]
    private void InstallProxmox()
    {
        if (_lastVm is { } vm) _onInstallProxmox?.Invoke(vm.Ip, vm.User, vm.Password);
    }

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
    private void Back()
    {
        if (IsWorking) _cts?.Cancel();
        else _onClose();
    }
}

public partial class CatalogItem(ImageCatalogEntry entry) : ObservableObject
{
    public ImageCatalogEntry Entry { get; } = entry;
    public string Name => Entry.Name;
    public string Description => Entry.Description;
    public string Info => $"{(Entry.Kind == ImageKind.CloudImage ? "Cloud-Image" : "ISO")} · {Entry.ApproxSize}";

    [ObservableProperty] private string _localStatus = string.Empty;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(ButtonText))] private bool _isAvailable;
    [ObservableProperty] private bool _isDownloading;
    [ObservableProperty] private bool _hasPercent;
    [ObservableProperty] private double _percent;

    public string ButtonText => IsAvailable ? "Aktualisieren" : "Herunterladen";
}
