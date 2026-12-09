# =====================================================================
#  HvLinux.psm1 - Kernfunktionen fuer den Hyper-V Linux-Installer
#  Kompatibel mit Windows PowerShell 5.1 (Windows 11 / Server 2022+)
# =====================================================================

$ErrorActionPreference = 'Stop'

$script:Root = Split-Path -Parent $PSScriptRoot
$script:Paths = [ordered]@{
    Root     = $script:Root
    Iso      = Join-Path $script:Root 'ISO'
    Keys     = Join-Path $script:Root 'keys'
    Seeds    = Join-Path $script:Root 'seeds'
    Logs     = Join-Path $script:Root 'logs'
    Jobs     = Join-Path $script:Root 'jobs'
    Data     = Join-Path $script:Root 'data'
    Registry = Join-Path $script:Root 'vms.json'
    Settings = Join-Path $script:Root 'settings.json'
    KnownHosts = Join-Path (Join-Path $script:Root 'keys') 'known_hosts'
}
foreach ($k in 'Iso','Keys','Seeds','Logs','Jobs') {
    if (-not (Test-Path $script:Paths[$k])) { New-Item -ItemType Directory -Path $script:Paths[$k] -Force | Out-Null }
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls13
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

# ---------------------------------------------------------------------
#  C#-Helfer: SHA-512-crypt (Passwort-Hash fuer Linux) und ISO-Writer
# ---------------------------------------------------------------------
if (-not ('HvlNative' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Text;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Security.Cryptography;

public static class HvlNative
{
    const string B64 = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

    static byte[] H(byte[] d) { using (var s = SHA512.Create()) { return s.ComputeHash(d); } }
    static void W(MemoryStream m, byte[] b, int len) { m.Write(b, 0, len); }
    static byte[] Rep(byte[] src, int len) { var r = new byte[len]; for (int i = 0; i < len; i++) r[i] = src[i % 64]; return r; }
    static string Enc(int v, int n) { var sb = new StringBuilder(); for (int i = 0; i < n; i++) { sb.Append(B64[v & 63]); v >>= 6; } return sb.ToString(); }

    // SHA-512-crypt ($6$) nach Ulrich Drepper, 5000 Runden (Standard)
    public static string Sha512Crypt(string password, string salt)
    {
        if (salt.Length > 16) salt = salt.Substring(0, 16);
        byte[] p = Encoding.UTF8.GetBytes(password);
        byte[] s = Encoding.ASCII.GetBytes(salt);

        var mb = new MemoryStream(); W(mb, p, p.Length); W(mb, s, s.Length); W(mb, p, p.Length);
        byte[] b = H(mb.ToArray());

        var ma = new MemoryStream(); W(ma, p, p.Length); W(ma, s, s.Length);
        int n = p.Length;
        while (n > 64) { W(ma, b, 64); n -= 64; }
        W(ma, b, n);
        n = p.Length;
        while (n > 0) { if ((n & 1) != 0) W(ma, b, 64); else W(ma, p, p.Length); n >>= 1; }
        byte[] A = H(ma.ToArray());

        var mdp = new MemoryStream(); for (int i = 0; i < p.Length; i++) W(mdp, p, p.Length);
        byte[] P = Rep(H(mdp.ToArray()), p.Length);

        var mds = new MemoryStream(); for (int i = 0; i < 16 + A[0]; i++) W(mds, s, s.Length);
        byte[] S = Rep(H(mds.ToArray()), s.Length);

        byte[] C = A;
        for (int i = 0; i < 5000; i++)
        {
            var x = new MemoryStream();
            if ((i & 1) != 0) W(x, P, P.Length); else W(x, C, 64);
            if (i % 3 != 0) W(x, S, S.Length);
            if (i % 7 != 0) W(x, P, P.Length);
            if ((i & 1) != 0) W(x, C, 64); else W(x, P, P.Length);
            C = H(x.ToArray());
        }

        int[,] o = { {0,21,42},{22,43,1},{44,2,23},{3,24,45},{25,46,4},{47,5,26},{6,27,48},{28,49,7},{50,8,29},{9,30,51},{31,52,10},
                     {53,11,32},{12,33,54},{34,55,13},{56,14,35},{15,36,57},{37,58,16},{59,17,38},{18,39,60},{40,61,19},{62,20,41} };
        var outp = new StringBuilder();
        for (int i = 0; i < 21; i++) outp.Append(Enc((C[o[i,0]] << 16) | (C[o[i,1]] << 8) | C[o[i,2]], 4));
        outp.Append(Enc(C[63], 2));
        return "$6$" + salt + "$" + outp.ToString();
    }

    // Schreibt den IMAPI2-Ergebnis-Stream in eine ISO-Datei
    public static void WriteIso(string path, object stream, int blockSize, int totalBlocks)
    {
        IStream i = (IStream)stream;
        byte[] buf = new byte[blockSize];
        IntPtr pcb = Marshal.AllocHGlobal(4);
        try
        {
            using (FileStream fs = File.Create(path))
            {
                for (int blk = 0; blk < totalBlocks; blk++)
                {
                    i.Read(buf, blockSize, pcb);
                    int read = Marshal.ReadInt32(pcb);
                    if (read <= 0) break;
                    fs.Write(buf, 0, read);
                }
            }
        }
        finally { Marshal.FreeHGlobal(pcb); }
    }
}
'@
}

# ---------------------------------------------------------------------
#  Allgemein
# ---------------------------------------------------------------------
function Get-HvlPaths { return $script:Paths }

function Write-HvlLog {
    param([Parameter(Mandatory)][string]$Message, [ValidateSet('INFO','OK','WARN','ERR','STEP')][string]$Level = 'INFO')
    $ts = Get-Date -Format 'HH:mm:ss'
    $color = @{ INFO='Gray'; OK='Green'; WARN='Yellow'; ERR='Red'; STEP='Cyan' }[$Level]
    Write-Host "[$ts] $Message" -ForegroundColor $color
    $logFile = Join-Path $script:Paths.Logs ("hvl-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd'))
    Add-Content -Path $logFile -Value "[$(Get-Date -Format s)] [$Level] $Message" -Encoding UTF8
}

function Test-HvlAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Read-HvlJson {
    param([string]$Path, $Default = $null)
    if (Test-Path $Path) {
        $txt = Get-Content -Path $Path -Raw -Encoding UTF8
        if ($txt -and $txt.Trim()) { return ($txt | ConvertFrom-Json) }
    }
    return $Default
}

function Write-HvlJson {
    param([string]$Path, $Object)
    $json = $Object | ConvertTo-Json -Depth 8
    [IO.File]::WriteAllText($Path, $json, (New-Object Text.UTF8Encoding($false)))
}

function Get-HvlDistros { return @(Read-HvlJson (Join-Path $script:Paths.Data 'distros.json')) }
function Get-HvlPackages { return @(Read-HvlJson (Join-Path $script:Paths.Data 'packages.json')) }
function Get-HvlSshCommands { return @(Read-HvlJson (Join-Path $script:Paths.Data 'ssh-commands.json')) }
function Get-HvlDistro { param([string]$Id) return (Get-HvlDistros | Where-Object { $_.id -eq $Id } | Select-Object -First 1) }

function Get-HvlSettings {
    $s = Read-HvlJson $script:Paths.Settings
    if (-not $s) { $s = [pscustomobject]@{} }
    return $s
}
function Save-HvlSettings { param($Settings) Write-HvlJson $script:Paths.Settings $Settings }

function ConvertTo-HvlBase64 { param([string]$Text) return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Text -replace "`r`n", "`n"))) }

function New-HvlRandomString {
    param([int]$Length = 16)
    $chars = './0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz'
    $bytes = New-Object byte[] $Length
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

function Get-HvlPasswordHash {
    param([Parameter(Mandatory)][string]$Password)
    return [HvlNative]::Sha512Crypt($Password, (New-HvlRandomString 16))
}

# ---------------------------------------------------------------------
#  Host / Hyper-V
# ---------------------------------------------------------------------
function Get-HvlHostInfo {
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = @(Get-CimInstance Win32_Processor)
    $isServer = ($os.ProductType -ne 1)
    $hvState = 'Unbekannt'
    $hvTools = $false
    try {
        if ($isServer) {
            $f = Get-WindowsFeature -Name Hyper-V
            $hvState = if ($f.Installed) { 'Installiert' } else { 'Nicht installiert' }
            $t = Get-WindowsFeature -Name RSAT-Hyper-V-Tools
            $hvTools = [bool]$t.Installed
        } else {
            $f = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All
            $hvState = switch ($f.State) { 'Enabled' { 'Installiert' } 'EnablePending' { 'Neustart erforderlich' } default { 'Nicht installiert' } }
            $t = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-Management-PowerShell
            $hvTools = ($t.State -eq 'Enabled')
        }
    } catch { $hvState = "Fehler bei der Pruefung: $($_.Exception.Message)" }

    $sshClient = [bool](Get-Command ssh.exe -ErrorAction SilentlyContinue)
    $edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID
    $supported = $true; $hint = ''
    if (-not $isServer -and $edition -match 'Core|Home') { $supported = $false; $hint = 'Windows Home enthaelt kein Hyper-V. Pro, Enterprise oder Education wird benoetigt.' }
    if ($isServer -and [int]$os.BuildNumber -lt 20348) { $hint = 'Getestet fuer Windows Server 2022 (Build 20348) und neuer.' }

    [pscustomobject]@{
        Caption            = $os.Caption
        Build              = $os.BuildNumber
        Edition            = $edition
        IsServer           = $isServer
        HyperV             = $hvState
        HyperVTools        = $hvTools
        HypervisorPresent  = [bool]$cs.HypervisorPresent
        VirtFirmware       = [bool]($cpu | Select-Object -First 1).VirtualizationFirmwareEnabled
        LogicalCpus        = [int]$cs.NumberOfLogicalProcessors
        RamGB              = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        SshClient          = $sshClient
        Supported          = $supported
        Hint               = $hint
    }
}

function Test-HvlHyperVReady {
    return [bool](Get-Command Get-VM -ErrorAction SilentlyContinue) -and ((Get-HvlHostInfo).HyperV -eq 'Installiert')
}

function Enable-HvlHyperV {
    $info = Get-HvlHostInfo
    if ($info.IsServer) {
        $r = Install-WindowsFeature -Name Hyper-V -IncludeManagementTools
        return [pscustomobject]@{ Success = $r.Success; RestartNeeded = ($r.RestartNeeded -ne 'No') }
    } else {
        $r = Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All -All -NoRestart
        return [pscustomobject]@{ Success = $true; RestartNeeded = [bool]$r.RestartNeeded }
    }
}

function Install-HvlOpenSshClient {
    $cap = Get-WindowsCapability -Online | Where-Object Name -like 'OpenSSH.Client*' | Select-Object -First 1
    if ($cap -and $cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }
}

function Get-HvlSwitches {
    if (-not (Get-Command Get-VMSwitch -ErrorAction SilentlyContinue)) { return @() }
    return @(Get-VMSwitch | Sort-Object @{e={ if ($_.Name -eq 'Default Switch') {0} elseif ($_.SwitchType -eq 'External') {1} else {2} }}, Name)
}

function New-HvlExternalSwitch {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$AdapterName)
    New-VMSwitch -Name $Name -NetAdapterName $AdapterName -AllowManagementOS $true | Out-Null
}

# ---------------------------------------------------------------------
#  ISO: neueste Version ermitteln, pruefen, herunterladen
# ---------------------------------------------------------------------
function Get-HvlWeb {
    param([string]$Url)
    $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 30 -Headers @{ 'User-Agent' = 'HyperV-Linux-Installer' }
    if ($r.Content -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($r.Content) }
    return [string]$r.Content
}

function ConvertTo-HvlVersion {
    param([string]$Text)
    $parts = @((($Text -replace '[^\d.]', '').Trim('.')).Split('.') | Where-Object { $_ -ne '' })
    while ($parts.Count -lt 2) { $parts += '0' }
    if ($parts.Count -gt 4) { $parts = $parts[0..3] }
    return [version]($parts -join '.')
}

function Get-HvlMaxVersion {
    param([string[]]$Versions)
    return ($Versions | Sort-Object { ConvertTo-HvlVersion $_ } | Select-Object -Last 1)
}

# Liest SHA256SUMS (GNU-Format) oder CHECKSUM (BSD-Format) und liefert Datei->Hash
function ConvertFrom-HvlChecksums {
    param([string]$Text)
    $map = @{}
    foreach ($line in ($Text -split "`n")) {
        $l = $line.Trim()
        if ($l -match '^([0-9a-fA-F]{64})\s+\*?(\S+)$') { $map[$Matches[2]] = $Matches[1].ToLower() }
        elseif ($l -match '^SHA256\s*\((.+)\)\s*=\s*([0-9a-fA-F]{64})$') { $map[$Matches[1]] = $Matches[2].ToLower() }
    }
    return $map
}

function Select-HvlNewestFile {
    param([hashtable]$Map, [string]$Pattern)   # Pattern mit Gruppe 1 = Version
    $cands = @()
    foreach ($f in $Map.Keys) { if ($f -match $Pattern) { $cands += [pscustomobject]@{ File = $f; Version = $Matches[1]; Sha = $Map[$f] } } }
    if (-not $cands) { return $null }
    $best = Get-HvlMaxVersion ($cands | ForEach-Object Version)
    return ($cands | Where-Object Version -eq $best | Select-Object -First 1)
}

function Resolve-HvlIso {
    <# Liefert @{ Name; FileName; Url; Sha256; Version } der aktuellsten ISO fuer den Resolver #>
    param([Parameter(Mandatory)][string]$Resolver)

    switch ($Resolver) {
        { $_ -in 'ubuntu-server','ubuntu-desktop' } {
            $idx = Get-HvlWeb 'https://releases.ubuntu.com/'
            $vers = [regex]::Matches($idx, 'href="(\d{2})\.04/"') | ForEach-Object { $_.Groups[1].Value } | Where-Object { [int]$_ % 2 -eq 0 }
            $major = ($vers | Sort-Object { [int]$_ } | Select-Object -Last 1) + '.04'
            $sums = ConvertFrom-HvlChecksums (Get-HvlWeb "https://releases.ubuntu.com/$major/SHA256SUMS")
            $kind = if ($Resolver -eq 'ubuntu-server') { 'live-server' } else { 'desktop' }
            $n = Select-HvlNewestFile $sums "^ubuntu-([\d.]+)-$kind-amd64\.iso$"
            if (-not $n) { throw "Keine Ubuntu-ISO ($kind) fuer $major gefunden." }
            return [pscustomobject]@{ FileName = $n.File; Url = "https://releases.ubuntu.com/$major/$($n.File)"; Sha256 = $n.Sha; Version = $n.Version }
        }
        'kubuntu' {
            $idx = Get-HvlWeb 'https://cdimage.ubuntu.com/kubuntu/releases/'
            $vers = [regex]::Matches($idx, 'href="(\d{2})\.04/"') | ForEach-Object { $_.Groups[1].Value } | Where-Object { [int]$_ % 2 -eq 0 }
            $major = ($vers | Sort-Object { [int]$_ } | Select-Object -Last 1) + '.04'
            $base = "https://cdimage.ubuntu.com/kubuntu/releases/$major/release"
            $sums = ConvertFrom-HvlChecksums (Get-HvlWeb "$base/SHA256SUMS")
            $n = Select-HvlNewestFile $sums '^kubuntu-([\d.]+)-desktop-amd64\.iso$'
            if (-not $n) { throw "Keine Kubuntu-ISO fuer $major gefunden." }
            return [pscustomobject]@{ FileName = $n.File; Url = "$base/$($n.File)"; Sha256 = $n.Sha; Version = $n.Version }
        }
        'debian' {
            $base = 'https://cdimage.debian.org/debian-cd/current/amd64/iso-cd'
            $sums = ConvertFrom-HvlChecksums (Get-HvlWeb "$base/SHA256SUMS")
            $n = Select-HvlNewestFile $sums '^debian-([\d.]+)-amd64-netinst\.iso$'
            if (-not $n) { throw 'Keine Debian-Netinst-ISO gefunden.' }
            return [pscustomobject]@{ FileName = $n.File; Url = "$base/$($n.File)"; Sha256 = $n.Sha; Version = $n.Version }
        }
        'kali' {
            $base = 'https://cdimage.kali.org/current'
            $sums = ConvertFrom-HvlChecksums (Get-HvlWeb "$base/SHA256SUMS")
            $n = Select-HvlNewestFile $sums '^kali-linux-([\d.]+[a-z]?)-installer-amd64\.iso$'
            if (-not $n) { throw 'Keine Kali-Installer-ISO gefunden.' }
            return [pscustomobject]@{ FileName = $n.File; Url = "$base/$($n.File)"; Sha256 = $n.Sha; Version = $n.Version }
        }
        'fedora-netinst' {
            $rel = (Get-HvlWeb 'https://fedoraproject.org/releases.json') | ConvertFrom-Json
            $c = @($rel | Where-Object { $_.arch -eq 'x86_64' -and $_.link -match 'Server-netinst-x86_64' -and $_.version -match '^\d+$' })
            $max = ($c | ForEach-Object { [int]$_.version } | Sort-Object | Select-Object -Last 1)
            $e = $c | Where-Object { [int]$_.version -eq $max } | Select-Object -First 1
            if (-not $e) { throw 'Keine Fedora-Netinst-ISO gefunden.' }
            return [pscustomobject]@{ FileName = ($e.link -split '/')[-1]; Url = $e.link; Sha256 = ([string]$e.sha256).ToLower(); Version = [string]$max }
        }
        { $_ -in 'rocky','alma' } {
            foreach ($m in 12,11,10,9) {
                if ($Resolver -eq 'rocky') { $base = "https://download.rockylinux.org/pub/rocky/$m/isos/x86_64"; $pat = '^Rocky-([\d.]+)-x86_64-minimal\.iso$' }
                else { $base = "https://repo.almalinux.org/almalinux/$m/isos/x86_64"; $pat = '^AlmaLinux-([\d.]+)-x86_64-minimal\.iso$' }
                try { $txt = Get-HvlWeb "$base/CHECKSUM" } catch { continue }
                $n = Select-HvlNewestFile (ConvertFrom-HvlChecksums $txt) $pat
                if ($n) { return [pscustomobject]@{ FileName = $n.File; Url = "$base/$($n.File)"; Sha256 = $n.Sha; Version = $n.Version } }
            }
            throw "Keine $Resolver-ISO gefunden."
        }
        'mint' {
            $base = 'https://mirrors.edge.kernel.org/linuxmint/stable'
            $idx = Get-HvlWeb "$base/"
            $vers = [regex]::Matches($idx, 'href="(\d+(?:\.\d+)?)/"') | ForEach-Object { $_.Groups[1].Value }
            $v = Get-HvlMaxVersion $vers
            $sums = ConvertFrom-HvlChecksums (Get-HvlWeb "$base/$v/sha256sum.txt")
            $n = Select-HvlNewestFile $sums '^linuxmint-([\d.]+)-cinnamon-64bit\.iso$'
            if (-not $n) { throw 'Keine Linux-Mint-ISO gefunden.' }
            return [pscustomobject]@{ FileName = $n.File; Url = "$base/$v/$($n.File)"; Sha256 = $n.Sha; Version = $n.Version }
        }
        'tumbleweed' {
            $url = 'https://download.opensuse.org/tumbleweed/iso/openSUSE-Tumbleweed-DVD-x86_64-Current.iso'
            $sha = ((Get-HvlWeb "$url.sha256").Trim() -split '\s+')[0].ToLower()
            return [pscustomobject]@{ FileName = 'openSUSE-Tumbleweed-DVD-x86_64-Current.iso'; Url = $url; Sha256 = $sha; Version = 'Snapshot ' + $sha.Substring(0,8) }
        }
        default { throw "Unbekannter Resolver: $Resolver" }
    }
}

function Get-HvlIsoStatus {
    <# Prueft lokal (und optional online), ob die aktuellste ISO vorhanden ist #>
    param([Parameter(Mandatory)]$Distro, [switch]$Online)
    $result = [ordered]@{ Remote = $null; LocalPath = $null; Status = 'Unbekannt'; Message = '' }
    $prefix = @{ 'ubuntu-server'='ubuntu-*-live-server-amd64.iso'; 'ubuntu-desktop'='ubuntu-*-desktop-amd64.iso'; 'kubuntu'='kubuntu-*-desktop-amd64.iso'
                 'debian'='debian-*-amd64-netinst.iso'; 'kali'='kali-linux-*-installer-amd64.iso'; 'fedora-netinst'='Fedora-Server-netinst-x86_64-*.iso'
                 'rocky'='Rocky-*-x86_64-minimal.iso'; 'alma'='AlmaLinux-*-x86_64-minimal.iso'; 'mint'='linuxmint-*-cinnamon-64bit.iso'
                 'tumbleweed'='openSUSE-Tumbleweed-DVD-x86_64-Current.iso' }[$Distro.iso]
    $local = @(Get-ChildItem -Path $script:Paths.Iso -Filter $prefix -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
    if ($local) { $result.LocalPath = $local[-1].FullName }

    if ($Online) {
        try {
            $r = Resolve-HvlIso $Distro.iso
            $result.Remote = $r
            $target = Join-Path $script:Paths.Iso $r.FileName
            $sidecar = "$target.sha256"
            if ((Test-Path $target) -and (Test-Path $sidecar) -and ((Get-Content $sidecar -Raw).Trim() -eq $r.Sha256)) {
                $result.LocalPath = $target; $result.Status = 'Aktuell'; $result.Message = "Aktuellste Version $($r.Version) ist vorhanden."
            } elseif (Test-Path $target) {
                $result.LocalPath = $target; $result.Status = 'Ungeprueft'; $result.Message = "$($r.FileName) ist vorhanden, Pruefsumme wird vor der Installation kontrolliert."
            } else {
                $result.Status = 'Fehlt'
                $result.Message = "Neueste Version: $($r.FileName). " + $(if ($result.LocalPath) { "Lokal liegt nur eine aeltere ISO." } else { 'Noch nicht heruntergeladen.' })
            }
        } catch {
            $result.Status = if ($result.LocalPath) { 'Offline' } else { 'Fehler' }
            $result.Message = "Online-Pruefung fehlgeschlagen: $($_.Exception.Message)" + $(if ($result.LocalPath) { " Lokale ISO wird verwendet." } else { '' })
        }
    } else {
        $result.Status = if ($result.LocalPath) { 'Vorhanden' } else { 'Fehlt' }
        $result.Message = if ($result.LocalPath) { "Lokal: $(Split-Path $result.LocalPath -Leaf)" } else { 'Noch keine ISO im Programmordner.' }
    }
    return [pscustomobject]$result
}

function Save-HvlIso {
    <# Laedt die ISO (fortsetzbar) mit curl.exe herunter und prueft die SHA256-Summe #>
    param([Parameter(Mandatory)]$Remote)
    $target = Join-Path $script:Paths.Iso $Remote.FileName
    $sidecar = "$target.sha256"
    if ((Test-Path $target) -and (Test-Path $sidecar) -and ((Get-Content $sidecar -Raw).Trim() -eq $Remote.Sha256)) {
        Write-HvlLog "ISO bereits vorhanden und geprueft: $($Remote.FileName)" OK
        return $target
    }
    if (Test-Path $target) {
        Write-HvlLog "Pruefe vorhandene ISO $($Remote.FileName) ..." STEP
        if ((Get-FileHash $target -Algorithm SHA256).Hash.ToLower() -eq $Remote.Sha256) {
            Set-Content -Path $sidecar -Value $Remote.Sha256 -Encoding ASCII
            Write-HvlLog 'Pruefsumme stimmt.' OK
            return $target
        }
        Write-HvlLog 'Vorhandene Datei ist unvollstaendig oder veraltet, Download wird fortgesetzt/neu gestartet.' WARN
    }
    $part = "$target.part"
    if ((Test-Path $target) -and -not (Test-Path $part)) { Move-Item $target $part -Force }
    Write-HvlLog "Lade $($Remote.Url) herunter ..." STEP
    $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
    for ($try = 1; $try -le 3; $try++) {
        & $curl -L --fail --retry 5 --retry-delay 5 -C - -o $part $Remote.Url
        if ($LASTEXITCODE -eq 0) { break }
        if ($LASTEXITCODE -eq 33) { Remove-Item $part -Force -ErrorAction SilentlyContinue }   # Server kann nicht fortsetzen
        Write-HvlLog "Download-Versuch $try fehlgeschlagen (curl Code $LASTEXITCODE)." WARN
    }
    if ($LASTEXITCODE -ne 0) { throw 'Download fehlgeschlagen.' }
    Write-HvlLog 'Pruefe SHA256-Summe ...' STEP
    $hash = (Get-FileHash $part -Algorithm SHA256).Hash.ToLower()
    if ($Remote.Sha256 -and $hash -ne $Remote.Sha256) {
        Remove-Item $part -Force
        throw "Pruefsumme falsch (erwartet $($Remote.Sha256), erhalten $hash). Datei wurde geloescht."
    }
    Move-Item $part $target -Force
    Set-Content -Path $sidecar -Value $hash -Encoding ASCII
    Write-HvlLog "ISO gespeichert: $target" OK
    return $target
}

# ---------------------------------------------------------------------
#  Seed-Medien (cloud-init / preseed / kickstart)
# ---------------------------------------------------------------------
function New-HvlIsoImage {
    param([Parameter(Mandatory)][string]$SourceDir, [Parameter(Mandatory)][string]$VolumeName, [Parameter(Mandatory)][string]$Path)
    $fsi = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $fsi.ChooseImageDefaultsForMediaType(13)   # setzt Standardwerte (u.a. nur UDF) - darum ZUERST aufrufen
    $fsi.FileSystemsToCreate = 3               # ISO9660 + Joliet (cloud-init, GRUB und Anaconda erwarten ISO9660)
    $fsi.VolumeName = $VolumeName
    $fsi.Root.AddTree($SourceDir, $false)
    $img = $fsi.CreateResultImage()
    if (Test-Path $Path) { Remove-Item $Path -Force }
    [HvlNative]::WriteIso($Path, $img.ImageStream, $img.BlockSize, $img.TotalBlocks)
    [Runtime.InteropServices.Marshal]::ReleaseComObject($fsi) | Out-Null
}

function New-HvlCpio {
    <# Erzeugt ein unkomprimiertes cpio-Archiv (newc) - wird als zusaetzliche initrd geladen #>
    param([Parameter(Mandatory)][hashtable]$Files, [Parameter(Mandatory)][string]$Path)
    $ms = New-Object IO.MemoryStream
    $ascii = [Text.Encoding]::ASCII
    $ino = 1
    $add = {
        param($name, [byte[]]$data, $mode)
        $nameBytes = $ascii.GetBytes($name + [char]0)
        $fields = @($ino, $mode, 0, 0, 1, 0, $data.Length, 0, 0, 0, 0, $nameBytes.Length, 0)
        $hdr = '070701' + (($fields | ForEach-Object { '{0:X8}' -f [int]$_ }) -join '')
        $hb = $ascii.GetBytes($hdr)
        $ms.Write($hb, 0, $hb.Length); $ms.Write($nameBytes, 0, $nameBytes.Length)
        while ($ms.Length % 4) { $ms.WriteByte(0) }
        if ($data.Length) { $ms.Write($data, 0, $data.Length) }
        while ($ms.Length % 4) { $ms.WriteByte(0) }
    }
    foreach ($k in $Files.Keys) {
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes(($Files[$k] -replace "`r`n", "`n"))
        & $add $k $bytes 0x81A4
        $ino++
    }
    & $add 'TRAILER!!!' (New-Object byte[] 0) 0
    [IO.File]::WriteAllBytes($Path, $ms.ToArray())
}

function Get-HvlPostScript {
    <# Shell-Skript, das am Ende der Installation im Zielsystem laeuft #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)]$Distro)
    $u = $Job.User
    $lines = @('#!/bin/sh', '# HyperV-Linux-Installer Post-Install', 'set +e', "U='$u'", 'H=$(getent passwd "$U" | cut -d: -f6)')
    # Bei Ubuntu (subiquity) legt cloud-init Benutzer + Schluessel erst beim ersten Start an (autoinstall: ssh.authorized-keys)
    if ($Job.PublicKey -and $Distro.installer -ne 'subiquity') {
        $lines += 'mkdir -p "$H/.ssh"'
        $lines += "echo '$($Job.PublicKey)' >> `"`$H/.ssh/authorized_keys`""
        $lines += 'chmod 700 "$H/.ssh"; chmod 600 "$H/.ssh/authorized_keys"; chown -R "$U": "$H/.ssh"'
        $lines += 'command -v restorecon >/dev/null 2>&1 && restorecon -R "$H/.ssh"'
    }
    if ($Job.NoPasswdSudo) {
        $lines += 'echo "$U ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-hvl-$U; chmod 440 /etc/sudoers.d/90-hvl-$U'
    }
    if ($Job.InstallSsh) {
        $lines += 'systemctl enable ssh 2>/dev/null || systemctl enable sshd 2>/dev/null'
    }
    if ($Distro.installer -eq 'debian-installer') {
        # Installations-DVD aus den Paketquellen nehmen, sonst wartet apt auf "Bitte CD einlegen"
        $lines += 'sed -i "s/^deb cdrom:/# deb cdrom:/" /etc/apt/sources.list'
        $lines += 'export DEBIAN_FRONTEND=noninteractive'
        $lines += 'apt-get update < /dev/null'
    }
    if ($Job.AutoUpdates) {
        $lines += (Get-HvlAutoUpdateScript -Distro $Distro) -split "`n"
    }
    if ($Distro.pkgFlavor -eq 'kali') {
        # Kali-Werkzeuge erst hier: ein Abhaengigkeitsproblem in Kali Rolling bricht so nicht die ganze Installation ab
        $lines += 'echo "deb http://http.kali.org/kali kali-rolling main contrib non-free non-free-firmware" > /etc/apt/sources.list'
        $lines += 'apt-get update < /dev/null'
        $lines += 'apt-get install -y kali-linux-default < /dev/null || apt-get install -y kali-tools-top10 < /dev/null || echo "WARNUNG: Kali-Werkzeuge nicht installiert - spaeter: sudo apt install kali-linux-default"'
    }
    if ($Distro.pkgFamily -eq 'dnf') {
        $lines += 'dnf -y install hyperv-daemons >/dev/null 2>&1; systemctl enable hypervkvpd hypervvssd 2>/dev/null'
    }
    if ($Distro.installer -eq 'subiquity') {
        if ($Distro.desktop -ne 'none') {
            $lines += 'printf "network:\n  version: 2\n  renderer: NetworkManager\n" > /etc/netplan/01-network-manager-all.yaml'
            $lines += 'rm -f /etc/netplan/00-installer-config.yaml /etc/netplan/50-cloud-init.yaml; chmod 600 /etc/netplan/*.yaml'
        }
    }
    if ($Distro.desktop -ne 'none') { $lines += 'systemctl set-default graphical.target' }
    if ($Job.InstallRdp) {
        # in einer Subshell, damit ein Fehler hier den Rest nicht abbricht
        $lines += '('
        $lines += (Get-HvlRdpSetupScript) -split "`n"
        $lines += ')'
    }
    $lines += 'exit 0'
    return ($lines -join "`n") + "`n"
}

function Get-HvlRdpSetupScript {
    <# Richtet xrdp im Gast ein (als root ausfuehren). Waehlt eine X11-faehige Desktop-Sitzung:
       KDE (X11), Xfce, Cinnamon, MATE, LXQt - sonst (GNOME, Server) wird Xfce nachinstalliert. #>
    return @'
# --- Remote-Desktop (xrdp) ---
export DEBIAN_FRONTEND=noninteractive
PM=""
command -v apt-get >/dev/null 2>&1 && PM=apt
[ -z "$PM" ] && command -v dnf >/dev/null 2>&1 && PM=dnf
[ -z "$PM" ] && command -v zypper >/dev/null 2>&1 && PM=zypper
hvl_inst() {
    case "$PM" in
        apt) apt-get install -y --no-install-recommends "$@" < /dev/null ;;
        dnf) dnf -y install "$@" ;;
        zypper) zypper -n install "$@" ;;
        *) return 1 ;;
    esac
}
echo ">>> Remote-Desktop: installiere xrdp ..."
if [ "$PM" = apt ]; then apt-get update < /dev/null >/dev/null; fi
if [ "$PM" = dnf ] && grep -qiE '^ID="?(rocky|almalinux|rhel|centos)' /etc/os-release; then
    dnf -y install epel-release; command -v crb >/dev/null 2>&1 && crb enable
fi
hvl_inst xrdp
hvl_inst xorgxrdp
if [ ! -x /usr/sbin/xrdp ] && ! command -v xrdp >/dev/null 2>&1; then
    echo "FEHLER: xrdp konnte nicht installiert werden."; exit 1
fi
S=""
if command -v startplasma-x11 >/dev/null 2>&1; then
    S=startplasma-x11
elif command -v startplasma-wayland >/dev/null 2>&1; then
    echo ">>> KDE Plasma: installiere die X11-Sitzung fuer RDP ..."
    case "$PM" in
        apt) hvl_inst plasma-session-x11 || hvl_inst plasma-workspace-x11 ;;
        dnf) hvl_inst plasma-workspace-x11 ;;
        zypper) hvl_inst plasma6-session-x11 ;;
    esac
    command -v startplasma-x11 >/dev/null 2>&1 && S=startplasma-x11
fi
if [ -z "$S" ]; then
    for c in startxfce4 cinnamon-session mate-session startlxqt; do
        if command -v $c >/dev/null 2>&1; then S=$c; break; fi
    done
fi
if [ -z "$S" ]; then
    echo ">>> Kein RDP-faehiger Desktop gefunden (z. B. GNOME oder Server) - installiere Xfce fuer RDP ..."
    case "$PM" in
        apt) hvl_inst xfce4 xfce4-terminal xfce4-notifyd dbus-x11 fonts-dejavu-core ;;
        dnf) dnf -y install @xfce-desktop-environment || dnf -y group install xfce-desktop ;;
        zypper) zypper -n install -t pattern xfce ;;
    esac
    command -v startxfce4 >/dev/null 2>&1 && S=startxfce4
fi
if [ -z "$S" ]; then echo "FEHLER: Keine Desktop-Sitzung fuer RDP verfuegbar."; exit 1; fi
getent group ssl-cert >/dev/null 2>&1 && usermod -aG ssl-cert xrdp 2>/dev/null
W=/etc/xrdp/startwm.sh
if [ -f $W ] && [ ! -f $W.hvl-orig ]; then cp $W $W.hvl-orig; fi
cat > $W <<HVLWM
#!/bin/sh
# HyperV-Linux-Installer: Desktop-Sitzung fuer RDP
if [ -r /etc/profile ]; then . /etc/profile; fi
if [ -r /etc/default/locale ]; then . /etc/default/locale; export LANG LANGUAGE; fi
unset DBUS_SESSION_BUS_ADDRESS
unset WAYLAND_DISPLAY
export XDG_SESSION_TYPE=x11
if command -v dbus-run-session >/dev/null 2>&1; then exec dbus-run-session -- $S; else exec $S; fi
HVLWM
chmod 755 $W
# Verhindert die Passwort-Abfrage "Farbverwaltetes Geraet erstellen" in RDP-Sitzungen
if [ -d /etc/polkit-1 ]; then
    mkdir -p /etc/polkit-1/rules.d
    cat > /etc/polkit-1/rules.d/45-hvl-xrdp-colord.rules <<'HVLPK'
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.color-manager.") == 0) { return polkit.Result.YES; }
});
HVLPK
fi
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then ufw allow 3389/tcp; fi
if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port=3389/tcp; firewall-cmd --reload
elif command -v firewall-offline-cmd >/dev/null 2>&1; then
    firewall-offline-cmd --add-port=3389/tcp
fi
systemctl enable xrdp 2>/dev/null
systemctl enable xrdp-sesman 2>/dev/null
systemctl restart xrdp 2>/dev/null
echo ">>> Remote-Desktop (xrdp) eingerichtet: Sitzung $S, Port 3389."
'@
}

function New-HvlRdpFile {
    <# Erzeugt eine .rdp-Datei fuer die Windows-Remotedesktopverbindung (mstsc) #>
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Ip, [switch]$FullScreen, [int]$Width = 1600, [int]$Height = 900)
    $dir = Join-Path $script:Paths.Root 'rdp'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $f = Join-Path $dir (($Entry.Name -replace '[\\/:*?"<>|]', '_') + '.rdp')
    $mode = 1
    if ($FullScreen) { $mode = 2 }
    $lines = @(
        "full address:s:$Ip", "username:s:$($Entry.User)",
        "screen mode id:i:$mode", "desktopwidth:i:$Width", "desktopheight:i:$Height",
        'dynamic resolution:i:1', 'smart sizing:i:0', 'session bpp:i:32', 'use multimon:i:0',
        'redirectclipboard:i:1', 'audiomode:i:2', 'redirectprinters:i:0', 'redirectdrives:i:0',
        'authentication level:i:0', 'prompt for credentials:i:0', 'enablecredsspsupport:i:0', 'negotiate security layer:i:1',
        'connection type:i:7', 'networkautodetect:i:1', 'autoreconnection enabled:i:1'
    )
    [IO.File]::WriteAllLines($f, $lines, [Text.Encoding]::Unicode)
    return $f
}

function Open-HvlRdp {
    <# Oeffnet den Linux-Desktop der VM in der Windows-Remotedesktopverbindung #>
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Ip, [switch]$FullScreen, [int]$Width = 1600, [int]$Height = 900)
    $f = New-HvlRdpFile -Entry $Entry -Ip $Ip -FullScreen:$FullScreen -Width $Width -Height $Height
    Start-Process -FilePath 'mstsc.exe' -ArgumentList ('"' + $f + '"')
    return $f
}

function Get-HvlAutoUpdateScript {
    <# Richtet automatische Updates im Gast ein (unattended-upgrades bzw. dnf-automatic) #>
    param([Parameter(Mandatory)]$Distro)
    switch ($Distro.pkgFamily) {
        'apt' {
            return @'
export DEBIAN_FRONTEND=noninteractive
apt-get install -y unattended-upgrades apt-listchanges < /dev/null
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Download-Upgradeable-Packages "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
systemctl enable --now unattended-upgrades 2>/dev/null
'@
        }
        'dnf' {
            return @'
if dnf install -y dnf-automatic 2>/dev/null; then :; else dnf install -y dnf5-plugin-automatic; fi
mkdir -p /etc/dnf
if [ -f /etc/dnf/automatic.conf ]; then sed -i 's/^apply_updates.*/apply_updates = yes/' /etc/dnf/automatic.conf; else printf "[commands]\napply_updates = yes\nupgrade_type = default\n" > /etc/dnf/automatic.conf; fi
systemctl enable --now dnf-automatic.timer 2>/dev/null || systemctl enable --now dnf5-automatic.timer 2>/dev/null
'@
        }
        default { return 'echo "Automatische Updates: fuer diese Distribution bitte die Windows-Aufgabe im Tool nutzen."' }
    }
}

function New-HvlSeedIso {
    <# Baut das Seed-Medium fuer die automatische Installation und liefert den Pfad #>
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)]$Distro)
    $dir = Join-Path $script:Paths.Seeds $Job.VmName
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    New-Item -ItemType Directory -Path $dir | Out-Null
    $utf8 = New-Object Text.UTF8Encoding($false)
    $post = Get-HvlPostScript -Job $Job -Distro $Distro
    $postB64 = ConvertTo-HvlBase64 $post
    $label = 'CIDATA'

    # GRUB-Konfiguration auf dem Seed-Medium (wird per Tastatureingabe geladen)
    $grub = @"
set timeout=0
set default=0
# configfile startet einen neuen Kontext ohne die Variablen der Kommandozeile - Seed-Medium hier erneut suchen
search --no-floppy --label --set=seed CIDATA
menuentry "HyperV-Linux-Installer: automatische Installation" {
  search --no-floppy --label --set=seed CIDATA
  if [ -f /casper/vmlinuz ]; then
    linux /casper/vmlinuz autoinstall ds=nocloud ---
    if [ -f /casper/initrd ]; then initrd /casper/initrd; elif [ -f /casper/initrd.gz ]; then initrd /casper/initrd.gz; else initrd /casper/initrd.lz; fi
  elif [ -f /install.amd/vmlinuz ]; then
    linux /install.amd/vmlinuz priority=critical debian-installer/locale=$($Job.Locale) debian-installer/country=$($Job.Locale.Substring(3,2)) keyboard-configuration/xkb-keymap=$($Job.Keyboard) ---
    if [ -n "`$seed" ]; then initrd /install.amd/initrd.gz (`$seed)/preseed.cpio; else echo "Seed-Medium CIDATA nicht gefunden - Installer startet ohne Antwortdatei."; sleep 5; initrd /install.amd/initrd.gz; fi
  else
    echo "Kein bekannter Installer-Kernel gefunden."
    sleep 10
  fi
}
"@

    switch ($Distro.installer) {
        'subiquity' {
            $pkgs = @('linux-cloud-tools-generic', 'curl') + @($Distro.extraPackages)
            if ($Job.InstallSsh) { $pkgs += 'openssh-server' }
            $yamlPkgs = ($pkgs | Where-Object { $_ } | ForEach-Object { "    - $_" }) -join "`n"
            $keys = if ($Job.PublicKey) { "    authorized-keys:`n      - '$($Job.PublicKey)'" } else { '    authorized-keys: []' }
            $sshInstall = if ($Job.InstallSsh) { 'true' } else { 'false' }
            $userData = @"
#cloud-config
autoinstall:
  version: 1
  interactive-sections: []
  locale: $($Job.Locale)
  keyboard:
    layout: $($Job.Keyboard)
  timezone: $($Job.Timezone)
  identity:
    hostname: $($Job.Hostname)
    realname: '$($Job.User)'
    username: $($Job.User)
    password: '$($Job.PasswordHash)'
  ssh:
    install-server: $sshInstall
    allow-pw: true
$keys
  storage:
    layout:
      name: lvm
      sizing-policy: all
  updates: security
  packages:
$yamlPkgs
  late-commands:
    - curtin in-target -- sh -c 'echo $postB64 | base64 -d > /root/hvl-post.sh && sh /root/hvl-post.sh > /root/hvl-post.log 2>&1'
  shutdown: reboot
"@
            [IO.File]::WriteAllText((Join-Path $dir 'user-data'), ($userData -replace "`r`n", "`n"), $utf8)
            [IO.File]::WriteAllText((Join-Path $dir 'meta-data'), "instance-id: $($Job.Hostname)`nlocal-hostname: $($Job.Hostname)`n", $utf8)
            [IO.File]::WriteAllText((Join-Path $dir 'hvl.cfg'), ($grub -replace "`r`n", "`n"), $utf8)
        }
        'debian-installer' {
            $isKali = ($Distro.pkgFlavor -eq 'kali')
            $mirrorHost = if ($isKali) { 'http.kali.org' } else { 'deb.debian.org' }
            $mirrorDir  = if ($isKali) { '/kali' } else { '/debian' }
            $tasks = @($Distro.tasks)
            if ($Job.InstallSsh -and -not $isKali) { $tasks += 'ssh-server' }
            $include = @('sudo', 'curl', 'hyperv-daemons') + @($Distro.extraPackages)
            if ($Job.InstallSsh) { $include += 'openssh-server' }
            $kaliExtra = if ($isKali) { @"
d-i mirror/suite string kali-rolling
d-i mirror/codename string kali-rolling
d-i apt-setup/use_mirror boolean true
d-i apt-setup/services-select multiselect
d-i apt-setup/security_host string
d-i apt-setup/enable-source-repositories boolean false
d-i apt-setup/contrib boolean true
d-i apt-setup/non-free boolean true
d-i apt-setup/non-free-firmware boolean true
"@ } else { @"
d-i apt-setup/non-free-firmware boolean true
d-i apt-setup/contrib boolean true
"@ }
            $preseed = @"
# Preseed erzeugt vom HyperV-Linux-Installer
d-i debian-installer/locale string $($Job.Locale)
d-i debian-installer/language string $($Job.Locale.Substring(0,2))
d-i debian-installer/country string $($Job.Locale.Substring(3,2))
d-i localechooser/supported-locales multiselect $($Job.Locale)
d-i localechooser/shortlist select $($Job.Locale.Substring(3,2))
d-i countrychooser/shortlist select $($Job.Locale.Substring(3,2))
d-i keyboard-configuration/xkb-keymap select $($Job.Keyboard)
d-i netcfg/choose_interface select auto
d-i netcfg/get_hostname string $($Job.Hostname)
d-i netcfg/get_domain string localdomain
d-i netcfg/hostname string $($Job.Hostname)
d-i netcfg/wireless_wep string
d-i hw-detect/load_firmware boolean true
d-i mirror/country string manual
d-i mirror/http/hostname string $mirrorHost
d-i mirror/http/directory string $mirrorDir
d-i mirror/http/proxy string
$kaliExtra
d-i passwd/root-login boolean false
d-i passwd/make-user boolean true
d-i passwd/user-fullname string $($Job.User)
d-i passwd/username string $($Job.User)
d-i passwd/user-password-crypted password $($Job.PasswordHash)
d-i user-setup/allow-password-weak boolean true
d-i clock-setup/utc boolean true
d-i time/zone string $($Job.Timezone)
d-i clock-setup/ntp boolean true
d-i partman-auto/disk string /dev/sda
d-i partman-auto/method string lvm
d-i partman-auto-lvm/guided_size string max
d-i partman-lvm/device_remove_lvm boolean true
d-i partman-md/device_remove_md boolean true
d-i partman-lvm/confirm boolean true
d-i partman-lvm/confirm_nooverwrite boolean true
d-i partman-auto/choose_recipe select atomic
d-i partman-partitioning/confirm_write_new_label boolean true
d-i partman/choose_partition select finish
d-i partman/confirm boolean true
d-i partman/confirm_nooverwrite boolean true
d-i partman-efi/non_efi_system boolean true
d-i apt-setup/cdrom/set-first boolean false
d-i apt-setup/cdrom/set-next boolean false
d-i apt-setup/disable-cdrom-entries boolean true
tasksel tasksel/first multiselect $($tasks -join ', ')
d-i pkgsel/include string $($include -join ' ')
d-i pkgsel/upgrade select full-upgrade
d-i pkgsel/update-policy select none
popularity-contest popularity-contest/participate boolean false
d-i grub-installer/only_debian boolean true
d-i grub-installer/with_other_os boolean true
d-i grub-installer/bootdev string default
d-i grub-installer/force-efi-extra-removable boolean true
d-i finish-install/reboot_in_progress note
d-i cdrom-detect/eject boolean true
d-i preseed/late_command string in-target sh -c 'echo $postB64 | base64 -d > /root/hvl-post.sh && sh /root/hvl-post.sh > /root/hvl-post.log 2>&1'
"@
            $preseed = $preseed -replace "`r`n", "`n"
            [IO.File]::WriteAllText((Join-Path $dir 'preseed.cfg'), $preseed, $utf8)
            New-HvlCpio -Files @{ 'preseed.cfg' = $preseed } -Path (Join-Path $dir 'preseed.cpio')
            [IO.File]::WriteAllText((Join-Path $dir 'hvl.cfg'), ($grub -replace "`r`n", "`n"), $utf8)
        }
        'anaconda' {
            $label = 'OEMDRV'
            if ($Distro.pkgFlavor -eq 'fedora') {
                $v = $Job.IsoVersion
                $source = "url --mirrorlist=`"https://mirrors.fedoraproject.org/mirrorlist?repo=fedora-$v&arch=x86_64`"`nrepo --name=updates --mirrorlist=`"https://mirrors.fedoraproject.org/mirrorlist?repo=updates-released-f$v&arch=x86_64`""
                $part = 'autopart'
            } else {
                $source = 'cdrom'
                $part = 'autopart --type=lvm'
            }
            $sshSvc = if ($Job.InstallSsh) { 'services --enabled=sshd' } else { '' }
            $fw = if ($Job.InstallSsh) { 'firewall --enabled --service=ssh' } else { 'firewall --enabled' }
            $pk = @("@^$($Distro.environment)", 'hyperv-daemons', 'curl') + @($Distro.extraPackages)
            if ($Job.InstallSsh) { $pk += 'openssh-server' }
            $ks = @"
# Kickstart erzeugt vom HyperV-Linux-Installer
text
lang $($Job.Locale)
keyboard --vckeymap=$($Job.Keyboard) --xlayouts='$($Job.Keyboard)'
timezone $($Job.Timezone) --utc
network --bootproto=dhcp --device=link --activate --hostname=$($Job.Hostname)
$source
zerombr
clearpart --all --initlabel
$part
bootloader
rootpw --lock
user --name=$($Job.User) --groups=wheel --password=$($Job.PasswordHash) --iscrypted
$sshSvc
$fw
selinux --enforcing
firstboot --disable
reboot --eject

%packages --ignoremissing
$($pk -join "`n")
%end

%post --log=/root/hvl-post.log
echo $postB64 | base64 -d > /root/hvl-post.sh
sh /root/hvl-post.sh
%end
"@
            [IO.File]::WriteAllText((Join-Path $dir 'ks.cfg'), ($ks -replace "`r`n", "`n"), $utf8)
        }
        default { throw "Fuer '$($Distro.name)' gibt es keine automatische Installation." }
    }

    $iso = Join-Path $script:Paths.Seeds "$($Job.VmName)-seed.iso"
    New-HvlIsoImage -SourceDir $dir -VolumeName $label -Path $iso
    return $iso
}

# ---------------------------------------------------------------------
#  SSH-Schluessel
# ---------------------------------------------------------------------
function Protect-HvlKeyFile {
    param([string]$Path)
    # Nur Administratoren + SYSTEM (funktioniert interaktiv als Admin und als geplante Aufgabe)
    & icacls.exe $Path /setowner '*S-1-5-32-544' | Out-Null
    & icacls.exe $Path /inheritance:r /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F' | Out-Null
}

function New-HvlSshKey {
    param([Parameter(Mandatory)][string]$VmName)
    $dir = Join-Path $script:Paths.Keys $VmName
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir | Out-Null }
    $key = Join-Path $dir 'id_ed25519'
    if (-not (Test-Path $key)) {
        $p = Start-Process -FilePath 'ssh-keygen.exe' -ArgumentList "-q -t ed25519 -C `"hvl-$VmName`" -N `"`" -f `"$key`"" -NoNewWindow -Wait -PassThru
        if ($p.ExitCode -ne 0 -or -not (Test-Path $key)) { throw 'ssh-keygen ist fehlgeschlagen. Ist der OpenSSH-Client installiert?' }
    }
    Protect-HvlKeyFile $key
    return [pscustomobject]@{ PrivateKey = $key; PublicKey = (Get-Content "$key.pub" -Raw).Trim() }
}

# ---------------------------------------------------------------------
#  VM erstellen und Tastatureingaben senden
# ---------------------------------------------------------------------
function New-HvlVm {
    param([Parameter(Mandatory)]$Job, [Parameter(Mandatory)][string]$IsoPath, [string]$SeedIsoPath)
    if (Get-VM -Name $Job.VmName -ErrorAction SilentlyContinue) { throw "Es existiert bereits eine VM mit dem Namen '$($Job.VmName)'." }
    $vmPath = if ($Job.VmPath) { $Job.VmPath } else { (Get-VMHost).VirtualMachinePath }
    $vhdDir = Join-Path (Join-Path $vmPath $Job.VmName) 'Virtual Hard Disks'
    if (-not (Test-Path $vhdDir)) { New-Item -ItemType Directory -Path $vhdDir -Force | Out-Null }
    $vhd = Join-Path $vhdDir "$($Job.VmName).vhdx"

    Write-HvlLog "Erstelle VM '$($Job.VmName)' (Gen 2, $($Job.RamMB) MB RAM, $($Job.Cpu) vCPU, $($Job.DiskGB) GB Disk, Switch '$($Job.Switch)') ..." STEP
    $vm = New-VM -Name $Job.VmName -Generation 2 -MemoryStartupBytes ([int64]$Job.RamMB * 1MB) -NewVHDPath $vhd -NewVHDSizeBytes ([int64]$Job.DiskGB * 1GB) -SwitchName $Job.Switch -Path $vmPath
    Set-VMProcessor -VM $vm -Count $Job.Cpu
    if ($Job.DynamicMemory) {
        Set-VMMemory -VM $vm -DynamicMemoryEnabled $true -MinimumBytes 512MB -StartupBytes ([int64]$Job.RamMB * 1MB) -MaximumBytes ([int64]$Job.RamMB * 2MB)
    } else {
        Set-VMMemory -VM $vm -DynamicMemoryEnabled $false
    }
    if ($Job.SecureBoot) { Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate 'MicrosoftUEFICertificateAuthority' }
    else { Set-VMFirmware -VM $vm -EnableSecureBoot Off }
    if ($Job.DisableAutoCheckpoints) { Set-VM -VM $vm -AutomaticCheckpointsEnabled $false }
    Set-VM -VM $vm -AutomaticStopAction ShutDown -Notes "Erstellt vom HyperV-Linux-Installer am $(Get-Date -Format 'dd.MM.yyyy HH:mm') - $($Job.DistroName)"
    Enable-VMIntegrationService -VM $vm -Name 'Guest Service Interface' -ErrorAction SilentlyContinue

    $dvd = Add-VMDvdDrive -VM $vm -Path $IsoPath -Passthru
    if ($SeedIsoPath) { Add-VMDvdDrive -VM $vm -Path $SeedIsoPath | Out-Null }
    # Festplatte zuerst: leer -> Firmware faellt auf DVD zurueck; nach der Installation startet die VM von der Platte.
    $disk = Get-VMHardDiskDrive -VM $vm | Select-Object -First 1
    $net = Get-VMNetworkAdapter -VM $vm | Select-Object -First 1
    Set-VMFirmware -VM $vm -BootOrder $disk, $dvd, $net
    Write-HvlLog 'VM erstellt.' OK
    return (Get-VM -Name $Job.VmName)
}

function Get-HvlVmKeyboard {
    param([string]$VmName)
    $cs = Get-CimInstance -Namespace root\virtualization\v2 -ClassName Msvm_ComputerSystem -Filter "ElementName='$VmName'"
    return (Get-CimAssociatedInstance -InputObject $cs -ResultClassName Msvm_Keyboard)
}

function Send-HvlVmKeys {
    <# Sequenz: Text wird getippt; Spezialtasten: <enter> <up> <down> <esc> <wait> <waitN> <c> #>
    param([Parameter(Mandatory)][string]$VmName, [Parameter(Mandatory)][string[]]$Sequence)
    $kb = Get-HvlVmKeyboard $VmName
    if (-not $kb) { throw 'Virtuelle Tastatur der VM nicht gefunden.' }
    $vk = @{ '<enter>' = 13; '<up>' = 38; '<down>' = 40; '<esc>' = 27; '<space>' = 32 }
    foreach ($item in $Sequence) {
        foreach ($tok in [regex]::Split($item, '(<[a-z]+\d*>)') | Where-Object { $_ -ne '' }) {
            if ($tok -match '^<wait(\d*)>$') { $s = if ($Matches[1]) { [int]$Matches[1] } else { 1 }; Start-Sleep -Seconds $s; continue }
            if ($vk.ContainsKey($tok)) { Invoke-CimMethod -InputObject $kb -MethodName TypeKey -Arguments @{ keyCode = [uint32]$vk[$tok] } | Out-Null; Start-Sleep -Milliseconds 250; continue }
            Invoke-CimMethod -InputObject $kb -MethodName TypeText -Arguments @{ asciiText = $tok } | Out-Null
            Start-Sleep -Milliseconds 300
        }
    }
}

function Get-HvlBootSequence {
    param([Parameter(Mandatory)]$Distro, [int]$BootWait = 12)
    switch ($Distro.installer) {
        { $_ -in 'subiquity','debian-installer' } {
            return @("<wait$BootWait>", 'c', '<wait2>', 'search --no-floppy --label --set=seed CIDATA<enter>', '<wait1>', 'configfile ($seed)/hvl.cfg<enter>')
        }
        'anaconda' { return @("<wait$BootWait>", '<up>', '<wait1>', '<enter>') }
        default { return @() }
    }
}

# ---------------------------------------------------------------------
#  IP-Ermittlung und SSH
# ---------------------------------------------------------------------
function Get-HvlVmIp {
    param([Parameter(Mandatory)][string]$VmName, [string]$Hostname)
    $ad = Get-VMNetworkAdapter -VMName $VmName -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($ad) {
        $ip = $ad.IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and $_ -notmatch '^169\.254\.' } | Select-Object -First 1
        if ($ip) { return $ip }
        if ($ad.MacAddress -and $ad.MacAddress -ne '000000000000') {
            $mac = ($ad.MacAddress -replace '(..)(?!$)', '$1-').ToUpper()
            $n = Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.LinkLayerAddress -eq $mac -and $_.State -ne 'Unreachable' } | Select-Object -First 1
            if ($n) { return $n.IPAddress }
        }
    }
    if ($Hostname) {
        foreach ($name in "$Hostname.mshome.net", $Hostname) {
            try {
                $r = Resolve-DnsName -Name $name -Type A -QuickTimeout -ErrorAction Stop | Where-Object IPAddress | Select-Object -First 1
                if ($r) { return $r.IPAddress }
            } catch { }
        }
    }
    return $null
}

function Test-HvlTcp {
    param([string]$Address, [int]$Port = 22, [int]$TimeoutMs = 2000)
    $c = New-Object Net.Sockets.TcpClient
    try {
        $ar = $c.BeginConnect($Address, $Port, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne($TimeoutMs) -and $c.Connected) { return $true }
        return $false
    } catch { return $false } finally { $c.Close() }
}

function Get-HvlSshArgs {
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Ip, [switch]$Batch, [switch]$Tty)
    $a = @()
    if ($Entry.KeyPath -and (Test-Path $Entry.KeyPath)) { $a += @('-i', $Entry.KeyPath, '-o', 'IdentitiesOnly=yes') }
    $a += @('-o', 'StrictHostKeyChecking=accept-new', '-o', "UserKnownHostsFile=$($script:Paths.KnownHosts)", '-o', 'ConnectTimeout=10', '-o', 'ServerAliveInterval=30')
    if ($Batch) { $a += @('-o', 'BatchMode=yes') }
    if ($Tty) { $a += '-t' }
    $a += "$($Entry.User)@$Ip"
    return $a
}

function ConvertTo-HvlArgString {
    param([string[]]$Arguments)
    return (($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
}

function Get-HvlRemoteCommand {
    <# Verpackt ein Bash-Skript Base64-kodiert, damit keine Anfuehrungszeichen-Probleme entstehen #>
    param([Parameter(Mandatory)][string]$Script)
    $b64 = ConvertTo-HvlBase64 $Script
    $f = '/tmp/hvl-' + (Get-Random) + '.sh'
    return "echo $b64 | base64 -d > $f && bash $f; rc=`$?; rm -f $f; exit `$rc"
}

function Invoke-HvlSsh {
    <# Fuehrt ein Skript per SSH aus (ohne Fenster) und liefert Ausgabe + ExitCode #>
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Ip, [Parameter(Mandatory)][string]$Script, [int]$TimeoutSec = 120)
    $argList = (Get-HvlSshArgs -Entry $Entry -Ip $Ip -Batch) + (Get-HvlRemoteCommand $Script)
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = (Get-Command ssh.exe).Source
    $psi.Arguments = ConvertTo-HvlArgString $argList
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $p.StandardInput.Close()
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { try { $p.Kill() } catch { }; throw "SSH-Zeitueberschreitung nach $TimeoutSec s." }
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Output = $outTask.Result; Error = $errTask.Result }
}

function Open-HvlTerminal {
    <# Oeffnet ein neues (Admin-)Terminal und fuehrt dort ssh aus; optional mit Remote-Skript #>
    param([Parameter(Mandatory)]$Entry, [Parameter(Mandatory)][string]$Ip, [string]$Script, [string]$Title, [switch]$KeepOpen)
    $sshArgs = Get-HvlSshArgs -Entry $Entry -Ip $Ip -Tty
    if ($Script) { $sshArgs += (Get-HvlRemoteCommand $Script) }
    $psArgs = ($sshArgs | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ', '
    if (-not $Title) { $Title = "SSH $($Entry.Name) ($($Entry.User)@$Ip)" }
    $content = @"
`$Host.UI.RawUI.WindowTitle = '$($Title -replace "'", "''")'
Write-Host 'Verbinde: ssh $($Entry.User)@$Ip' -ForegroundColor Cyan
& ssh.exe @($psArgs)
Write-Host ''
Write-Host "SSH beendet (Code `$LASTEXITCODE)." -ForegroundColor DarkGray
"@
    if ($Script) { $content += "`nRead-Host 'Enter zum Schliessen' | Out-Null`n" }
    $tmp = Join-Path $script:Paths.Jobs ("ssh-{0}.ps1" -f ([guid]::NewGuid().ToString('N').Substring(0,8)))
    [IO.File]::WriteAllText($tmp, $content, (New-Object Text.UTF8Encoding($true)))
    $wt = Get-Command wt.exe -ErrorAction SilentlyContinue
    if ($wt) {
        Start-Process -FilePath $wt.Source -ArgumentList "-w new powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$tmp`""
    } else {
        Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$tmp`""
    }
}

function Remove-HvlKnownHost {
    param([Parameter(Mandatory)][string]$Ip)
    if (Test-Path $script:Paths.KnownHosts) { & ssh-keygen.exe -R $Ip -f $script:Paths.KnownHosts 2>&1 | Out-Null }
}

# ---------------------------------------------------------------------
#  Register der vom Tool verwalteten VMs (vms.json)
# ---------------------------------------------------------------------
function Get-HvlRegistry { return @(Read-HvlJson $script:Paths.Registry @()) }

function Get-HvlRegistryEntry { param([string]$Name) return (Get-HvlRegistry | Where-Object Name -eq $Name | Select-Object -First 1) }

function Set-HvlRegistryEntry {
    param([Parameter(Mandatory)]$Entry)
    $list = @(Get-HvlRegistry | Where-Object Name -ne $Entry.Name)
    $list += [pscustomobject]$Entry
    Write-HvlJson $script:Paths.Registry @($list | Sort-Object Name)
}

function Remove-HvlRegistryEntry {
    param([Parameter(Mandatory)][string]$Name)
    Write-HvlJson $script:Paths.Registry @(Get-HvlRegistry | Where-Object Name -ne $Name)
}

# ---------------------------------------------------------------------
#  Updates und Pakete
# ---------------------------------------------------------------------
function Get-HvlUpdateScript {
    param([Parameter(Mandatory)][string]$PkgFamily)
    switch ($PkgFamily) {
        'apt' { return @'
set -e
export DEBIAN_FRONTEND=noninteractive
sudo -E apt-get update
sudo -E apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade
sudo -E apt-get -y autoremove --purge
sudo apt-get clean
if [ -f /var/run/reboot-required ]; then echo; echo '>>> Neustart erforderlich (sudo reboot).'; fi
'@ }
        'dnf' { return @'
set -e
sudo dnf -y upgrade --refresh
sudo dnf -y autoremove
if command -v needs-restarting >/dev/null 2>&1; then sudo needs-restarting -r || echo '>>> Neustart empfohlen (sudo reboot).'; fi
'@ }
        'zypper' { return @'
set -e
sudo zypper --non-interactive refresh
if grep -qi tumbleweed /etc/os-release; then sudo zypper --non-interactive dup; else sudo zypper --non-interactive update; fi
'@ }
    }
}

function Get-HvlPkgName {
    <# Paketname fuer die Distribution: zuerst spezieller Schluessel (z.B. ubuntu, rhel), dann Familie (apt/dnf/zypper) #>
    param([Parameter(Mandatory)]$Package, [Parameter(Mandatory)][string]$PkgFamily, [string]$PkgFlavor)
    $props = $Package.PSObject.Properties.Name
    if ($PkgFlavor -and ($props -contains $PkgFlavor)) { return [string]$Package.$PkgFlavor }
    if ($props -contains $PkgFamily) { return [string]$Package.$PkgFamily }
    return ''
}

function Get-HvlPkgStatusScript {
    param([Parameter(Mandatory)][hashtable]$IdToPkg, [Parameter(Mandatory)][string]$PkgFamily)
    $lines = @()
    foreach ($id in $IdToPkg.Keys) {
        $first = ($IdToPkg[$id] -split '\s+')[0]
        if ($PkgFamily -eq 'apt') { $lines += "if dpkg-query -W -f='`${Status}' $first 2>/dev/null | grep -q 'install ok installed'; then echo '$id=1'; else echo '$id=0'; fi" }
        else { $lines += "if rpm -q $first >/dev/null 2>&1; then echo '$id=1'; else echo '$id=0'; fi" }
    }
    return ($lines -join "`n")
}

function Get-HvlPkgChangeScript {
    param([Parameter(Mandatory)]$Entry, [object[]]$Install = @(), [object[]]$Remove = @())
    $fam = $Entry.PkgFamily; $flv = $Entry.PkgFlavor
    $s = @('set +e')
    if ($fam -eq 'apt') { $s += 'export DEBIAN_FRONTEND=noninteractive'; $s += 'sudo -E apt-get update' }
    if ($Install) {
        $names = @($Install | ForEach-Object { Get-HvlPkgName $_ $fam $flv } | Where-Object { $_ })
        if ($fam -eq 'dnf' -and $flv -eq 'rhel' -and ($Install | Where-Object { $_.PSObject.Properties.Name -contains 'epel' -and $_.epel })) {
            $s += 'echo ">>> Aktiviere EPEL + CRB ..."'
            $s += 'sudo dnf -y install epel-release; sudo dnf config-manager --set-enabled crb 2>/dev/null || sudo crb enable 2>/dev/null'
        }
        $s += "echo '>>> Installiere: $($names -join ' ')'"
        switch ($fam) {
            'apt'    { $s += "sudo -E apt-get install -y $($names -join ' ')" }
            'dnf'    { $s += "sudo dnf install -y $($names -join ' ')" }
            'zypper' { $s += "sudo zypper --non-interactive install $($names -join ' ')" }
        }
        foreach ($p in $Install) {
            if ($p.PSObject.Properties.Name -contains 'post' -and $p.post) {
                $s += "echo '>>> Einrichtung: $($p.name)'"
                $post = ($p.post -replace '\{user\}', $Entry.User) -replace "'", "'\''"
                $s += "sudo bash -c '$post'"
            }
        }
    }
    if ($Remove) {
        foreach ($p in $Remove) {
            if ($p.PSObject.Properties.Name -contains 'preRemove' -and $p.preRemove) { $s += "sudo bash -c '$($p.preRemove -replace "'", "'\''")'" }
        }
        $names = @($Remove | ForEach-Object { Get-HvlPkgName $_ $fam $flv } | Where-Object { $_ })
        $s += "echo '>>> Entferne: $($names -join ' ')'"
        switch ($fam) {
            'apt'    { $s += "sudo -E apt-get purge -y $($names -join ' ')"; $s += 'sudo -E apt-get autoremove -y --purge' }
            'dnf'    { $s += "sudo dnf remove -y $($names -join ' ')" }
            'zypper' { $s += "sudo zypper --non-interactive remove $($names -join ' ')" }
        }
    }
    $s += "echo; echo '>>> Fertig.'"
    return ($s -join "`n")
}

$script:TaskName = 'HyperV-Linux-Installer - Linux-VM-Updates'
function Get-HvlUpdateTask { return (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) }

function Register-HvlUpdateTask {
    param([Parameter(Mandatory)][string]$Day, [Parameter(Mandatory)][string]$Time, [switch]$StartStopped)
    $scriptPath = Join-Path $PSScriptRoot 'Update-LinuxVMs.ps1'
    $arg = "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`"" + $(if ($StartStopped) { ' -StartStopped' } else { '' })
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg
    $trigger = if ($Day -eq 'Taeglich') { New-ScheduledTaskTrigger -Daily -At $Time } else { New-ScheduledTaskTrigger -Weekly -DaysOfWeek $Day -At $Time }
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 4)
    Register-ScheduledTask -TaskName $script:TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Aktualisiert alle vom HyperV-Linux-Installer verwalteten Linux-VMs per SSH.' -Force | Out-Null
}

function Unregister-HvlUpdateTask {
    if (Get-HvlUpdateTask) { Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false }
}

Export-ModuleMember -Function *-Hvl*
