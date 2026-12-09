# =====================================================================
#  Update-LinuxVMs.ps1 - aktualisiert alle registrierten Linux-VMs per SSH
#  Wird von der geplanten Aufgabe oder per Button "Jetzt alle aktualisieren" gestartet.
#  Voraussetzung: SSH-Schluessel + "sudo ohne Passwort" in der VM.
# =====================================================================
param([switch]$StartStopped, [switch]$Interactive)

$ErrorActionPreference = 'Continue'
Import-Module (Join-Path $PSScriptRoot 'HvLinux.psm1') -Force
$paths = Get-HvlPaths
$log = Join-Path $paths.Logs ("updates-{0}.log" -f (Get-Date -Format 'yyyy-MM-dd_HHmm'))
Start-Transcript -Path $log -Append | Out-Null

foreach ($e in Get-HvlRegistry) {
    Write-Host ''
    Write-Host "=== $($e.Name) ($($e.Distro)) ===" -ForegroundColor Cyan
    if (-not $e.KeyPath -or -not (Test-Path $e.KeyPath)) { Write-Host 'Uebersprungen: kein SSH-Schluessel hinterlegt.' -ForegroundColor Yellow; continue }
    $vm = Get-VM -Name $e.Name -ErrorAction SilentlyContinue
    if (-not $vm) { Write-Host 'Uebersprungen: VM existiert nicht mehr.' -ForegroundColor Yellow; continue }
    $startedByUs = $false
    if ($vm.State -ne 'Running') {
        if (-not $StartStopped) { Write-Host 'Uebersprungen: VM laeuft nicht.' -ForegroundColor Yellow; continue }
        Start-VM -VM $vm; $startedByUs = $true
    }
    $ip = $null
    for ($i = 0; $i -lt 40 -and -not $ip; $i++) {
        $ip = Get-HvlVmIp -VmName $e.Name -Hostname $e.Hostname
        if ($ip -and -not (Test-HvlTcp $ip 22)) { $ip = $null }
        if (-not $ip) { Start-Sleep -Seconds 5 }
    }
    if (-not $ip) { Write-Host 'Uebersprungen: keine SSH-Verbindung.' -ForegroundColor Yellow; continue }
    try {
        $r = Invoke-HvlSsh -Entry $e -Ip $ip -Script (Get-HvlUpdateScript $e.PkgFamily) -TimeoutSec 3600
        Write-Host $r.Output
        if ($r.ExitCode -eq 0) { Write-Host 'Update erfolgreich.' -ForegroundColor Green }
        else { Write-Host "Update mit Fehlercode $($r.ExitCode). $($r.Error)" -ForegroundColor Red
               if ($r.Error -match 'password is required|a terminal is required') { Write-Host 'Hinweis: sudo verlangt ein Passwort. "sudo ohne Passwort" aktivieren oder ueber "Jetzt updaten" im Tool aktualisieren.' -ForegroundColor Yellow } }
    } catch { Write-Host "Fehler: $($_.Exception.Message)" -ForegroundColor Red }
    if ($startedByUs) { Stop-VM -VM $vm -Force }
}

Stop-Transcript | Out-Null
if ($Interactive) { Read-Host 'Enter zum Schliessen' | Out-Null }
