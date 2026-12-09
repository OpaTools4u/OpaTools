using System.Text;

namespace WinProx.Core.Lab;

/// <summary>
/// Erzeugt die Cloud-Init-Konfiguration, die aus einem minimalen Debian-13-Cloud-Image
/// einen vollwertigen Proxmox-VE-9-Server macht – nach der offiziellen Anleitung
/// „Install Proxmox VE on Debian 13 Trixie“. Alles läuft im Server selbst.
/// </summary>
public static class CloudInitBuilder
{
    public const string InstallLog = PveInstallScripts.InstallLog;
    public const string DoneMarker = PveInstallScripts.DoneMarker;

    public static Dictionary<string, string> Build(LabOptions o, string? passwordHash = null)
    {
        passwordHash ??= Sha512Crypt.Hash(o.RootPassword);
        return new Dictionary<string, string>
        {
            ["meta-data"] = $"instance-id: winprox-{o.Hostname}-{DateTime.UtcNow:yyyyMMddHHmmss}\nlocal-hostname: {o.Hostname}\n",
            ["user-data"] = UserData(o, passwordHash),
            ["network-config"] = NetworkConfig(o),
        };
    }

    public static string NetworkConfig(LabOptions o)
    {
        var sb = new StringBuilder();
        sb.Append("version: 2\nethernets:\n  lan:\n    match:\n      driver: hv_netvsc\n");
        if (o.NetworkMode == LabNetworkMode.Nat)
        {
            sb.Append($"    dhcp4: false\n    addresses: [{o.NatServerIp}/24]\n");
            sb.Append($"    routes:\n      - to: default\n        via: {o.NatGateway}\n");
            sb.Append("    nameservers:\n      addresses: [1.1.1.1, 9.9.9.9]\n");
        }
        else
        {
            sb.Append("    dhcp4: true\n");
        }
        return sb.ToString();
    }

    /// <summary>Variablen für die Installationsskripte im Server.</summary>
    public static PveInstallEnv Env(LabOptions o) =>
        new(o.NetworkMode == LabNetworkMode.Nat ? PveInstallMode.Nat : PveInstallMode.External, o.Hostname, o.Domain, GuestDhcp: o.NetworkMode == LabNetworkMode.Nat) { Language = o.Language };

    public static string UserData(LabOptions o, string passwordHash)
    {
        var sb = new StringBuilder();
        sb.Append("#cloud-config\n");
        sb.Append($"hostname: {o.Hostname}\n");
        sb.Append($"fqdn: {o.Fqdn}\n");
        sb.Append("manage_etc_hosts: false\n");
        sb.Append("preserve_hostname: false\n");
        sb.Append("disable_root: false\n");
        sb.Append("ssh_pwauth: true\n");
        sb.Append("timezone: Europe/Berlin\n");
        sb.Append("chpasswd:\n  expire: false\n  users:\n    - name: root\n");
        sb.Append($"      password: \"{passwordHash}\"\n      type: hash\n");
        if (!string.IsNullOrWhiteSpace(o.SshPublicKey))
            sb.Append($"ssh_authorized_keys:\n  - \"{o.SshPublicKey.Trim().Replace("\"", "")}\"\n");
        sb.Append("package_update: true\n");
        sb.Append("packages:\n  - hyperv-daemons\n  - wget\n  - ca-certificates\n  - locales\n  - console-setup\n");
        sb.Append("write_files:\n");
        AppendFile(sb, "/etc/ssh/sshd_config.d/10-winprox.conf", "0644", "PermitRootLogin yes\nPasswordAuthentication yes\nKbdInteractiveAuthentication yes\n");
        foreach (var (path, mode, content) in PveInstallScripts.Files(Env(o)))
            AppendFile(sb, path, mode, content);
        AppendFile(sb, LinuxLanguage.ScriptPath, "0755", LinuxLanguage.Script);
        sb.Append("runcmd:\n");
        sb.Append($"  - [{LinuxLanguage.ScriptPath}, {o.Language.Locale}, {o.Language.KeyboardLayout}]\n");
        sb.Append("  - [systemctl, restart, ssh]\n");
        sb.Append("  - [systemctl, daemon-reload]\n");
        sb.Append($"  - [{PveInstallScripts.Stage1Path}]\n");
        return sb.ToString();
    }

    internal static void AppendFile(StringBuilder sb, string path, string permissions, string content)
    {
        sb.Append($"  - path: {path}\n    permissions: '{permissions}'\n    owner: root:root\n    content: |\n");
        foreach (var line in content.Replace("\r\n", "\n").TrimEnd('\n').Split('\n'))
            sb.Append(line.Length == 0 ? "\n" : $"      {line}\n");
    }
}

/// <summary>Einstellungen für eine eigene Linux-VM aus einem Cloud-Image.</summary>
public sealed class GuestCloudOptions
{
    public string Hostname { get; set; } = "linux-vm";
    public string UserName { get; set; } = "admin";
    public string Password { get; set; } = string.Empty;
    public LinuxLanguage Language { get; set; } = LinuxLanguage.German;
    public string? SshPublicKey { get; set; }

    /// <summary>Feste Adresse (nur im WinProx-NAT-Netz); null = DHCP.</summary>
    public string? StaticIp { get; set; }
    public string? Gateway { get; set; }

    public string? Validate()
    {
        if (!System.Text.RegularExpressions.Regex.IsMatch(Hostname, @"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")) return "Der Hostname darf nur Kleinbuchstaben, Ziffern und - enthalten.";
        if (!System.Text.RegularExpressions.Regex.IsMatch(UserName, @"^[a-z_][a-z0-9_-]{0,31}$") || UserName == "root") return "Der Benutzername muss klein geschrieben sein (z. B. admin) und darf nicht root sein.";
        if (Password.Length < 6) return "Das Passwort muss mindestens 6 Zeichen lang sein.";
        if (StaticIp is not null && !System.Net.IPAddress.TryParse(StaticIp, out _)) return "Die feste IP-Adresse ist ungültig.";
        return null;
    }
}

/// <summary>Cloud-Init für eigene Linux-VMs (Benutzer mit sudo, SSH, Hyper-V-Integration).</summary>
public static class GuestCloudInit
{
    public static Dictionary<string, string> Build(GuestCloudOptions o, string? passwordHash = null)
    {
        passwordHash ??= Sha512Crypt.Hash(o.Password);
        var user = new StringBuilder();
        user.Append("#cloud-config\n");
        user.Append($"hostname: {o.Hostname}\n");
        user.Append("manage_etc_hosts: true\n");
        user.Append("ssh_pwauth: true\n");
        user.Append("timezone: Europe/Berlin\n");
        user.Append("users:\n");
        user.Append($"  - name: {o.UserName}\n");
        user.Append("    groups: [sudo, adm]\n");
        user.Append("    shell: /bin/bash\n");
        user.Append("    sudo: \"ALL=(ALL) ALL\"\n");
        user.Append("    lock_passwd: false\n");
        user.Append($"    passwd: \"{passwordHash}\"\n");
        if (!string.IsNullOrWhiteSpace(o.SshPublicKey))
            user.Append($"    ssh_authorized_keys:\n      - \"{o.SshPublicKey.Trim().Replace("\"", "")}\"\n");
        user.Append("package_update: true\n");
        user.Append("packages:\n  - hyperv-daemons\n  - locales\n  - console-setup\n");
        user.Append("write_files:\n");
        // Gleicher GRUB-Fix wie beim Proxmox-Server: spätere GRUB-Updates sollen nicht an der Zielplatte des Cloud-Images scheitern.
        CloudInitBuilder.AppendFile(user, "/usr/local/sbin/winprox-grubfix.sh", "0755", GrubFix);
        CloudInitBuilder.AppendFile(user, LinuxLanguage.ScriptPath, "0755", LinuxLanguage.Script);
        user.Append("runcmd:\n  - [/usr/local/sbin/winprox-grubfix.sh]\n");
        user.Append($"  - [{LinuxLanguage.ScriptPath}, {o.Language.Locale}, {o.Language.KeyboardLayout}]\n");

        var net = new StringBuilder("version: 2\nethernets:\n  lan:\n    match:\n      driver: hv_netvsc\n");
        if (o.StaticIp is not null)
        {
            net.Append($"    dhcp4: false\n    addresses: [{o.StaticIp}/24]\n");
            net.Append($"    routes:\n      - to: default\n        via: {o.Gateway}\n");
            net.Append("    nameservers:\n      addresses: [1.1.1.1, 9.9.9.9]\n");
        }
        else
        {
            net.Append("    dhcp4: true\n");
        }

        return new Dictionary<string, string>
        {
            ["meta-data"] = $"instance-id: winprox-{o.Hostname}-{DateTime.UtcNow:yyyyMMddHHmmss}\nlocal-hostname: {o.Hostname}\n",
            ["user-data"] = user.ToString(),
            ["network-config"] = net.ToString(),
        };
    }

    public const string GrubFix = """
        #!/bin/sh
        # WinProx: GRUB-Zielplatte (BIOS) auf die echte Systemplatte setzen
        dpkg-query -W -f='${Status}' grub-pc 2>/dev/null | grep -q "ok installed" || exit 0
        d=$(lsblk -rnso NAME,TYPE "$(findmnt -no SOURCE /)" | awk '$2=="disk" {print $1; exit}')
        [ -n "$d" ] || exit 0
        echo "grub-pc grub-pc/install_devices multiselect /dev/$d" | debconf-set-selections
        """;
}
