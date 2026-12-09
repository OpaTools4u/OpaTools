using System.Collections.ObjectModel;
using System.Diagnostics;
using Avalonia.Threading;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Models;
using WinProx.Core.Services;
using WinProx.Core.Ssh;

namespace WinProx.App.ViewModels;

/// <summary>Angemeldete Sitzung: Ressourcenbaum links, Detailansicht rechts, Aufgaben unten.</summary>
public partial class SessionViewModel : ViewModelBase, IDisposable
{
    private readonly DispatcherTimer _timer;
    private readonly Dictionary<string, TreeItemViewModel> _items = [];
    private readonly Dictionary<string, DetailViewModel> _details = [];
    private readonly string? _loginPassword;
    private bool _refreshing;

    public SessionViewModel(ProxmoxService api, ConnectionProfile profile, PveVersion version, string? loginPassword)
    {
        Api = api;
        Profile = profile;
        Version = version;
        _loginPassword = loginPassword;
        Datacenter = new TreeItemViewModel("datacenter", TreeItemKind.Datacenter) { Title = "Datacenter", Icon = "🏢", IsOnline = true };
        Tree.Add(Datacenter);
        _items[Datacenter.Key] = Datacenter;

        _timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(5) };
        _timer.Tick += async (_, _) => await RefreshAsync();
        _timer.Start();
        _ = InitialLoadAsync();
    }

    public event Action? LoggedOut;

    public ProxmoxService Api { get; }
    public ConnectionProfile Profile { get; }
    public PveVersion Version { get; }
    public string Title => $"{Api.Client.Username} @ {Profile.Host}  ·  Proxmox VE {Version.Version}";

    public ObservableCollection<TreeItemViewModel> Tree { get; } = [];
    public TreeItemViewModel Datacenter { get; }
    public ObservableCollection<PveTask> Tasks { get; } = [];
    public List<ClusterResource> Resources { get; private set; } = [];
    public IEnumerable<string> NodeNames => Resources.Where(r => r.Type == "node").Select(r => r.Node!).OrderBy(n => n);

    [ObservableProperty] private TreeItemViewModel? _selectedItem;
    [ObservableProperty] private ViewModelBase? _currentDetail;
    [ObservableProperty] private PveTask? _selectedTask;
    [ObservableProperty] private string? _statusMessage;
    [ObservableProperty] private DateTime? _lastRefresh;

    private async Task InitialLoadAsync()
    {
        await RefreshAsync();
        SelectedItem = Datacenter;
    }

    partial void OnSelectedItemChanged(TreeItemViewModel? value)
    {
        if (value is null) return;
        if (!_details.TryGetValue(value.Key, out var detail))
        {
            detail = value.Kind switch
            {
                TreeItemKind.Datacenter => new DatacenterViewModel(this),
                TreeItemKind.Node => new NodeViewModel(this, value.Resource!.Node!),
                TreeItemKind.Guest => new GuestViewModel(this, value.Resource!),
                TreeItemKind.Storage => new StorageViewModel(this, value.Resource!.Node!, value.Resource!.Storage!),
                _ => null,
            };
            if (detail is null) return;
            _details[value.Key] = detail;
            _ = detail.LoadAsync();
        }
        else
        {
            _ = detail.LoadAsync();
        }
        CurrentDetail = detail;
    }

    // ---------- Aktualisierung ----------

    [RelayCommand]
    public async Task RefreshAsync()
    {
        if (_refreshing) return;
        _refreshing = true;
        try
        {
            var resources = await Api.GetResourcesAsync();
            Resources = resources;
            UpdateTree(resources);
            foreach (var d in _details.Values) d.OnResourcesUpdated(resources);

            var tasks = await Api.GetClusterTasksAsync();
            SyncTasks(tasks.OrderByDescending(t => t.Starttime).Take(50).ToList());
            LastRefresh = DateTime.Now;
        }
        catch (Exception ex)
        {
            StatusMessage = $"Aktualisierung fehlgeschlagen: {ex.Message}";
        }
        finally
        {
            _refreshing = false;
        }
    }

    private void SyncTasks(List<PveTask> tasks)
    {
        var selected = SelectedTask?.Upid;
        Tasks.Clear();
        foreach (var t in tasks) Tasks.Add(t);
        if (selected is not null) SelectedTask = Tasks.FirstOrDefault(t => t.Upid == selected);
    }

    private void UpdateTree(List<ClusterResource> resources)
    {
        var seen = new HashSet<string> { Datacenter.Key };
        foreach (var nodeRes in resources.Where(r => r.Type == "node").OrderBy(r => r.Node))
        {
            var nodeKey = $"node/{nodeRes.Node}";
            seen.Add(nodeKey);
            var nodeItem = GetOrAdd(nodeKey, TreeItemKind.Node, Datacenter.Children);
            nodeItem.Update(nodeRes);

            var guests = resources.Where(r => r.IsGuest && r.Node == nodeRes.Node).OrderBy(r => r.Vmid);
            foreach (var g in guests)
            {
                var key = $"{g.Type}/{g.Vmid}";
                seen.Add(key);
                var item = GetOrAdd(key, TreeItemKind.Guest, nodeItem.Children);
                if (!nodeItem.Children.Contains(item))
                {
                    // Gast wurde migriert: in den neuen Node verschieben.
                    foreach (var n in Datacenter.Children) n.Children.Remove(item);
                    nodeItem.Children.Add(item);
                }
                item.Update(g);
            }

            foreach (var s in resources.Where(r => r.Type == "storage" && r.Node == nodeRes.Node).OrderBy(r => r.Storage))
            {
                var key = $"storage/{s.Node}/{s.Storage}";
                seen.Add(key);
                GetOrAdd(key, TreeItemKind.Storage, nodeItem.Children).Update(s);
            }
            SortChildren(nodeItem);
        }

        foreach (var stale in _items.Keys.Where(k => !seen.Contains(k)).ToList())
        {
            var item = _items[stale];
            RemoveFromTree(Tree, item);
            _items.Remove(stale);
            _details.Remove(stale);
            if (SelectedItem == item) SelectedItem = Datacenter;
        }
    }

    private static void SortChildren(TreeItemViewModel parent)
    {
        var sorted = parent.Children.OrderBy(c => c.SortKey).ToList();
        for (var i = 0; i < sorted.Count; i++)
        {
            var cur = parent.Children.IndexOf(sorted[i]);
            if (cur != i) parent.Children.Move(cur, i);
        }
    }

    private static bool RemoveFromTree(ObservableCollection<TreeItemViewModel> list, TreeItemViewModel item)
    {
        if (list.Remove(item)) return true;
        return list.Any(c => RemoveFromTree(c.Children, item));
    }

    private TreeItemViewModel GetOrAdd(string key, TreeItemKind kind, ObservableCollection<TreeItemViewModel> parent)
    {
        if (!_items.TryGetValue(key, out var item))
        {
            item = new TreeItemViewModel(key, kind);
            _items[key] = item;
            parent.Add(item);
        }
        return item;
    }

    /// <summary>Wählt einen Eintrag im Baum per Schlüssel aus (z. B. "qemu/100").</summary>
    public void Select(string key)
    {
        if (_items.TryGetValue(key, out var item)) SelectedItem = item;
    }

    // ---------- Server-Tasks ----------

    /// <summary>
    /// Startet eine Aktion, die auf dem Server einen Task erzeugt, verfolgt ihn
    /// und meldet das Ergebnis in der Statusleiste.
    /// </summary>
    public async Task RunServerTaskAsync(string description, Func<Task<string?>> start, Func<Task>? onSuccess = null)
    {
        StatusMessage = $"{description} …";
        string? upid;
        try
        {
            upid = await start();
        }
        catch (Exception ex)
        {
            StatusMessage = $"{description}: Fehler";
            await Dialogs.ErrorAsync(description, ex);
            return;
        }

        await RefreshAsync();
        if (string.IsNullOrEmpty(upid) || !upid.StartsWith("UPID", StringComparison.Ordinal))
        {
            StatusMessage = $"{description}: erledigt";
            if (onSuccess is not null) await onSuccess();
            return;
        }

        try
        {
            var exit = await Api.WaitForTaskAsync(upid);
            await RefreshAsync();
            if (exit == "OK" || exit.StartsWith("WARNINGS", StringComparison.Ordinal))
            {
                StatusMessage = $"{description}: erfolgreich ({exit})";
                if (onSuccess is not null) await onSuccess();
            }
            else
            {
                StatusMessage = $"{description}: fehlgeschlagen ({exit})";
                var log = await Api.GetTaskLogAsync(ProxmoxService.NodeFromUpid(upid), upid);
                await Dialogs.ShowTextAsync($"{description} – fehlgeschlagen", $"{exit}\n\n{log}");
            }
        }
        catch (Exception ex)
        {
            StatusMessage = $"{description}: Status unbekannt ({ex.Message})";
        }
    }

    [RelayCommand]
    private async Task ShowTaskLogAsync(PveTask? task)
    {
        task ??= SelectedTask;
        if (task?.Node is null) return;
        await RunAsync(async () =>
        {
            var log = await Api.GetTaskLogAsync(task.Node, task.Upid);
            await Dialogs.ShowTextAsync($"Task-Log: {task.Description}", log);
        });
    }

    [RelayCommand]
    private async Task StopTaskAsync()
    {
        var task = SelectedTask;
        if (task?.Node is null || !task.IsRunning) return;
        if (!await Dialogs.ConfirmAsync("Task stoppen", $"Task \"{task.Description}\" wirklich abbrechen?", "Stoppen", danger: true)) return;
        await RunAsync(async () =>
        {
            await Api.StopTaskAsync(task.Node, task.Upid);
            await RefreshAsync();
        });
    }

    // ---------- Neu anlegen ----------

    [RelayCommand]
    private void CreateVm()
    {
        SelectedItem = null;
        var vm = new CreateGuestViewModel(this, isContainer: false);
        CurrentDetail = vm;
        _ = vm.LoadAsync();
    }

    [RelayCommand]
    private void CreateContainer()
    {
        SelectedItem = null;
        var vm = new CreateGuestViewModel(this, isContainer: true);
        CurrentDetail = vm;
        _ = vm.LoadAsync();
    }

    // ---------- Konsole / SSH ----------

    /// <summary>Öffnet die noVNC-Konsole der Proxmox-Weboberfläche im Standardbrowser.</summary>
    public void OpenWebConsole(string node, string? type = null, int? vmid = null, string? name = null)
    {
        var console = type switch { "qemu" => "kvm", "lxc" => "lxc", _ => "shell" };
        var url = $"{Api.Client.ConnectionInfo.WebUrl}?console={console}&novnc=1&node={Uri.EscapeDataString(node)}&resize=scale";
        if (vmid is not null) url += $"&vmid={vmid}&vmname={Uri.EscapeDataString(name ?? string.Empty)}";
        OpenUrl(url);
    }

    [RelayCommand]
    private void ShowLicense() => Dialogs.ShowWindow(Views.InfoWindows.CreateLicenseWindow());

    [RelayCommand]
    private void ShowHelp() => Dialogs.ShowWindow(Views.InfoWindows.CreateHelpWindow());

    [RelayCommand]
    private void OpenWebUi() => OpenUrl(Api.Client.ConnectionInfo.WebUrl);

    public static void OpenUrl(string url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch (Exception ex)
        {
            _ = Dialogs.ErrorAsync("Browser konnte nicht geöffnet werden", ex);
        }
    }

    /// <summary>SSH-Verbindungsdaten für einen Node. Ohne eigenen Schlüssel wird das Proxmox-Passwort (bei root@pam) vorgeschlagen.</summary>
    public SshConnectionInfo CreateSshInfo(string host, string? password) => Profile.ToSsh(host, password);

    public string? DefaultSshPassword =>
        Profile.Realm == "pam" && Profile.User == Profile.SshUser ? _loginPassword : null;

    public void RememberSshHostKey(string host, string fingerprint)
    {
        if (Profile.SshHostKeys.GetValueOrDefault(host) == fingerprint) return;
        Profile.SshHostKeys[host] = fingerprint;
        var all = ProfileStore.Load();
        var idx = all.FindIndex(p => p.Host == Profile.Host && p.Port == Profile.Port && p.User == Profile.User);
        if (idx >= 0) all[idx] = Profile; else all.Add(Profile);
        ProfileStore.Save(all);
    }

    [RelayCommand]
    private void Logout()
    {
        Dispose();
        LoggedOut?.Invoke();
    }

    public void Dispose()
    {
        _timer.Stop();
        foreach (var d in _details.Values.OfType<IDisposable>()) d.Dispose();
        Api.Client.Dispose();
    }
}

public enum TreeItemKind { Datacenter, Node, Guest, Storage }

public partial class TreeItemViewModel(string key, TreeItemKind kind) : ObservableObject
{
    public string Key { get; } = key;
    public TreeItemKind Kind { get; } = kind;
    public ObservableCollection<TreeItemViewModel> Children { get; } = [];
    public ClusterResource? Resource { get; private set; }

    [ObservableProperty] private string _title = string.Empty;
    [ObservableProperty] private string _icon = string.Empty;
    [ObservableProperty] private string? _statusText;
    [ObservableProperty] private bool _isOnline;
    [ObservableProperty] private bool _isExpanded = true;

    /// <summary>Sortierung im Baum: erst Gäste nach VMID, dann Storages.</summary>
    public string SortKey => Kind == TreeItemKind.Guest ? $"0{Resource?.Vmid:D9}" : $"1{Title}";

    public void Update(ClusterResource r)
    {
        Resource = r;
        IsOnline = r.Status is "running" or "online" or "available";
        switch (Kind)
        {
            case TreeItemKind.Node:
                Title = r.Node ?? r.Id;
                Icon = "🖥";
                StatusText = r.Status;
                break;
            case TreeItemKind.Guest:
                Title = $"{r.Vmid} ({r.Name})";
                Icon = r.IsTemplate ? "📄" : r.Type == "qemu" ? "💻" : "📦";
                StatusText = r.Lock is null ? r.Status : $"{r.Status} · 🔒 {r.Lock}";
                break;
            case TreeItemKind.Storage:
                Title = r.Storage ?? r.Id;
                Icon = "💾";
                StatusText = r.Status;
                break;
        }
    }
}
