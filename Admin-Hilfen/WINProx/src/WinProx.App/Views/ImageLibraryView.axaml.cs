using Avalonia.Controls;

namespace WinProx.App.Views;

public partial class ImageLibraryView : UserControl
{
    public ImageLibraryView() => InitializeComponent();

    private void OnLogChanged(object? sender, TextChangedEventArgs e)
    {
        if (sender is TextBox box) box.CaretIndex = box.Text?.Length ?? 0;
    }
}
