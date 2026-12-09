using System.Reflection;

namespace WinProx.App.Services;

public static class AppInfo
{
    public const string Name = "WinProx";
    public const string Author = "R.Hecker";
    public const string Copyright = "(c) R.Hecker";

    public static string Version =>
        Assembly.GetExecutingAssembly().GetName().Version is { } v ? $"{v.Major}.{v.Minor}.{v.Build}" : "0.0.0";

    public static string WindowTitle => $"{Name} – Proxmox VE Verwaltung   {Copyright}";

    public static string LicenseText => $"""
        WinProx – Lizenzhinweis
        Version {Version}
        Copyright (c) 2026 R.Hecker. Alle Rechte vorbehalten.

        ─────────────────────────────────────────────
        1. Kostenlose Nutzung (Freeware)
        ─────────────────────────────────────────────
        WinProx ist kostenlos. Jede natürliche und juristische Person darf das Programm
        ohne Gebühr, ohne Registrierung und ohne zeitliche Begrenzung nutzen –
        privat, in Vereinen, Schulen, Behörden und gewerblich.

        Erlaubt ist:
          • das Programm auf beliebig vielen Rechnern zu installieren und zu nutzen,
          • unveränderte Kopien kostenlos an andere weiterzugeben, sofern dieser
            Lizenzhinweis und der Copyright-Vermerk erhalten bleiben.

        Nicht erlaubt ist:
          • das Programm oder Teile davon zu verkaufen oder gegen Entgelt anzubieten,
          • den Copyright-Vermerk oder diesen Lizenzhinweis zu entfernen oder zu ändern,
          • veränderte Fassungen unter dem Namen „WinProx“ oder unter dem Namen des
            Urhebers zu verbreiten.

        ─────────────────────────────────────────────
        2. Haftungsausschluss
        ─────────────────────────────────────────────
        WinProx wird „wie besehen“ (as is) bereitgestellt, ohne jede ausdrückliche oder
        stillschweigende Gewährleistung, insbesondere ohne Gewähr für Fehlerfreiheit,
        Eignung für einen bestimmten Zweck oder ununterbrochenen Betrieb.

        WinProx führt Verwaltungsaktionen direkt auf Ihrem Proxmox-VE-Server aus
        (z. B. VMs stoppen oder löschen, Netzwerk ändern, Backups wiederherstellen,
        Befehle per SSH). Diese Aktionen können Daten unwiderruflich verändern oder
        löschen. Die Nutzung erfolgt auf eigenes Risiko. Legen Sie vor wichtigen
        Änderungen Backups an.

        Der Urheber haftet nicht für Schäden, Datenverluste, Ausfallzeiten oder
        Folgeschäden, die aus der Nutzung oder Nichtnutzbarkeit des Programms
        entstehen. Dies gilt nicht bei Vorsatz oder grober Fahrlässigkeit sowie bei
        Verletzung von Leben, Körper oder Gesundheit; insoweit gelten die
        gesetzlichen Bestimmungen. Da das Programm unentgeltlich überlassen wird,
        gilt im Übrigen die Haftungsbeschränkung des Schenkungsrechts (§§ 521, 524 BGB).

        ─────────────────────────────────────────────
        3. Datenschutz
        ─────────────────────────────────────────────
        WinProx sendet keine Daten an den Urheber oder an Dritte. Es gibt keine
        Telemetrie und keine Werbung. Das Programm verbindet sich ausschließlich mit
        den Proxmox-Servern, die Sie selbst eintragen.

        Verbindungsprofile werden lokal gespeichert unter
          %AppData%\WinProx\profiles.json
        Passwörter und Token werden nur gespeichert, wenn Sie das ausdrücklich
        auswählen, und dann mit Windows-DPAPI an Ihr Windows-Benutzerkonto gebunden
        verschlüsselt.

        ─────────────────────────────────────────────
        4. Marken
        ─────────────────────────────────────────────
        Proxmox und Proxmox VE sind eingetragene Marken der Proxmox Server Solutions
        GmbH, Wien. WinProx ist ein unabhängiges Projekt und steht in keiner
        Verbindung zur Proxmox Server Solutions GmbH; es wird von ihr weder
        unterstützt noch geprüft. Windows ist eine Marke der Microsoft Corporation.

        ─────────────────────────────────────────────
        5. Verwendete Open-Source-Komponenten
        ─────────────────────────────────────────────
        WinProx verwendet die folgenden Bibliotheken. Deren Lizenzen gelten für die
        jeweilige Komponente unverändert weiter:

          • .NET Runtime              © .NET Foundation           MIT-Lizenz
          • Avalonia UI 11            © AvaloniaUI OÜ             MIT-Lizenz
          • Avalonia DataGrid         © AvaloniaUI OÜ             MIT-Lizenz
          • CommunityToolkit.Mvvm     © .NET Foundation           MIT-Lizenz
          • SSH.NET (Renci.SshNet)    © RENCI und Mitwirkende     MIT-Lizenz
          • SkiaSharp / HarfBuzzSharp © Microsoft Corporation     MIT-Lizenz
          • Schriftart Inter          © The Inter Project Authors SIL Open Font License 1.1

        MIT-Lizenz (Kurzfassung): Die Software darf kostenlos genutzt, kopiert,
        verändert und weitergegeben werden, sofern der Copyright-Vermerk und der
        Lizenztext erhalten bleiben. Sie wird ohne Gewährleistung bereitgestellt.
        Die vollständigen Lizenztexte finden Sie auf den Projektseiten der
        jeweiligen Komponente (z. B. github.com/AvaloniaUI/Avalonia,
        github.com/sshnet/SSH.NET, github.com/CommunityToolkit/dotnet).

        ─────────────────────────────────────────────
        6. Schlussbestimmungen
        ─────────────────────────────────────────────
        Es gilt das Recht der Bundesrepublik Deutschland. Sollte eine Bestimmung
        dieses Lizenzhinweises unwirksam sein, bleiben die übrigen Bestimmungen
        davon unberührt.

        Mit der Nutzung von WinProx erklären Sie sich mit diesen Bedingungen
        einverstanden.
        """;
}
