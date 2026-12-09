using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Layout;
using Avalonia.Media;

namespace WinProx.App.Services;

/// <summary>Einfache modale Dialoge (Bestätigung, Eingabe, Text anzeigen, Fehler).</summary>
public static class Dialogs
{
    private static Window? Owner =>
        (Application.Current?.ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.MainWindow;

    public static async Task<bool> ConfirmAsync(string title, string message, string okText = "OK", bool danger = false)
    {
        var result = false;
        var win = CreateWindow(title, 460);
        var ok = new Button { Content = okText, IsDefault = true, MinWidth = 90 };
        if (danger) ok.Classes.Add("danger"); else ok.Classes.Add("accent");
        var cancel = new Button { Content = "Abbrechen", IsCancel = true, MinWidth = 90 };
        ok.Click += (_, _) => { result = true; win.Close(); };
        cancel.Click += (_, _) => win.Close();
        win.Content = Layout(new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap }, ok, cancel);
        await ShowAsync(win);
        return result;
    }

    public static async Task<string?> PromptAsync(string title, string message, string? initial = null, bool password = false)
    {
        string? result = null;
        var win = CreateWindow(title, 460);
        var box = new TextBox { Text = initial, PasswordChar = password ? '•' : default };
        var ok = new Button { Content = "OK", IsDefault = true, MinWidth = 90 };
        ok.Classes.Add("accent");
        var cancel = new Button { Content = "Abbrechen", IsCancel = true, MinWidth = 90 };
        ok.Click += (_, _) => { result = box.Text; win.Close(); };
        cancel.Click += (_, _) => win.Close();
        var body = new StackPanel { Spacing = 8, Children = { new TextBlock { Text = message, TextWrapping = TextWrapping.Wrap }, box } };
        win.Content = Layout(body, ok, cancel);
        win.Opened += (_, _) => box.Focus();
        await ShowAsync(win);
        return result;
    }

    public static async Task ShowTextAsync(string title, string text)
    {
        var win = CreateWindow(title, 900);
        win.Height = 600;
        win.SizeToContent = SizeToContent.Manual;
        var box = new TextBox
        {
            Text = text,
            IsReadOnly = true,
            AcceptsReturn = true,
            TextWrapping = TextWrapping.NoWrap,
            FontFamily = new FontFamily("Cascadia Mono,Consolas,Menlo,monospace"),
        };
        var close = new Button { Content = "Schließen", IsCancel = true, IsDefault = true, MinWidth = 90 };
        close.Click += (_, _) => win.Close();
        var grid = new DockPanel { Margin = new Thickness(12) };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0), Children = { close } };
        DockPanel.SetDock(buttons, Dock.Bottom);
        grid.Children.Add(buttons);
        grid.Children.Add(box);
        win.Content = grid;
        await ShowAsync(win);
    }

    /// <summary>Dateiauswahl; liefert den lokalen Pfad oder null.</summary>
    public static async Task<string?> PickFileAsync(string title, string[]? patterns, string? patternName = null)
    {
        if (Owner?.StorageProvider is not { } sp) return null;
        var options = new Avalonia.Platform.Storage.FilePickerOpenOptions { Title = title, AllowMultiple = false };
        if (patterns is not null)
            options.FileTypeFilter = [new Avalonia.Platform.Storage.FilePickerFileType(patternName ?? "Dateien") { Patterns = patterns }];
        var files = await sp.OpenFilePickerAsync(options);
        return files.Count > 0 ? Avalonia.Platform.Storage.StorageProviderExtensions.TryGetLocalPath(files[0]) : null;
    }

    /// <summary>Zeigt ein nicht-modales Fenster über dem Hauptfenster.</summary>
    public static void ShowWindow(Window win)
    {
        if (Owner is { } owner) win.Show(owner); else win.Show();
    }

    public static Task ErrorAsync(string title, Exception ex) => ErrorAsync(title, ex.Message);

    public static async Task ErrorAsync(string title, string message)
    {
        var win = CreateWindow(title, 520);
        var ok = new Button { Content = "OK", IsDefault = true, IsCancel = true, MinWidth = 90 };
        ok.Click += (_, _) => win.Close();
        var text = new SelectableTextBlock { Text = message, TextWrapping = TextWrapping.Wrap, Foreground = Brushes.IndianRed };
        win.Content = Layout(text, ok);
        await ShowAsync(win);
    }

    private static Window CreateWindow(string title, double width) => new()
    {
        Title = title,
        Width = width,
        SizeToContent = SizeToContent.Height,
        CanResize = true,
        WindowStartupLocation = WindowStartupLocation.CenterOwner,
        ShowInTaskbar = false,
    };

    private static Control Layout(Control body, params Button[] buttons)
    {
        var panel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Spacing = 4, Margin = new Thickness(0, 16, 0, 0) };
        foreach (var b in buttons) panel.Children.Add(b);
        return new StackPanel { Margin = new Thickness(16), Children = { body, panel } };
    }

    private static Task ShowAsync(Window win) =>
        Owner is { } owner ? win.ShowDialog(owner) : ShowStandalone(win);

    private static Task ShowStandalone(Window win)
    {
        var tcs = new TaskCompletionSource();
        win.Closed += (_, _) => tcs.TrySetResult();
        win.Show();
        return tcs.Task;
    }
}
