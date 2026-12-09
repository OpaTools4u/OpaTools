using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;

namespace WinProx.App.Controls;

/// <summary>Kleines Verlaufsdiagramm für Werte zwischen 0 und 1 (CPU, RAM).</summary>
public sealed class Sparkline : Control
{
    public static readonly StyledProperty<double[]?> ValuesProperty =
        AvaloniaProperty.Register<Sparkline, double[]?>(nameof(Values));

    public static readonly StyledProperty<IBrush?> StrokeProperty =
        AvaloniaProperty.Register<Sparkline, IBrush?>(nameof(Stroke), Brushes.DodgerBlue);

    static Sparkline() => AffectsRender<Sparkline>(ValuesProperty, StrokeProperty);

    public double[]? Values { get => GetValue(ValuesProperty); set => SetValue(ValuesProperty, value); }
    public IBrush? Stroke { get => GetValue(StrokeProperty); set => SetValue(StrokeProperty, value); }

    public override void Render(DrawingContext context)
    {
        var b = Bounds;
        context.DrawRectangle(new SolidColorBrush(Colors.Gray, 0.08), new Pen(new SolidColorBrush(Colors.Gray, 0.3)), new Rect(0, 0, b.Width, b.Height), 4, 4);
        var v = Values;
        if (v is null || v.Length < 2 || b.Width < 4 || b.Height < 4) return;

        var stroke = Stroke ?? Brushes.DodgerBlue;
        var geo = new StreamGeometry();
        using (var g = geo.Open())
        {
            double X(int i) => i * (b.Width - 2) / (v.Length - 1) + 1;
            double Y(double val) => b.Height - 1 - val * (b.Height - 2);
            g.BeginFigure(new Point(X(0), b.Height), true);
            for (var i = 0; i < v.Length; i++) g.LineTo(new Point(X(i), Y(v[i])));
            g.LineTo(new Point(X(v.Length - 1), b.Height));
            g.EndFigure(true);
        }
        var fill = stroke is ISolidColorBrush sc ? new SolidColorBrush(sc.Color, 0.25) : null;
        context.DrawGeometry(fill, new Pen(stroke, 1.5), geo);
    }
}
