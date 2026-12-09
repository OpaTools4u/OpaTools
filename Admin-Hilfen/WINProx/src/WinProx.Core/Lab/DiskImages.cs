using System.Buffers.Binary;
using System.Text;
using DiscUtils.Iso9660;

namespace WinProx.Core.Lab;

/// <summary>Hilfsfunktionen für Disk-Images: RAW → feste VHD, Cloud-Init-Seed-ISO.</summary>
public static class DiskImages
{
    /// <summary>
    /// Macht aus einem RAW-Image eine feste VHD, indem der 512-Byte-VHD-Footer angehängt wird.
    /// Die Größe wird vorher auf ein Vielfaches von 1 MiB aufgefüllt (Hyper-V-Anforderung).
    /// </summary>
    public static void ConvertRawToFixedVhd(string path)
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.ReadWrite);
        const long mib = 1024 * 1024;
        var size = (fs.Length + mib - 1) / mib * mib;
        fs.SetLength(size);
        fs.Seek(0, SeekOrigin.End);
        fs.Write(CreateFixedFooter(size));
    }

    public static bool HasVhdFooter(string path)
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read);
        if (fs.Length < 512) return false;
        fs.Seek(-512, SeekOrigin.End);
        var cookie = new byte[8];
        fs.ReadExactly(cookie);
        return Encoding.ASCII.GetString(cookie) == "conectix";
    }

    public static byte[] CreateFixedFooter(long size)
    {
        var f = new byte[512];
        Encoding.ASCII.GetBytes("conectix").CopyTo(f, 0);
        BinaryPrimitives.WriteUInt32BigEndian(f.AsSpan(8), 2);                 // Features: reserved
        BinaryPrimitives.WriteUInt32BigEndian(f.AsSpan(12), 0x00010000);       // Format-Version 1.0
        BinaryPrimitives.WriteUInt64BigEndian(f.AsSpan(16), ulong.MaxValue);   // Data offset: keiner (fest)
        var seconds = (uint)(DateTime.UtcNow - new DateTime(2000, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
        BinaryPrimitives.WriteUInt32BigEndian(f.AsSpan(24), seconds);
        Encoding.ASCII.GetBytes("win ").CopyTo(f, 28);                          // Creator application (wie Hyper-V)
        BinaryPrimitives.WriteUInt32BigEndian(f.AsSpan(32), 0x000A0000);       // Creator version
        Encoding.ASCII.GetBytes("Wi2k").CopyTo(f, 36);                          // Creator host OS
        BinaryPrimitives.WriteUInt64BigEndian(f.AsSpan(40), (ulong)size);      // Original size
        BinaryPrimitives.WriteUInt64BigEndian(f.AsSpan(48), (ulong)size);      // Current size
        var (c, h, s) = Geometry(size);
        BinaryPrimitives.WriteUInt16BigEndian(f.AsSpan(56), (ushort)c);
        f[58] = (byte)h;
        f[59] = (byte)s;
        BinaryPrimitives.WriteUInt32BigEndian(f.AsSpan(60), 2);                // Disk type: fixed
        Guid.NewGuid().ToByteArray().CopyTo(f, 68);
        uint sum = 0;
        foreach (var b in f) sum += b;
        BinaryPrimitives.WriteUInt32BigEndian(f.AsSpan(64), ~sum);
        return f;
    }

    /// <summary>CHS-Geometrie nach VHD-Spezifikation.</summary>
    private static (int C, int H, int S) Geometry(long size)
    {
        var totalSectors = Math.Min(size / 512, 65535L * 16 * 255);
        int spt, heads;
        long cth;
        if (totalSectors >= 65535L * 16 * 63)
        {
            spt = 255; heads = 16; cth = totalSectors / spt;
        }
        else
        {
            spt = 17; cth = totalSectors / spt;
            heads = (int)((cth + 1023) / 1024);
            if (heads < 4) heads = 4;
            if (cth >= heads * 1024 || heads > 16) { spt = 31; heads = 16; cth = totalSectors / spt; }
            if (cth >= heads * 1024) { spt = 63; heads = 16; cth = totalSectors / spt; }
        }
        return ((int)(cth / heads), heads, spt);
    }

    /// <summary>Baut die NoCloud-Seed-ISO (Volume-Label "cidata") mit user-data, meta-data und network-config.</summary>
    public static void BuildSeedIso(string path, IReadOnlyDictionary<string, string> files)
    {
        var builder = new CDBuilder { UseJoliet = true, VolumeIdentifier = "cidata" };
        foreach (var (name, content) in files)
            builder.AddFile(name, Encoding.UTF8.GetBytes(content.Replace("\r\n", "\n")));
        builder.Build(path);
    }
}
