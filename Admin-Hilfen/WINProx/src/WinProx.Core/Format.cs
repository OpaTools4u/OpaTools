namespace WinProx.Core;

public static class Format
{
    public static string Bytes(double? bytes)
    {
        if (bytes is null) return "–";
        string[] units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"];
        var v = bytes.Value;
        var i = 0;
        while (Math.Abs(v) >= 1024 && i < units.Length - 1) { v /= 1024; i++; }
        return $"{v:0.##} {units[i]}";
    }

    public static string Percent(double? fraction) => fraction is null ? "–" : $"{fraction.Value * 100:0.0} %";

    public static string Usage(double? used, double? total) =>
        total is null or 0 ? "–" : $"{Bytes(used)} / {Bytes(total)} ({used / total * 100:0.0} %)";

    public static string Uptime(long? seconds)
    {
        if (seconds is null or 0) return "–";
        var t = TimeSpan.FromSeconds(seconds.Value);
        return t.Days > 0 ? $"{t.Days} T {t.Hours:00}:{t.Minutes:00}:{t.Seconds:00}" : $"{t.Hours:00}:{t.Minutes:00}:{t.Seconds:00}";
    }
}
