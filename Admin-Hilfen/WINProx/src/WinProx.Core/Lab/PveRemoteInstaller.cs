using System.Text;
using WinProx.Core.Ssh;

namespace WinProx.Core.Lab;

/// <summary>Was die Vorprüfung über das Zielsystem herausgefunden hat.</summary>
public sealed class RemoteSystemInfo
{
    public Dictionary<string, string> Values { get; } = new(StringComparer.OrdinalIgnoreCase);
    public string Get(string key) => Values.TryGetValue(key, out var v) ? v : string.Empty;

    public string PrettyName => Get("PRETTY");
    public bool IsTrixie => Get("CODENAME") == "trixie";
    public bool IsAmd64 => Get("ARCH") is "amd64" or "x86_64";
    public bool HasCpuVirtualization => int.TryParse(Get("VIRTCPU"), out var n) && n > 0;
    public string Virtualization => Get("VIRT");
    public long MemoryMb => long.TryParse(Get("MEM"), out var m) ? m : 0;
    public long DiskFreeMb => long.TryParse(Get("DISKFREE"), out var d) ? d : 0;
    public string Interface => Get("IFACE");
    public string Address => Get("ADDR");
    public string Ip => Address.Split('/')[0];
    public bool IsWireless => Get("WIRELESS") == "1";
    public bool PveInstalled => Get("PVE") == "1";
    public bool InstallDone => Get("DONE") == "1";
    public bool InstallRunning => Get("RUNNING") == "1";
    public bool HasNetworkManager => Get("NM") == "1";
    public string Hostname => Get("HOSTNAME");
    public string Domain => Get("DOMAIN");

    /// <summary>Gründe, warum die Installation nicht möglich ist.</summary>
    public List<string> Blockers { get; } = [];

    /// <summary>Hinweise, die man vor dem Start kennen sollte.</summary>
    public List<string> Warnings { get; } = [];
}

/// <summary>
/// Installiert Proxmox VE per SSH auf einem vorhandenen Debian 13 – oder setzt eine
/// abgebrochene Installation fort. Die Skripte laufen im Server als systemd-Dienst,
/// die SSH-Verbindung darf also zwischendurch abreißen (Neustarts).
/// Benutzer root oder ein Benutzer mit sudo-Rechten.
/// </summary>
public sealed class PveRemoteInstaller(SshConnectionInfo connection, IProgress<LabProgress> progress)
{
    private readonly SshConnectionInfo _c = connection;
    private readonly IProgress<LabProgress> _p = progress;

    private bool IsRoot => _c.User == "root";

    private void Report(LabStep step, string? detail = null, double? percent = null) => _p.Report(new LabProgress(step, detail, percent));
    private void Log(LabStep step, string line) => _p.Report(new LabProgress(step, LogLine: line));

    public static string ShellQuote(string s) => "'" + s.Replace("'", "'\\''") + "'";

    /// <summary>Führt einen Befehl als root aus (direkt oder per sudo; das sudo-Passwort geht über stdin, nicht über die Befehlszeile).</summary>
    private async Task<SshCommandResult> RunAsRootAsync(SshService ssh, string command, TimeSpan? timeout, CancellationToken ct)
    {
        if (IsRoot) return await ssh.RunAsync(command, timeout, ct);
        if (string.IsNullOrEmpty(_c.Password))
            return await ssh.RunAsync($"sudo -n bash -c {ShellQuote(command)}", timeout, ct);
        return await ssh.RunWithInputAsync($"sudo -S -p '' bash -c {ShellQuote(command)}", _c.Password + "\n", timeout, ct);
    }

    private async Task<SshService> ConnectAsync(CancellationToken ct)
    {
        var ssh = new SshService(_c);
        try
        {
            await ssh.ConnectAsync(ct);
            return ssh;
        }
        catch (Renci.SshNet.Common.SshAuthenticationException)
        {
            ssh.Dispose();
            throw new InvalidOperationException($"SSH-Anmeldung als {_c.User} an {_c.Host} fehlgeschlagen. Bitte Benutzer und Passwort (bzw. Schlüssel) prüfen. Hinweis: Debian erlaubt root-Anmeldung per Passwort standardmäßig nicht – dann einen normalen Benutzer mit sudo verwenden.");
        }
        catch
        {
            ssh.Dispose();
            throw;
        }
    }

    private const string CheckScript = """
        . /etc/os-release 2>/dev/null
        echo "PRETTY=${PRETTY_NAME:-unbekannt}"
        echo "CODENAME=${VERSION_CODENAME:-}"
        echo "ARCH=$(dpkg --print-architecture 2>/dev/null || uname -m)"
        echo "KERNEL=$(uname -r)"
        echo "UID=$(id -u)"
        echo "VIRTCPU=$(grep -cE 'vmx|svm' /proc/cpuinfo)"
        echo "VIRT=$(systemd-detect-virt 2>/dev/null || echo none)"
        echo "MEM=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
        echo "DISKFREE=$(df -Pm / | awk 'NR==2 {print $4}')"
        IF=$(ip -o -4 route show to default | awk '{print $5; exit}')
        echo "IFACE=$IF"
        echo "ADDR=$(ip -o -4 addr show dev "$IF" 2>/dev/null | awk '{print $4; exit}')"
        [ -n "$IF" ] && [ -d "/sys/class/net/$IF/wireless" ] && echo "WIRELESS=1"
        dpkg-query -W -f='${Status}' proxmox-ve 2>/dev/null | grep -q 'install ok installed' && echo "PVE=1"
        [ -f /etc/winprox/done ] && echo "DONE=1"
        for u in winprox-stage1 winprox-stage2; do
          [ "$(systemctl show -p ActiveState --value "$u" 2>/dev/null)" = "activating" ] && echo "RUNNING=1"
          [ "$(systemctl show -p ActiveState --value "$u" 2>/dev/null)" = "active" ] && [ "$u" = winprox-stage1 ] && echo "RUNNING=1"
        done
        systemctl is-enabled NetworkManager.service >/dev/null 2>&1 && echo "NM=1"
        echo "HOSTNAME=$(hostname -s)"
        echo "DOMAIN=$(hostname -d 2>/dev/null)"
        true
        """;

    /// <summary>Verbindet sich und prüft, ob Proxmox VE auf dem System installiert werden kann.</summary>
    public async Task<RemoteSystemInfo> CheckAsync(CancellationToken ct)
    {
        Report(LabStep.Prerequisites, $"Verbinde mit {_c.User}@{_c.Host}:{_c.Port} …");
        using var ssh = await ConnectAsync(ct);
        Log(LabStep.Prerequisites, $"SSH verbunden, Host-Key {ssh.SeenHostKeyFingerprint}");
        var r = await RunAsRootAsync(ssh, CheckScript, TimeSpan.FromMinutes(1), ct);
        var info = new RemoteSystemInfo();
        foreach (var line in r.Output.Replace("\r", string.Empty).Split('\n'))
        {
            var i = line.IndexOf('=');
            if (i > 0) info.Values[line[..i]] = line[(i + 1)..].Trim();
        }
        if (info.Get("UID") != "0")
        {
            info.Blockers.Add(IsRoot
                ? "Die Prüfung konnte nicht ausgeführt werden: " + (r.Error.Trim().Length > 0 ? r.Error.Trim() : "unbekannter Fehler")
                : $"Der Benutzer {_c.User} bekommt keine root-Rechte per sudo. Bitte Passwort prüfen oder als root anmelden. {r.Error.Trim()}");
            return info;
        }

        Log(LabStep.Prerequisites, $"System: {info.PrettyName}, Kernel {info.Get("KERNEL")}, {info.MemoryMb / 1024d:0.#} GB RAM, {info.DiskFreeMb / 1024d:0} GB frei, Netz {info.Interface} {info.Address}");
        if (!info.IsTrixie) info.Blockers.Add($"Proxmox VE 9 lässt sich nur auf Debian 13 (trixie) installieren. Gefunden: {info.PrettyName}.");
        if (!info.IsAmd64) info.Blockers.Add("Proxmox VE gibt es nur für 64-Bit-x86 (amd64).");
        if (string.IsNullOrEmpty(info.Interface)) info.Blockers.Add("Das System hat keine Standardroute (kein Netzwerk/Internet).");
        if (info.IsWireless) info.Blockers.Add($"Die Netzwerkverbindung läuft über WLAN ({info.Interface}). Die Proxmox-Bridge vmbr0 braucht eine kabelgebundene Verbindung.");
        if (info.DiskFreeMb is > 0 and < 8 * 1024) info.Blockers.Add($"Zu wenig freier Platz auf / ({info.DiskFreeMb / 1024d:0.#} GB). Mindestens 8 GB werden benötigt.");
        if (info.InstallRunning) info.Blockers.Add("Auf dem Server läuft gerade schon eine WinProx-Installation. Bitte abwarten.");

        if (info.PveInstalled && info.InstallDone) info.Warnings.Add("Proxmox VE ist hier bereits fertig installiert. Ein erneuter Lauf aktualisiert nur die Pakete.");
        else if (info.PveInstalled) info.Warnings.Add("Proxmox VE ist bereits (teilweise) installiert – die Installation wird fortgesetzt.");
        if (!info.HasCpuVirtualization) info.Warnings.Add("Die CPU meldet keine Virtualisierung (vmx/svm). Container (LXC) laufen, VMs nur sehr langsam ohne KVM. Bei einer VM: Nested Virtualization einschalten.");
        if (info.MemoryMb is > 0 and < 3500) info.Warnings.Add($"Nur {info.MemoryMb / 1024d:0.#} GB RAM – Proxmox braucht mindestens 4 GB, besser 8 GB.");
        if (info.HasNetworkManager) info.Warnings.Add("NetworkManager wird abgeschaltet; das Netz verwaltet danach Proxmox (ifupdown2, Bridge vmbr0).");
        if (info.Interface != "vmbr0") info.Warnings.Add($"Das Netzwerk wird auf die Bridge vmbr0 mit fester Adresse {info.Address} (über {info.Interface}) umgestellt. Diese Adresse sollte im Router reserviert sein.");
        info.Warnings.Add("Der Server startet während der Installation zweimal neu.");
        return info;
    }

    /// <summary>Überträgt die Skripte und startet Stufe 1 als systemd-Dienst. Ein altes Protokoll wird umbenannt.</summary>
    public async Task UploadAndStartAsync(PveInstallEnv env, CancellationToken ct)
    {
        Report(LabStep.CreateSeed, "Installationsskripte übertragen …");
        using var ssh = await ConnectAsync(ct);
        var sb = new StringBuilder();
        sb.Append("set -e\nmkdir -p /etc/winprox /usr/local/sbin\n");
        foreach (var (path, mode, content) in PveInstallScripts.Files(env))
        {
            var b64 = Convert.ToBase64String(Encoding.UTF8.GetBytes(content.Replace("\r\n", "\n").TrimEnd('\n') + "\n"));
            sb.Append($"echo {b64} | base64 -d > {path}\nchmod {mode} {path}\n");
        }
        sb.Append($"if [ -f {PveInstallScripts.InstallLog} ]; then mv {PveInstallScripts.InstallLog} {PveInstallScripts.InstallLog}.$(date +%Y%m%d-%H%M%S); fi\n");
        sb.Append($"rm -f {PveInstallScripts.DoneMarker}\n");
        sb.Append("systemctl daemon-reload\n");
        sb.Append("systemctl reset-failed winprox-stage1 2>/dev/null || true\n");
        sb.Append($"systemd-run --unit=winprox-stage1 --description='WinProx: Proxmox VE installieren (Stufe 1)' --property=TimeoutStartSec=0 {PveInstallScripts.Stage1Path}\n");
        sb.Append("echo WINPROX-STARTED\n");
        var r = await RunAsRootAsync(ssh, sb.ToString(), TimeSpan.FromMinutes(2), ct);
        if (!r.Output.Contains("WINPROX-STARTED"))
            throw new InvalidOperationException("Die Installation konnte nicht gestartet werden: " + (r.Error.Trim().Length > 0 ? r.Error.Trim() : r.Output.Trim()));
        Report(LabStep.CreateSeed, "Installation im Server gestartet.", 1);
    }

    /// <summary>Verfolgt das Installationsprotokoll im Server bis zum Ende (Neustarts inklusive).</summary>
    public async Task FollowAsync(LabStep firstStep, string firstText, CancellationToken ct, TimeSpan? maxDuration = null)
    {
        Report(firstStep, firstText);
        var deadline = DateTime.UtcNow + (maxDuration ?? TimeSpan.FromMinutes(90));
        var seenLines = 0;
        var lastStep = firstStep;
        var failures = 0;
        while (DateTime.UtcNow < deadline)
        {
            ct.ThrowIfCancellationRequested();
            string? log = null;
            try
            {
                using var ssh = await ConnectAsync(ct);
                var r = await RunAsRootAsync(ssh, $"cat {PveInstallScripts.InstallLog} 2>/dev/null; test -f {PveInstallScripts.DoneMarker} && echo '#WINPROX-DONE#'; true", TimeSpan.FromSeconds(30), ct);
                log = r.Output;
                failures = 0;
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                // Server startet gerade (neu) oder SSH ist noch nicht bereit.
                if (++failures % 8 == 0) Log(lastStep, $"(Server noch nicht per SSH erreichbar: {ex.Message})");
            }

            if (log is not null)
            {
                var lines = log.Replace("\r", string.Empty).Split('\n');
                if (lines.Length < seenLines) seenLines = 0;
                foreach (var line in lines.Skip(seenLines).Where(l => l.Length > 0 && l != "#WINPROX-DONE#"))
                {
                    if (line.StartsWith("### "))
                    {
                        var text = line[4..];
                        lastStep = StepFor(text, lastStep);
                        Report(lastStep, text);
                        if (text.Contains("FEHLER"))
                        {
                            var tail = string.Join("\n", lines.Where(l => l.Length > 0).TakeLast(40));
                            throw new LabInstallException($"Die Installation im Server ist fehlgeschlagen:\n{text}\n\nLetzte Zeilen von {PveInstallScripts.InstallLog}:\n{tail}");
                        }
                    }
                    Log(lastStep, line);
                }
                seenLines = lines.Length;
                if (log.Contains("#WINPROX-DONE#")) return;
            }
            await Task.Delay(TimeSpan.FromSeconds(15), ct);
        }
        throw new LabInstallException($"Die Installation dauert ungewöhnlich lange (über {(maxDuration ?? TimeSpan.FromMinutes(90)).TotalMinutes:0} Minuten). Bitte {PveInstallScripts.InstallLog} im Server prüfen.");
    }

    private static LabStep StepFor(string text, LabStep current)
    {
        if (text.Contains("Proxmox-Kernel") || text.Contains("System aktualisieren") || text.Contains("Paketquelle")) return LabStep.ProxmoxKernel;
        if (text.Contains("Stufe 2/2") || text.Contains("Proxmox VE installieren") || text.Contains("Debian-Kernel")) return LabStep.ProxmoxInstall;
        if (text.Contains("vmbr0") || text.Contains("DHCP-Server") || text.Contains("Aufräumen") || text.Contains("FERTIG")) return LabStep.NetworkBridge;
        return current;
    }

    /// <summary>Nacharbeiten nach der Installation mit dem Proxmox-ISO (Paketquellen, Gäste-DHCP, Sprache). Nur als root.</summary>
    public async Task PostIsoSetupAsync(LabStep step, string? natNetwork, string? gateway, LinuxLanguage? language, CancellationToken ct)
    {
        using var ssh = await ConnectAsync(ct);
        var r = await ssh.RunWithInputAsync(PveInstallScripts.PostIsoCommand(natNetwork, gateway, language),
            PveInstallScripts.PostIsoScript.Replace("\r", string.Empty) + "\n", TimeSpan.FromMinutes(20), ct);
        foreach (var line in (r.Output + r.Error).Replace("\r", string.Empty).Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            if (line.StartsWith("### ")) Report(step, line[4..]);
            else Log(step, line);
        }
        if (!r.Success)
        {
            var err = (r.Output + "\n" + r.Error).Split('\n').LastOrDefault(l => l.StartsWith("### FEHLER: "))?["### FEHLER: ".Length..] ?? $"Nacharbeiten fehlgeschlagen (Exit-Code {r.ExitStatus}).";
            throw new LabInstallException(err);
        }
    }

    /// <summary>Wartet, bis https://ip:8006 antwortet.</summary>
    public static async Task WaitForWebInterfaceAsync(string ip, TimeSpan timeout, CancellationToken ct, string? timeoutMessage = null)
    {
        using var handler = new HttpClientHandler { ServerCertificateCustomValidationCallback = (_, _, _, _) => true };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(10) };
        var deadline = DateTime.UtcNow + timeout;
        await Task.Delay(TimeSpan.FromSeconds(20), ct); // Neustart abwarten
        while (DateTime.UtcNow < deadline)
        {
            try
            {
                using var resp = await http.GetAsync($"https://{ip}:8006/api2/json/version", ct);
                // 401 = Weboberfläche läuft (ohne Anmeldung)
                if ((int)resp.StatusCode is 200 or 401) return;
            }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { }
            catch (HttpRequestException) { }
            await Task.Delay(TimeSpan.FromSeconds(5), ct);
        }
        throw new TimeoutException(timeoutMessage ?? $"Proxmox ist installiert, aber https://{ip}:8006 antwortet nicht. Bitte den Server prüfen.");
    }

    /// <summary>Kompletter Ablauf für ein vorhandenes System: Skripte übertragen, Installation verfolgen, Weboberfläche abwarten.</summary>
    public async Task<string> InstallAsync(PveInstallEnv env, string ip, CancellationToken ct)
    {
        await UploadAndStartAsync(env, ct);
        await FollowAsync(LabStep.ProxmoxKernel, "Debian vorbereiten und Proxmox-Kernel installieren …", ct);
        Report(LabStep.WebInterface, $"Warte auf https://{ip}:8006 …");
        await WaitForWebInterfaceAsync(ip, TimeSpan.FromMinutes(15), ct);
        Report(LabStep.WebInterface, $"Proxmox VE läuft: https://{ip}:8006", 1);
        return ip;
    }
}

/// <summary>Fehler bei der Installation im Server – kann mit „Fortsetzen“ erneut versucht werden.</summary>
public sealed class LabInstallException(string message) : Exception(message);
