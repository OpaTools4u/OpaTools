using CommunityToolkit.Mvvm.ComponentModel;
using WinProx.App.Services;

namespace WinProx.App.ViewModels;

public partial class MainWindowViewModel : ViewModelBase
{
    [ObservableProperty] private ViewModelBase _currentPage;

    public MainWindowViewModel()
    {
        _currentPage = CreateLogin();
    }

    private LoginViewModel CreateLogin() => new(OnLoggedIn, OpenTool);

    private void OpenTool(string tool)
    {
        switch (tool)
        {
            case "lab": ShowLabSetup(); break;
            case "existing": ShowExistingInstall(); break;
            case "images": ShowImageLibrary(); break;
        }
    }

    /// <summary>Öffnet „Proxmox auf vorhandenem Debian installieren“ (optional vorausgefüllt).</summary>
    public void ShowExistingInstall(string? host = null, string? user = null, string? password = null) =>
        CurrentPage = new ExistingInstallViewModel(OnLabClosed, host, user, password);

    /// <summary>Öffnet die Image-Bibliothek.</summary>
    public void ShowImageLibrary() =>
        CurrentPage = new ImageLibraryViewModel(() => CurrentPage = CreateLogin(), (ip, user, pw) => ShowExistingInstall(ip, user, pw));

    private void OnLoggedIn(SessionViewModel session)
    {
        session.LoggedOut += () => CurrentPage = CreateLogin();
        CurrentPage = session;
    }

    /// <summary>Öffnet den Assistenten „Proxmox in Hyper-V installieren“.</summary>
    public void ShowLabSetup() => CurrentPage = new LabSetupViewModel(OnLabClosed);

    private void OnLabClosed(ConnectionProfile? profile, string? password)
    {
        var login = CreateLogin();
        CurrentPage = login;
        if (profile is not null && password is not null)
        {
            login.Prefill(profile, password);
            login.ConnectCommand.Execute(null);
        }
    }
}
