using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Api;
using WinProx.Core.Services;

namespace WinProx.App.ViewModels;

public partial class LoginViewModel : ViewModelBase
{
    private readonly Action<SessionViewModel> _onLoggedIn;
    private readonly Action<string>? _onTool;

    /// <param name="onTool">Öffnet ein Werkzeug: "lab", "existing" oder "images".</param>
    public LoginViewModel(Action<SessionViewModel> onLoggedIn, Action<string>? onTool = null)
    {
        _onLoggedIn = onLoggedIn;
        _onTool = onTool;
        foreach (var p in ProfileStore.Load()) Profiles.Add(p);
        SelectedProfile = Profiles.FirstOrDefault();
    }

    public ObservableCollection<ConnectionProfile> Profiles { get; } = [];
    public string[] Realms { get; } = ["pam", "pve"];
    public bool CanSavePassword => ProfileStore.CanProtect;

    [ObservableProperty] private ConnectionProfile? _selectedProfile;
    [ObservableProperty] private string _profileName = string.Empty;
    [ObservableProperty] private string _host = string.Empty;
    [ObservableProperty] private int _port = 8006;
    [ObservableProperty] private string _user = "root";
    [ObservableProperty] private string _realm = "pam";
    [ObservableProperty] private string? _password;
    [ObservableProperty] private string? _otp;
    [ObservableProperty] private bool _useApiToken;
    [ObservableProperty] private string? _apiTokenId;
    [ObservableProperty] private string? _apiTokenSecret;
    [ObservableProperty] private bool _acceptInvalidCertificate = true;
    [ObservableProperty] private bool _savePassword;
    [ObservableProperty] private int _sshPort = 22;
    [ObservableProperty] private string _sshUser = "root";
    [ObservableProperty] private string? _sshKeyPath;
    [ObservableProperty] private string? _statusText;

    partial void OnSelectedProfileChanged(ConnectionProfile? value)
    {
        if (value is null) return;
        ProfileName = value.Name;
        Host = value.Host;
        Port = value.Port;
        User = value.User;
        Realm = value.Realm;
        UseApiToken = !string.IsNullOrWhiteSpace(value.ApiTokenId);
        ApiTokenId = value.ApiTokenId;
        AcceptInvalidCertificate = value.AcceptInvalidCertificate;
        SshPort = value.SshPort;
        SshUser = value.SshUser;
        SshKeyPath = value.SshKeyPath;
        Password = ProfileStore.Unprotect(value.ProtectedPassword);
        ApiTokenSecret = ProfileStore.Unprotect(value.ProtectedTokenSecret);
        SavePassword = Password is not null || ApiTokenSecret is not null;
    }

    [RelayCommand]
    private void NewProfile()
    {
        SelectedProfile = null;
        ProfileName = string.Empty;
        Host = string.Empty;
        Port = 8006;
        User = "root";
        Realm = "pam";
        Password = null;
        UseApiToken = false;
        ApiTokenId = null;
        ApiTokenSecret = null;
        SshPort = 22;
        SshUser = "root";
        SshKeyPath = null;
    }

    [RelayCommand]
    private void DeleteProfile()
    {
        if (SelectedProfile is null) return;
        Profiles.Remove(SelectedProfile);
        ProfileStore.Save(Profiles);
        SelectedProfile = Profiles.FirstOrDefault();
    }

    [RelayCommand]
    private async Task ConnectAsync()
    {
        if (string.IsNullOrWhiteSpace(Host))
        {
            StatusText = "Bitte Host oder IP-Adresse eingeben.";
            return;
        }

        var existing = Profiles.FirstOrDefault(p => p.Host == Host.Trim() && p.Port == Port && p.User == User);
        var profile = existing ?? new ConnectionProfile();
        profile.Name = string.IsNullOrWhiteSpace(ProfileName) ? Host.Trim() : ProfileName.Trim();
        profile.Host = Host.Trim();
        profile.Port = Port;
        profile.User = User.Trim();
        profile.Realm = Realm;
        profile.ApiTokenId = UseApiToken ? ApiTokenId : null;
        profile.AcceptInvalidCertificate = AcceptInvalidCertificate;
        profile.SshPort = SshPort;
        profile.SshUser = SshUser;
        profile.SshKeyPath = SshKeyPath;

        StatusText = "Verbinde …";
        var client = new PveClient(profile.ToPve(UseApiToken ? null : Password, UseApiToken ? ApiTokenSecret : null, Otp));
        var ok = await RunAsync(async () =>
        {
            await client.LoginAsync();
            var api = new ProxmoxService(client);
            var version = await api.GetVersionAsync();

            // Zertifikat beim ersten erfolgreichen Login merken (Trust on first use).
            profile.TrustedFingerprint ??= client.LastCertificateFingerprint;
            profile.ProtectedPassword = SavePassword && !UseApiToken ? ProfileStore.Protect(Password) : null;
            profile.ProtectedTokenSecret = SavePassword && UseApiToken ? ProfileStore.Protect(ApiTokenSecret) : null;
            if (existing is null) Profiles.Add(profile);
            ProfileStore.Save(Profiles);

            var session = new SessionViewModel(api, profile, version, UseApiToken ? null : Password);
            _onLoggedIn(session);
        }, "Verbindung fehlgeschlagen", showDialog: false);

        if (!ok)
        {
            client.Dispose();
            StatusText = ErrorMessage;
            if (ErrorMessage?.Contains("Zwei-Faktor") == true) StatusText += " Bitte den 2FA-Code eintragen.";
            if (ErrorMessage?.Contains("SSL", StringComparison.OrdinalIgnoreCase) == true && profile.TrustedFingerprint is not null)
                StatusText += $"\nDas Server-Zertifikat hat sich geändert (gespeichert: {profile.TrustedFingerprint}, aktuell: {client.LastCertificateFingerprint}).";
        }
        else
        {
            StatusText = null;
        }
    }

    /// <summary>Wählt ein (neu angelegtes) Profil aus und setzt das Passwort.</summary>
    public void Prefill(ConnectionProfile profile, string password)
    {
        SelectedProfile = Profiles.FirstOrDefault(p => p.Host == profile.Host && p.User == profile.User) ?? SelectedProfile;
        Password = password;
    }

    [RelayCommand]
    private void OpenLabSetup() => _onTool?.Invoke("lab");

    [RelayCommand]
    private void OpenExistingInstall() => _onTool?.Invoke("existing");

    [RelayCommand]
    private void OpenImageLibrary() => _onTool?.Invoke("images");

    [RelayCommand]
    private void ShowLicense() => Dialogs.ShowWindow(Views.InfoWindows.CreateLicenseWindow());

    [RelayCommand]
    private void ShowHelp() => Dialogs.ShowWindow(Views.InfoWindows.CreateHelpWindow(1));

    [RelayCommand]
    private void ForgetCertificate()
    {
        if (SelectedProfile is null) return;
        SelectedProfile.TrustedFingerprint = null;
        ProfileStore.Save(Profiles);
        StatusText = "Gespeicherter Zertifikats-Fingerprint gelöscht. Beim nächsten Login wird der aktuelle übernommen.";
    }
}
