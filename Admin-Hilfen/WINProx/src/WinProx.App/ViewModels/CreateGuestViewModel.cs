using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Services;

namespace WinProx.App.ViewModels;

/// <summary>Assistent zum Anlegen einer VM oder eines LXC-Containers.</summary>
public partial class CreateGuestViewModel(SessionViewModel session, bool isContainer) : DetailViewModel(session)
{
    public bool IsContainer { get; } = isContainer;
    public bool IsVm => !IsContainer;
    public override string Header => IsContainer ? "Neuen LXC-Container erstellen" : "Neue virtuelle Maschine erstellen";

    public ObservableCollection<string> Nodes { get; } = [];
    public ObservableCollection<string> Isos { get; } = [];
    public ObservableCollection<string> CtTemplates { get; } = [];
    public ObservableCollection<string> DiskStorages { get; } = [];
    public ObservableCollection<string> Bridges { get; } = [];

    public OsTypeOption[] OsTypes { get; } =
    [
        new("l26", "Linux 6.x / 5.x / 2.6"),
        new("win11", "Windows 11 / Server 2022/2025"),
        new("win10", "Windows 10 / Server 2016/2019"),
        new("win8", "Windows 8 / Server 2012"),
        new("solaris", "Solaris"),
        new("other", "Andere"),
    ];

    [ObservableProperty] private string? _node;
    [ObservableProperty] private int _vmid;
    [ObservableProperty] private string _name = string.Empty;
    [ObservableProperty] private int _cores = 2;
    [ObservableProperty] private int _memoryMb = 2048;
    [ObservableProperty] private int _diskGb = 32;
    [ObservableProperty] private string? _diskStorage;
    [ObservableProperty] private string? _bridge;
    [ObservableProperty] private int _vlanTag;
    [ObservableProperty] private bool _startOnBoot;
    [ObservableProperty] private bool _startAfterCreate;

    // VM
    [ObservableProperty] private string? _iso;
    [ObservableProperty] private OsTypeOption? _osType;
    [ObservableProperty] private bool _uefi;
    [ObservableProperty] private bool _qemuAgent = true;

    // CT
    [ObservableProperty] private string? _ctTemplate;
    [ObservableProperty] private string? _password;
    [ObservableProperty] private string? _sshPublicKey;
    [ObservableProperty] private string _ipCidr = "dhcp";
    [ObservableProperty] private string? _gateway;
    [ObservableProperty] private bool _unprivileged = true;
    [ObservableProperty] private bool _nesting = true;
    [ObservableProperty] private int _swapMb = 512;

    public override Task LoadAsync() => RunAsync(async () =>
    {
        OsType ??= OsTypes[0];
        if (IsContainer) { Cores = 1; MemoryMb = 1024; DiskGb = 8; StartAfterCreate = true; }
        Nodes.Clear();
        foreach (var n in Session.NodeNames) Nodes.Add(n);
        Node ??= Nodes.FirstOrDefault();
        Vmid = await Api.GetNextVmidAsync();
    }, showDialog: false);

    partial void OnNodeChanged(string? value)
    {
        if (value is not null) _ = RunAsync(() => LoadNodeDataAsync(value), showDialog: false);
    }

    private async Task LoadNodeDataAsync(string node)
    {
        var storages = (await Api.GetNodeStoragesAsync(node)).Where(s => s.Active == 1 && s.Enabled != 0).ToList();

        DiskStorages.Clear();
        foreach (var s in storages.Where(s => s.Supports(IsContainer ? "rootdir" : "images"))) DiskStorages.Add(s.Storage);
        DiskStorage = DiskStorages.Contains("local-lvm") ? "local-lvm" : DiskStorages.FirstOrDefault();

        Isos.Clear();
        CtTemplates.Clear();
        foreach (var s in storages.Where(s => s.Supports(IsContainer ? "vztmpl" : "iso")))
        {
            var items = await Api.GetStorageContentAsync(node, s.Storage, IsContainer ? "vztmpl" : "iso");
            foreach (var i in items.OrderBy(i => i.Volid)) (IsContainer ? CtTemplates : Isos).Add(i.Volid);
        }
        Iso = Isos.FirstOrDefault();
        CtTemplate = CtTemplates.FirstOrDefault();

        Bridges.Clear();
        foreach (var b in (await Api.GetNetworkAsync(node)).Where(n => n.Type is "bridge" or "OVSBridge").OrderBy(n => n.Iface)) Bridges.Add(b.Iface);
        Bridge = Bridges.Contains("vmbr0") ? "vmbr0" : Bridges.FirstOrDefault();
    }

    [RelayCommand]
    private async Task CreateAsync()
    {
        if (Node is null || DiskStorage is null || Bridge is null)
        {
            await Dialogs.ErrorAsync("Erstellen", "Bitte Node, Storage und Netzwerk-Bridge auswählen.");
            return;
        }
        if (string.IsNullOrWhiteSpace(Name))
        {
            await Dialogs.ErrorAsync("Erstellen", IsContainer ? "Bitte einen Hostnamen angeben." : "Bitte einen Namen angeben.");
            return;
        }

        var node = Node;
        var vmid = Vmid;
        if (IsContainer)
        {
            if (string.IsNullOrEmpty(CtTemplate))
            {
                await Dialogs.ErrorAsync("Erstellen", "Keine Container-Vorlage vorhanden. Lade unter Storage → \"LXC-Vorlagen\" eine herunter.");
                return;
            }
            if (string.IsNullOrEmpty(Password) && string.IsNullOrEmpty(SshPublicKey))
            {
                await Dialogs.ErrorAsync("Erstellen", "Bitte ein root-Passwort oder einen SSH-Schlüssel angeben.");
                return;
            }
            var req = new CreateCtRequest
            {
                Vmid = vmid, Hostname = Name.Trim(), TemplateVolid = CtTemplate, Password = Password, SshPublicKey = SshPublicKey,
                MemoryMb = MemoryMb, SwapMb = SwapMb, Cores = Cores, RootStorage = DiskStorage, DiskGb = DiskGb,
                Bridge = Bridge, IpCidr = IpCidr, Gateway = Gateway, VlanTag = VlanTag > 0 ? VlanTag : null,
                Unprivileged = Unprivileged, Nesting = Nesting, StartOnBoot = StartOnBoot, StartAfterCreate = StartAfterCreate,
            };
            await Session.RunServerTaskAsync($"Container {vmid} erstellen", () => Api.CreateContainerAsync(node, req), () => { Session.Select($"lxc/{vmid}"); return Task.CompletedTask; });
        }
        else
        {
            var req = new CreateVmRequest
            {
                Vmid = vmid, Name = Name.Trim(), MemoryMb = MemoryMb, Cores = Cores, OsType = OsType?.Id ?? "l26",
                DiskStorage = DiskStorage, DiskGb = DiskGb, IsoVolid = Iso, Bridge = Bridge, VlanTag = VlanTag > 0 ? VlanTag : null,
                Uefi = Uefi, QemuAgent = QemuAgent, StartOnBoot = StartOnBoot, StartAfterCreate = StartAfterCreate,
            };
            await Session.RunServerTaskAsync($"VM {vmid} erstellen", () => Api.CreateVmAsync(node, req), () => { Session.Select($"qemu/{vmid}"); return Task.CompletedTask; });
        }
    }

    partial void OnOsTypeChanged(OsTypeOption? value)
    {
        if (value?.Id.StartsWith("win") == true) { Uefi = true; MemoryMb = Math.Max(MemoryMb, 4096); DiskGb = Math.Max(DiskGb, 64); }
    }
}

public sealed record OsTypeOption(string Id, string Name)
{
    public override string ToString() => Name;
}
