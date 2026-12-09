using System.Security.Cryptography;
using System.Text;

namespace WinProx.Core.Lab;

/// <summary>
/// SHA-512-crypt ($6$) wie in glibc/Linux-/etc/shadow – damit landet das root-Passwort
/// nur als Hash in der Cloud-Init-Konfiguration, nie im Klartext.
/// </summary>
public static class Sha512Crypt
{
    private const string Itoa64 = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

    public static string Hash(string password, string? salt = null, int rounds = 5000)
    {
        salt ??= RandomSalt();
        var key = Encoding.UTF8.GetBytes(password);
        var s = Encoding.ASCII.GetBytes(salt.Length > 16 ? salt[..16] : salt);

        // Digest B
        var b = SHA512.HashData([.. key, .. s, .. key]);

        // Digest A
        var a = new List<byte>(key);
        a.AddRange(s);
        int len;
        for (len = key.Length; len > 64; len -= 64) a.AddRange(b);
        a.AddRange(b.AsSpan(0, len).ToArray());
        for (len = key.Length; len > 0; len >>= 1) a.AddRange((len & 1) != 0 ? b : key);
        var da = SHA512.HashData(a.ToArray());

        // Digest DP
        var dpInput = new List<byte>();
        for (var i = 0; i < key.Length; i++) dpInput.AddRange(key);
        var dp = SHA512.HashData(dpInput.ToArray());
        var p = new byte[key.Length];
        for (var i = 0; i < key.Length; i++) p[i] = dp[i % 64];

        // Digest DS
        var dsInput = new List<byte>();
        for (var i = 0; i < 16 + da[0]; i++) dsInput.AddRange(s);
        var ds = SHA512.HashData(dsInput.ToArray());
        var sBytes = new byte[s.Length];
        for (var i = 0; i < s.Length; i++) sBytes[i] = ds[i % 64];

        var c = da;
        for (var r = 0; r < rounds; r++)
        {
            var buf = new List<byte>();
            buf.AddRange((r & 1) != 0 ? p : c);
            if (r % 3 != 0) buf.AddRange(sBytes);
            if (r % 7 != 0) buf.AddRange(p);
            buf.AddRange((r & 1) != 0 ? c : p);
            c = SHA512.HashData(buf.ToArray());
        }

        var sb = new StringBuilder();
        void B64(int b2, int b1, int b0, int n)
        {
            var w = (b2 << 16) | (b1 << 8) | b0;
            for (var i = 0; i < n; i++) { sb.Append(Itoa64[w & 0x3f]); w >>= 6; }
        }
        B64(c[0], c[21], c[42], 4); B64(c[22], c[43], c[1], 4); B64(c[44], c[2], c[23], 4); B64(c[3], c[24], c[45], 4);
        B64(c[25], c[46], c[4], 4); B64(c[47], c[5], c[26], 4); B64(c[6], c[27], c[48], 4); B64(c[28], c[49], c[7], 4);
        B64(c[50], c[8], c[29], 4); B64(c[9], c[30], c[51], 4); B64(c[31], c[52], c[10], 4); B64(c[53], c[11], c[32], 4);
        B64(c[12], c[33], c[54], 4); B64(c[34], c[55], c[13], 4); B64(c[56], c[14], c[35], 4); B64(c[15], c[36], c[57], 4);
        B64(c[37], c[58], c[16], 4); B64(c[59], c[17], c[38], 4); B64(c[18], c[39], c[60], 4); B64(c[40], c[61], c[19], 4);
        B64(c[62], c[20], c[41], 4); B64(0, 0, c[63], 2);

        var prefix = rounds == 5000 ? "$6$" : $"$6$rounds={rounds}$";
        return $"{prefix}{Encoding.ASCII.GetString(s)}${sb}";
    }

    private static string RandomSalt()
    {
        var bytes = RandomNumberGenerator.GetBytes(16);
        return new string(bytes.Select(x => Itoa64[x % 64]).ToArray());
    }
}
