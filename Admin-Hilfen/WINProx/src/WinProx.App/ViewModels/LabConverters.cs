using Avalonia.Data.Converters;
using Avalonia.Media;

namespace WinProx.App.ViewModels;

public static class LabConverters
{
    public static readonly IValueConverter BoldIfTrue =
        new FuncValueConverter<bool, FontWeight>(b => b ? FontWeight.Bold : FontWeight.Normal);
}
