# Baut LanAnalyser-Weitergabe.zip im Hauptordner: leere Version ohne Daten, Umgebung, Sicherungen und Admin-Werkzeuge.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$zip  = Join-Path $root 'LanAnalyser-Weitergabe.zip'
$tmp  = Join-Path ([IO.Path]::GetTempPath()) ('la-weitergabe-' + [guid]::NewGuid().ToString('N'))
$dst  = Join-Path $tmp 'LanAnalyser'
New-Item -ItemType Directory -Force -Path $dst | Out-Null
try {
    foreach ($f in @('LanAnalyser.vbs', 'LanAnalyser als Administrator.vbs', 'Diagnose.cmd', 'ANLEITUNG.txt', 'LIZENZ.txt', 'LanAnalyser-Bedienungsanleitung.pdf')) {
        $src = Join-Path $root $f
        if (-not (Test-Path $src)) { throw "Datei fehlt: $f" }
        Copy-Item $src $dst
    }
    $app = Join-Path $root 'app'
    $skipDirs = @('data', '.venv', 'backups', '__pycache__')
    Get-ChildItem $app -Recurse -File | Where-Object {
        $rel = $_.FullName.Substring($app.Length + 1)
        $parts = $rel -split '\\'
        -not ($parts[0..($parts.Count - 2)] | Where-Object { $skipDirs -contains $_ }) -and
        $rel -ne 'README.md' -and $_.Extension -ne '.pyc'
    } | ForEach-Object {
        $rel = $_.FullName.Substring($app.Length + 1)
        $target = Join-Path (Join-Path $dst 'app') $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Copy-Item $_.FullName $target
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if (Test-Path $zip) { Remove-Item $zip -Force }
    [IO.Compression.ZipFile]::CreateFromDirectory($dst, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)
    $n = (Get-ChildItem $dst -Recurse -File).Count
    Write-Host "Fertig: $zip ($n Dateien, $([math]::Round((Get-Item $zip).Length / 1KB)) KB)"
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
