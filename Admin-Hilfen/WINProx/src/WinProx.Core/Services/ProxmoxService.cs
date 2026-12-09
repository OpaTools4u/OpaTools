using System.Text.Json;
using System.Text.Json.Nodes;
using WinProx.Core.Api;
using WinProx.Core.Models;
using TaskStatus = WinProx.Core.Models.TaskStatus;

namespace WinProx.Core.Services;

/// <summary>
/// Typisierte Proxmox-Operationen. Jede Methode ruft genau einen API-Endpunkt auf;
/// die eigentliche Arbeit (Download, Backup, Start …) erledigt der Proxmox-Server selbst.
/// Methoden, die einen Server-Task starten, geben die UPID zurück.
/// </summary>
public sealed class ProxmoxService(PveClient client)
{
    public PveClient Client { get; } = client;

    private static string E(string s) => Uri.EscapeDataString(s);
    private static string? Upid(JsonNode? n) => n?.GetValueKind() == JsonValueKind.String ? n.GetValue<string>() : n?.ToJsonString();

    // ---------- Cluster / Datacenter ----------

    public Task<PveVersion> GetVersionAsync(CancellationToken ct = default) => Client.GetAsync<PveVersion>("version", ct: ct);

    public Task<List<ClusterResource>> GetResourcesAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<ClusterResource>>("cluster/resources", ct: ct);

    public Task<List<ClusterStatusEntry>> GetClusterStatusAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<ClusterStatusEntry>>("cluster/status", ct: ct);

    public async Task<int> GetNextVmidAsync(CancellationToken ct = default)
    {
        var n = await Client.GetAsync("cluster/nextid", ct: ct);
        return int.Parse(n!.ToString());
    }

    public Task<List<PveTask>> GetClusterTasksAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<PveTask>>("cluster/tasks", ct: ct);

    // ---------- Nodes ----------

    public Task<NodeStatus> GetNodeStatusAsync(string node, CancellationToken ct = default) =>
        Client.GetAsync<NodeStatus>($"nodes/{E(node)}/status", ct: ct);

    /// <summary>command: reboot | shutdown</summary>
    public Task NodePowerAsync(string node, string command, CancellationToken ct = default) =>
        Client.PostAsync($"nodes/{E(node)}/status", new Dictionary<string, object?> { ["command"] = command }, ct);

    public Task<List<RrdPoint>> GetNodeRrdAsync(string node, string timeframe = "hour", CancellationToken ct = default) =>
        Client.GetAsync<List<RrdPoint>>($"nodes/{E(node)}/rrddata", new Dictionary<string, object?> { ["timeframe"] = timeframe, ["cf"] = "AVERAGE" }, ct);

    public async Task<string> GetNodeSyslogAsync(string node, int limit = 500, CancellationToken ct = default)
    {
        var lines = await Client.GetAsync<List<TaskLogLine>>($"nodes/{E(node)}/syslog", new Dictionary<string, object?> { ["limit"] = limit }, ct);
        return string.Join(Environment.NewLine, lines.Select(l => l.T));
    }

    /// <summary>Paket-Updates auf dem Server prüfen (apt update läuft auf dem Node).</summary>
    public async Task<string?> RefreshAptAsync(string node, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/apt/update", ct: ct));

    public async Task<List<JsonObject>> GetAptUpdatesAsync(string node, CancellationToken ct = default)
    {
        var n = await Client.GetAsync($"nodes/{E(node)}/apt/update", ct: ct);
        return n?.AsArray().OfType<JsonObject>().ToList() ?? [];
    }

    // ---------- Gäste (QEMU-VMs und LXC-Container) ----------

    /// <summary>type: qemu | lxc; action: start | stop | shutdown | reboot | suspend | resume | reset</summary>
    public async Task<string?> GuestActionAsync(string node, string type, int vmid, string action, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/{type}/{vmid}/status/{action}", ct: ct));

    public async Task<JsonObject> GetGuestConfigAsync(string node, string type, int vmid, CancellationToken ct = default) =>
        (await Client.GetAsync($"nodes/{E(node)}/{type}/{vmid}/config", ct: ct))?.AsObject() ?? [];

    public Task UpdateGuestConfigAsync(string node, string type, int vmid, IDictionary<string, object?> values, CancellationToken ct = default) =>
        type == "qemu"
            ? Client.PostAsync($"nodes/{E(node)}/qemu/{vmid}/config", values, ct)
            : Client.PutAsync($"nodes/{E(node)}/lxc/{vmid}/config", values, ct);

    public async Task<string?> DeleteGuestAsync(string node, string type, int vmid, bool purge = true, CancellationToken ct = default) =>
        Upid(await Client.DeleteAsync($"nodes/{E(node)}/{type}/{vmid}", new Dictionary<string, object?> { ["purge"] = purge, ["destroy-unreferenced-disks"] = true }, ct));

    public async Task<string?> CloneGuestAsync(string node, string type, int vmid, int newId, string? name, bool full, string? targetStorage = null, CancellationToken ct = default)
    {
        var form = new Dictionary<string, object?> { ["newid"] = newId, ["full"] = full, ["storage"] = targetStorage };
        form[type == "qemu" ? "name" : "hostname"] = name;
        return Upid(await Client.PostAsync($"nodes/{E(node)}/{type}/{vmid}/clone", form, ct));
    }

    public async Task<string?> MigrateGuestAsync(string node, string type, int vmid, string target, bool online, CancellationToken ct = default)
    {
        var form = new Dictionary<string, object?> { ["target"] = target };
        if (type == "qemu") form["online"] = online; else form["restart"] = online;
        return Upid(await Client.PostAsync($"nodes/{E(node)}/{type}/{vmid}/migrate", form, ct));
    }

    public Task ConvertToTemplateAsync(string node, string type, int vmid, CancellationToken ct = default) =>
        Client.PostAsync($"nodes/{E(node)}/{type}/{vmid}/template", ct: ct);

    public Task<List<RrdPoint>> GetGuestRrdAsync(string node, string type, int vmid, string timeframe = "hour", CancellationToken ct = default) =>
        Client.GetAsync<List<RrdPoint>>($"nodes/{E(node)}/{type}/{vmid}/rrddata", new Dictionary<string, object?> { ["timeframe"] = timeframe, ["cf"] = "AVERAGE" }, ct);

    /// <summary>Legt eine neue QEMU-VM auf dem Server an.</summary>
    public async Task<string?> CreateVmAsync(string node, CreateVmRequest r, CancellationToken ct = default)
    {
        var form = new Dictionary<string, object?>
        {
            ["vmid"] = r.Vmid,
            ["name"] = r.Name,
            ["memory"] = r.MemoryMb,
            ["cores"] = r.Cores,
            ["sockets"] = 1,
            ["cpu"] = r.CpuType,
            ["ostype"] = r.OsType,
            ["scsihw"] = "virtio-scsi-single",
            ["scsi0"] = $"{r.DiskStorage}:{r.DiskGb},iothread=1",
            ["net0"] = $"virtio,bridge={r.Bridge}" + (r.VlanTag is > 0 ? $",tag={r.VlanTag}" : string.Empty),
            ["boot"] = "order=scsi0;ide2;net0",
            ["agent"] = r.QemuAgent ? "1" : null,
            ["onboot"] = r.StartOnBoot,
            ["start"] = r.StartAfterCreate,
        };
        form["ide2"] = string.IsNullOrWhiteSpace(r.IsoVolid) ? "none,media=cdrom" : $"{r.IsoVolid},media=cdrom";
        if (r.Uefi)
        {
            form["bios"] = "ovmf";
            form["machine"] = "q35";
            form["efidisk0"] = $"{r.DiskStorage}:1,efitype=4m,pre-enrolled-keys=1";
        }
        if (r.OsType.StartsWith("win", StringComparison.OrdinalIgnoreCase) && r.Uefi)
            form["tpmstate0"] = $"{r.DiskStorage}:1,version=v2.0";
        return Upid(await Client.PostAsync($"nodes/{E(node)}/qemu", form, ct));
    }

    /// <summary>Legt einen neuen LXC-Container auf dem Server an.</summary>
    public async Task<string?> CreateContainerAsync(string node, CreateCtRequest r, CancellationToken ct = default)
    {
        var net = $"name=eth0,bridge={r.Bridge}," + (string.IsNullOrWhiteSpace(r.IpCidr) || r.IpCidr == "dhcp" ? "ip=dhcp" : $"ip={r.IpCidr}")
                  + (string.IsNullOrWhiteSpace(r.Gateway) ? string.Empty : $",gw={r.Gateway}")
                  + (r.VlanTag is > 0 ? $",tag={r.VlanTag}" : string.Empty);
        var form = new Dictionary<string, object?>
        {
            ["vmid"] = r.Vmid,
            ["hostname"] = r.Hostname,
            ["ostemplate"] = r.TemplateVolid,
            ["password"] = r.Password,
            ["ssh-public-keys"] = r.SshPublicKey,
            ["memory"] = r.MemoryMb,
            ["swap"] = r.SwapMb,
            ["cores"] = r.Cores,
            ["rootfs"] = $"{r.RootStorage}:{r.DiskGb}",
            ["net0"] = net,
            ["unprivileged"] = r.Unprivileged,
            ["features"] = r.Nesting ? "nesting=1" : null,
            ["onboot"] = r.StartOnBoot,
            ["start"] = r.StartAfterCreate,
        };
        return Upid(await Client.PostAsync($"nodes/{E(node)}/lxc", form, ct));
    }

    // ---------- Snapshots ----------

    public Task<List<Snapshot>> GetSnapshotsAsync(string node, string type, int vmid, CancellationToken ct = default) =>
        Client.GetAsync<List<Snapshot>>($"nodes/{E(node)}/{type}/{vmid}/snapshot", ct: ct);

    public async Task<string?> CreateSnapshotAsync(string node, string type, int vmid, string name, string? description, bool includeRam, CancellationToken ct = default)
    {
        var form = new Dictionary<string, object?> { ["snapname"] = name, ["description"] = description };
        if (type == "qemu") form["vmstate"] = includeRam;
        return Upid(await Client.PostAsync($"nodes/{E(node)}/{type}/{vmid}/snapshot", form, ct));
    }

    public async Task<string?> RollbackSnapshotAsync(string node, string type, int vmid, string name, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/{type}/{vmid}/snapshot/{E(name)}/rollback", ct: ct));

    public async Task<string?> DeleteSnapshotAsync(string node, string type, int vmid, string name, CancellationToken ct = default) =>
        Upid(await Client.DeleteAsync($"nodes/{E(node)}/{type}/{vmid}/snapshot/{E(name)}", ct: ct));

    // ---------- Backups ----------

    /// <summary>Startet vzdump auf dem Node. mode: snapshot | suspend | stop</summary>
    public async Task<string?> BackupNowAsync(string node, int vmid, string storage, string mode = "snapshot", string compress = "zstd", string? notes = null, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/vzdump", new Dictionary<string, object?>
        {
            ["vmid"] = vmid,
            ["storage"] = storage,
            ["mode"] = mode,
            ["compress"] = compress,
            ["notes-template"] = notes,
        }, ct));

    /// <summary>Stellt ein Backup wieder her (überschreibt die Gast-ID, wenn force=true).</summary>
    public async Task<string?> RestoreBackupAsync(string node, string type, int vmid, string archiveVolid, string targetStorage, bool force, CancellationToken ct = default)
    {
        var form = new Dictionary<string, object?> { ["vmid"] = vmid, ["storage"] = targetStorage, ["force"] = force };
        if (type == "qemu") form["archive"] = archiveVolid;
        else { form["ostemplate"] = archiveVolid; form["restore"] = true; }
        return Upid(await Client.PostAsync($"nodes/{E(node)}/{type}", form, ct));
    }

    public Task<List<BackupJob>> GetBackupJobsAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<BackupJob>>("cluster/backup", ct: ct);

    public Task CreateBackupJobAsync(string schedule, string storage, string? vmids, bool all, string mode, string? comment, CancellationToken ct = default) =>
        Client.PostAsync("cluster/backup", new Dictionary<string, object?>
        {
            ["schedule"] = schedule,
            ["storage"] = storage,
            ["vmid"] = all ? null : vmids,
            ["all"] = all,
            ["mode"] = mode,
            ["compress"] = "zstd",
            ["enabled"] = true,
            ["comment"] = comment,
        }, ct);

    public Task DeleteBackupJobAsync(string id, CancellationToken ct = default) =>
        Client.DeleteAsync($"cluster/backup/{E(id)}", ct: ct);

    /// <summary>Führt einen Backup-Job sofort auf einem Node aus. vmids: nur die Gäste dieses Nodes (bei all=0).</summary>
    public async Task<string?> RunBackupJobNowAsync(string node, BackupJob job, string? vmids = null, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/vzdump", new Dictionary<string, object?>
        {
            ["vmid"] = job.All == 1 ? null : vmids ?? job.Vmid,
            ["all"] = job.All == 1,
            ["storage"] = job.Storage,
            ["mode"] = job.Mode ?? "snapshot",
            ["compress"] = "zstd",
        }, ct));

    // ---------- Storage ----------

    public Task<List<StorageStatus>> GetNodeStoragesAsync(string node, string? content = null, CancellationToken ct = default) =>
        Client.GetAsync<List<StorageStatus>>($"nodes/{E(node)}/storage", new Dictionary<string, object?> { ["content"] = content }, ct);

    public Task<List<StorageContentItem>> GetStorageContentAsync(string node, string storage, string? content = null, int? vmid = null, CancellationToken ct = default) =>
        Client.GetAsync<List<StorageContentItem>>($"nodes/{E(node)}/storage/{E(storage)}/content",
            new Dictionary<string, object?> { ["content"] = content, ["vmid"] = vmid }, ct);

    public async Task<string?> DeleteVolumeAsync(string node, string storage, string volid, CancellationToken ct = default) =>
        Upid(await Client.DeleteAsync($"nodes/{E(node)}/storage/{E(storage)}/content/{E(volid)}", ct: ct));

    /// <summary>Fragt Dateiname/Größe einer URL ab – der Server macht den Request, nicht Windows.</summary>
    public Task<UrlMetadata> QueryUrlMetadataAsync(string node, string url, bool verifyCertificates = true, CancellationToken ct = default) =>
        Client.GetAsync<UrlMetadata>($"nodes/{E(node)}/query-url-metadata",
            new Dictionary<string, object?> { ["url"] = url, ["verify-certificates"] = verifyCertificates }, ct);

    /// <summary>
    /// Lässt den Proxmox-Server eine Datei (ISO, CT-Template, Import-Image) direkt aus dem Internet laden.
    /// Die Datei läuft nicht über den Windows-PC. content: iso | vztmpl | import
    /// </summary>
    public async Task<string?> DownloadUrlToStorageAsync(string node, string storage, string url, string filename, string content = "iso",
        string? checksum = null, string? checksumAlgorithm = null, bool verifyCertificates = true, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/storage/{E(storage)}/download-url", new Dictionary<string, object?>
        {
            ["url"] = url,
            ["filename"] = filename,
            ["content"] = content,
            ["checksum"] = string.IsNullOrWhiteSpace(checksum) ? null : checksum.Trim(),
            ["checksum-algorithm"] = string.IsNullOrWhiteSpace(checksum) ? null : checksumAlgorithm,
            ["verify-certificates"] = verifyCertificates,
        }, ct));

    /// <summary>Liste der offiziellen LXC-Vorlagen (pveam).</summary>
    public Task<List<ApplianceTemplate>> GetApplianceTemplatesAsync(string node, CancellationToken ct = default) =>
        Client.GetAsync<List<ApplianceTemplate>>($"nodes/{E(node)}/aplinfo", ct: ct);

    /// <summary>Lädt eine offizielle LXC-Vorlage direkt auf den Server.</summary>
    public async Task<string?> DownloadApplianceTemplateAsync(string node, string storage, string template, CancellationToken ct = default) =>
        Upid(await Client.PostAsync($"nodes/{E(node)}/aplinfo", new Dictionary<string, object?> { ["storage"] = storage, ["template"] = template }, ct));

    // ---------- Netzwerk ----------

    public Task<List<NetworkInterface>> GetNetworkAsync(string node, CancellationToken ct = default) =>
        Client.GetAsync<List<NetworkInterface>>($"nodes/{E(node)}/network", ct: ct);

    public Task CreateBridgeAsync(string node, string iface, string? ports, string? cidr, string? gateway, bool vlanAware, string? comment, CancellationToken ct = default) =>
        Client.PostAsync($"nodes/{E(node)}/network", new Dictionary<string, object?>
        {
            ["iface"] = iface,
            ["type"] = "bridge",
            ["bridge_ports"] = ports,
            ["cidr"] = cidr,
            ["gateway"] = gateway,
            ["bridge_vlan_aware"] = vlanAware ? true : null,
            ["autostart"] = true,
            ["comments"] = comment,
        }, ct);

    public Task DeleteNetworkInterfaceAsync(string node, string iface, CancellationToken ct = default) =>
        Client.DeleteAsync($"nodes/{E(node)}/network/{E(iface)}", ct: ct);

    /// <summary>Übernimmt ausstehende Netzwerkänderungen (ifreload auf dem Server).</summary>
    public async Task<string?> ApplyNetworkAsync(string node, CancellationToken ct = default) =>
        Upid(await Client.PutAsync($"nodes/{E(node)}/network", ct: ct));

    public Task RevertNetworkAsync(string node, CancellationToken ct = default) =>
        Client.DeleteAsync($"nodes/{E(node)}/network", ct: ct);

    // ---------- Tasks ----------

    public Task<TaskStatus> GetTaskStatusAsync(string node, string upid, CancellationToken ct = default) =>
        Client.GetAsync<TaskStatus>($"nodes/{E(node)}/tasks/{E(upid)}/status", ct: ct);

    public async Task<string> GetTaskLogAsync(string node, string upid, CancellationToken ct = default)
    {
        var lines = await Client.GetAsync<List<TaskLogLine>>($"nodes/{E(node)}/tasks/{E(upid)}/log", new Dictionary<string, object?> { ["limit"] = 5000 }, ct);
        return string.Join(Environment.NewLine, lines.Select(l => l.T));
    }

    public Task StopTaskAsync(string node, string upid, CancellationToken ct = default) =>
        Client.DeleteAsync($"nodes/{E(node)}/tasks/{E(upid)}", ct: ct);

    /// <summary>Wartet, bis ein Task auf dem Server fertig ist, und liefert den Exit-Status.</summary>
    public async Task<string> WaitForTaskAsync(string upid, TimeSpan? pollInterval = null, CancellationToken ct = default)
    {
        var node = NodeFromUpid(upid);
        while (true)
        {
            var st = await GetTaskStatusAsync(node, upid, ct);
            if (!st.IsRunning) return st.Exitstatus ?? "unbekannt";
            await Task.Delay(pollInterval ?? TimeSpan.FromSeconds(1.5), ct);
        }
    }

    /// <summary>UPID-Format: UPID:node:pid:pstart:starttime:type:id:user:</summary>
    public static string NodeFromUpid(string upid) => upid.Split(':') is { Length: > 2 } p ? p[1] : string.Empty;

    // ---------- Benutzer & Rechte ----------

    public Task<List<PveUser>> GetUsersAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<PveUser>>("access/users", new Dictionary<string, object?> { ["full"] = true }, ct);

    public Task CreateUserAsync(string userid, string? password, string? email, string? comment, string? groups, CancellationToken ct = default) =>
        Client.PostAsync("access/users", new Dictionary<string, object?>
        {
            ["userid"] = userid,
            ["password"] = password,
            ["email"] = email,
            ["comment"] = comment,
            ["groups"] = groups,
            ["enable"] = true,
        }, ct);

    public Task SetUserEnabledAsync(string userid, bool enabled, CancellationToken ct = default) =>
        Client.PutAsync($"access/users/{E(userid)}", new Dictionary<string, object?> { ["enable"] = enabled }, ct);

    public Task DeleteUserAsync(string userid, CancellationToken ct = default) =>
        Client.DeleteAsync($"access/users/{E(userid)}", ct: ct);

    public Task ChangePasswordAsync(string userid, string password, CancellationToken ct = default) =>
        Client.PutAsync("access/password", new Dictionary<string, object?> { ["userid"] = userid, ["password"] = password }, ct);

    public Task<List<PveAcl>> GetAclAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<PveAcl>>("access/acl", ct: ct);

    public Task<List<PveRole>> GetRolesAsync(CancellationToken ct = default) =>
        Client.GetAsync<List<PveRole>>("access/roles", ct: ct);

    public Task SetAclAsync(string path, string roles, string? users, string? groups, bool propagate, bool delete = false, CancellationToken ct = default) =>
        Client.PutAsync("access/acl", new Dictionary<string, object?>
        {
            ["path"] = path,
            ["roles"] = roles,
            ["users"] = users,
            ["groups"] = groups,
            ["propagate"] = propagate,
            ["delete"] = delete ? true : null,
        }, ct);
}

public sealed class CreateVmRequest
{
    public int Vmid { get; set; }
    public string Name { get; set; } = string.Empty;
    public int MemoryMb { get; set; } = 2048;
    public int Cores { get; set; } = 2;
    public string CpuType { get; set; } = "x86-64-v2-AES";
    public string OsType { get; set; } = "l26";
    public string DiskStorage { get; set; } = "local-lvm";
    public int DiskGb { get; set; } = 32;
    public string? IsoVolid { get; set; }
    public string Bridge { get; set; } = "vmbr0";
    public int? VlanTag { get; set; }
    public bool Uefi { get; set; }
    public bool QemuAgent { get; set; } = true;
    public bool StartOnBoot { get; set; }
    public bool StartAfterCreate { get; set; }
}

public sealed class CreateCtRequest
{
    public int Vmid { get; set; }
    public string Hostname { get; set; } = string.Empty;
    public string TemplateVolid { get; set; } = string.Empty;
    public string? Password { get; set; }
    public string? SshPublicKey { get; set; }
    public int MemoryMb { get; set; } = 1024;
    public int SwapMb { get; set; } = 512;
    public int Cores { get; set; } = 1;
    public string RootStorage { get; set; } = "local-lvm";
    public int DiskGb { get; set; } = 8;
    public string Bridge { get; set; } = "vmbr0";
    public string? IpCidr { get; set; } = "dhcp";
    public string? Gateway { get; set; }
    public int? VlanTag { get; set; }
    public bool Unprivileged { get; set; } = true;
    public bool Nesting { get; set; } = true;
    public bool StartOnBoot { get; set; }
    public bool StartAfterCreate { get; set; } = true;
}
