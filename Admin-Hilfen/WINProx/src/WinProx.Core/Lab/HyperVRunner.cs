using System.ComponentModel;
using System.Diagnostics;
using System.Text;

namespace WinProx.Core.Lab;

/// <summary>Startet ein von <see cref="HyperVScript"/> erzeugtes Skript mit Administratorrechten (eine UAC-Abfrage) und liest sein Protokoll mit.</summary>
public static class HyperVRunner
{
    /// <summary>Führt das Skript aus und liefert die gemeldete IP-Adresse (oder null).</summary>
    /// <param name="script">Skripttext; er muss in die Logdatei <c>winprox-hyperv.log</c> im Ordner <paramref name="folder"/> schreiben.</param>
    public static async Task<string?> RunElevatedAsync(string script, string folder, Action<string> onLine, CancellationToken ct)
    {
        if (!OperatingSystem.IsWindows()) throw new InvalidOperationException("Hyper-V gibt es nur unter Windows.");
        Directory.CreateDirectory(folder);
        var scriptPath = Path.Combine(folder, "winprox-hyperv.ps1");
        var log = Path.Combine(folder, "winprox-hyperv.log");
        File.WriteAllText(scriptPath, script, new UTF8Encoding(true));
        if (File.Exists(log)) File.Delete(log);

        Process proc;
        try
        {
            proc = Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -ExecutionPolicy Bypass -File \"{scriptPath}\"")
            {
                UseShellExecute = true,
                Verb = "runas",
                WindowStyle = ProcessWindowStyle.Hidden,
            }) ?? throw new InvalidOperationException("PowerShell konnte nicht gestartet werden.");
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode == 1223)
        {
            throw new InvalidOperationException("Die Administratorrechte wurden nicht erteilt. Ohne sie kann keine Hyper-V-VM angelegt werden.");
        }

        string? ip = null;
        string? error = null;
        var read = 0;
        using (proc)
        {
            while (true)
            {
                var exited = proc.HasExited;
                foreach (var line in ReadNewLines(log, ref read))
                {
                    if (line.StartsWith("IP:")) ip = line[3..].Trim();
                    else if (line.StartsWith("ERROR:")) error = line[6..];
                    onLine(line);
                }
                if (exited) break;
                await Task.Delay(500, ct);
            }
            if (error is not null) throw new InvalidOperationException("Hyper-V: " + error);
            if (proc.ExitCode != 0) throw new InvalidOperationException($"Das Hyper-V-Skript ist mit Code {proc.ExitCode} abgebrochen. Details: {log}");
        }
        return ip;
    }

    private static IEnumerable<string> ReadNewLines(string path, ref int alreadyRead)
    {
        if (!File.Exists(path)) return [];
        try
        {
            using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            using var reader = new StreamReader(fs, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            var lines = reader.ReadToEnd().Split('\n').Select(l => l.TrimEnd('\r').TrimStart('﻿')).Where(l => l.Length > 0).ToList();
            var fresh = lines.Skip(alreadyRead).ToList();
            alreadyRead = lines.Count;
            return fresh;
        }
        catch (IOException)
        {
            return [];
        }
    }
}
