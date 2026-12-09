using WinProx.Core.Models;
using WinProx.Core.Services;

namespace WinProx.App.ViewModels;

/// <summary>Basis für alle Detailansichten rechts neben dem Baum.</summary>
public abstract class DetailViewModel(SessionViewModel session) : ViewModelBase
{
    public SessionViewModel Session { get; } = session;
    protected ProxmoxService Api => Session.Api;

    public abstract string Header { get; }

    /// <summary>Lädt die Daten der Ansicht (beim Auswählen im Baum).</summary>
    public virtual Task LoadAsync() => Task.CompletedTask;

    /// <summary>Wird alle paar Sekunden mit den aktuellen Cluster-Ressourcen aufgerufen.</summary>
    public virtual void OnResourcesUpdated(List<ClusterResource> resources) { }

    /// <summary>Liste von Werten 0..1 für die Verlaufsdiagramme.</summary>
    protected static double[] Series(IEnumerable<RrdPoint> points, Func<RrdPoint, double?> selector) =>
        points.Select(selector).Where(v => v is not null && !double.IsNaN(v.Value)).Select(v => Math.Clamp(v!.Value, 0, 1)).ToArray();
}
