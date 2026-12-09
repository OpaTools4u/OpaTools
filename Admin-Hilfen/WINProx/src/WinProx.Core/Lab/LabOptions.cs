namespace WinProx.Core.Lab;

public enum LabNetworkMode
{
    /// <summary>Eigenes internes Netz mit Windows-NAT: feste IP, DHCP für Gäste durch Proxmox (dnsmasq), Internet über den PC.</summary>
    Nat,

    /// <summary>Externer vSwitch an der echten Netzwerkkarte: Server und Gäste hängen im Heimnetz wie echte Geräte.</summary>
    External,
}

/// <summary>Einstellungen für einen Proxmox-Testserver in Hyper-V.</summary>
public sealed class LabOptions
{
    public string VmName { get; set; } = "WinProx-PVE";
    public string Hostname { get; set; } = "pve-lab";
    public string Domain { get; set; } = "winprox.lan";
    public int CpuCount { get; set; } = 4;
    public int MemoryGb { get; set; } = 8;
    public int DiskGb { get; set; } = 128;
    public string BaseFolder { get; set; } = string.Empty;
    public string RootPassword { get; set; } = string.Empty;
    public string? SshPublicKey { get; set; }
    public LinuxLanguage Language { get; set; } = LinuxLanguage.German;

    /// <summary>Installationsquelle aus der Image-Bibliothek. null = aktuelles Debian-13-Cloud-Image (lädt bei Bedarf).</summary>
    public LocalImage? SourceImage { get; set; }

    /// <summary>Installation von Hand aus einer ISO (Proxmox-Installer o. Ä.) in der Hyper-V-Konsole.</summary>
    public bool IsManualIso => SourceImage?.Kind == ImageKind.InstallerIso;

    /// <summary>Die ISO ist der offizielle Proxmox-VE-Installer.</summary>
    public bool IsProxmoxIso => IsManualIso && LabSource.LooksLikeProxmoxIso(SourceImage!);

    public LabNetworkMode NetworkMode { get; set; } = LabNetworkMode.Nat;

    /// <summary>Die ersten drei Oktette des NAT-Netzes, z. B. "10.77.0". Windows ist .1, Proxmox .2, Gäste bekommen .100–.199.</summary>
    public string NatNetwork { get; set; } = "10.77.0";
    public string NatSwitchName { get; set; } = "WinProx-NAT";

    /// <summary>Name der physischen Netzwerkkarte für den externen vSwitch (falls noch keiner existiert).</summary>
    public string? ExternalAdapter { get; set; }
    public string ExternalSwitchName { get; set; } = "WinProx-Extern";

    public string Fqdn => $"{Hostname}.{Domain}";
    public string NatGateway => $"{NatNetwork}.1";
    public string NatServerIp => $"{NatNetwork}.2";
    public string NatPrefix => $"{NatNetwork}.0/24";
    public string SwitchName => NetworkMode == LabNetworkMode.Nat ? NatSwitchName : ExternalSwitchName;

    public string VmFolder => Path.Combine(BaseFolder, VmName);
    public string CacheFolder => Path.Combine(BaseFolder, "_cache");

    /// <summary>Prüft die Eingaben und liefert eine deutsche Fehlermeldung oder null.</summary>
    public string? Validate()
    {
        if (!System.Text.RegularExpressions.Regex.IsMatch(VmName, @"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,62}$")) return "Der VM-Name darf nur Buchstaben, Ziffern, Leerzeichen, Punkt, - und _ enthalten.";
        if (!System.Text.RegularExpressions.Regex.IsMatch(Hostname, @"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")) return "Der Hostname darf nur Kleinbuchstaben, Ziffern und - enthalten (z. B. pve-lab).";
        if (!System.Text.RegularExpressions.Regex.IsMatch(Domain, @"^[a-z0-9]([a-z0-9.-]{0,200}[a-z0-9])?$")) return "Die Domain ist ungültig (z. B. winprox.lan).";
        if (CpuCount < 2) return "Proxmox braucht mindestens 2 CPU-Kerne.";
        if (MemoryGb < 4) return "Proxmox braucht mindestens 4 GB RAM (empfohlen 8 GB oder mehr).";
        if (DiskGb < 32) return "Die Festplatte sollte mindestens 32 GB groß sein.";
        if (string.IsNullOrWhiteSpace(BaseFolder)) return "Bitte einen Ablageordner angeben.";
        if (SourceImage is not null && !SourceImage.Exists) return $"Die Image-Datei {SourceImage.Path} wurde nicht gefunden.";
        if (RootPassword.Length < 8) return "Das root-Passwort muss mindestens 8 Zeichen lang sein.";
        if (NetworkMode == LabNetworkMode.Nat)
        {
            var parts = NatNetwork.Split('.');
            if (parts.Length != 3 || parts.Any(p => !byte.TryParse(p, out _))) return "Das NAT-Netz muss aus drei Zahlen bestehen, z. B. 10.77.0.";
        }
        return null;
    }
}

/// <summary>Hilfen zur Auswahl der Installationsquelle.</summary>
public static class LabSource
{
    public static bool LooksLikeProxmoxIso(LocalImage image) =>
        image.Kind == ImageKind.InstallerIso &&
        (image.CatalogId == "proxmox-ve-iso" || Path.GetFileName(image.Path).Contains("proxmox-ve", StringComparison.OrdinalIgnoreCase));

    /// <summary>Kann das Image Quelle für den Proxmox-Testserver sein?</summary>
    public static bool IsUsable(LocalImage image) => image.Kind switch
    {
        ImageKind.CloudImage => image.CanHostProxmox,
        ImageKind.Disk => true,
        ImageKind.InstallerIso => true,
        _ => false,
    };
}
