using System.Text;

namespace WinProx.Core.Lab;

/// <summary>Womit die VM in Hyper-V verbunden wird.</summary>
public enum VmSwitchMode
{
    /// <summary>„Default Switch“ von Windows: NAT mit DHCP, keine Einrichtung nötig.</summary>
    DefaultSwitch,

    /// <summary>Eigenes WinProx-NAT-Netz (feste Adressen, Windows ist Gateway .1).</summary>
    WinProxNat,

    /// <summary>Externer vSwitch an der echten Netzwerkkarte (Heimnetz).</summary>
    External,
}

/// <summary>Beschreibung einer neuen Hyper-V-VM.</summary>
public sealed class HyperVVmSpec
{
    public string VmName { get; set; } = string.Empty;
    public string VmFolder { get; set; } = string.Empty;
    public int CpuCount { get; set; } = 2;
    public int MemoryGb { get; set; } = 2;
    public bool DynamicMemory { get; set; }
    public int DiskGb { get; set; } = 32;

    /// <summary>Vorhandene Festplatte (VHD/VHDX), die als Kopie die Systemplatte wird. Sonst: leere Platte.</summary>
    public string? BaseDiskPath { get; set; }

    /// <summary>Installations-ISO im DVD-Laufwerk.</summary>
    public string? InstallerIsoPath { get; set; }

    /// <summary>Cloud-Init-Seed (NoCloud) im DVD-Laufwerk.</summary>
    public string? SeedIsoPath { get; set; }

    public VmSwitchMode SwitchMode { get; set; } = VmSwitchMode.DefaultSwitch;
    public string NatSwitchName { get; set; } = "WinProx-NAT";
    public string NatNetwork { get; set; } = "10.77.0";
    public string ExternalSwitchName { get; set; } = "WinProx-Extern";
    public string? ExternalAdapter { get; set; }

    public bool NestedVirtualization { get; set; }
    public bool SecureBoot { get; set; }
    public bool MacAddressSpoofing { get; set; }

    /// <summary>So viele Minuten auf eine IP-Adresse warten (Hyper-V-Integrationsdienste im Gast nötig). 0 = nicht warten.</summary>
    public int WaitForIpMinutes { get; set; }

    /// <summary>Nach dem Start die Hyper-V-Konsole (vmconnect) öffnen.</summary>
    public bool OpenConsole { get; set; }

    public string Notes { get; set; } = "Angelegt von WinProx";

    public string VhdxPath => Path.Combine(VmFolder, $"{VmName}.vhdx");
    public string SwitchName => SwitchMode switch
    {
        VmSwitchMode.WinProxNat => NatSwitchName,
        VmSwitchMode.External => ExternalSwitchName,
        _ => "Default Switch",
    };

    public static string? ValidateName(string name) =>
        System.Text.RegularExpressions.Regex.IsMatch(name, @"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,62}$")
            ? null
            : "Der VM-Name darf nur Buchstaben, Ziffern, Leerzeichen, Punkt, - und _ enthalten.";
}

/// <summary>
/// Erzeugt das PowerShell-Skript, das (mit Administratorrechten) in Hyper-V
/// Netzwerk und VM anlegt. Fortschritt und Fehler schreibt es zeilenweise in eine Logdatei:
/// "STEP:…", "INFO:…", "IP:…", "ERROR:…", "DONE".
/// </summary>
public static class HyperVScript
{
    private static string Q(string? s) => "'" + (s ?? string.Empty).Replace("'", "''") + "'";
    private static string B(bool b) => b ? "$true" : "$false";

    /// <summary>Spezifikation für den Proxmox-Testserver.</summary>
    public static HyperVVmSpec LabSpec(LabOptions o, string baseVhdPath, string seedIsoPath) => new()
    {
        VmName = o.VmName,
        VmFolder = o.VmFolder,
        CpuCount = o.CpuCount,
        MemoryGb = o.MemoryGb,
        DynamicMemory = false,
        DiskGb = o.DiskGb,
        BaseDiskPath = baseVhdPath,
        SeedIsoPath = seedIsoPath,
        SwitchMode = o.NetworkMode == LabNetworkMode.Nat ? VmSwitchMode.WinProxNat : VmSwitchMode.External,
        NatSwitchName = o.NatSwitchName,
        NatNetwork = o.NatNetwork,
        ExternalSwitchName = o.ExternalSwitchName,
        ExternalAdapter = o.ExternalAdapter,
        NestedVirtualization = true,
        SecureBoot = false,
        MacAddressSpoofing = true,
        WaitForIpMinutes = o.NetworkMode == LabNetworkMode.External ? 30 : 0,
        Notes = "Proxmox-VE-Testserver, angelegt von WinProx",
    };

    public static string Build(LabOptions o, string baseVhdPath, string seedIsoPath, string logPath) =>
        Build(LabSpec(o, baseVhdPath, seedIsoPath), logPath);

    public static string Build(HyperVVmSpec s, string logPath)
    {
        var sb = new StringBuilder();
        sb.AppendLine("# WinProx – VM in Hyper-V anlegen (automatisch erzeugt)");
        sb.AppendLine("$ErrorActionPreference = 'Stop'");
        sb.AppendLine("$ProgressPreference = 'SilentlyContinue'");
        sb.AppendLine($"$Log = {Q(logPath)}");
        sb.AppendLine($"$VmName = {Q(s.VmName)}");
        sb.AppendLine($"$VmFolder = {Q(s.VmFolder)}");
        sb.AppendLine($"$BaseDisk = {Q(s.BaseDiskPath)}");
        sb.AppendLine($"$Vhdx = {Q(s.VhdxPath)}");
        sb.AppendLine($"$InstallerIso = {Q(s.InstallerIsoPath)}");
        sb.AppendLine($"$SeedIso = {Q(s.SeedIsoPath)}");
        sb.AppendLine($"$SwitchName = {Q(s.SwitchName)}");
        sb.AppendLine($"$Mode = {Q(s.SwitchMode switch { VmSwitchMode.WinProxNat => "nat", VmSwitchMode.External => "external", _ => "default" })}");
        sb.AppendLine($"$NatGateway = {Q(s.NatNetwork + ".1")}");
        sb.AppendLine($"$NatPrefix = {Q(s.NatNetwork + ".0/24")}");
        sb.AppendLine($"$ExternalAdapter = {Q(s.ExternalAdapter)}");
        sb.AppendLine($"$Cpus = {s.CpuCount}");
        sb.AppendLine($"$MemoryBytes = {s.MemoryGb}GB");
        sb.AppendLine($"$DynamicMemory = {B(s.DynamicMemory && !s.NestedVirtualization)}");
        sb.AppendLine($"$DiskBytes = {s.DiskGb}GB");
        sb.AppendLine($"$Nested = {B(s.NestedVirtualization)}");
        sb.AppendLine($"$SecureBoot = {B(s.SecureBoot)}");
        sb.AppendLine($"$MacSpoofing = {B(s.MacAddressSpoofing)}");
        sb.AppendLine($"$WaitForIpMinutes = {s.WaitForIpMinutes}");
        sb.AppendLine($"$OpenConsole = {B(s.OpenConsole)}");
        sb.AppendLine($"$Notes = {Q(s.Notes)}");
        sb.Append(Body);
        return sb.ToString();
    }

    private const string Body = """
        function Write-Log([string]$Text) { Add-Content -LiteralPath $Log -Value $Text -Encoding UTF8 }

        try {
            Write-Log 'STEP:Hyper-V prüfen'
            if (-not (Get-Command New-VM -ErrorAction SilentlyContinue)) {
                throw 'Das Hyper-V-PowerShell-Modul fehlt. Bitte Hyper-V in den Windows-Features aktivieren (inklusive "Hyper-V-Modul für Windows PowerShell") und Windows neu starten.'
            }
            if ((Get-Service vmms -ErrorAction SilentlyContinue).Status -ne 'Running') {
                throw 'Der Dienst "Hyper-V-Verwaltungsdienst" (vmms) läuft nicht. Ist Hyper-V aktiviert und wurde Windows danach neu gestartet?'
            }
            if (Get-VM -Name $VmName -ErrorAction SilentlyContinue) {
                throw "In Hyper-V gibt es bereits eine VM mit dem Namen '$VmName'. Bitte einen anderen Namen wählen oder die alte VM im Hyper-V-Manager löschen."
            }

            Write-Log 'STEP:Netzwerk einrichten'
            if ($Mode -eq 'nat') {
                if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
                    New-VMSwitch -Name $SwitchName -SwitchType Internal | Out-Null
                    Write-Log "INFO:Interner vSwitch '$SwitchName' angelegt"
                }
                $ifAlias = "vEthernet ($SwitchName)"
                $adapter = $null
                for ($i = 0; $i -lt 30 -and -not $adapter; $i++) {
                    $adapter = Get-NetAdapter -Name $ifAlias -ErrorAction SilentlyContinue
                    if (-not $adapter) { Start-Sleep -Seconds 1 }
                }
                if (-not $adapter) { throw "Netzwerkadapter '$ifAlias' wurde nicht gefunden." }
                if (-not (Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $NatGateway -ErrorAction SilentlyContinue)) {
                    Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
                    New-NetIPAddress -InterfaceIndex $adapter.ifIndex -IPAddress $NatGateway -PrefixLength 24 | Out-Null
                    Write-Log "INFO:Windows hat im Lab-Netz die Adresse $NatGateway"
                }
                $nat = Get-NetNat -ErrorAction SilentlyContinue | Where-Object { $_.InternalIPInterfaceAddressPrefix -eq $NatPrefix }
                if (-not $nat) {
                    try {
                        New-NetNat -Name 'WinProxNAT' -InternalIPInterfaceAddressPrefix $NatPrefix | Out-Null
                        Write-Log "INFO:NAT für $NatPrefix eingerichtet (Internetzugang über diesen PC)"
                    } catch {
                        $others = (Get-NetNat -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) ($($_.InternalIPInterfaceAddressPrefix))" }) -join ', '
                        throw "Windows-NAT konnte nicht eingerichtet werden: $($_.Exception.Message) Vorhandene NAT-Netze: $others. Tipp: Netzwerkmodus 'Extern' wählen."
                    }
                }
            } elseif ($Mode -eq 'external') {
                $sw = Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue
                if (-not $sw) {
                    $sw = Get-VMSwitch -SwitchType External -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($sw) {
                        $SwitchName = $sw.Name
                        Write-Log "INFO:Vorhandener externer vSwitch '$SwitchName' wird verwendet"
                    } else {
                        if (-not $ExternalAdapter) {
                            $ExternalAdapter = (Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Sort-Object -Property @{Expression = { $_.MediaType -ne '802.3' }}, ifIndex | Select-Object -First 1).Name
                        }
                        if (-not $ExternalAdapter) { throw 'Keine aktive physische Netzwerkkarte gefunden.' }
                        Write-Log "INFO:Externer vSwitch wird an '$ExternalAdapter' angelegt – die Netzwerkverbindung des PCs ist dabei kurz unterbrochen"
                        New-VMSwitch -Name $SwitchName -NetAdapterName $ExternalAdapter -AllowManagementOS $true | Out-Null
                        Start-Sleep -Seconds 10
                    }
                }
            } else {
                if (-not (Get-VMSwitch -Name $SwitchName -ErrorAction SilentlyContinue)) {
                    throw "Der Hyper-V-Switch '$SwitchName' existiert nicht. Bitte 'WinProx-NAT' oder 'Extern' wählen."
                }
                Write-Log "INFO:Netz über '$SwitchName' (NAT und DHCP durch Windows)"
            }

            Write-Log 'STEP:Festplatte vorbereiten'
            New-Item -ItemType Directory -Path $VmFolder -Force | Out-Null
            if (Test-Path -LiteralPath $Vhdx) { throw "Die Datei $Vhdx existiert bereits." }
            if ($BaseDisk) {
                Convert-VHD -Path $BaseDisk -DestinationPath $Vhdx -VHDType Dynamic
                if ((Get-VHD -Path $Vhdx).Size -lt $DiskBytes) { Resize-VHD -Path $Vhdx -SizeBytes $DiskBytes }
                Write-Log "INFO:Festplatte $Vhdx aus Image erstellt ($([math]::Round((Get-VHD -Path $Vhdx).Size / 1GB)) GB, dynamisch)"
            } else {
                New-VHD -Path $Vhdx -SizeBytes $DiskBytes -Dynamic | Out-Null
                Write-Log "INFO:Leere Festplatte $Vhdx ($([math]::Round($DiskBytes / 1GB)) GB, dynamisch)"
            }

            Write-Log 'STEP:VM anlegen'
            New-VM -Name $VmName -Generation 2 -MemoryStartupBytes $MemoryBytes -VHDPath $Vhdx -SwitchName $SwitchName -Path $VmFolder | Out-Null
            if ($DynamicMemory) {
                Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $true -MinimumBytes 512MB -StartupBytes $MemoryBytes -MaximumBytes $MemoryBytes
            } else {
                Set-VMMemory -VMName $VmName -DynamicMemoryEnabled $false
            }
            Set-VMProcessor -VMName $VmName -Count $Cpus -ExposeVirtualizationExtensions $Nested
            if ($SecureBoot) {
                Set-VMFirmware -VMName $VmName -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority'
            } else {
                Set-VMFirmware -VMName $VmName -EnableSecureBoot Off
            }
            if ($MacSpoofing) { Get-VMNetworkAdapter -VMName $VmName | Set-VMNetworkAdapter -MacAddressSpoofing On }
            $disk = Get-VMHardDiskDrive -VMName $VmName | Select-Object -First 1
            if ($InstallerIso) {
                $dvd = Add-VMDvdDrive -VMName $VmName -Path $InstallerIso -Passthru
                # Erst die Festplatte, dann DVD: solange die Platte leer ist, startet der Installer; danach das installierte System.
                Set-VMFirmware -VMName $VmName -BootOrder $disk, $dvd
            } elseif ($SeedIso) {
                Add-VMDvdDrive -VMName $VmName -Path $SeedIso
                Set-VMFirmware -VMName $VmName -FirstBootDevice $disk
            } else {
                Set-VMFirmware -VMName $VmName -FirstBootDevice $disk
            }
            Set-VM -Name $VmName -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -Notes $Notes
            try { Set-VM -Name $VmName -AutomaticCheckpointsEnabled $false } catch { }
            Enable-VMIntegrationService -VMName $VmName -Name 'Guest Service Interface' -ErrorAction SilentlyContinue
            $extras = @()
            if ($Nested) { $extras += 'Nested Virtualization' }
            if ($MacSpoofing) { $extras += 'MAC-Spoofing' }
            if ($SecureBoot) { $extras += 'Secure Boot' }
            Write-Log "INFO:VM '$VmName' mit $Cpus CPUs, $([math]::Round($MemoryBytes / 1GB)) GB RAM $(if ($extras) { '(' + ($extras -join ', ') + ')' })"

            Write-Log 'STEP:VM starten'
            Start-VM -Name $VmName
            if ($OpenConsole) {
                try { Start-Process -FilePath 'vmconnect.exe' -ArgumentList 'localhost', "`"$VmName`"" } catch { Write-Log "INFO:Konsole konnte nicht geöffnet werden: $($_.Exception.Message)" }
            }

            if ($WaitForIpMinutes -gt 0) {
                Write-Log 'STEP:Warte auf die IP-Adresse der VM'
                $deadline = (Get-Date).AddMinutes($WaitForIpMinutes)
                $ip = $null
                while (-not $ip -and (Get-Date) -lt $deadline) {
                    Start-Sleep -Seconds 5
                    $ip = (Get-VMNetworkAdapter -VMName $VmName).IPAddresses |
                        Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' -and $_ -notlike '169.254.*' } |
                        Select-Object -First 1
                }
                if ($ip) { Write-Log "IP:$ip" } elseif ($Mode -eq 'external' -and $SeedIso) {
                    throw "Die VM hat nach $WaitForIpMinutes Minuten keine IP-Adresse gemeldet. Bekommt sie per DHCP eine Adresse aus dem Heimnetz?"
                } else {
                    Write-Log 'INFO:Die VM hat (noch) keine IP-Adresse gemeldet.'
                }
            }
            Write-Log 'DONE'
        }
        catch {
            Write-Log ('ERROR:' + $_.Exception.Message)
            exit 1
        }
        """;
}
