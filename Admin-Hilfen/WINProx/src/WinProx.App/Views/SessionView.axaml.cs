using Avalonia.Controls;
using Avalonia.Input;
using WinProx.App.ViewModels;

namespace WinProx.App.Views;

public partial class SessionView : UserControl
{
    public SessionView() => InitializeComponent();

    private void OnTaskDoubleTapped(object? sender, TappedEventArgs e)
    {
        if (DataContext is SessionViewModel vm && vm.SelectedTask is { } task)
            vm.ShowTaskLogCommand.Execute(task);
    }
}
