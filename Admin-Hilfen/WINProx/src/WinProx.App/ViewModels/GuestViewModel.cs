using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Models;

namespace WinProx.App.ViewModels;

/// <summary>Eine VM (qemu) oder ein Container (lxc): Status, Aktionen, Konfiguration, Snapshots, Backups.</summary>
public partial class GuestViewModel : DetailViewModel
{
    public GuestViewModel(SessionViewModel session, ClusterResource resource) : base(session)
    {
        Type = resource.Type;
        Vmid = resource.Vmid!.Value;
        _node = resource.Node!;
        _name = resource.Name ?? string.Empty;
        ApplyResource(resource);
    }

    public string Type { get; }
    public int Vmid { get; }
    public bool IsVm => Type == "qemu";
    public bool IsContainer => Type == "lxc";
    public string TypeText => IsVm ? "Virtuelle Maschine" : "LXC-Container";
    public override string Header => $"{(IsVm ? "VM" : "CT")} {Vmid} ({Name}) auf {Node}";

    [ObservableProperty] [NotifyPropertyChangedFor(nameof(Header))] private string _node;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(Header))] private string _name;
    [ObservableProperty] [NotifyPropertyChangedFor(nameof(IsRunning), nameof(IsStopped))] private string _status = "–";
    [ObservableProperty] private string? _lockText;
    [ObservableProperty] private bool _isTemplate;
    [ObservableProperty] private string _cpuText = "–";
    [ObservableProperty] private double _cpuFraction;
    [ObservableProperty] private string _memText = "–";
    [ObservableProperty] private double _memFraction;
    [ObservableProperty] private string _diskText = "–";
    [ObservableProperty] private string _uptimeText = "–";
    [ObservableProperty] private string? _tags;
    [ObservableProperty] private double[] _cpuHistory = [];
    [ObservableProperty] private double[] _memHistory = [];

    public bool IsRunning => Status == "running";
    public bool IsStopped => Status == "stopped";

    // Konfiguration
    public ObservableCollection<ConfigEntry> Config { get; } = [];
    [ObservableProperty] private ConfigEntry? _selectedConfig;
    [ObservableProperty] private string? _editName;
    [ObservableProperty] private int _editMemory;
    [ObservableProperty] private int _editCores;
    [ObservableProperty] private bool _editOnBoot;
    [ObservableProperty] private string? _editDescription;
    [ObservableProperty] private string? _optionKey;
    [ObservableProperty] private string? _optionValue;

    // Snapshots
    public ObservableCollection<Snapshot> Snapshots { get; } = [];
    [ObservableProperty] private Snapshot? _selectedSnapshot;
    [ObservableProperty] private string _newSnapshotName = string.Empty;
    [ObservableProperty] private string? _newSnapshotDescription;
    [ObservableProperty] private bool _newSnapshotRam;

    // Backups
    public ObservableCollection<StorageContentItem> Backups { get; } = [];
    public ObservableCollection<string> BackupStorages { get; } = [];
    public string[] BackupModes { get; } = ["snapshot", "suspend", "stop"];
    public string[] CompressionModes { get; } = ["zstd", "lzo", "gzip", "0"];
    [ObservableProperty] private StorageContentItem? _selectedBackup;
    [ObservableProperty] private string? _backupStorage;
    [ObservableProperty] private string _backupMode = "snapshot";
    [ObservableProperty] private string _backupCompress = "zstd";
    [ObservableProperty] private string? _backupNotes = "{{guestname}}";

    public override Task LoadAsync() => RunAsync(async () =>
    {
        await LoadConfigAsync();
        await LoadSnapshotsAsync();
        await LoadBackupsAsync();
        var rrd = await Api.GetGuestRrdAsync(Node, Type, Vmid);
        CpuHistory = Series(rrd, p => p.Cpu);
        MemHistory = Series(rrd, p => p.Maxmem is > 0 ? p.Mem / p.Maxmem : null);
    }, showDialog: false);

    public override void OnResourcesUpdated(List<ClusterResource> resources)
    {
        var r = resources.FirstOrDefault(x => x.Type == Type && x.Vmid == Vmid);
        if (r is not null) ApplyResource(r);
    }

    private void ApplyResource(ClusterResource r)
    {
        Node = r.Node ?? Node;
        Name = r.Name ?? Name;
        Status = r.Status ?? "–";
        LockText = r.Lock;
        IsTemplate = r.IsTemplate;
        CpuFraction = r.Cpu ?? 0;
        CpuText = $"{Format.Percent(r.Cpu)} von {r.Maxcpu} vCPU";
        MemFraction = (double)(r.Mem ?? 0) / Math.Max(1, r.Maxmem ?? 1);
        MemText = Format.Usage(r.Mem, r.Maxmem);
        DiskText = IsVm ? Format.Bytes(r.Maxdisk) : Format.Usage(r.Disk, r.Maxdisk);
        UptimeText = Format.Uptime(r.Uptime);
        Tags = r.Tags;
    }

    // ---------- Energie-Aktionen ----------

    private Task PowerAsync(string action, string text) =>
        Session.RunServerTaskAsync($"{text} {Vmid} ({Name})", () => Api.GuestActionAsync(Node, Type, Vmid, action));

    [RelayCommand] private Task StartAsync() => PowerAsync("start", "Starten");
    [RelayCommand] private Task ShutdownAsync() => PowerAsync("shutdown", "Herunterfahren");
    [RelayCommand] private Task RebootAsync() => PowerAsync("reboot", "Neustart");
    [RelayCommand] private Task SuspendAsync() => PowerAsync("suspend", "Pausieren");
    [RelayCommand] private Task ResumeAsync() => PowerAsync("resume", "Fortsetzen");

    [RelayCommand]
    private async Task StopAsync()
    {
        if (!await Dialogs.ConfirmAsync("Hart stoppen", $"{Vmid} ({Name}) sofort ausschalten? Nicht gespeicherte Daten im Gast gehen verloren.", "Stoppen", true)) return;
        await PowerAsync("stop", "Stoppen");
    }

    [RelayCommand]
    private void OpenConsole() => Session.OpenWebConsole(Node, Type, Vmid, Name);

    [RelayCommand]
    private async Task CloneAsync()
    {
        var newIdText = await Dialogs.PromptAsync("Klonen", "Neue VM-ID:", (await Api.GetNextVmidAsync()).ToString());
        if (!int.TryParse(newIdText, out var newId)) return;
        var newName = await Dialogs.PromptAsync("Klonen", "Name des Klons:", $"{Name}-clone");
        if (newName is null) return;
        var full = await Dialogs.ConfirmAsync("Klonen", "Vollständigen Klon erstellen (unabhängige Kopie)?\nBei \"Abbrechen\" wird – falls möglich – ein Linked Clone erstellt.", "Vollständig");
        await Session.RunServerTaskAsync($"Klonen {Vmid} → {newId}", () => Api.CloneGuestAsync(Node, Type, Vmid, newId, newName, full || !IsTemplate));
    }

    [RelayCommand]
    private async Task MigrateAsync()
    {
        var targets = Session.NodeNames.Where(n => n != Node).ToList();
        if (targets.Count == 0)
        {
            await Dialogs.ErrorAsync("Migrieren", "Es gibt keinen anderen Node im Cluster.");
            return;
        }
        var target = await Dialogs.PromptAsync("Migrieren", $"Ziel-Node ({string.Join(", ", targets)}):", targets[0]);
        if (string.IsNullOrWhiteSpace(target)) return;
        await Session.RunServerTaskAsync($"Migration {Vmid} → {target}", () => Api.MigrateGuestAsync(Node, Type, Vmid, target.Trim(), IsRunning));
    }

    [RelayCommand]
    private async Task ConvertToTemplateAsync()
    {
        if (!await Dialogs.ConfirmAsync("In Vorlage umwandeln", $"{Vmid} ({Name}) in eine Vorlage umwandeln? Das lässt sich nicht rückgängig machen.", "Umwandeln", true)) return;
        await RunAsync(async () => { await Api.ConvertToTemplateAsync(Node, Type, Vmid); await Session.RefreshAsync(); });
    }

    [RelayCommand]
    private async Task DeleteAsync()
    {
        var confirm = await Dialogs.PromptAsync("Löschen", $"{TypeText} {Vmid} ({Name}) inklusive aller Disks endgültig löschen?\nZur Bestätigung die ID {Vmid} eingeben:");
        if (confirm?.Trim() != Vmid.ToString()) return;
        await Session.RunServerTaskAsync($"Löschen {Vmid} ({Name})", () => Api.DeleteGuestAsync(Node, Type, Vmid));
    }

    // ---------- Konfiguration ----------

    private async Task LoadConfigAsync()
    {
        var cfg = await Api.GetGuestConfigAsync(Node, Type, Vmid);
        Config.Clear();
        foreach (var (k, v) in cfg.OrderBy(kv => kv.Key)) Config.Add(new ConfigEntry(k, v?.ToString() ?? string.Empty));
        EditName = cfg[IsVm ? "name" : "hostname"]?.ToString();
        EditMemory = int.TryParse(cfg["memory"]?.ToString(), out var m) ? m : 0;
        EditCores = int.TryParse(cfg["cores"]?.ToString(), out var c) ? c : 1;
        EditOnBoot = cfg["onboot"]?.ToString() == "1";
        EditDescription = cfg["description"]?.ToString();
    }

    partial void OnSelectedConfigChanged(ConfigEntry? value)
    {
        if (value is null) return;
        OptionKey = value.Key;
        OptionValue = value.Value;
    }

    [RelayCommand]
    private Task SaveConfigAsync() => RunAsync(async () =>
    {
        await Api.UpdateGuestConfigAsync(Node, Type, Vmid, new Dictionary<string, object?>
        {
            [IsVm ? "name" : "hostname"] = EditName,
            ["memory"] = EditMemory,
            ["cores"] = EditCores,
            ["onboot"] = EditOnBoot,
            ["description"] = EditDescription,
        });
        await LoadConfigAsync();
        Session.StatusMessage = $"Konfiguration von {Vmid} gespeichert{(IsRunning ? " (manche Änderungen erst nach Neustart aktiv)" : string.Empty)}.";
    });

    /// <summary>Setzt eine beliebige Option (z. B. net1, scsi1, ide2, cpu, args) – wie im Hardware-Dialog der Weboberfläche.</summary>
    [RelayCommand]
    private Task SetOptionAsync() => RunAsync(async () =>
    {
        if (string.IsNullOrWhiteSpace(OptionKey)) throw new InvalidOperationException("Bitte einen Schlüssel angeben, z. B. net1 oder scsi1.");
        await Api.UpdateGuestConfigAsync(Node, Type, Vmid, new Dictionary<string, object?> { [OptionKey.Trim()] = OptionValue });
        await LoadConfigAsync();
    });

    [RelayCommand]
    private async Task RemoveOptionAsync()
    {
        if (string.IsNullOrWhiteSpace(OptionKey)) return;
        if (!await Dialogs.ConfirmAsync("Option entfernen", $"Option \"{OptionKey}\" entfernen? Bei Disks wird die Disk nur abgehängt (unused).", "Entfernen", true)) return;
        await RunAsync(async () =>
        {
            await Api.UpdateGuestConfigAsync(Node, Type, Vmid, new Dictionary<string, object?> { ["delete"] = OptionKey.Trim() });
            await LoadConfigAsync();
        });
    }

    [RelayCommand]
    private async Task ChangeIsoAsync()
    {
        var isos = new List<string>();
        foreach (var s in (await Api.GetNodeStoragesAsync(Node, "iso")).Where(s => s.Active == 1))
            isos.AddRange((await Api.GetStorageContentAsync(Node, s.Storage, "iso")).Select(i => i.Volid));
        var choice = await Dialogs.PromptAsync("ISO einlegen", "Volume-ID der ISO (leer = auswerfen):\n" + string.Join("\n", isos), isos.FirstOrDefault());
        if (choice is null) return;
        await RunAsync(async () =>
        {
            var value = string.IsNullOrWhiteSpace(choice) ? "none,media=cdrom" : $"{choice.Trim()},media=cdrom";
            await Api.UpdateGuestConfigAsync(Node, Type, Vmid, new Dictionary<string, object?> { ["ide2"] = value });
            await LoadConfigAsync();
        });
    }

    // ---------- Snapshots ----------

    private async Task LoadSnapshotsAsync()
    {
        var list = await Api.GetSnapshotsAsync(Node, Type, Vmid);
        Snapshots.Clear();
        foreach (var s in list.OrderBy(s => s.IsCurrent).ThenBy(s => s.Snaptime)) Snapshots.Add(s);
    }

    [RelayCommand]
    private Task CreateSnapshotAsync()
    {
        var name = NewSnapshotName.Trim();
        if (name.Length == 0 || !char.IsLetter(name[0]))
            return Dialogs.ErrorAsync("Snapshot", "Der Name muss mit einem Buchstaben beginnen (nur A–Z, 0–9, - und _).");
        return Session.RunServerTaskAsync($"Snapshot {name} von {Vmid}",
            () => Api.CreateSnapshotAsync(Node, Type, Vmid, name, NewSnapshotDescription, NewSnapshotRam && IsRunning),
            async () => { NewSnapshotName = string.Empty; NewSnapshotDescription = null; await LoadSnapshotsAsync(); });
    }

    [RelayCommand]
    private async Task RollbackSnapshotAsync()
    {
        var s = SelectedSnapshot;
        if (s is null || s.IsCurrent) return;
        if (!await Dialogs.ConfirmAsync("Snapshot zurücksetzen", $"{Vmid} auf Snapshot \"{s.Name}\" zurücksetzen? Alle Änderungen seitdem gehen verloren.", "Zurücksetzen", true)) return;
        await Session.RunServerTaskAsync($"Rollback {Vmid} → {s.Name}", () => Api.RollbackSnapshotAsync(Node, Type, Vmid, s.Name), LoadSnapshotsAsync);
    }

    [RelayCommand]
    private async Task DeleteSnapshotAsync()
    {
        var s = SelectedSnapshot;
        if (s is null || s.IsCurrent) return;
        if (!await Dialogs.ConfirmAsync("Snapshot löschen", $"Snapshot \"{s.Name}\" löschen?", "Löschen", true)) return;
        await Session.RunServerTaskAsync($"Snapshot {s.Name} löschen", () => Api.DeleteSnapshotAsync(Node, Type, Vmid, s.Name), LoadSnapshotsAsync);
    }

    // ---------- Backups ----------

    private async Task LoadBackupsAsync()
    {
        var storages = (await Api.GetNodeStoragesAsync(Node, "backup")).Where(s => s.Active == 1).ToList();
        BackupStorages.Clear();
        foreach (var s in storages) BackupStorages.Add(s.Storage);
        BackupStorage ??= BackupStorages.FirstOrDefault();

        var all = new List<StorageContentItem>();
        foreach (var s in storages)
            all.AddRange(await Api.GetStorageContentAsync(Node, s.Storage, "backup", Vmid));
        Backups.Clear();
        foreach (var b in all.OrderByDescending(b => b.Ctime)) Backups.Add(b);
    }

    [RelayCommand]
    private Task LoadBackupsListAsync() => RunAsync(LoadBackupsAsync);

    [RelayCommand]
    private Task BackupNowAsync() =>
        string.IsNullOrEmpty(BackupStorage)
            ? Dialogs.ErrorAsync("Backup", "Kein Storage mit Inhaltstyp \"backup\" auf diesem Node.")
            : Session.RunServerTaskAsync($"Backup {Vmid} → {BackupStorage}",
                () => Api.BackupNowAsync(Node, Vmid, BackupStorage, BackupMode, BackupCompress, BackupNotes), LoadBackupsAsync);

    [RelayCommand]
    private async Task RestoreBackupAsync()
    {
        var b = SelectedBackup;
        if (b is null) return;
        var target = await Dialogs.PromptAsync("Wiederherstellen", $"Backup {b.FileName} wiederherstellen.\nZiel-Storage für die Disks:", "local-lvm");
        if (string.IsNullOrWhiteSpace(target)) return;
        if (!await Dialogs.ConfirmAsync("Wiederherstellen", $"{Vmid} ({Name}) wird mit dem Backup überschrieben. Fortfahren?", "Überschreiben", true)) return;
        if (IsRunning)
        {
            var stopTask = await Api.GuestActionAsync(Node, Type, Vmid, "stop");
            if (stopTask is not null) await Api.WaitForTaskAsync(stopTask);
        }
        await Session.RunServerTaskAsync($"Restore {Vmid} aus {b.FileName}", () => Api.RestoreBackupAsync(Node, Type, Vmid, b.Volid, target.Trim(), force: true), LoadAsync);
    }

    [RelayCommand]
    private async Task DeleteBackupAsync()
    {
        var b = SelectedBackup;
        if (b is null) return;
        if (!await Dialogs.ConfirmAsync("Backup löschen", $"Backup {b.FileName} endgültig löschen?", "Löschen", true)) return;
        var storage = b.Volid.Split(':')[0];
        await Session.RunServerTaskAsync($"Backup {b.FileName} löschen", () => Api.DeleteVolumeAsync(Node, storage, b.Volid), LoadBackupsAsync);
    }
}

public sealed record ConfigEntry(string Key, string Value);
