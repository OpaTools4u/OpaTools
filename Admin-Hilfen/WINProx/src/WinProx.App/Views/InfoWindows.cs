using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using WinProx.App.Services;

namespace WinProx.App.Views;

/// <summary>Lizenzhinweis- und Hilfe-Fenster.</summary>
public static class InfoWindows
{
    public static Window CreateLicenseWindow()
    {
        var text = new SelectableTextBlock
        {
            Text = AppInfo.LicenseText,
            FontFamily = new FontFamily("Cascadia Mono,Consolas,Menlo,monospace"),
            FontSize = 13,
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(20),
        };
        var close = new Button { Content = "Schließen", IsDefault = true, IsCancel = true, MinWidth = 100, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 0, 16, 12) };
        var dock = new DockPanel();
        DockPanel.SetDock(close, Dock.Bottom);
        dock.Children.Add(close);
        dock.Children.Add(new ScrollViewer { Content = text });
        var win = new Window
        {
            Title = $"Lizenzhinweis – {AppInfo.Name} {AppInfo.Version}   {AppInfo.Copyright}",
            Width = 820,
            Height = 700,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Content = dock,
        };
        close.Click += (_, _) => win.Close();
        return win;
    }

    public static Window CreateHelpWindow(int chapter = 0)
    {
        var content = new ScrollViewer { Padding = new Thickness(24, 16, 24, 24) };
        var list = new ListBox
        {
            ItemsSource = HelpContent.Chapters,
            Width = 300,
            SelectedIndex = Math.Clamp(chapter, 0, HelpContent.Chapters.Length - 1),
        };
        list.SelectionChanged += (_, _) =>
        {
            if (list.SelectedItem is HelpContent.Chapter c)
            {
                content.Content = RenderChapter(c);
                content.Offset = default;
            }
        };
        content.Content = RenderChapter(HelpContent.Chapters[list.SelectedIndex]);

        var header = new Border
        {
            Padding = new Thickness(16, 10),
            BorderThickness = new Thickness(0, 0, 0, 1),
            BorderBrush = new SolidColorBrush(Colors.Gray, 0.3),
            Child = new TextBlock { Text = $"{AppInfo.Name} {AppInfo.Version} – Hilfe   ·   {AppInfo.Copyright}", FontSize = 16, FontWeight = FontWeight.SemiBold },
        };
        var listBorder = new Border { BorderThickness = new Thickness(0, 0, 1, 0), BorderBrush = new SolidColorBrush(Colors.Gray, 0.3), Child = list };

        var dock = new DockPanel();
        DockPanel.SetDock(header, Dock.Top);
        DockPanel.SetDock(listBorder, Dock.Left);
        dock.Children.Add(header);
        dock.Children.Add(listBorder);
        dock.Children.Add(content);

        return new Window
        {
            Title = $"Hilfe – {AppInfo.Name}   {AppInfo.Copyright}",
            Width = 1200,
            Height = 850,
            MinWidth = 800,
            MinHeight = 500,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Content = dock,
        };
    }

    private static Control RenderChapter(HelpContent.Chapter chapter)
    {
        var panel = new StackPanel { Spacing = 8, MaxWidth = 900, HorizontalAlignment = HorizontalAlignment.Left };
        panel.Children.Add(new TextBlock { Text = chapter.Title, FontSize = 24, FontWeight = FontWeight.SemiBold, Margin = new Thickness(0, 0, 0, 8) });

        foreach (var line in chapter.Lines)
        {
            if (line.StartsWith("## "))
            {
                panel.Children.Add(new TextBlock { Text = line[3..], FontSize = 17, FontWeight = FontWeight.SemiBold, Margin = new Thickness(0, 12, 0, 0), TextWrapping = TextWrapping.Wrap });
            }
            else if (line.StartsWith("img:"))
            {
                var img = LoadImage(line[4..]);
                if (img is null) continue;
                panel.Children.Add(new Border
                {
                    BorderBrush = new SolidColorBrush(Colors.Gray, 0.4),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(4),
                    ClipToBounds = true,
                    Margin = new Thickness(0, 6, 0, 10),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Child = new Image { Source = img, Stretch = Stretch.Uniform, MaxWidth = 880 },
                });
            }
            else if (line.StartsWith("! "))
            {
                panel.Children.Add(new Border
                {
                    Background = new SolidColorBrush(Color.Parse("#FFB300"), 0.15),
                    BorderBrush = new SolidColorBrush(Color.Parse("#FFB300")),
                    BorderThickness = new Thickness(3, 0, 0, 0),
                    Padding = new Thickness(12, 8),
                    Margin = new Thickness(0, 4),
                    Child = new SelectableTextBlock { Text = "⚠ " + line[2..], TextWrapping = TextWrapping.Wrap, FontSize = 14 },
                });
            }
            else if (line.StartsWith("    "))
            {
                // Befehl zum Abtippen/Kopieren
                panel.Children.Add(new Border
                {
                    Background = new SolidColorBrush(Color.Parse("#1E1E1E")),
                    CornerRadius = new CornerRadius(3),
                    Padding = new Thickness(10, 5),
                    Margin = new Thickness(12, 0, 0, 0),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Child = new SelectableTextBlock { Text = line.Trim(), FontFamily = new FontFamily("Cascadia Mono,Consolas,monospace"), FontSize = 13, Foreground = new SolidColorBrush(Color.Parse("#E0E0E0")) },
                });
            }
            else if (line.StartsWith("• "))
            {
                panel.Children.Add(new SelectableTextBlock { Text = line, TextWrapping = TextWrapping.Wrap, FontSize = 14, Margin = new Thickness(12, 0, 0, 0) });
            }
            else
            {
                panel.Children.Add(new SelectableTextBlock { Text = line, TextWrapping = TextWrapping.Wrap, FontSize = 14, LineHeight = 21 });
            }
        }
        return panel;
    }

    private static Bitmap? LoadImage(string name)
    {
        try
        {
            using var stream = AssetLoader.Open(new Uri($"avares://WinProx/Assets/Help/{name}"));
            return new Bitmap(stream);
        }
        catch
        {
            return null;
        }
    }
}
