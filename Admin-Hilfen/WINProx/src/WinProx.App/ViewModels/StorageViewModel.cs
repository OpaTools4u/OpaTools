using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Models;

namespace WinProx.App.ViewModels;

/// <summary>
/// Ein Storage auf einem Node: Inhalt, Download per URL direkt auf den Server, LXC-Vorlagen.
/// Downloads laufen über die Proxmox-API (download-url / aplinfo) – der Server lädt selbst,
/// die Datei geht nie über den Windows-PC.
/// </summary>
public partial class StorageViewModel(SessionViewModel session, string node, string storage) : DetailViewModel(session)
{
    public string Node { get; } = node;
    public string Storage { get; } = storage;
    public override string Header => $"Storage {Storage} auf {Node}";

    public ObservableCollection<StorageContentItem> Content { get; } = [];
    public ObservableCollection<ApplianceTemplate> Templates { get; } = [];
    private List<StorageContentItem> _allContent = [];
    private List<ApplianceTemplate> _allTemplates = [];

    public string[] ContentFilters { get; } = ["alle", "iso", "vztmpl", "backup", "images", "rootdir", "import", "snippets"];
    public string[] DownloadContentTypes { get; } = ["iso", "vztmpl", "import"];
    public string[] ChecksumAlgorithms { get; } = ["sha256", "sha512", "sha1", "md5", "sha224", "sha384"];

    [ObservableProperty] private string _typeText = "–";
    [ObservableProperty] private string _contentTypes = "–";
    [ObservableProperty] private string _usageText = "–";
    [ObservableProperty] private double _usageFraction;
    [ObservableProperty] private bool _isShared;
    [ObservableProperty] private bool _supportsIso;
    [ObservableProperty] private bool _supportsTemplates;
    [ObservableProperty] private string _contentFilter = "alle";
    [ObservableProperty] private StorageContentItem? _selectedContent;

    // Download per URL
    [ObservableProperty] private string? _downloadUrl;
    [ObservableProperty] private string? _downloadFileName;
    [ObservableProperty] private string _downloadContentType = "iso";
    [ObservableProperty] private string? _downloadChecksum;
    [ObservableProperty] private string _downloadChecksumAlgorithm = "sha256";
    [ObservableProperty] private bool _downloadVerifyCertificates = true;
    [ObservableProperty] private string? _downloadInfo;

    // Vorlagen
    [ObservableProperty] private string? _templateFilter;
    [ObservableProperty] private ApplianceTemplate? _selectedTemplate;

    public override Task LoadAsync() => RunAsync(async () =>
    {
        var st = (await Api.GetNodeStoragesAsync(Node)).FirstOrDefault(s => s.Storage == Storage);
        if (st is not null)
        {
            TypeText = st.Type ?? "–";
            ContentTypes = st.Content ?? "–";
            UsageText = Format.Usage(st.Used, st.Total);
            UsageFraction = st.Total > 0 ? (double)st.Used / st.Total : 0;
            IsShared = st.Shared == 1;
            SupportsIso = st.Supports("iso") || st.Supports("vztmpl") || st.Supports("import");
            SupportsTemplates = st.Supports("vztmpl");
            if (!st.Supports(DownloadContentType))
                DownloadContentType = DownloadContentTypes.FirstOrDefault(st.Supports) ?? "iso";
        }
        await LoadContentAsync();
    }, showDialog: false);

    private async Task LoadContentAsync()
    {
        _allContent = await Api.GetStorageContentAsync(Node, Storage);
        ApplyContentFilter();
    }

    partial void OnContentFilterChanged(string value) => ApplyContentFilter();

    private void ApplyContentFilter()
    {
        Content.Clear();
        foreach (var c in _allContent.Where(c => ContentFilter == "alle" || c.Content == ContentFilter).OrderBy(c => c.Content).ThenBy(c => c.Volid))
            Content.Add(c);
    }

    [RelayCommand]
    private Task RefreshAsync() => LoadAsync();

    [RelayCommand]
    private async Task DeleteContentAsync()
    {
        var c = SelectedContent;
        if (c is null) return;
        if (!await Dialogs.ConfirmAsync("Löschen", $"{c.Volid} endgültig vom Server löschen?", "Löschen", true)) return;
        await Session.RunServerTaskAsync($"{c.FileName} löschen", () => Api.DeleteVolumeAsync(Node, Storage, c.Volid), LoadContentAsync);
    }

    // ---------- Download per URL (läuft auf dem Server) ----------

    [RelayCommand]
    private Task QueryUrlAsync() => RunAsync(async () =>
    {
        if (string.IsNullOrWhiteSpace(DownloadUrl)) throw new InvalidOperationException("Bitte eine URL eingeben.");
        var meta = await Api.QueryUrlMetadataAsync(Node, DownloadUrl.Trim(), DownloadVerifyCertificates);
        if (!string.IsNullOrWhiteSpace(meta.Filename)) DownloadFileName = meta.Filename;
        DownloadInfo = $"Größe: {Format.Bytes(meta.Size)} · Typ: {meta.Mimetype ?? "?"}";
        if (DownloadFileName?.EndsWith(".tar.zst") == true || DownloadFileName?.EndsWith(".tar.gz") == true || DownloadFileName?.EndsWith(".tar.xz") == true)
            DownloadContentType = SupportsTemplates ? "vztmpl" : DownloadContentType;
        else if (DownloadFileName?.EndsWith(".qcow2") == true || DownloadFileName?.EndsWith(".ova") == true || DownloadFileName?.EndsWith(".vmdk") == true)
            DownloadContentType = "import";
    }, "URL konnte nicht abgefragt werden");

    [RelayCommand]
    private async Task DownloadAsync()
    {
        if (string.IsNullOrWhiteSpace(DownloadUrl))
        {
            await Dialogs.ErrorAsync("Download", "Bitte eine URL eingeben.");
            return;
        }
        if (string.IsNullOrWhiteSpace(DownloadFileName))
        {
            await QueryUrlAsync();
            if (string.IsNullOrWhiteSpace(DownloadFileName))
                DownloadFileName = Path.GetFileName(new Uri(DownloadUrl.Trim()).LocalPath);
        }
        var url = DownloadUrl.Trim();
        var file = DownloadFileName!.Trim();
        await Session.RunServerTaskAsync($"Download {file} → {Storage}",
            () => Api.DownloadUrlToStorageAsync(Node, Storage, url, file, DownloadContentType, DownloadChecksum, DownloadChecksumAlgorithm, DownloadVerifyCertificates),
            async () =>
            {
                DownloadUrl = null;
                DownloadFileName = null;
                DownloadChecksum = null;
                DownloadInfo = null;
                await LoadContentAsync();
            });
    }

    // ---------- Offizielle LXC-Vorlagen ----------

    [RelayCommand]
    private Task LoadTemplatesAsync() => RunAsync(async () =>
    {
        _allTemplates = await Api.GetApplianceTemplatesAsync(Node);
        ApplyTemplateFilter();
    });

    partial void OnTemplateFilterChanged(string? value) => ApplyTemplateFilter();

    private void ApplyTemplateFilter()
    {
        Templates.Clear();
        var f = TemplateFilter?.Trim();
        foreach (var t in _allTemplates
                     .Where(t => string.IsNullOrEmpty(f) || t.Template.Contains(f, StringComparison.OrdinalIgnoreCase) || (t.Headline?.Contains(f, StringComparison.OrdinalIgnoreCase) ?? false))
                     .OrderBy(t => t.Section).ThenBy(t => t.Template))
            Templates.Add(t);
    }

    [RelayCommand]
    private Task DownloadTemplateAsync()
    {
        var t = SelectedTemplate;
        if (t is null) return Task.CompletedTask;
        return Session.RunServerTaskAsync($"Vorlage {t.Template} → {Storage}", () => Api.DownloadApplianceTemplateAsync(Node, Storage, t.Template), LoadContentAsync);
    }
}
