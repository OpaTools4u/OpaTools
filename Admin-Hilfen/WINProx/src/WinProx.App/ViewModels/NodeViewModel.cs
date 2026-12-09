using System.Collections.ObjectModel;
using System.Text.Json.Nodes;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Models;

namespace WinProx.App.ViewModels;

/// <summary>Ein Proxmox-Node: Übersicht, Netzwerk, Speicher, Updates, Syslog, SSH-Shell.</summary>
public partial class NodeViewModel : DetailViewModel, IDisposable
{
    public NodeViewModel(SessionViewModel session, string node) : base(session)
    {
        Node = node;
        Ssh = new SshConsoleViewModel(session, ResolveSshHostAsync);
    }

    public string Node { get; }
    public override string Header => $"Node {Node}";
    public SshConsoleViewModel Ssh { get; }

    [ObservableProperty] private string _status = "–";
    [ObservableProperty] private string _cpuText = "–";
    [ObservableProperty] private double _cpuFraction;
    [ObservableProperty] private string _memText = "–";
    [ObservableProperty] private double _memFraction;
    [ObservableProperty] private string _rootText = "–";
    [ObservableProperty] private double _rootFraction;
    [ObservableProperty] private string _swapText = "–";
    [ObservableProperty] private string _uptimeText = "–";
    [ObservableProperty] private string _loadText = "–";
    [ObservableProperty] private string _cpuModel = "–";
    [ObservableProperty] private string _kernel = "–";
    [ObservableProperty] private string _pveVersion = "–";
    [ObservableProperty] private double[] _cpuHistory = [];
    [ObservableProperty] private double[] _memHistory = [];

    public ObservableCollection<NetworkInterface> Network { get; } = [];
    public ObservableCollection<StorageStatus> Storages { get; } = [];
    public ObservableCollection<AptUpdate> Updates { get; } = [];

    [ObservableProperty] private NetworkInterface? _selectedInterface;
    [ObservableProperty] private string _newBridgeName = "vmbr1";
    [ObservableProperty] private string? _newBridgePorts;
    [ObservableProperty] private string? _newBridgeCidr;
    [ObservableProperty] private string? _newBridgeGateway;
    [ObservableProperty] private bool _newBridgeVlanAware;
    [ObservableProperty] private string? _newBridgeComment;
    [ObservableProperty] private string _syslog = string.Empty;

    public override Task LoadAsync() => RunAsync(async () =>
    {
        await LoadStatusAsync();
        await LoadNetworkAsync();
        await LoadStoragesAsync();
    }, showDialog: false);

    private async Task LoadStatusAsync()
    {
        var st = await Api.GetNodeStatusAsync(Node);
        CpuFraction = st.Cpu;
        CpuText = $"{Format.Percent(st.Cpu)} von {st.Cpuinfo?.Cpus} CPUs";
        if (st.Memory is { } m) { MemFraction = (double)m.Used / Math.Max(1, m.Total); MemText = Format.Usage(m.Used, m.Total); }
        if (st.Rootfs is { } r) { RootFraction = (double)r.Used / Math.Max(1, r.Total); RootText = Format.Usage(r.Used, r.Total); }
        if (st.Swap is { } s) SwapText = Format.Usage(s.Used, s.Total);
        UptimeText = Format.Uptime(st.Uptime);
        LoadText = st.Loadavg is null ? "–" : string.Join(" / ", st.Loadavg);
        CpuModel = $"{st.Cpuinfo?.Model} ({st.Cpuinfo?.Sockets} Socket)";
        Kernel = st.Kversion ?? "–";
        PveVersion = st.Pveversion ?? "–";

        var rrd = await Api.GetNodeRrdAsync(Node);
        CpuHistory = Series(rrd, p => p.Cpu);
        MemHistory = Series(rrd, p => p.Memtotal is > 0 ? p.Memused / p.Memtotal : null);
    }

    public override void OnResourcesUpdated(List<ClusterResource> resources)
    {
        var r = resources.FirstOrDefault(x => x.Type == "node" && x.Node == Node);
        if (r is null) return;
        Status = r.Status ?? "–";
        CpuFraction = r.Cpu ?? 0;
        CpuText = $"{Format.Percent(r.Cpu)} von {r.Maxcpu} CPUs";
        MemFraction = (double)(r.Mem ?? 0) / Math.Max(1, r.Maxmem ?? 1);
        MemText = Format.Usage(r.Mem, r.Maxmem);
        UptimeText = Format.Uptime(r.Uptime);
    }

    [RelayCommand]
    private Task RefreshAsync() => LoadAsync();

    /// <summary>Der verbundene Node ist über die Login-Adresse erreichbar, andere Cluster-Nodes über ihre Cluster-IP.</summary>
    private async Task<string> ResolveSshHostAsync()
    {
        var status = await Api.GetClusterStatusAsync();
        var entry = status.FirstOrDefault(s => s.Type == "node" && s.Name == Node);
        if (entry is null || entry.Local == 1 || string.IsNullOrWhiteSpace(entry.Ip)) return Session.Profile.Host;
        return entry.Ip;
    }

    [RelayCommand]
    private async Task RebootAsync()
    {
        if (!await Dialogs.ConfirmAsync("Node neu starten", $"Node {Node} wirklich neu starten? Laufende Gäste werden heruntergefahren.", "Neu starten", true)) return;
        await RunAsync(async () => { await Api.NodePowerAsync(Node, "reboot"); Session.StatusMessage = $"Node {Node} startet neu."; });
    }

    [RelayCommand]
    private async Task ShutdownAsync()
    {
        if (!await Dialogs.ConfirmAsync("Node herunterfahren", $"Node {Node} wirklich herunterfahren? Er muss danach physisch/per IPMI wieder eingeschaltet werden.", "Herunterfahren", true)) return;
        await RunAsync(async () => { await Api.NodePowerAsync(Node, "shutdown"); Session.StatusMessage = $"Node {Node} fährt herunter."; });
    }

    [RelayCommand]
    private void OpenWebShell() => Session.OpenWebConsole(Node);

    // ---------- Netzwerk ----------

    private async Task LoadNetworkAsync()
    {
        var list = await Api.GetNetworkAsync(Node);
        Network.Clear();
        foreach (var n in list.OrderBy(n => n.Type).ThenBy(n => n.Iface)) Network.Add(n);
    }

    [RelayCommand]
    private Task CreateBridgeAsync() => RunAsync(async () =>
    {
        await Api.CreateBridgeAsync(Node, NewBridgeName.Trim(), NewBridgePorts, NewBridgeCidr, NewBridgeGateway, NewBridgeVlanAware, NewBridgeComment);
        await LoadNetworkAsync();
        Session.StatusMessage = $"Bridge {NewBridgeName} angelegt – mit \"Übernehmen\" aktivieren.";
    });

    [RelayCommand]
    private async Task DeleteInterfaceAsync()
    {
        var i = SelectedInterface;
        if (i is null) return;
        if (!await Dialogs.ConfirmAsync("Interface löschen", $"Interface {i.Iface} löschen? Die Änderung wird erst mit \"Übernehmen\" aktiv.", "Löschen", true)) return;
        await RunAsync(async () => { await Api.DeleteNetworkInterfaceAsync(Node, i.Iface); await LoadNetworkAsync(); });
    }

    [RelayCommand]
    private async Task ApplyNetworkAsync()
    {
        if (!await Dialogs.ConfirmAsync("Netzwerk übernehmen", "Ausstehende Netzwerkänderungen jetzt auf dem Server aktivieren (ifreload)? Eine falsche Konfiguration kann die Verbindung trennen.", "Übernehmen", true)) return;
        await Session.RunServerTaskAsync($"Netzwerk auf {Node} übernehmen", () => Api.ApplyNetworkAsync(Node), LoadNetworkAsync);
    }

    [RelayCommand]
    private Task RevertNetworkAsync() => RunAsync(async () => { await Api.RevertNetworkAsync(Node); await LoadNetworkAsync(); });

    // ---------- Speicher ----------

    private async Task LoadStoragesAsync()
    {
        var list = await Api.GetNodeStoragesAsync(Node);
        Storages.Clear();
        foreach (var s in list.OrderBy(s => s.Storage)) Storages.Add(s);
    }

    // ---------- Updates & Syslog ----------

    [RelayCommand]
    private Task LoadUpdatesAsync() => RunAsync(async () =>
    {
        var list = await Api.GetAptUpdatesAsync(Node);
        Updates.Clear();
        foreach (var u in list.Select(AptUpdate.From).OrderBy(u => u.Package)) Updates.Add(u);
        Session.StatusMessage = $"{Updates.Count} Updates verfügbar auf {Node}.";
    });

    [RelayCommand]
    private Task RefreshAptAsync() =>
        Session.RunServerTaskAsync($"Paketlisten auf {Node} aktualisieren", () => Api.RefreshAptAsync(Node), LoadUpdatesAsync);

    [RelayCommand]
    private Task LoadSyslogAsync() => RunAsync(async () => Syslog = await Api.GetNodeSyslogAsync(Node));

    public void Dispose() => Ssh.Dispose();
}

public sealed record AptUpdate(string Package, string? OldVersion, string? Version, string? Title)
{
    public static AptUpdate From(JsonObject o) => new(
        o["Package"]?.ToString() ?? string.Empty,
        o["OldVersion"]?.ToString(),
        o["Version"]?.ToString(),
        o["Title"]?.ToString());
}
