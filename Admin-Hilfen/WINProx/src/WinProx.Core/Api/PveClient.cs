using System.Net;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace WinProx.Core.Api;

/// <summary>
/// Schlanker Client für die Proxmox-VE-REST-API (/api2/json).
/// Alle Aktionen laufen auf dem Server; der Client schickt nur die Befehle.
/// Unterstützt Ticket-Login (Benutzer/Passwort, optional TOTP) und API-Tokens.
/// </summary>
public sealed class PveClient : IDisposable
{
    private readonly HttpClient _http;
    private readonly PveConnectionInfo _info;
    private string? _ticket;
    private string? _csrfToken;

    public static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        NumberHandling = System.Text.Json.Serialization.JsonNumberHandling.AllowReadingFromString,
    };

    public PveClient(PveConnectionInfo info)
    {
        _info = info;
        var handler = new HttpClientHandler
        {
            UseCookies = false,
            ServerCertificateCustomValidationCallback = ValidateCertificate,
        };
        _http = new HttpClient(handler)
        {
            BaseAddress = new Uri($"https://{info.Host}:{info.Port}/api2/json/"),
            Timeout = TimeSpan.FromSeconds(60),
        };
        _http.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
    }

    public PveConnectionInfo ConnectionInfo => _info;

    /// <summary>SHA-256-Fingerprint des zuletzt gesehenen Server-Zertifikats (AA:BB:...).</summary>
    public string? LastCertificateFingerprint { get; private set; }

    public string? Ticket => _ticket;
    public string? CsrfToken => _csrfToken;
    public string? Username { get; private set; }

    private bool ValidateCertificate(HttpRequestMessage msg, X509Certificate2? cert, X509Chain? chain, SslPolicyErrors errors)
    {
        if (cert is null) return false;
        var fp = Convert.ToHexString(SHA256.HashData(cert.RawData));
        fp = string.Join(':', Enumerable.Range(0, fp.Length / 2).Select(i => fp.Substring(i * 2, 2)));
        LastCertificateFingerprint = fp;

        if (errors == SslPolicyErrors.None) return true;
        if (!string.IsNullOrWhiteSpace(_info.TrustedFingerprint))
            return string.Equals(_info.TrustedFingerprint, fp, StringComparison.OrdinalIgnoreCase);
        // Kein gepinnter Fingerprint: nur wenn der Benutzer selbstsignierte Zertifikate erlaubt (Trust on first use).
        return _info.AcceptInvalidCertificate;
    }

    /// <summary>Meldet sich an. Bei API-Token wird nur die Verbindung geprüft.</summary>
    public async Task LoginAsync(CancellationToken ct = default)
    {
        if (_info.UsesApiToken)
        {
            _http.DefaultRequestHeaders.Authorization =
                new AuthenticationHeaderValue("PVEAPIToken", $"{_info.FullUserId}!{_info.ApiTokenId}={_info.ApiTokenSecret}");
            Username = _info.FullUserId;
            await GetAsync("version", ct: ct).ConfigureAwait(false);
            return;
        }

        var form = new Dictionary<string, object?>
        {
            ["username"] = _info.FullUserId,
            ["password"] = _info.Password,
        };
        var data = await SendAsync(HttpMethod.Post, "access/ticket", form, authenticated: false, ct).ConfigureAwait(false)
                   ?? throw new PveApiException(HttpStatusCode.Unauthorized, "Leere Antwort beim Login.");

        // Zwei-Faktor: Ticket ist ein "PVE:!tfa!..."-Teilticket, das mit dem TOTP-Code bestätigt werden muss.
        if (data["NeedTFA"]?.GetValue<int>() == 1 || data["ticket"]?.GetValue<string>()?.Contains("!tfa!") == true)
        {
            if (string.IsNullOrWhiteSpace(_info.Otp))
                throw new PveApiException(HttpStatusCode.Unauthorized, "Zwei-Faktor-Code erforderlich.");
            var tfaForm = new Dictionary<string, object?>
            {
                ["username"] = _info.FullUserId,
                ["password"] = $"totp:{_info.Otp}",
                ["tfa-challenge"] = data["ticket"]!.GetValue<string>(),
            };
            data = await SendAsync(HttpMethod.Post, "access/ticket", tfaForm, authenticated: false, ct).ConfigureAwait(false)
                   ?? throw new PveApiException(HttpStatusCode.Unauthorized, "Leere Antwort beim 2FA-Login.");
        }

        _ticket = data["ticket"]?.GetValue<string>();
        _csrfToken = data["CSRFPreventionToken"]?.GetValue<string>();
        Username = data["username"]?.GetValue<string>();
        if (_ticket is null) throw new PveApiException(HttpStatusCode.Unauthorized, "Login fehlgeschlagen.");
    }

    public Task<JsonNode?> GetAsync(string path, IDictionary<string, object?>? query = null, CancellationToken ct = default)
        => SendAsync(HttpMethod.Get, AppendQuery(path, query), null, true, ct);

    public Task<JsonNode?> PostAsync(string path, IDictionary<string, object?>? form = null, CancellationToken ct = default)
        => SendAsync(HttpMethod.Post, path, form ?? new Dictionary<string, object?>(), true, ct);

    public Task<JsonNode?> PutAsync(string path, IDictionary<string, object?>? form = null, CancellationToken ct = default)
        => SendAsync(HttpMethod.Put, path, form ?? new Dictionary<string, object?>(), true, ct);

    public Task<JsonNode?> DeleteAsync(string path, IDictionary<string, object?>? query = null, CancellationToken ct = default)
        => SendAsync(HttpMethod.Delete, AppendQuery(path, query), null, true, ct);

    public async Task<T> GetAsync<T>(string path, IDictionary<string, object?>? query = null, CancellationToken ct = default)
    {
        var node = await GetAsync(path, query, ct).ConfigureAwait(false);
        return node is null ? default! : node.Deserialize<T>(JsonOptions)!;
    }

    private async Task<JsonNode?> SendAsync(HttpMethod method, string path, IDictionary<string, object?>? form, bool authenticated, CancellationToken ct)
    {
        using var req = new HttpRequestMessage(method, path.TrimStart('/'));
        if (form is not null)
        {
            var pairs = form.Where(kv => kv.Value is not null && !(kv.Value is string s && s.Length == 0))
                            .Select(kv => new KeyValuePair<string, string>(kv.Key, FormatValue(kv.Value!)));
            req.Content = new FormUrlEncodedContent(pairs);
        }

        if (authenticated && !_info.UsesApiToken)
        {
            if (_ticket is null) throw new InvalidOperationException("Nicht angemeldet.");
            req.Headers.Add("Cookie", $"PVEAuthCookie={Uri.EscapeDataString(_ticket)}");
            if (method != HttpMethod.Get && _csrfToken is not null)
                req.Headers.Add("CSRFPreventionToken", _csrfToken);
        }

        using var resp = await _http.SendAsync(req, ct).ConfigureAwait(false);
        var body = await resp.Content.ReadAsStringAsync(ct).ConfigureAwait(false);

        if (!resp.IsSuccessStatusCode)
        {
            var msg = resp.ReasonPhrase ?? resp.StatusCode.ToString();
            try
            {
                var errNode = JsonNode.Parse(body);
                if (errNode?["errors"] is JsonObject errs && errs.Count > 0)
                    msg += Environment.NewLine + string.Join(Environment.NewLine, errs.Select(e => $"{e.Key}: {e.Value}"));
                else if (errNode?["message"] is JsonNode m)
                    msg += Environment.NewLine + m;
            }
            catch (JsonException) { }
            throw new PveApiException(resp.StatusCode, msg);
        }

        if (string.IsNullOrWhiteSpace(body)) return null;
        return JsonNode.Parse(body)?["data"];
    }

    private static string FormatValue(object v) => v switch
    {
        bool b => b ? "1" : "0",
        IFormattable f => f.ToString(null, System.Globalization.CultureInfo.InvariantCulture),
        _ => v.ToString() ?? string.Empty,
    };

    private static string AppendQuery(string path, IDictionary<string, object?>? query)
    {
        if (query is null || query.Count == 0) return path;
        var sb = new StringBuilder(path);
        var first = !path.Contains('?');
        foreach (var (k, v) in query)
        {
            if (v is null) continue;
            sb.Append(first ? '?' : '&');
            first = false;
            sb.Append(Uri.EscapeDataString(k)).Append('=').Append(Uri.EscapeDataString(FormatValue(v)));
        }
        return sb.ToString();
    }

    public void Dispose() => _http.Dispose();
}

public sealed class PveApiException(HttpStatusCode statusCode, string message) : Exception(message)
{
    public HttpStatusCode StatusCode { get; } = statusCode;
}
