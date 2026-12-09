using System.Text.Json.Serialization;

namespace WinProx.Core.Models;

/// <summary>Eintrag aus /cluster/resources (Node, VM, Container, Storage, Pool).</summary>
public sealed class ClusterResource
{
    public string Id { get; set; } = string.Empty;
    public string Type { get; set; } = string.Empty;   // node | qemu | lxc | storage | pool | sdn
    public string? Node { get; set; }
    public int? Vmid { get; set; }
    public string? Name { get; set; }
    public string? Status { get; set; }
    public double? Cpu { get; set; }
    public double? Maxcpu { get; set; }
    public long? Mem { get; set; }
    public long? Maxmem { get; set; }
    public long? Disk { get; set; }
    public long? Maxdisk { get; set; }
    public long? Uptime { get; set; }
    public int? Template { get; set; }
    public string? Storage { get; set; }
    public string? Content { get; set; }
    public string? Plugintype { get; set; }
    public string? Pool { get; set; }
    public string? Tags { get; set; }
    public string? Lock { get; set; }
    public int? Shared { get; set; }

    public bool IsGuest => Type is "qemu" or "lxc";
    public bool IsTemplate => Template == 1;
}

public sealed class PveVersion
{
    public string Version { get; set; } = string.Empty;
    public string Release { get; set; } = string.Empty;
    public string Repoid { get; set; } = string.Empty;
}

public sealed class NodeStatus
{
    public double Cpu { get; set; }
    public NodeMemory? Memory { get; set; }
    public NodeMemory? Rootfs { get; set; }
    public NodeMemory? Swap { get; set; }
    public long Uptime { get; set; }
    public string[]? Loadavg { get; set; }
    public string? Pveversion { get; set; }
    public string? Kversion { get; set; }
    public NodeCpuInfo? Cpuinfo { get; set; }
}

public sealed class NodeMemory
{
    public long Total { get; set; }
    public long Used { get; set; }
    public long Free { get; set; }
}

public sealed class NodeCpuInfo
{
    public string? Model { get; set; }
    public int Cpus { get; set; }
    public int Sockets { get; set; }
}

public sealed class StorageStatus
{
    public string Storage { get; set; } = string.Empty;
    public string? Type { get; set; }
    public string? Content { get; set; }
    public long Total { get; set; }
    public long Used { get; set; }
    public long Avail { get; set; }
    public int Active { get; set; }
    public int Enabled { get; set; }
    public int Shared { get; set; }

    public string UsageText => Format.Usage(Used, Total);

    public bool Supports(string content) =>
        Content?.Split(',', StringSplitOptions.TrimEntries).Contains(content) == true;
}

public sealed class StorageContentItem
{
    public string Volid { get; set; } = string.Empty;
    public string? Format { get; set; }
    public string? Content { get; set; }
    public long Size { get; set; }
    public int? Vmid { get; set; }
    public long? Ctime { get; set; }
    public string? Notes { get; set; }
    public int? Protected { get; set; }

    public string SizeText => WinProx.Core.Format.Bytes(Size);
    public string FileName => Volid.Contains('/') ? Volid[(Volid.LastIndexOf('/') + 1)..] : Volid;
    public DateTime? Created => Ctime is null ? null : DateTimeOffset.FromUnixTimeSeconds(Ctime.Value).LocalDateTime;
}

public sealed class Snapshot
{
    public string Name { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string? Parent { get; set; }
    public long? Snaptime { get; set; }
    public int? Vmstate { get; set; }

    public bool IsCurrent => Name == "current";
    public DateTime? Created => Snaptime is null ? null : DateTimeOffset.FromUnixTimeSeconds(Snaptime.Value).LocalDateTime;
}

public sealed class PveTask
{
    public string Upid { get; set; } = string.Empty;
    public string? Node { get; set; }
    public string? Type { get; set; }
    public string? Id { get; set; }
    public string? User { get; set; }
    public string? Status { get; set; }
    public long Starttime { get; set; }
    public long? Endtime { get; set; }

    public bool IsRunning => Endtime is null && string.IsNullOrEmpty(Status);
    public bool IsOk => Status == "OK";
    public DateTime Started => DateTimeOffset.FromUnixTimeSeconds(Starttime).LocalDateTime;
    public string StatusText => IsRunning ? "läuft…" : Status ?? string.Empty;
    public string Description => string.IsNullOrEmpty(Id) ? Type ?? string.Empty : $"{Type} {Id}";
}

public sealed class TaskStatus
{
    public string Status { get; set; } = string.Empty;       // running | stopped
    public string? Exitstatus { get; set; }
    public string? Type { get; set; }
    public string? Upid { get; set; }
    public bool IsRunning => Status == "running";
}

public sealed class TaskLogLine
{
    [JsonPropertyName("n")] public int N { get; set; }
    [JsonPropertyName("t")] public string T { get; set; } = string.Empty;
}

public sealed class NetworkInterface
{
    public string Iface { get; set; } = string.Empty;
    public string? Type { get; set; }
    public int? Active { get; set; }
    public int? Autostart { get; set; }
    public string? Cidr { get; set; }
    public string? Address { get; set; }
    public string? Gateway { get; set; }
    [JsonPropertyName("bridge_ports")] public string? BridgePorts { get; set; }
    [JsonPropertyName("bridge_vlan_aware")] public int? BridgeVlanAware { get; set; }
    public string? Comments { get; set; }
    public string? Method { get; set; }
}

public sealed class PveUser
{
    public string Userid { get; set; } = string.Empty;
    public string? Firstname { get; set; }
    public string? Lastname { get; set; }
    public string? Email { get; set; }
    public string? Comment { get; set; }
    public int? Enable { get; set; }
    public long? Expire { get; set; }
    public System.Text.Json.JsonElement? Groups { get; set; }

    public bool Enabled => Enable != 0;
    public string GroupsText => Groups is { } g
        ? g.ValueKind == System.Text.Json.JsonValueKind.Array ? string.Join(", ", g.EnumerateArray().Select(x => x.ToString())) : g.ToString()
        : string.Empty;
}

public sealed class PveAcl
{
    public string Path { get; set; } = string.Empty;
    public string Type { get; set; } = string.Empty;
    public string Ugid { get; set; } = string.Empty;
    public string Roleid { get; set; } = string.Empty;
    public int Propagate { get; set; }
}

public sealed class PveRole
{
    public string Roleid { get; set; } = string.Empty;
    public string? Privs { get; set; }
    public int? Special { get; set; }
}

public sealed class ClusterStatusEntry
{
    public string Id { get; set; } = string.Empty;
    public string Type { get; set; } = string.Empty; // cluster | node
    public string? Name { get; set; }
    public string? Ip { get; set; }
    public int? Online { get; set; }
    public int? Local { get; set; }
    public int? Nodes { get; set; }
    public int? Quorate { get; set; }
    public int? Version { get; set; }
}

public sealed class BackupJob
{
    public string Id { get; set; } = string.Empty;
    public string? Schedule { get; set; }
    public string? Storage { get; set; }
    public string? Vmid { get; set; }
    public int? All { get; set; }
    public string? Mode { get; set; }
    public int? Enabled { get; set; }
    public string? Comment { get; set; }
    [JsonPropertyName("next-run")] public long? NextRun { get; set; }

    public string Target => All == 1 ? "alle" : Vmid ?? string.Empty;
}

public sealed class ApplianceTemplate
{
    public string Template { get; set; } = string.Empty;
    public string? Package { get; set; }
    public string? Os { get; set; }
    public string? Version { get; set; }
    public string? Section { get; set; }
    public string? Headline { get; set; }
}

public sealed class RrdPoint
{
    public long Time { get; set; }
    public double? Cpu { get; set; }
    public double? Mem { get; set; }
    public double? Maxmem { get; set; }
    public double? Memused { get; set; }
    public double? Memtotal { get; set; }
    public double? Netin { get; set; }
    public double? Netout { get; set; }
    public double? Diskread { get; set; }
    public double? Diskwrite { get; set; }
}

public sealed class UrlMetadata
{
    public string? Filename { get; set; }
    public long? Size { get; set; }
    public string? Mimetype { get; set; }
}
