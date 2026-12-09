using System.ComponentModel;
using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using WinProx.Core.Ssh;

namespace WinProx.Core.Lab;

/// <summary>Schritte der Installation (Index für die Fortschrittsanzeige).</summary>
public enum LabStep
{
    Prerequisites,
    DownloadImage,
    CreateSeed,
    HyperV,
    DebianSetup,
    ProxmoxKernel,
    ProxmoxInstall,
    NetworkBridge,
    WebInterface,
}

public sealed record LabProgress(LabStep Step, string? Detail = null, double? Percent = null, string? LogLine = null);

/// <summary>
/// Richtet einen Proxmox-VE-Testserver in Hyper-V ein:
/// Debian-13-Cloud-Image laden → feste VHD → Cloud-Init-Seed → Hyper-V-Skript (als Administrator) →
/// Installation im Server über SSH verfolgen → warten, bis die Weboberfläche antwortet.
/// </summary>
public sealed class LabInstaller(LabOptions options, IProgress<LabProgress> progress)
{
    private readonly LabOptions _o = options;
    private readonly IProgress<LabProgress> _p = progress;

    public string? ServerIp { get; private set; }

    private void Report(LabStep step, string? detail = null, double? percent = null) => _p.Report(new LabProgress(step, detail, percent));
    private void Log(LabStep step, string line) => _p.Report(new LabProgress(step, LogLine: line));

    public static bool IsHyperVInstalled =>
        OperatingSystem.IsWindows() && File.Exists(Path.Combine(Environment.SystemDirectory, "vmms.exe"));

    /// <summary>Führt die Installation aus. Liefert die Adresse des Servers oder null, wenn sie (bei einer Installation von Hand) unbekannt ist.</summary>
    public async Task<string?> RunAsync(CancellationToken ct)
    {
        // 1. Voraussetzungen
        Report(LabStep.Prerequisites, "Prüfe Windows, Hyper-V und Speicherplatz …");
        if (!OperatingSystem.IsWindows()) throw new InvalidOperationException("Diese Funktion gibt es nur unter Windows (Hyper-V).");
        if (!IsHyperVInstalled) throw new InvalidOperationException("Hyper-V ist auf diesem PC nicht aktiviert. Bitte zuerst „Hyper-V aktivieren“ klicken und Windows neu starten (benötigt Windows 10/11 Pro, Enterprise oder Education).");
        Directory.CreateDirectory(_o.CacheFolder);
        Directory.CreateDirectory(_o.VmFolder);
        var free = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(_o.BaseFolder))!).AvailableFreeSpace;
        Log(LabStep.Prerequisites, $"Freier Speicher auf dem Ziellaufwerk: {Format.Bytes(free)}");
        if (free < 12L * 1024 * 1024 * 1024) throw new InvalidOperationException($"Zu wenig freier Speicher ({Format.Bytes(free)}). Es werden mindestens 12 GB benötigt.");
        if (File.Exists(Path.Combine(_o.VmFolder, $"{_o.VmName}.vhdx")))
            throw new InvalidOperationException($"Im Ordner {_o.VmFolder} liegt schon eine Festplatte. Bitte einen anderen VM-Namen wählen.");

        if (_o.IsManualIso) return await RunManualIsoAsync(ct);

        // 2. Debian-Image
        var baseVhd = await EnsureBaseImageAsync(ct);

        // 3. Cloud-Init-Seed
        Report(LabStep.CreateSeed, "Erzeuge Cloud-Init-Konfiguration …");
        var seedIso = Path.Combine(_o.VmFolder, "winprox-seed.iso");
        DiskImages.BuildSeedIso(seedIso, CloudInitBuilder.Build(_o));
        Log(LabStep.CreateSeed, $"Seed-ISO: {seedIso}");

        // 4. Hyper-V (als Administrator)
        Report(LabStep.HyperV, "Bitte die Windows-Abfrage (Administratorrechte) bestätigen …");
        var ip = await RunHyperVScriptAsync(HyperVScript.LabSpec(_o, baseVhd, seedIso), ct);
        ServerIp = ip ?? _o.NatServerIp;
        Log(LabStep.HyperV, $"Proxmox-Server erhält die Adresse {ServerIp}");

        // 5.–8. Installation im Server verfolgen
        await Remote(ServerIp).FollowAsync(LabStep.DebianSetup, "Debian startet und richtet sich ein (Cloud-Init) …", ct);

        // 9. Weboberfläche
        Report(LabStep.WebInterface, $"Warte auf https://{ServerIp}:8006 …");
        await PveRemoteInstaller.WaitForWebInterfaceAsync(ServerIp, TimeSpan.FromMinutes(15), ct);
        Report(LabStep.WebInterface, $"Proxmox VE läuft: https://{ServerIp}:8006", 1);
        return ServerIp;
    }

    // ---------- Image ----------

    private async Task<string> EnsureBaseImageAsync(CancellationToken ct)
    {
        if (_o.SourceImage is { } chosen)
        {
            Report(LabStep.DownloadImage, $"Image aus der Bibliothek: {chosen.DisplayName}");
            if (!chosen.Exists) throw new InvalidOperationException($"Die Image-Datei {chosen.Path} wurde nicht gefunden.");
            Log(LabStep.DownloadImage, $"Datei: {chosen.Path} ({Format.Bytes(chosen.Size)}) – kein Download nötig.");
            if (chosen.Kind == ImageKind.Disk)
                Log(LabStep.DownloadImage, "Hinweis: Eigene Festplatte – sie muss ein Debian 13 (amd64) mit cloud-init enthalten, sonst richtet sich der Server nicht automatisch ein.");
            Report(LabStep.DownloadImage, "Image bereit.", 1);
            return chosen.Path;
        }
        Report(LabStep.DownloadImage, "Prüfe Debian-13-Image in der Bibliothek …");
        var library = new ImageLibrary(_o.CacheFolder);
        var image = await library.EnsureAsync(ImageLibrary.Debian13CloudId, (text, pct) => Report(LabStep.DownloadImage, text, pct), ct);
        Report(LabStep.DownloadImage, "Debian-Image bereit.", 1);
        return image.Path;
    }

    // ---------- Hyper-V ----------

    private async Task<string?> RunHyperVScriptAsync(HyperVVmSpec spec, CancellationToken ct)
    {
        var script = HyperVScript.Build(spec, Path.Combine(_o.VmFolder, "winprox-hyperv.log"));
        return await HyperVRunner.RunElevatedAsync(script, _o.VmFolder, line =>
        {
            if (line.StartsWith("STEP:")) Report(LabStep.HyperV, line[5..]);
            else if (line.StartsWith("INFO:")) Log(LabStep.HyperV, line[5..]);
            else if (line == "DONE") Report(LabStep.HyperV, "VM läuft.", 1);
        }, ct);
    }

    // ---------- Installation von Hand aus einer ISO ----------

    /// <summary>Was im Installer einzugeben ist (für Bestätigung und Protokoll).</summary>
    public static IReadOnlyList<string> ManualIsoHints(LabOptions o)
    {
        var lines = new List<string>();
        var proxmox = o.IsProxmoxIso;
        lines.Add(proxmox
            ? "Im Proxmox-Installer „Install Proxmox VE (Graphical)“ wählen (startet er nicht: „Terminal UI“)."
            : "Das System in der Hyper-V-Konsole installieren.");
        lines.Add($"Land/Zeitzone/Tastatur: {(o.Language.Id == "de" ? "Germany, Europe/Berlin, German" : "nach Wunsch, Tastatur U.S. English")}.");
        lines.Add("root-Passwort: dasselbe wie hier in WinProx (dann kann WinProx sich anmelden und das Profil speichern).");
        if (o.NetworkMode == LabNetworkMode.Nat)
        {
            lines.Add($"Netzwerk (kein DHCP im NAT-Netz, bitte von Hand): Hostname {o.Fqdn}, IP {o.NatServerIp}/24, Gateway {o.NatGateway}, DNS 1.1.1.1.");
        }
        else
        {
            lines.Add($"Netzwerk: Adresse vom Router übernehmen (DHCP), Hostname {o.Fqdn}. Die Adresse zeigt die Konsole nach dem Neustart an.");
        }
        lines.Add("Festplatte: Vorgabe übernehmen (die ganze virtuelle Platte).");
        if (!proxmox)
            lines.Add("Danach mit „Proxmox auf vorhandenem Debian“ (Anmeldeseite) Proxmox VE aufspielen – das funktioniert mit Debian 13.");
        return lines;
    }

    private async Task<string?> RunManualIsoAsync(CancellationToken ct)
    {
        var iso = _o.SourceImage!;
        Report(LabStep.DownloadImage, $"ISO aus der Bibliothek: {iso.DisplayName}");
        if (!iso.Exists) throw new InvalidOperationException($"Die ISO-Datei {iso.Path} wurde nicht gefunden.");
        Log(LabStep.DownloadImage, $"Datei: {iso.Path} ({Format.Bytes(iso.Size)}) – kein Download nötig.");
        Report(LabStep.DownloadImage, "ISO bereit.", 1);

        Report(LabStep.HyperV, "Bitte die Windows-Abfrage (Administratorrechte) bestätigen …");
        var spec = HyperVScript.LabSpec(_o, string.Empty, string.Empty);
        spec.BaseDiskPath = null;
        spec.SeedIsoPath = null;
        spec.InstallerIsoPath = iso.Path;
        spec.OpenConsole = true;
        spec.WaitForIpMinutes = 0;
        spec.Notes = $"Proxmox-Testserver (Installation von Hand aus {Path.GetFileName(iso.Path)}), angelegt von WinProx";
        await RunHyperVScriptAsync(spec, ct);

        Log(LabStep.HyperV, "");
        Log(LabStep.HyperV, "So geht es in der Hyper-V-Konsole weiter:");
        foreach (var hint in ManualIsoHints(_o)) Log(LabStep.HyperV, "  • " + hint);
        Log(LabStep.HyperV, "");

        if (!_o.IsProxmoxIso || _o.NetworkMode != LabNetworkMode.Nat)
        {
            Report(LabStep.DebianSetup, "VM läuft – bitte die Installation in der Hyper-V-Konsole durchführen.", 1);
            return null;
        }

        var ip = _o.NatServerIp;
        ServerIp = ip;
        Report(LabStep.DebianSetup, $"Bitte Proxmox jetzt in der Hyper-V-Konsole installieren – WinProx wartet auf https://{ip}:8006 …");
        await PveRemoteInstaller.WaitForWebInterfaceAsync(ip, TimeSpan.FromHours(3), ct,
            $"Nach 3 Stunden antwortet https://{ip}:8006 noch nicht. Wurde im Installer die IP {ip}/24 mit Gateway {_o.NatGateway} eingetragen?");
        Report(LabStep.DebianSetup, "Proxmox ist installiert und gestartet.", 1);

        await PostIsoSetupAsync(ip, ct);
        Report(LabStep.WebInterface, $"Proxmox VE läuft: https://{ip}:8006", 1);
        return ip;
    }

    private async Task PostIsoSetupAsync(string ip, CancellationToken ct)
    {
        Report(LabStep.ProxmoxInstall, "Paketquellen (no-subscription), DHCP für Gäste und Sprache einrichten …");
        try
        {
            await Remote(ip).PostIsoSetupAsync(LabStep.ProxmoxInstall, _o.NatNetwork, _o.NatGateway, _o.Language, ct);
        }
        catch (InvalidOperationException ex)
        {
            throw new LabInstallException(ex.Message + "\n\nFalls im Installer ein anderes root-Passwort gewählt wurde: in der Hyper-V-Konsole mit „passwd“ auf das Passwort aus WinProx ändern und dann „Installation fortsetzen“ klicken.");
        }
        Report(LabStep.ProxmoxInstall, "Nacharbeiten erledigt.", 1);
    }

    // ---------- Installation im Server ----------

    private PveRemoteInstaller Remote(string ip) =>
        new(new SshConnectionInfo { Host = ip, User = "root", Password = _o.RootPassword }, _p);

    /// <summary>Setzt eine abgebrochene Installation im schon angelegten Server fort (Skripte neu übertragen und erneut starten).</summary>
    public async Task<string> ResumeAsync(string ip, CancellationToken ct)
    {
        ServerIp = ip;
        if (_o.IsManualIso)
        {
            await PostIsoSetupAsync(ip, ct);
            Report(LabStep.WebInterface, $"Proxmox VE läuft: https://{ip}:8006", 1);
            return ip;
        }
        Report(LabStep.DebianSetup, $"Verbinde mit {ip} …");
        var info = await Remote(ip).CheckAsync(ct);
        if (info.Blockers.Count > 0) throw new InvalidOperationException(string.Join("\n", info.Blockers));
        Report(LabStep.DebianSetup, "Server erreichbar.", 1);
        return await Remote(ip).InstallAsync(CloudInitBuilder.Env(_o), ip, ct);
    }

    /// <summary>Aktiviert Hyper-V (als Administrator). Danach ist ein Neustart von Windows nötig.</summary>
    public static async Task EnableHyperVAsync()
    {
        try
        {
            using var proc = Process.Start(new ProcessStartInfo("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -Command \"Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All -NoRestart; exit $LASTEXITCODE\"")
            {
                UseShellExecute = true,
                Verb = "runas",
            }) ?? throw new InvalidOperationException("PowerShell konnte nicht gestartet werden.");
            await proc.WaitForExitAsync();
            if (proc.ExitCode != 0)
                throw new InvalidOperationException("Hyper-V konnte nicht aktiviert werden. Hyper-V gibt es nur in Windows 10/11 Pro, Enterprise und Education, und die Virtualisierung muss im BIOS/UEFI eingeschaltet sein.");
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            throw new InvalidOperationException("Die Administratorrechte wurden nicht erteilt.");
        }
    }
}
