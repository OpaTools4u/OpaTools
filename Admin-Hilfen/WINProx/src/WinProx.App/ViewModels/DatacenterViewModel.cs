using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Models;

namespace WinProx.App.ViewModels;

/// <summary>Datacenter: Cluster-Übersicht, Benutzer, Berechtigungen, Backup-Jobs.</summary>
public partial class DatacenterViewModel(SessionViewModel session) : DetailViewModel(session)
{
    public override string Header => "Datacenter";

    public ObservableCollection<ClusterStatusEntry> ClusterStatus { get; } = [];
    public ObservableCollection<PveUser> Users { get; } = [];
    public ObservableCollection<PveAcl> Acl { get; } = [];
    public ObservableCollection<string> Roles { get; } = [];
    public ObservableCollection<BackupJob> BackupJobs { get; } = [];
    public ObservableCollection<string> BackupStorages { get; } = [];
    public string[] BackupModes { get; } = ["snapshot", "suspend", "stop"];

    [ObservableProperty] private string _clusterName = "–";
    [ObservableProperty] private string _summary = string.Empty;
    [ObservableProperty] private string _guestSummary = string.Empty;
    [ObservableProperty] private string _storageSummary = string.Empty;

    // Benutzer
    [ObservableProperty] private PveUser? _selectedUser;
    [ObservableProperty] private string _newUserName = string.Empty;
    [ObservableProperty] private string _newUserRealm = "pve";
    [ObservableProperty] private string? _newUserPassword;
    [ObservableProperty] private string? _newUserEmail;
    [ObservableProperty] private string? _newUserComment;
    public string[] Realms { get; } = ["pve", "pam"];

    // Berechtigungen
    [ObservableProperty] private PveAcl? _selectedAcl;
    [ObservableProperty] private string _aclPath = "/";
    [ObservableProperty] private string? _aclUser;
    [ObservableProperty] private string? _aclRole;
    [ObservableProperty] private bool _aclPropagate = true;

    // Backup-Jobs
    [ObservableProperty] private BackupJob? _selectedBackupJob;
    [ObservableProperty] private string _jobSchedule = "sun 01:00";
    [ObservableProperty] private string? _jobStorage;
    [ObservableProperty] private string? _jobVmids;
    [ObservableProperty] private bool _jobAll = true;
    [ObservableProperty] private string _jobMode = "snapshot";
    [ObservableProperty] private string? _jobComment;

    public override Task LoadAsync() => RunAsync(async () =>
    {
        var status = await Api.GetClusterStatusAsync();
        ClusterStatus.Clear();
        foreach (var s in status.Where(s => s.Type == "node").OrderBy(s => s.Name)) ClusterStatus.Add(s);
        var cluster = status.FirstOrDefault(s => s.Type == "cluster");
        ClusterName = cluster is null ? "kein Cluster (Einzel-Node)" : $"{cluster.Name} · {(cluster.Quorate == 1 ? "Quorum OK" : "KEIN QUORUM")} · {cluster.Nodes} Nodes";

        await LoadUsersAsync();
        await LoadAclAsync();
        await LoadBackupJobsAsync();
        OnResourcesUpdated(Session.Resources);
    }, showDialog: false);

    public override void OnResourcesUpdated(List<ClusterResource> resources)
    {
        var nodes = resources.Where(r => r.Type == "node").ToList();
        Summary = $"Nodes: {nodes.Count(n => n.Status == "online")} online / {nodes.Count} gesamt";
        var vms = resources.Where(r => r.Type == "qemu" && !r.IsTemplate).ToList();
        var cts = resources.Where(r => r.Type == "lxc" && !r.IsTemplate).ToList();
        GuestSummary = $"VMs: {vms.Count(v => v.Status == "running")} laufen / {vms.Count}   ·   Container: {cts.Count(c => c.Status == "running")} laufen / {cts.Count}";
        var storages = resources.Where(r => r.Type == "storage").GroupBy(r => r.Shared == 1 ? r.Storage : r.Id).Select(g => g.First()).ToList();
        StorageSummary = $"Speicher: {Format.Usage(storages.Sum(s => s.Disk ?? 0), storages.Sum(s => s.Maxdisk ?? 0))}";

        var backup = resources.Where(r => r.Type == "storage" && r.Content?.Contains("backup") == true).Select(r => r.Storage!).Distinct().OrderBy(s => s).ToList();
        if (!backup.SequenceEqual(BackupStorages))
        {
            BackupStorages.Clear();
            foreach (var b in backup) BackupStorages.Add(b);
            JobStorage ??= BackupStorages.FirstOrDefault();
        }
    }

    // ---------- Benutzer ----------

    private async Task LoadUsersAsync()
    {
        var users = await Api.GetUsersAsync();
        Users.Clear();
        foreach (var u in users.OrderBy(u => u.Userid)) Users.Add(u);
    }

    [RelayCommand]
    private Task CreateUserAsync() => RunAsync(async () =>
    {
        if (string.IsNullOrWhiteSpace(NewUserName)) throw new InvalidOperationException("Bitte einen Benutzernamen angeben.");
        var id = NewUserName.Contains('@') ? NewUserName.Trim() : $"{NewUserName.Trim()}@{NewUserRealm}";
        // Passwort setzen geht nur im Realm "pve"; PAM-Benutzer müssen auf dem Linux-Host existieren.
        await Api.CreateUserAsync(id, id.EndsWith("@pve") ? NewUserPassword : null, NewUserEmail, NewUserComment, null);
        NewUserName = string.Empty;
        NewUserPassword = null;
        NewUserEmail = null;
        NewUserComment = null;
        await LoadUsersAsync();
        Session.StatusMessage = $"Benutzer {id} angelegt.";
    });

    [RelayCommand]
    private async Task DeleteUserAsync()
    {
        if (SelectedUser is null) return;
        if (!await Dialogs.ConfirmAsync("Benutzer löschen", $"Benutzer {SelectedUser.Userid} wirklich löschen?", "Löschen", true)) return;
        await RunAsync(async () =>
        {
            await Api.DeleteUserAsync(SelectedUser.Userid);
            await LoadUsersAsync();
        });
    }

    [RelayCommand]
    private Task ToggleUserAsync() => SelectedUser is null ? Task.CompletedTask : RunAsync(async () =>
    {
        await Api.SetUserEnabledAsync(SelectedUser.Userid, !SelectedUser.Enabled);
        await LoadUsersAsync();
    });

    [RelayCommand]
    private async Task ChangePasswordAsync()
    {
        if (SelectedUser is null) return;
        var pw = await Dialogs.PromptAsync("Passwort ändern", $"Neues Passwort für {SelectedUser.Userid}:", password: true);
        if (string.IsNullOrEmpty(pw)) return;
        await RunAsync(async () =>
        {
            await Api.ChangePasswordAsync(SelectedUser.Userid, pw);
            Session.StatusMessage = $"Passwort für {SelectedUser.Userid} geändert.";
        });
    }

    // ---------- Berechtigungen ----------

    private async Task LoadAclAsync()
    {
        var acl = await Api.GetAclAsync();
        Acl.Clear();
        foreach (var a in acl.OrderBy(a => a.Path)) Acl.Add(a);
        if (Roles.Count == 0)
        {
            foreach (var r in (await Api.GetRolesAsync()).OrderBy(r => r.Roleid)) Roles.Add(r.Roleid);
            AclRole ??= Roles.Contains("PVEVMUser") ? "PVEVMUser" : Roles.FirstOrDefault();
        }
    }

    [RelayCommand]
    private Task AddAclAsync() => RunAsync(async () =>
    {
        if (string.IsNullOrWhiteSpace(AclUser) || string.IsNullOrWhiteSpace(AclRole))
            throw new InvalidOperationException("Bitte Benutzer und Rolle angeben.");
        var isGroup = !AclUser.Contains('@') && !AclUser.Contains('!');
        await Api.SetAclAsync(AclPath, AclRole, isGroup ? null : AclUser.Trim(), isGroup ? AclUser.Trim() : null, AclPropagate);
        await LoadAclAsync();
    });

    [RelayCommand]
    private async Task RemoveAclAsync()
    {
        var a = SelectedAcl;
        if (a is null) return;
        if (!await Dialogs.ConfirmAsync("Berechtigung entfernen", $"{a.Roleid} für {a.Ugid} auf {a.Path} entfernen?", "Entfernen", true)) return;
        await RunAsync(async () =>
        {
            await Api.SetAclAsync(a.Path, a.Roleid, a.Type == "user" || a.Type == "token" ? a.Ugid : null, a.Type == "group" ? a.Ugid : null, a.Propagate == 1, delete: true);
            await LoadAclAsync();
        });
    }

    // ---------- Backup-Jobs ----------

    private async Task LoadBackupJobsAsync()
    {
        var jobs = await Api.GetBackupJobsAsync();
        BackupJobs.Clear();
        foreach (var j in jobs) BackupJobs.Add(j);
    }

    [RelayCommand]
    private Task CreateBackupJobAsync() => RunAsync(async () =>
    {
        if (string.IsNullOrWhiteSpace(JobStorage)) throw new InvalidOperationException("Kein Backup-Speicher ausgewählt.");
        if (!JobAll && string.IsNullOrWhiteSpace(JobVmids)) throw new InvalidOperationException("Bitte VM-IDs angeben (z. B. 100,101) oder \"Alle\" wählen.");
        await Api.CreateBackupJobAsync(JobSchedule, JobStorage, JobVmids, JobAll, JobMode, JobComment);
        await LoadBackupJobsAsync();
        Session.StatusMessage = "Backup-Job angelegt.";
    });

    [RelayCommand]
    private async Task DeleteBackupJobAsync()
    {
        var job = SelectedBackupJob;
        if (job is null) return;
        if (!await Dialogs.ConfirmAsync("Backup-Job löschen", $"Job \"{job.Schedule} → {job.Storage}\" löschen?", "Löschen", true)) return;
        await RunAsync(async () =>
        {
            await Api.DeleteBackupJobAsync(job.Id);
            await LoadBackupJobsAsync();
        });
    }

    [RelayCommand]
    private async Task RunBackupJobAsync()
    {
        var job = SelectedBackupJob;
        if (job is null) return;
        // vzdump läuft je Node für die dort liegenden Gäste.
        var wanted = job.All == 1 ? null : (job.Vmid ?? string.Empty).Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToHashSet();
        foreach (var node in Session.Resources.Where(r => r.Type == "node" && r.Status == "online").Select(r => r.Node!))
        {
            string? vmids = null;
            if (wanted is not null)
            {
                var local = Session.Resources.Where(r => r.IsGuest && r.Node == node && wanted.Contains(r.Vmid.ToString()!)).Select(r => r.Vmid!.Value).ToList();
                if (local.Count == 0) continue;
                vmids = string.Join(',', local);
            }
            await Session.RunServerTaskAsync($"Backup-Job auf {node}", () => Api.RunBackupJobNowAsync(node, job, vmids));
        }
    }
}
