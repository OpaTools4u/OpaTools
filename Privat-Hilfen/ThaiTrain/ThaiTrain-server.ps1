# ThaiTrain lokaler Webserver (ohne Python). Liefert diesen Ordner auf http://localhost:8765 aus.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Split-Path -Parent $MyInvocation.MyCommand.Path)).Path.TrimEnd('\') + '\'
$port = 8765
$url  = "http://localhost:$port/Thai-Sprechtrainer.html"
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$port/")
try { $listener.Start() } catch {
  # Laeuft schon (zweiter Start): nur den Browser oeffnen.
  Start-Process $url; exit
}
$Host.UI.RawUI.WindowTitle = 'ThaiTrain Server - offen lassen'
Write-Host "ThaiTrain laeuft auf $url"
Write-Host "Dieses Fenster offen lassen. Zum Beenden einfach schliessen."
Start-Process $url
$mime = @{ '.html'='text/html; charset=utf-8'; '.mp3'='audio/mpeg'; '.md'='text/plain; charset=utf-8';
           '.css'='text/css'; '.js'='text/javascript'; '.png'='image/png'; '.ico'='image/x-icon'; '.json'='application/json' }
while ($listener.IsListening) {
  $ctx = $listener.GetContext(); $res = $ctx.Response
  try {
    $rel = [Uri]::UnescapeDataString($ctx.Request.Url.AbsolutePath).TrimStart('/').Replace('/','\')
    if ($rel -eq '') { $rel = 'Thai-Sprechtrainer.html' }
    $full = [IO.Path]::GetFullPath((Join-Path $root $rel))
    if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $full -PathType Leaf)) {
      $res.StatusCode = 404
    } else {
      $ext = [IO.Path]::GetExtension($full).ToLower()
      if ($mime.ContainsKey($ext)) { $res.ContentType = $mime[$ext] } else { $res.ContentType = 'application/octet-stream' }
      $res.Headers.Add('Cache-Control','no-cache')
      $bytes = [IO.File]::ReadAllBytes($full)
      $res.ContentLength64 = $bytes.Length
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
    }
  } catch { try { $res.StatusCode = 500 } catch {} } finally { try { $res.Close() } catch {} }
}
