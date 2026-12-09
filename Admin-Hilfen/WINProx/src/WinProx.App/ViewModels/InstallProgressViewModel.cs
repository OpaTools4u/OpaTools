using System.Collections.ObjectModel;
using System.Text;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using WinProx.App.Services;
using WinProx.Core.Lab;

namespace WinProx.App.ViewModels;

/// <summary>Gemeinsame Basis der Installations-Assistenten: Schrittliste, Status, Protokoll, Ergebnis.</summary>
public abstract partial class InstallProgressViewModel : ViewModelBase
{
    private const int MaxLogChars = 150_000;
    private readonly StringBuilder _log = new();
    protected readonly Action<ConnectionProfile?, string?> OnClose;
    protected CancellationTokenSource? Cts;
    protected ConnectionProfile? ResultProfile;
    protected string? ResultPassword;

    protected InstallProgressViewModel(Action<ConnectionProfile?, string?> onClose, IEnumerable<(LabStep Step, string Title)> steps)
    {
        OnClose = onClose;
        foreach (var (step, title) in steps) Steps.Add(new LabStepItem(step, title));
    }

    public ObservableCollection<LabStepItem> Steps { get; } = [];

    /// <summary>Ersetzt die angezeigten Schritte (z. B. wenn sich die Installationsquelle ändert).</summary>
    protected void SetSteps(IEnumerable<(LabStep Step, string Title)> steps)
    {
        Steps.Clear();
        foreach (var (step, title) in steps) Steps.Add(new LabStepItem(step, title));
    }

    [ObservableProperty] [NotifyPropertyChangedFor(nameof(CanEdit))] private bool _isRunning;
    [ObservableProperty] private bool _isFinished;
    [ObservableProperty] private bool _canResume;
    [ObservableProperty] private string? _currentStatus;
    [ObservableProperty] private double _currentPercent;
    [ObservableProperty] private bool _hasPercent;
    [ObservableProperty] private string _logText = string.Empty;
    [ObservableProperty] private string? _resultText;

    public bool CanEdit => !IsRunning;
    public bool CanSavePassword => ProfileStore.CanProtect;

    protected void ResetProgress()
    {
        foreach (var s in Steps) s.State = LabStepState.Pending;
        _log.Clear();
        LogText = string.Empty;
        ResultText = null;
        IsFinished = false;
        CanResume = false;
    }

    /// <summary>Führt einen Installationslauf aus und kümmert sich um Abbruch, Fehler und Anzeige.</summary>
    protected async Task<bool> RunInstallAsync(Func<CancellationToken, Task> work, string errorTitle)
    {
        IsRunning = true;
        Cts = new CancellationTokenSource();
        try
        {
            await Task.Run(() => work(Cts.Token));
            foreach (var s in Steps) s.State = LabStepState.Done;
            return true;
        }
        catch (OperationCanceledException)
        {
            CurrentStatus = "Abgebrochen.";
            MarkFailed();
        }
        catch (Exception ex)
        {
            CurrentStatus = "Fehler: " + ex.Message.Split('\n')[0];
            AppendLog("FEHLER: " + ex.Message);
            MarkFailed();
            OnFailed(ex);
            await Dialogs.ErrorAsync(errorTitle, ex.Message + (CanResume ? "\n\nNach einer Korrektur kann die Installation mit „Installation fortsetzen“ weiterlaufen." : string.Empty));
        }
        finally
        {
            IsRunning = false;
            HasPercent = false;
        }
        return false;
    }

    /// <summary>Wird nach einem Fehler aufgerufen (z. B. um „Fortsetzen“ zu erlauben).</summary>
    protected virtual void OnFailed(Exception ex) { }

    private void MarkFailed()
    {
        var running = Steps.LastOrDefault(s => s.State == LabStepState.Running);
        if (running is not null) running.State = LabStepState.Failed;
    }

    protected void OnProgress(LabProgress p)
    {
        foreach (var s in Steps)
        {
            if (s.Step < p.Step && s.State is LabStepState.Running or LabStepState.Pending) s.State = LabStepState.Done;
            else if (s.Step == p.Step && s.State is LabStepState.Pending or LabStepState.Failed) s.State = LabStepState.Running;
        }
        if (p.Detail is not null)
        {
            CurrentStatus = p.Detail;
            AppendLog("» " + p.Detail);
        }
        if (p.LogLine is not null) AppendLog(p.LogLine);
        HasPercent = p.Percent is not null && p.Percent < 1;
        if (p.Percent is not null) CurrentPercent = p.Percent.Value * 100;
        if (p.Percent >= 1)
        {
            var step = Steps.FirstOrDefault(s => s.Step == p.Step);
            if (step is not null) step.State = LabStepState.Done;
        }
    }

    protected void AppendLog(string line)
    {
        _log.AppendLine(line);
        if (_log.Length > MaxLogChars) _log.Remove(0, _log.Length - MaxLogChars);
        LogText = _log.ToString();
    }

    /// <summary>Legt ein Verbindungsprofil für den neuen Server an (root@pam).</summary>
    protected ConnectionProfile SaveProfile(string name, string host, string? password, bool savePassword)
    {
        var all = ProfileStore.Load();
        all.RemoveAll(p => p.Host == host && p.User == "root");
        var profile = new ConnectionProfile
        {
            Name = name,
            Host = host,
            Port = 8006,
            User = "root",
            Realm = "pam",
            AcceptInvalidCertificate = true,
            SshUser = "root",
            ProtectedPassword = savePassword && password is not null ? ProfileStore.Protect(password) : null,
        };
        all.Add(profile);
        ProfileStore.Save(all);
        ResultProfile = profile;
        ResultPassword = password;
        return profile;
    }

    [RelayCommand]
    private void Cancel()
    {
        if (IsRunning) Cts?.Cancel();
        else OnClose(null, null);
    }

    [RelayCommand]
    private Task ResumeAsync() => ResumeCoreAsync();

    /// <summary>Setzt eine fehlgeschlagene Installation fort (nur, wenn <see cref="CanResume"/> gesetzt wurde).</summary>
    protected virtual Task ResumeCoreAsync() => Task.CompletedTask;

    [RelayCommand]
    private void ConnectNow() => OnClose(ResultProfile, ResultPassword ?? string.Empty);
}

public enum LabStepState { Pending, Running, Done, Failed }

public partial class LabStepItem(LabStep step, string title) : ObservableObject
{
    public LabStep Step { get; } = step;
    public string Title { get; } = title;

    [ObservableProperty] [NotifyPropertyChangedFor(nameof(Icon), nameof(IsActive))] private LabStepState _state;

    public string Icon => State switch
    {
        LabStepState.Done => "✔",
        LabStepState.Running => "➜",
        LabStepState.Failed => "✖",
        _ => "○",
    };

    public bool IsActive => State == LabStepState.Running;
}
