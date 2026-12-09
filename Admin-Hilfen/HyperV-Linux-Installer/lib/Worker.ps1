# =====================================================================
#  Worker.ps1 - fuehrt einen Installationsauftrag aus (laeuft im eigenen Konsolenfenster)
# =====================================================================
param([Parameter(Mandatory)][string]$JobFile)

$ErrorActionPreference = 'Stop'
$startLog = Join-Path (Split-Path -Parent $PSScriptRoot) 'logs\worker-start.log'
try { Add-Content -Path $startLog -Value "[$(Get-Date -Format s)] Worker gestartet: $JobFile" -Encoding UTF8 } catch { }
trap {
    try { Add-Content -Path $startLog -Value "[$(Get-Date -Format s)] FEHLER: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" -Encoding UTF8 } catch { }
    Write-Host $_ -ForegroundColor Red
    Write-Host $_.InvocationInfo.PositionMessage -ForegroundColor DarkRed
    Read-Host 'Fehler. Enter zum Schliessen' | Out-Null
    exit 1
}
Import-Module (Join-Path $PSScriptRoot 'HvLinux.psm1') -Force
$Host.UI.RawUI.WindowTitle = 'HyperV-Linux-Installer - Installation'

function Stop-WithError([string]$msg) {
    Write-HvlLog $msg ERR
    Write-Host ''
    Read-Host 'Fehler. Enter zum Schliessen' | Out-Null
    exit 1
}

try {
    $job = Get-Content $JobFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Remove-Item $JobFile -Force   # enthaelt nur den Passwort-Hash, wird trotzdem sofort geloescht
    $distro = Get-HvlDistro $job.DistroId
    if (-not $distro) { Stop-WithError "Unbekannte Distribution: $($job.DistroId)" }

    Write-Host ''
    Write-Host "  HyperV-Linux-Installer: $($distro.name) -> VM '$($job.VmName)'" -ForegroundColor White
    Write-Host '  ------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host ''

    # 1) ISO
    Write-HvlLog '1/6  ISO bereitstellen' STEP
    if ($job.CustomIso) {
        if (-not (Test-Path $job.CustomIso)) { Stop-WithError "ISO nicht gefunden: $($job.CustomIso)" }
        $iso = $job.CustomIso
        Write-HvlLog "Verwende eigene ISO: $iso" OK
    } else {
        try {
            $remote = Resolve-HvlIso $distro.iso
            Write-HvlLog "Aktuellste Version: $($remote.FileName)"
            $iso = Save-HvlIso $remote
            $job | Add-Member -NotePropertyName IsoVersion -NotePropertyValue $remote.Version -Force
        } catch {
            Write-HvlLog "Online-Ermittlung fehlgeschlagen: $($_.Exception.Message)" WARN
            $st = Get-HvlIsoStatus $distro
            if (-not $st.LocalPath) { Stop-WithError 'Keine ISO verfuegbar. Bitte Internetverbindung pruefen oder eine eigene ISO im Tool waehlen.' }
            $iso = $st.LocalPath
            Write-HvlLog "Verwende lokale ISO: $iso" WARN
        }
    }
    if ($distro.installer -eq 'anaconda' -and $distro.pkgFlavor -eq 'fedora' -and -not $job.IsoVersion) {
        if ((Split-Path $iso -Leaf) -match '-(\d+)-[\d.]+\.iso$') { $job | Add-Member -NotePropertyName IsoVersion -NotePropertyValue $Matches[1] -Force }
    }

    # 2) SSH-Schluessel
    Write-HvlLog '2/6  SSH-Schluessel' STEP
    $keyPath = $null
    if ($job.UseSshKey) {
        $k = New-HvlSshKey -VmName $job.VmName
        $keyPath = $k.PrivateKey
        $job | Add-Member -NotePropertyName PublicKey -NotePropertyValue $k.PublicKey -Force
        Write-HvlLog "Schluessel: $keyPath" OK
    } else {
        $job | Add-Member -NotePropertyName PublicKey -NotePropertyValue $null -Force
        Write-HvlLog 'Kein Schluessel gewuenscht (Login nur mit Passwort).'
    }

    # 3) Seed-Medium
    $auto = ($distro.installer -ne 'manual')
    $seed = $null
    Write-HvlLog '3/6  Antwortdatei fuer die automatische Installation' STEP
    if ($auto) {
        $seed = New-HvlSeedIso -Job $job -Distro $distro
        Write-HvlLog "Seed-Medium erstellt: $seed" OK
    } else {
        Write-HvlLog 'Diese Distribution wird manuell installiert (Installer in der Hyper-V-Konsole).' WARN
    }

    # 4) VM
    Write-HvlLog '4/6  Hyper-V-VM anlegen' STEP
    $vm = New-HvlVm -Job $job -IsoPath $iso -SeedIsoPath $seed

    $entry = [ordered]@{
        Name = $job.VmName; DistroId = $distro.id; Distro = $distro.name; PkgFamily = $distro.pkgFamily; PkgFlavor = $distro.pkgFlavor
        User = $job.User; Hostname = $job.Hostname; KeyPath = $keyPath; Ip = $null; Created = (Get-Date -Format s); Status = 'Installation laeuft'
    }
    Set-HvlRegistryEntry $entry

    # 5) Start + Bootmenue
    Write-HvlLog '5/6  VM starten' STEP
    Start-VM -VM $vm
    $consoleProc = $null
    if ($job.OpenConsole) { $consoleProc = Start-Process vmconnect.exe -ArgumentList "localhost `"$($job.VmName)`"" -PassThru }
    if ($auto) {
        $seq = Get-HvlBootSequence -Distro $distro -BootWait $job.BootWait
        Write-HvlLog "Sende Boot-Befehle an das Installationsmenue (nach $($job.BootWait) s) ..."
        try {
            Send-HvlVmKeys -VmName $job.VmName -Sequence $seq; Write-HvlLog 'Boot-Befehle gesendet.' OK
            if ($distro.installer -eq 'debian-installer') {
                # Die Antwortdatei steckt jetzt in der Ramdisk. Seed-DVD auswerfen, damit der Debian-Installer
                # beim Einrichten von apt nicht ueber das zweite Laufwerk stolpert.
                Start-Sleep -Seconds 25
                Get-VMDvdDrive -VMName $job.VmName | Where-Object { $_.Path -eq $seed } | Set-VMDvdDrive -Path $null
                Write-HvlLog 'Seed-DVD ausgeworfen (Antwortdatei ist geladen).'
            }
        }
        catch { Write-HvlLog "Tastatureingabe fehlgeschlagen: $($_.Exception.Message). Bitte in der Konsole den ersten Menuepunkt waehlen." WARN }
    } else {
        Write-HvlLog 'Bitte die Installation in der Hyper-V-Konsole durchfuehren. Danach die VM im Tool unter "VMs" registrieren.' WARN
        $entry.Status = 'Manuelle Installation'
        Set-HvlRegistryEntry $entry
        if (-not $job.OpenConsole) { Start-Process vmconnect.exe -ArgumentList "localhost `"$($job.VmName)`"" }
        Write-Host ''
        Read-Host 'Enter zum Schliessen' | Out-Null
        exit 0
    }

    # 6) Warten bis SSH erreichbar ist
    Write-HvlLog '6/6  Installation laeuft - warte, bis die VM per SSH erreichbar ist (Desktop-Varianten: 20-60 Minuten) ...' STEP
    $deadline = (Get-Date).AddMinutes(150)
    $ip = $null; $lastReport = Get-Date '2000-01-01'; $offSince = $null
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 15
        $v = Get-VM -Name $job.VmName
        if ($v.State -eq 'Off') {
            if (-not $offSince) { $offSince = Get-Date }
            elseif (((Get-Date) - $offSince).TotalSeconds -gt 30) { Write-HvlLog 'VM ist ausgeschaltet - starte sie neu.' WARN; Start-VM -VM $v; $offSince = $null }
            continue
        }
        $offSince = $null
        $ip = Get-HvlVmIp -VmName $job.VmName -Hostname $job.Hostname
        if ($ip -and $job.InstallSsh -and (Test-HvlTcp $ip 22)) {
            # Waehrend der Installation laeuft (bei Ubuntu) ein SSH-Server des Installers: nur Login mit unserem Konto zaehlt.
            if ($keyPath) {
                $tmpEntry = [pscustomobject]$entry
                try { $r = Invoke-HvlSsh -Entry $tmpEntry -Ip $ip -Script 'test -f /etc/hostname && hostname' -TimeoutSec 20 } catch { $r = $null }
                if ($r -and $r.ExitCode -eq 0) { break }
            } else { break }
        }
        if (((Get-Date) - $lastReport).TotalMinutes -ge 2) {
            $hb = (Get-VMIntegrationService -VM $v -Name 'Heartbeat' -ErrorAction SilentlyContinue).PrimaryStatusDescription
            Write-HvlLog ("  ... Status: {0}, Uptime {1:hh\:mm\:ss}, IP: {2}" -f $v.State, $v.Uptime, $(if ($ip) { $ip } else { 'noch keine' }))
            $lastReport = Get-Date
        }
        $ip = $null
    }

    if (-not $ip) {
        if (-not $job.InstallSsh) { Write-HvlLog 'SSH wurde nicht installiert - das Ende der Installation kann nicht automatisch erkannt werden. Bitte in der Konsole pruefen.' WARN }
        else { Write-HvlLog 'Zeitlimit erreicht. Bitte die Hyper-V-Konsole pruefen.' WARN }
        Read-Host 'Enter zum Schliessen' | Out-Null
        exit 0
    }

    Write-HvlLog "Installation abgeschlossen. IP-Adresse: $ip" OK
    # Das vom Tool geoeffnete Konsolenfenster schliessen (die VM laeuft weiter)
    if ($consoleProc -and -not $consoleProc.HasExited) {
        try { $consoleProc.CloseMainWindow() | Out-Null; Start-Sleep -Seconds 2; if (-not $consoleProc.HasExited) { $consoleProc.Kill() } } catch { }
    }
    Remove-HvlKnownHost $ip
    # Installationsmedien auswerfen und Seed loeschen
    Get-VMDvdDrive -VMName $job.VmName | ForEach-Object { Set-VMDvdDrive -VMDvdDrive $_ -Path $null }
    if ($seed) {
        Get-VMDvdDrive -VMName $job.VmName | Where-Object { -not $_.Path } | Select-Object -Skip 1 | Remove-VMDvdDrive
        Remove-Item $seed -Force -ErrorAction SilentlyContinue
        Remove-Item (Join-Path (Get-HvlPaths).Seeds $job.VmName) -Recurse -Force -ErrorAction SilentlyContinue
    }
    $entry.Ip = $ip
    $entry.Status = 'Installiert'
    Set-HvlRegistryEntry $entry

    Write-Host ''
    Write-Host '  Fertig!' -ForegroundColor Green
    $keyArg = ''
    if ($keyPath) { $keyArg = '-i "' + $keyPath + '" ' }
    Write-Host ('  SSH-Login:  ssh ' + $keyArg + $job.User + '@' + $ip) -ForegroundColor White
    Write-Host '  Oder im Tool unter "VMs" auf "SSH-Login" klicken.' -ForegroundColor Gray
    if ($job.InstallRdp) { Write-Host '  Desktop: im Tool unter "VMs" auf "Desktop oeffnen (RDP)" klicken.' -ForegroundColor Gray }
    elseif ($distro.desktop -ne 'none') { Write-Host '  Desktop: in der Hyper-V-Konsole anmelden (ggf. einmal neu starten).' -ForegroundColor Gray }
    Write-Host ''
    if ($job.OpenSshWhenDone -and $job.InstallSsh) { Open-HvlTerminal -Entry ([pscustomobject]$entry) -Ip $ip }
    Read-Host 'Enter zum Schliessen' | Out-Null
} catch {
    Stop-WithError ("Unerwarteter Fehler: " + $_.Exception.Message + "`n" + $_.ScriptStackTrace)
}
