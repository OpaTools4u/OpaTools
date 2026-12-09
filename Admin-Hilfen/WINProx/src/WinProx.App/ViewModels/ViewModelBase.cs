using CommunityToolkit.Mvvm.ComponentModel;
using WinProx.App.Services;

namespace WinProx.App.ViewModels;

public abstract partial class ViewModelBase : ObservableObject
{
    [ObservableProperty] private bool _isBusy;
    [ObservableProperty] private string? _errorMessage;

    /// <summary>Führt eine Aktion aus, setzt IsBusy und zeigt Fehler an.</summary>
    protected async Task<bool> RunAsync(Func<Task> action, string? errorTitle = "Fehler", bool showDialog = true)
    {
        IsBusy = true;
        ErrorMessage = null;
        try
        {
            await action();
            return true;
        }
        catch (OperationCanceledException)
        {
            return false;
        }
        catch (Exception ex)
        {
            ErrorMessage = ex.Message;
            if (showDialog) await Dialogs.ErrorAsync(errorTitle ?? "Fehler", ex);
            return false;
        }
        finally
        {
            IsBusy = false;
        }
    }
}
