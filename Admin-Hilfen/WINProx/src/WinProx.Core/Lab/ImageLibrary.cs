using System.Diagnostics;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace WinProx.Core.Lab;

public enum ImageKind
{
    /// <summary>Fertig installiertes Cloud-Image (wird zu VHD/VHDX, Einrichtung per Cloud-Init).</summary>
    CloudImage,

    /// <summary>Installations-ISO (VM startet vom DVD-Laufwerk, Installation von Hand).</summary>
    InstallerIso,

    /// <summary>Eigene virtuelle Festplatte (.vhd/.vhdx), wird für jede VM kopiert.</summary>
    Disk,
}

/// <summary>Ein herunterladbares Image aus dem eingebauten Katalog.</summary>
public sealed record ImageCatalogEntry(
    string Id,
    string Name,
    string Description,
    ImageKind Kind,
    string BaseUrl,
    string SumsFile,
    string FilePattern,
    bool SupportsCloudInit,
    bool CanHostProxmox,
    string ApproxSize)
{
    public HashAlgorithmName HashAlgorithm => SumsFile.StartsWith("SHA512", StringComparison.OrdinalIgnoreCase) ? HashAlgorithmName.SHA512 : HashAlgorithmName.SHA256;
}

/// <summary>Ein Image, das lokal in der Bibliothek liegt.</summary>
public sealed class LocalImage
{
    public string CatalogId { get; set; } = string.Empty;
    public string Name { get; set; } = string.Empty;
    public ImageKind Kind { get; set; }
    public string Path { get; set; } = string.Empty;
    public string? SourceFile { get; set; }
    public string? Hash { get; set; }
    public DateTime Added { get; set; } = DateTime.Now;
    public bool SupportsCloudInit { get; set; }
    public bool CanHostProxmox { get; set; }

    public bool Exists => File.Exists(Path);
    public long Size => Exists ? new FileInfo(Path).Length : 0;
    public string DisplayName => SourceFile is null ? Name : $"{Name} – {SourceFile}";
    public override string ToString() => DisplayName;
}

/// <summary>
/// Bibliothek der Linux-Images auf dem Windows-PC (Ordner „_cache“ im Lab-Ordner).
/// Einmal geladene Images werden wiederverwendet – für den Proxmox-Testserver und für eigene Hyper-V-VMs.
/// </summary>
public sealed class ImageLibrary(string folder)
{
    public const string Debian13CloudId = "debian-13-cloud";

    public static IReadOnlyList<ImageCatalogEntry> Catalog { get; } =
    [
        new(Debian13CloudId, "Debian 13 „Trixie“ (Cloud, minimal)",
            "Fertig installiertes Minimal-Debian. Die VM ist in 1–2 Minuten bereit; Benutzer, Passwort, SSH-Schlüssel und Netzwerk richtet WinProx automatisch ein. Basis für den Proxmox-Testserver.",
            ImageKind.CloudImage, "https://cloud.debian.org/images/cloud/trixie/latest/", "SHA512SUMS", @"^debian-13-generic-amd64\.raw$", true, true, "ca. 3 GB"),
        new("debian-12-cloud", "Debian 12 „Bookworm“ (Cloud, minimal)",
            "Wie oben, aber die Vorgängerversion Debian 12 (Oldstable).",
            ImageKind.CloudImage, "https://cloud.debian.org/images/cloud/bookworm/latest/", "SHA512SUMS", @"^debian-12-generic-amd64\.raw$", true, false, "ca. 2 GB"),
        new("debian-13-netinst", "Debian 13 Netinstall-ISO",
            "Offizieller Debian-Installer (klein, lädt Pakete während der Installation). Für eine Installation von Hand, z. B. mit Desktop.",
            ImageKind.InstallerIso, "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/", "SHA512SUMS", @"^debian-13[\d.]*-amd64-netinst\.iso$", false, true, "ca. 0,8 GB"),
        new("ubuntu-2404-server", "Ubuntu Server 24.04 LTS (ISO)",
            "Installations-ISO von Ubuntu Server 24.04 LTS (aktuelles Point-Release).",
            ImageKind.InstallerIso, "https://releases.ubuntu.com/24.04/", "SHA256SUMS", @"^ubuntu-24\.04(\.\d+)*-live-server-amd64\.iso$", false, false, "ca. 3 GB"),
        new("proxmox-ve-iso", "Proxmox VE (offizielles ISO)",
            "Der originale Proxmox-Installer. Für eine Installation von Hand in Hyper-V (Nested Virtualization wird eingeschaltet).",
            ImageKind.InstallerIso, "https://enterprise.proxmox.com/iso/", "SHA256SUMS", @"^proxmox-ve_[\d.]+-\d+\.iso$", false, false, "ca. 1,5 GB"),
    ];

    public string Folder { get; } = folder;
    private string IndexPath => System.IO.Path.Combine(Folder, "library.json");

    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };

    /// <summary>Alle vorhandenen Images (fehlende Dateien werden ausgeblendet).</summary>
    public List<LocalImage> Load()
    {
        var list = new List<LocalImage>();
        try
        {
            if (File.Exists(IndexPath))
                list = JsonSerializer.Deserialize<List<LocalImage>>(File.ReadAllText(IndexPath)) ?? [];
        }
        catch (Exception)
        {
            list = [];
        }

        // Image aus Version 0.3 (vor der Bibliothek) übernehmen.
        var legacy = System.IO.Path.Combine(Folder, "debian-13-generic-amd64.vhd");
        if (File.Exists(legacy) && File.Exists(legacy + ".sha512") && list.All(i => !SamePath(i.Path, legacy)))
            list.Add(FromCatalog(Catalog[0], legacy, "debian-13-generic-amd64.raw", File.ReadAllText(legacy + ".sha512").Trim()));

        return list.Where(i => i.Exists).OrderBy(i => i.Kind).ThenBy(i => i.Name).ThenByDescending(i => i.Added).ToList();
    }

    private void Save(List<LocalImage> list)
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllText(IndexPath, JsonSerializer.Serialize(list, JsonOptions));
    }

    private static bool SamePath(string a, string b) => string.Equals(System.IO.Path.GetFullPath(a), System.IO.Path.GetFullPath(b), StringComparison.OrdinalIgnoreCase);

    private static LocalImage FromCatalog(ImageCatalogEntry e, string path, string sourceFile, string? hash) => new()
    {
        CatalogId = e.Id,
        Name = e.Name,
        Kind = e.Kind,
        Path = path,
        SourceFile = sourceFile,
        Hash = hash,
        SupportsCloudInit = e.SupportsCloudInit,
        CanHostProxmox = e.CanHostProxmox,
    };

    private void Upsert(LocalImage image)
    {
        var list = Load();
        list.RemoveAll(i => SamePath(i.Path, image.Path));
        list.Add(image);
        Save(list);
    }

    /// <summary>Nimmt eine eigene ISO- oder VHD(X)-Datei in die Bibliothek auf (die Datei bleibt, wo sie ist).</summary>
    public LocalImage AddCustom(string path, string? name = null)
    {
        var ext = System.IO.Path.GetExtension(path).ToLowerInvariant();
        var kind = ext switch
        {
            ".iso" => ImageKind.InstallerIso,
            ".vhd" or ".vhdx" => ImageKind.Disk,
            _ => throw new InvalidOperationException("Unterstützt werden .iso, .vhd und .vhdx."),
        };
        var image = new LocalImage
        {
            CatalogId = "custom",
            Name = name ?? System.IO.Path.GetFileNameWithoutExtension(path),
            Kind = kind,
            Path = System.IO.Path.GetFullPath(path),
        };
        Upsert(image);
        return image;
    }

    /// <summary>Entfernt einen Eintrag aus der Liste. Dateien im Bibliotheksordner werden gelöscht, eigene Dateien bleiben.</summary>
    public void Remove(LocalImage image)
    {
        var list = Load();
        list.RemoveAll(i => SamePath(i.Path, image.Path));
        Save(list);
        var inLibrary = SamePath(System.IO.Path.GetDirectoryName(image.Path)!, Folder);
        if (inLibrary && File.Exists(image.Path))
        {
            File.Delete(image.Path);
            foreach (var marker in new[] { image.Path + ".sha512", image.Path + ".sha256" })
                if (File.Exists(marker)) File.Delete(marker);
        }
    }

    /// <summary>Aktuelle Datei und Prüfsumme laut Prüfsummenliste des Anbieters.</summary>
    public static async Task<(string File, string Hash)> ResolveLatestAsync(HttpClient http, ImageCatalogEntry e, CancellationToken ct)
    {
        var sums = await http.GetStringAsync(e.BaseUrl + e.SumsFile, ct);
        var regex = new Regex(e.FilePattern, RegexOptions.IgnoreCase);
        var candidates = sums.Replace("\r", string.Empty).Split('\n')
            .Select(l => l.Split(' ', StringSplitOptions.RemoveEmptyEntries))
            .Where(p => p.Length == 2)
            .Select(p => (File: p[1].TrimStart('*'), Hash: p[0].ToLowerInvariant()))
            .Where(p => regex.IsMatch(p.File))
            .OrderByDescending(p => p.File, NaturalComparer.Instance)
            .ToList();
        if (candidates.Count == 0) throw new InvalidOperationException($"In {e.BaseUrl}{e.SumsFile} wurde keine passende Datei gefunden.");
        return candidates[0];
    }

    /// <summary>Stellt sicher, dass die aktuelle Version eines Katalog-Images vorhanden ist (lädt sie bei Bedarf).</summary>
    public async Task<LocalImage> EnsureAsync(string catalogId, Action<string, double?> progress, CancellationToken ct)
    {
        var e = Catalog.First(c => c.Id == catalogId);
        var have = Load().Where(i => i.CatalogId == catalogId).OrderByDescending(i => i.Added).FirstOrDefault();
        using var http = CreateHttp();
        (string File, string Hash) latest;
        try
        {
            progress($"Prüfe die aktuelle Version von {e.Name} …", null);
            latest = await ResolveLatestAsync(http, e, ct);
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException && !ct.IsCancellationRequested && have is not null)
        {
            progress($"Keine Verbindung zum Download-Server – vorhandenes Image wird verwendet ({have!.SourceFile}).", 1);
            return have;
        }

        var existing = Load().FirstOrDefault(i => i.CatalogId == catalogId && i.Hash == latest.Hash);
        if (existing is not null && (e.Kind != ImageKind.CloudImage || DiskImages.HasVhdFooter(existing.Path)))
        {
            progress($"{e.Name} ist bereits in der Bibliothek ({latest.File}).", 1);
            return existing;
        }
        return await DownloadAsync(http, e, latest.File, latest.Hash, progress, ct);
    }

    private async Task<LocalImage> DownloadAsync(HttpClient http, ImageCatalogEntry e, string file, string hash, Action<string, double?> progress, CancellationToken ct)
    {
        Directory.CreateDirectory(Folder);
        var target = System.IO.Path.Combine(Folder, e.Kind == ImageKind.CloudImage ? System.IO.Path.ChangeExtension(file, ".vhd") : file);
        var part = System.IO.Path.Combine(Folder, file + ".part");
        using (var resp = await http.GetAsync(e.BaseUrl + file, HttpCompletionOption.ResponseHeadersRead, ct))
        {
            resp.EnsureSuccessStatusCode();
            var total = resp.Content.Headers.ContentLength;
            await using var src = await resp.Content.ReadAsStreamAsync(ct);
            await using var dst = new FileStream(part, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20, true);
            using var sha = IncrementalHash.CreateHash(e.HashAlgorithm);
            var buffer = new byte[1 << 20];
            long done = 0;
            var sw = Stopwatch.StartNew();
            var lastReport = TimeSpan.Zero;
            int n;
            while ((n = await src.ReadAsync(buffer, ct)) > 0)
            {
                await dst.WriteAsync(buffer.AsMemory(0, n), ct);
                sha.AppendData(buffer, 0, n);
                done += n;
                if (sw.Elapsed - lastReport > TimeSpan.FromMilliseconds(500))
                {
                    lastReport = sw.Elapsed;
                    var speed = done / Math.Max(1, sw.Elapsed.TotalSeconds);
                    progress($"Lade {file}: {Format.Bytes(done)} von {Format.Bytes(total)} · {Format.Bytes(speed)}/s",
                        total is > 0 ? (double)done / total.Value : null);
                }
            }
            var actual = Convert.ToHexString(sha.GetHashAndReset()).ToLowerInvariant();
            if (actual != hash)
            {
                dst.Close();
                File.Delete(part);
                throw new InvalidOperationException($"Die Prüfsumme von {file} stimmt nicht. Bitte erneut versuchen.");
            }
        }
        progress($"Prüfsumme ({e.HashAlgorithm.Name}) von {file} korrekt.", null);
        if (File.Exists(target)) File.Delete(target);
        File.Move(part, target);
        if (e.Kind == ImageKind.CloudImage)
        {
            progress("Wandle das Image in eine Hyper-V-Festplatte (VHD) um …", null);
            DiskImages.ConvertRawToFixedVhd(target);
        }
        var image = FromCatalog(e, target, file, hash);
        Upsert(image);
        progress($"{e.Name} ist in der Bibliothek.", 1);
        return image;
    }

    public static HttpClient CreateHttp()
    {
        var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        http.DefaultRequestHeaders.UserAgent.ParseAdd("WinProx/1.0");
        return http;
    }
}

/// <summary>Sortiert „…24.04.10…“ nach „…24.04.9…“ (Zahlen als Zahlen).</summary>
public sealed class NaturalComparer : IComparer<string>
{
    public static NaturalComparer Instance { get; } = new();

    public int Compare(string? x, string? y)
    {
        var a = Regex.Split(x ?? string.Empty, @"(\d+)");
        var b = Regex.Split(y ?? string.Empty, @"(\d+)");
        for (var i = 0; i < Math.Min(a.Length, b.Length); i++)
        {
            int c;
            if (long.TryParse(a[i], out var na) && long.TryParse(b[i], out var nb)) c = na.CompareTo(nb);
            else c = string.Compare(a[i], b[i], StringComparison.OrdinalIgnoreCase);
            if (c != 0) return c;
        }
        return a.Length.CompareTo(b.Length);
    }
}
