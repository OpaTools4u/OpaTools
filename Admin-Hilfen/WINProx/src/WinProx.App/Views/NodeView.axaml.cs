using Avalonia.Controls;
using Avalonia.Input;
using WinProx.App.ViewModels;

namespace WinProx.App.Views;

public partial class NodeView : UserControl
{
    public NodeView() => InitializeComponent();

    private void OnInputKeyDown(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Enter && sender is Control { DataContext: SshConsoleViewModel vm })
        {
            vm.SendCommand.Execute(null);
            e.Handled = true;
        }
    }

    private void OnOutputChanged(object? sender, TextChangedEventArgs e)
    {
        if (sender is TextBox box)
        {
            box.CaretIndex = box.Text?.Length ?? 0;
        }
    }
}
