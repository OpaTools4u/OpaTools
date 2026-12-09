# LanAnalyser-Starter für Windows
# Prüft die Voraussetzungen, richtet beim ersten Start alles ein (Python-Umgebung, Pakete)
# und startet LanAnalyser ohne Konsolenfenster. Läuft er schon, wird nur der Browser geöffnet.
# Aufruf über LanAnalyser.vbs als Skriptblock ($LA_APP = Pfad des app-Ordners); so greift keine
# Ausführungsrichtlinie für .ps1-Dateien.
param([switch]$Admin)

$ErrorActionPreference = 'Continue'   # Fehler werden unten gezielt behandelt
if ($LA_APP) { $App = $LA_APP.TrimEnd('\') } else { $App = Split-Path -Parent $MyInvocation.MyCommand.Path }
$Root = Split-Path -Parent $App
$Data = Join-Path $App 'data'
$Venv = Join-Path $App '.venv'
$Port = 8470
$Url  = "http://localhost:$Port/"
New-Item -ItemType Directory -Force -Path $Data | Out-Null
$Log  = Join-Path $Data 'start.log'

function Write-Log([string]$m) {
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m
    Add-Content -Path $Log -Value $line -Encoding UTF8
    if ($LA_DEBUG) { Write-Host $line }
}
Write-Log "Starter: PowerShell $($PSVersionTable.PSVersion), Sprachmodus $($ExecutionContext.SessionState.LanguageMode), App $App"
trap { Write-Log "Unerwarteter Fehler: $_"; try { Stop-LanAnalyser 'unerwarteter Fehler' } catch {}; try { [System.Windows.Forms.MessageBox]::Show("Unerwarteter Fehler beim Start:`n$_", 'LanAnalyser', 'OK', 'Error') | Out-Null } catch {}; exit 1 }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
function Show-Msg([string]$text, [string]$buttons = 'OK', [string]$icon = 'Information') {
    return [System.Windows.Forms.MessageBox]::Show($text, 'LanAnalyser', $buttons, $icon)
}
function Fail([string]$text, [switch]$Cleanup) {
    Write-Log "FEHLER: $text"
    if ($Cleanup) { Stop-LanAnalyser 'Start fehlgeschlagen' }
    if ($script:Splash) { $script:Splash.Close() }
    Show-Msg ("$text`n`nDetails stehen in:`n$Log") 'OK' 'Error' | Out-Null
    exit 1
}

function Test-Running {
    # ohne Proxy: in Firmennetzen würde Invoke-WebRequest sonst auch "localhost" über den Proxy schicken
    try {
        $r = [System.Net.HttpWebRequest]::Create($Url + 'api/meta')
        $r.Proxy = $null; $r.Timeout = 2500
        $resp = $r.GetResponse(); $ok = ([int]$resp.StatusCode -eq 200); $resp.Close()
        return $ok
    } catch { return $false }
}

# Alle Prozesse, die zu LanAnalyser gehören (auch die hängengebliebenen eines früheren Starts)
function Get-LanAnalyserPids {
    $ids = New-Object System.Collections.Generic.HashSet[int]
    $venvL = $Venv.ToLower()
    Get-CimInstance Win32_Process -Filter "Name='pythonw.exe' OR Name='python.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
        $exe = "$($_.ExecutablePath)".ToLower(); $cl = "$($_.CommandLine)"
        if ($exe.StartsWith($venvL) -or $cl -match '(?i)lananalyser.*run\.pyw|-m\s+lananalyser') { [void]$ids.Add([int]$_.ProcessId) }
    }
    # Prozess, der den Port belegt, wenn es ein Python ist (bei Administrator-Prozessen fehlt sonst die Befehlszeile)
    Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | ForEach-Object {
        $p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
        if ($p -and $p.ProcessName -match '^pythonw?$') { [void]$ids.Add([int]$_.OwningProcess) }
    }
    $pidFile = Join-Path $Data 'lananalyser.pid'
    if (Test-Path $pidFile) {
        $old = 0
        if ([int]::TryParse((Get-Content $pidFile -Raw).Trim(), [ref]$old)) {
            $p = Get-Process -Id $old -ErrorAction SilentlyContinue
            if ($p -and $p.ProcessName -match '^pythonw?$') { [void]$ids.Add($old) }
        }
    }
    return @($ids)
}

function Stop-LanAnalyser([string]$why) {
    $ids = Get-LanAnalyserPids
    if (-not $ids.Count) { return }
    Write-Log "Beende LanAnalyser-Prozesse $($ids -join ', ') ($why)"
    foreach ($id in $ids) { & taskkill.exe /F /T /PID $id 2>&1 | Out-Null }
    Start-Sleep -Milliseconds 800
    $left = Get-LanAnalyserPids
    if ($left.Count) {
        # vermutlich "als Administrator" gestartet: Beenden braucht ebenfalls Administratorrechte
        Write-Log "Prozesse $($left -join ', ') laufen noch, beende mit Administratorrechten"
        $a = ($left | ForEach-Object { "/PID $_" }) -join ' '
        try { Start-Process taskkill.exe -ArgumentList "/F /T $a" -Verb RunAs -WindowStyle Hidden -Wait -ErrorAction Stop } catch { Write-Log "Beenden abgelehnt: $_" }
        Start-Sleep -Milliseconds 500
    }
    Remove-Item (Join-Path $Data 'lananalyser.pid') -ErrorAction SilentlyContinue
}

function Show-Splash([string]$text) {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'LanAnalyser'; $f.Width = 380; $f.Height = 120; $f.StartPosition = 'CenterScreen'
    $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.TopMost = $true; $f.ControlBox = $false
    $l = New-Object System.Windows.Forms.Label; $l.Text = $text; $l.Left = 16; $l.Top = 14; $l.Width = 340
    $b = New-Object System.Windows.Forms.ProgressBar; $b.Style = 'Marquee'; $b.Left = 16; $b.Top = 44; $b.Width = 330; $b.Height = 16
    $f.Controls.AddRange(@($l, $b)); $f.Show(); [System.Windows.Forms.Application]::DoEvents()
    return $f
}

# Kleines Fenster "Bitte warten", während ein Prozess im Hintergrund läuft
function Invoke-WithProgress([string]$title, [string]$exe, [string[]]$arguments) {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'LanAnalyser'; $form.Width = 460; $form.Height = 150; $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false; $form.MinimizeBox = $false; $form.TopMost = $true
    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $title; $lbl.Left = 16; $lbl.Top = 14; $lbl.Width = 420; $lbl.Height = 36
    $bar = New-Object System.Windows.Forms.ProgressBar
    $bar.Style = 'Marquee'; $bar.Left = 16; $bar.Top = 60; $bar.Width = 410; $bar.Height = 18
    $form.Controls.AddRange(@($lbl, $bar))
    $out = Join-Path $Data 'setup-out.log'; $err = Join-Path $Data 'setup-err.log'
    $p = Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden -PassThru `
        -RedirectStandardOutput $out -RedirectStandardError $err -WorkingDirectory $App
    $null = $p.Handle   # sonst liefert PowerShell 5.1 später keinen ExitCode
    $form.Show()
    while (-not $p.HasExited) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
    $form.Close()
    foreach ($f in @($out, $err)) { if (Test-Path $f) { Get-Content $f | Add-Content -Path $Log -Encoding UTF8; Remove-Item $f } }
    return $p.ExitCode
}

# ---------------------------------------------------------------- 1. nur ein Starter gleichzeitig, läuft schon?
Write-Log "Start (Admin: $Admin)"
$mutex = New-Object System.Threading.Mutex($false, 'Local\LanAnalyserStarter')
if (-not $mutex.WaitOne(0)) { Write-Log 'Ein anderer Start läuft schon, dieser endet.'; exit 0 }
if (Test-Running) { Write-Log 'läuft bereits, öffne Browser'; Start-Process $Url; exit 0 }
# Reste eines früheren Starts (hängengeblieben oder abgestürzt) beenden
Stop-LanAnalyser 'Reste eines früheren Starts'
$busy = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
if ($busy) {
    $pn = (Get-Process -Id $busy[0].OwningProcess -ErrorAction SilentlyContinue).ProcessName
    Fail "Port $Port ist von einem anderen Programm belegt ($pn, Prozess-ID $($busy[0].OwningProcess)). Bitte dieses Programm beenden."
}

# ---------------------------------------------------------------- 2. Python 3.11+ suchen
function Find-Python {
    $cands = New-Object System.Collections.ArrayList
    foreach ($c in @('py', 'python', 'python3')) {
        $cmd = Get-Command $c -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source -notlike '*WindowsApps*') { [void]$cands.Add($cmd.Source) }
    }
    foreach ($dir in @("$env:LOCALAPPDATA\Programs\Python", "$env:ProgramFiles\Python*", "${env:ProgramFiles(x86)}\Python*")) {
        Get-ChildItem -Path $dir -Filter python.exe -Recurse -Depth 2 -ErrorAction SilentlyContinue |
            ForEach-Object { [void]$cands.Add($_.FullName) }
    }
    foreach ($exe in $cands) {
        $args_ = @(); if ((Split-Path -Leaf $exe) -eq 'py.exe') { $args_ = @('-3') }
        try {
            $v = & $exe @args_ -c "import sys; print(sys.version_info >= (3, 11), sys.executable)" 2>$null
            if ($LASTEXITCODE -eq 0 -and $v -match '^True (.+)$') { return $Matches[1].Trim() }
        } catch {}
    }
    return $null
}

$py = $null
if (-not (Test-Path (Join-Path $Venv 'Scripts\pythonw.exe'))) {
    $py = Find-Python
    if (-not $py) {
        $winget = Get-Command winget -ErrorAction SilentlyContinue
        if ($winget) {
            $a = Show-Msg ("LanAnalyser braucht Python 3.11 oder neuer, das auf diesem Rechner fehlt.`n`n" +
                "Jetzt automatisch installieren? (Python 3.12 von python.org über winget, nur für diesen Benutzer, Internet nötig)`n`n" +
                "Nein öffnet stattdessen die Download-Seite.") 'YesNoCancel' 'Question'
            if ($a -eq 'Yes') {
                Write-Log 'Installiere Python über winget'
                $rc = Invoke-WithProgress 'Python 3.12 wird installiert … (1–3 Minuten)' $winget.Source `
                    @('install', '-e', '--id', 'Python.Python.3.12', '--scope', 'user', '--silent',
                      '--accept-package-agreements', '--accept-source-agreements')
                Write-Log "winget beendet mit $rc"
                $py = Find-Python
                if (-not $py) { Fail 'Python konnte nicht automatisch installiert werden. Bitte von https://www.python.org/downloads/ installieren (Haken bei "Add python.exe to PATH") und LanAnalyser erneut starten.' }
            } elseif ($a -eq 'No') {
                Start-Process 'https://www.python.org/downloads/'
                Show-Msg 'Bitte Python installieren (Haken bei "Add python.exe to PATH" setzen) und LanAnalyser danach erneut starten.' | Out-Null
                exit 1
            } else { exit 1 }
        } else {
            Start-Process 'https://www.python.org/downloads/'
            Fail 'Python 3.11 oder neuer fehlt. Die Download-Seite wurde geöffnet. Bitte installieren (Haken bei "Add python.exe to PATH") und LanAnalyser erneut starten.'
        }
    }
    Write-Log "Python: $py"
}

# ---------------------------------------------------------------- 3. eigene Umgebung und Pakete
$vpy  = Join-Path $Venv 'Scripts\python.exe'
$vpyw = Join-Path $Venv 'Scripts\pythonw.exe'
$req  = Join-Path $App 'requirements.txt'
$stamp = Join-Path $Venv 'requirements.sha256'
$reqHash = (Get-FileHash $req -Algorithm SHA256).Hash

function Test-Venv {
    if (-not (Test-Path $vpy)) { return $false }
    try {
        & $vpy -c "import fastapi, uvicorn, zeroconf, fritzconnection, cryptography, pypsrp" 2>$null | Out-Null
        return ($LASTEXITCODE -eq 0)
    } catch { return $false }
}

$ok = (Test-Path $stamp) -and ((Get-Content $stamp -Raw).Trim() -eq $reqHash) -and (Test-Venv)
if (-not $ok) {
    if ((Test-Path $Venv) -and -not (Test-Path $vpy -PathType Leaf)) { Remove-Item -Recurse -Force $Venv }
    if (Test-Path $vpy) {
        # Umgebung von einem anderen Rechner mitkopiert oder beschädigt? Dann neu anlegen.
        $alive = $false
        try { & $vpy -c "print(1)" 2>$null | Out-Null; $alive = ($LASTEXITCODE -eq 0) } catch {}
        if (-not $alive) { Remove-Item -Recurse -Force $Venv }
    }
    if (-not (Test-Path $vpy)) {
        if (-not $py) { $py = Find-Python }
        if (-not $py) { Fail 'Python 3.11 oder neuer wurde nicht gefunden.' }
        $rc = Invoke-WithProgress 'LanAnalyser wird eingerichtet (einmalig) … eigene Python-Umgebung anlegen' $py @('-m', 'venv', "`"$Venv`"")
        if ($rc -ne 0) { Fail 'Die Python-Umgebung konnte nicht angelegt werden.' }
    }
    $rc = Invoke-WithProgress 'LanAnalyser wird eingerichtet (einmalig) … Pakete aus dem Internet laden (1–2 Minuten)' $vpy `
        @('-m', 'pip', 'install', '--disable-pip-version-check', '-q', '-r', "`"$req`"")
    if ($rc -ne 0 -or -not (Test-Venv)) { Fail 'Die benötigten Pakete konnten nicht installiert werden. Besteht eine Internetverbindung?' }
    Set-Content -Path $stamp -Value $reqHash
    Write-Log 'Einrichtung fertig'

    # einmalig: Verknüpfungen auf dem Desktop
    $marker = Join-Path $Data 'shortcuts.done'
    if (-not (Test-Path $marker)) {
        $a = Show-Msg 'Einrichtung fertig. Verknüpfungen "LanAnalyser" und "LanAnalyser (Administrator)" auf dem Desktop anlegen?' 'YesNo' 'Question'
        if ($a -eq 'Yes') {
            $sh = New-Object -ComObject WScript.Shell
            $desk = [Environment]::GetFolderPath('Desktop')
            foreach ($pair in @(@('LanAnalyser', 'LanAnalyser.vbs'), @('LanAnalyser (Administrator)', 'LanAnalyser als Administrator.vbs'))) {
                $lnk = $sh.CreateShortcut((Join-Path $desk ($pair[0] + '.lnk')))
                $lnk.TargetPath = "$env:SystemRoot\System32\wscript.exe"
                $lnk.Arguments = '"' + (Join-Path $Root $pair[1]) + '"'
                $lnk.WorkingDirectory = $Root
                $lnk.IconLocation = "$env:SystemRoot\System32\imageres.dll,170"
                $lnk.Description = 'LanAnalyser – Heimnetz-Inventar'
                $lnk.Save()
            }
        }
        Set-Content -Path $marker -Value (Get-Date -Format s)
    }
}

# ---------------------------------------------------------------- 4. starten (ohne Konsolenfenster)
# run.pyw statt "-m lananalyser": bei "Als Administrator" ignoriert Windows das Arbeitsverzeichnis
$startArgs = @("`"$(Join-Path $App 'run.pyw')`"", '--no-browser', '--port', "$Port")
$appLog = Join-Path $Data 'lananalyser.log'
$logStart = 0; if (Test-Path $appLog) { $logStart = (Get-Item $appLog).Length }
Write-Log "Starte $vpyw"
$script:Splash = Show-Splash 'LanAnalyser startet …'
if ($Admin) {
    try { Start-Process -FilePath $vpyw -ArgumentList $startArgs -WorkingDirectory $App -Verb RunAs -ErrorAction Stop | Out-Null }
    catch { Fail 'Start als Administrator wurde abgebrochen.' }
} else {
    Start-Process -FilePath $vpyw -ArgumentList $startArgs -WorkingDirectory $App | Out-Null
}

for ($i = 0; $i -lt 90; $i++) {
    if (Test-Running) { $script:Splash.Close(); Start-Process $Url; Write-Log 'läuft'; exit 0 }
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 330
}
# Fehler: letzte Meldungen des Programms anzeigen und alle zugehörigen Prozesse beenden
$tail = ''
if (Test-Path $appLog) {
    $fs = [IO.File]::Open($appLog, 'Open', 'Read', 'ReadWrite'); $fs.Seek($logStart, 'Begin') | Out-Null
    $tail = (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd(); $fs.Close()
    $lines = @($tail -split "`r?`n" | Where-Object { $_.Trim() }); $tail = ($lines | Select-Object -Last 6) -join "`n"
}
Fail ("LanAnalyser ist nicht gestartet. Alle zugehörigen Prozesse wurden beendet, ein neuer Start ist möglich." + $(if ($tail) { "`n`nLetzte Meldung:`n$tail" } else { '' })) -Cleanup
