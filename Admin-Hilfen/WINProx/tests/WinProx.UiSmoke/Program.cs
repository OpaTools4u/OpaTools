using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Threading;
using Avalonia.VisualTree;
using WinProx.App;
using WinProx.App.ViewModels;
using WinProx.App.Views;

if (args.Length > 0 && args[0] == "ssh")
{
    // SSH-Test gegen einen lokalen sshd: ssh <host> <port> <user> <password>
    using var ssh = new WinProx.Core.Ssh.SshService(new WinProx.Core.Ssh.SshConnectionInfo { Host = args[1], Port = int.Parse(args[2]), User = args[3], Password = args[4] });
    await ssh.ConnectAsync();
    var r = await ssh.RunAsync("echo hallo-$(whoami); exit 3");
    Console.WriteLine($"exec: exit={r.ExitStatus} out={r.Output.Trim()} key={ssh.SeenHostKeyFingerprint}");
    var shellOut = new System.Text.StringBuilder();
    ssh.ShellOutput += t => { lock (shellOut) shellOut.Append(t); };
    ssh.OpenShell();
    ssh.SendToShell("echo SHELL-$((40+2))");
    await Task.Delay(1500);
    Console.WriteLine("shell enthält 42: " + shellOut.ToString().Contains("SHELL-42"));
    try
    {
        using var bad = new WinProx.Core.Ssh.SshService(new WinProx.Core.Ssh.SshConnectionInfo { Host = args[1], Port = int.Parse(args[2]), User = args[3], Password = args[4], TrustedHostKey = "AAAA" });
        await bad.ConnectAsync();
        Console.WriteLine("FEHLER: falscher Host-Key akzeptiert");
        return 1;
    }
    catch (Exception ex) { Console.WriteLine("falscher Host-Key abgelehnt: " + ex.GetType().Name + ": " + ex.Message); }
    return r.ExitStatus == 3 && r.Output.Contains("hallo-" + args[3]) ? 0 : 1;
}

// Rauchtest: startet die GUI ohne Bildschirm, meldet sich am Mock-Server an,
// klickt durch die wichtigsten Ansichten und speichert Screenshots.
var outDir = args.Length > 0 ? args[0] : "screens";
var port = args.Length > 1 ? int.Parse(args[1]) : 8006;
Directory.CreateDirectory(outDir);

AppBuilder.Configure<App>()
    .UseSkia()
    .UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false })
    .WithInterFont()
    .SetupWithoutStarting();

var failures = new List<string>();
var cts = new CancellationTokenSource(TimeSpan.FromMinutes(3));

Dispatcher.UIThread.Post(async () =>
{
    try
    {
        await RunAsync();
    }
    catch (Exception ex)
    {
        failures.Add(ex.ToString());
    }
    finally
    {
        cts.Cancel();
    }
});
Dispatcher.UIThread.MainLoop(cts.Token);

if (failures.Count > 0)
{
    Console.WriteLine("FEHLER:\n" + string.Join("\n", failures));
    return 1;
}
Console.WriteLine("Rauchtest OK");
return 0;

async Task RunAsync()
{
    var mainVm = new MainWindowViewModel();
    var window = new MainWindow { DataContext = mainVm, Width = 1400, Height = 900 };
    window.Show();
    await Settle();

    var login = (LoginViewModel)mainVm.CurrentPage;

    // Assistent "Proxmox in Hyper-V installieren"
    mainVm.ShowLabSetup();
    await Settle(500);
    var lab = (LabSetupViewModel)mainVm.CurrentPage;
    lab.HyperVInstalled = true;
    lab.RootPassword = "Geheim!123";
    lab.RootPassword2 = "Geheim!123";
    await Shot(window, "17-lab-einstellungen");
    var oldBase = lab.BaseFolder;
    var uiLab = Path.Combine(Path.GetTempPath(), "winprox-labui");
    Directory.CreateDirectory(uiLab);
    if (!Directory.Exists(Path.Combine(uiLab, "_cache")) && args.Length > 2)
        Directory.CreateSymbolicLink(Path.Combine(uiLab, "_cache"), args[2]);
    lab.BaseFolder = uiLab;
    foreach (var src in lab.Sources) Console.WriteLine("Quelle: " + src.Title);
    lab.SelectedSource = lab.Sources.FirstOrDefault(x => x.Title.StartsWith("Proxmox-ISO")) ?? lab.SelectedSource;
    await Shot(window, "17b-lab-quelle-iso");
    lab.SelectedSource = lab.Sources.FirstOrDefault(x => x.Title.StartsWith("Bibliothek")) ?? lab.SelectedSource;
    await Shot(window, "17c-lab-quelle-bibliothek");
    lab.BaseFolder = oldBase;
    var onProgress = typeof(LabSetupViewModel).GetMethod("OnProgress", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!;
    lab.IsRunning = true;
    foreach (var pr in new WinProx.Core.Lab.LabProgress[]
             {
                 new(WinProx.Core.Lab.LabStep.Prerequisites, "Prüfe Windows, Hyper-V und Speicherplatz …"),
                 new(WinProx.Core.Lab.LabStep.DownloadImage, "Debian-Image bereit.", 1),
                 new(WinProx.Core.Lab.LabStep.CreateSeed, "Erzeuge Cloud-Init-Konfiguration …"),
                 new(WinProx.Core.Lab.LabStep.HyperV, "VM starten"),
                 new(WinProx.Core.Lab.LabStep.HyperV, LogLine: "VM 'WinProx-PVE' mit 4 CPUs, 8 GB RAM, Nested Virtualization und MAC-Spoofing"),
                 new(WinProx.Core.Lab.LabStep.DebianSetup, "Debian startet und richtet sich ein (Cloud-Init) …"),
                 new(WinProx.Core.Lab.LabStep.ProxmoxKernel, "10:14:02 Proxmox-Kernel installieren"),
                 new(WinProx.Core.Lab.LabStep.ProxmoxInstall, "10:19:47 Proxmox VE installieren (dauert einige Minuten)"),
                 new(WinProx.Core.Lab.LabStep.ProxmoxInstall, LogLine: "Setting up pve-manager (9.1.1) ..."),
             })
        onProgress.Invoke(lab, [pr]);
    await Shot(window, "18-lab-fortschritt");
    lab.IsRunning = false;
    lab.CancelCommand.Execute(null);
    await Settle(300);

    // Proxmox auf vorhandenem Debian
    mainVm.ShowExistingInstall("10.77.0.2", "root", "Geheim!123");
    await Settle(500);
    var ex = (ExistingInstallViewModel)mainVm.CurrentPage;
    ex.Hostname = "pve-lab";
    ex.Domain = "winprox.lan";
    ex.CheckSummary = "✔ Debian GNU/Linux 13 (trixie) – bereit für Proxmox VE. Adresse danach: 10.77.0.2 (vmbr0).\nHinweise:\n   • Proxmox VE ist bereits (teilweise) installiert – die Installation wird fortgesetzt.\n   • Das Netzwerk wird auf die Bridge vmbr0 mit fester Adresse 10.77.0.2/24 (über eth0) umgestellt.\n   • Der Server startet während der Installation zweimal neu.";
    ex.CheckPassed = true;
    var exProgress = typeof(InstallProgressViewModel).GetMethod("OnProgress", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance)!;
    foreach (var pr in new WinProx.Core.Lab.LabProgress[]
             {
                 new(WinProx.Core.Lab.LabStep.Prerequisites, "Verbinde mit root@10.77.0.2:22 …"),
                 new(WinProx.Core.Lab.LabStep.Prerequisites, LogLine: "System: Debian GNU/Linux 13 (trixie), Kernel 6.17.2-1-pve, 7.8 GB RAM, 118 GB frei, Netz eth0 10.77.0.2/24"),
                 new(WinProx.Core.Lab.LabStep.CreateSeed, "Installation im Server gestartet.", 1),
                 new(WinProx.Core.Lab.LabStep.ProxmoxKernel, "11:42:10 Bootloader prüfen"),
                 new(WinProx.Core.Lab.LabStep.ProxmoxKernel, LogLine: "GRUB-Zielfestplatte: /dev/disk/by-id/scsi-36002248012345678"),
             })
        exProgress.Invoke(ex, [pr]);
    await Shot(window, "19-proxmox-auf-debian");
    ex.CancelCommand.Execute(null);
    await Settle(300);

    // Image-Bibliothek
    mainVm.ShowImageLibrary();
    await Settle(500);
    var lib = (ImageLibraryViewModel)mainVm.CurrentPage;
    lib.HyperVInstalled = true;
    if (args.Length > 2) lib.LibraryFolder = args[2];
    await Settle(300);
    lib.SelectedImage = lib.Images.FirstOrDefault(i => i.Kind == WinProx.Core.Lab.ImageKind.CloudImage) ?? lib.SelectedImage;
    lib.Password = "Geheim!123";
    lib.Password2 = "Geheim!123";
    await Shot(window, "20-image-bibliothek");
    lib.BackCommand.Execute(null);
    await Settle(300);
    login = (LoginViewModel)mainVm.CurrentPage;
    login.NewProfileCommand.Execute(null);
    login.ProfileName = "Test-PVE";
    login.Host = "127.0.0.1";
    login.Port = port;
    login.Password = "geheim";
    await Shot(window, "01-login");

    await login.ConnectCommand.ExecuteAsync(null);
    await Settle(1500);
    if (mainVm.CurrentPage is not SessionViewModel session)
        throw new Exception("Login fehlgeschlagen: " + login.StatusText);

    await Settle(1000);
    await Shot(window, "02-datacenter");
    await Tab(window, 1); await Shot(window, "03-datacenter-benutzer");
    await Tab(window, 3); await Shot(window, "04-datacenter-backupjobs");

    session.Select("node/pve1");
    await Settle(1200);
    await Shot(window, "05-node-uebersicht");
    await Tab(window, 1); await Shot(window, "06-node-netzwerk");
    await Tab(window, 5); await Shot(window, "07-node-ssh");

    session.Select("qemu/100");
    await Settle(1200);
    await Shot(window, "08-vm-uebersicht");
    await Tab(window, 1); await Shot(window, "09-vm-hardware");
    await Tab(window, 2); await Shot(window, "10-vm-snapshots");
    await Tab(window, 3); await Shot(window, "11-vm-backup");

    session.Select("storage/pve1/local");
    await Settle(1200);
    await Shot(window, "12-storage-inhalt");
    await Tab(window, 1);
    var storage = (StorageViewModel)session.CurrentDetail!;
    storage.DownloadUrl = "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-13.1.0-amd64-netinst.iso";
    await storage.QueryUrlCommand.ExecuteAsync(null);
    await Settle();
    await Shot(window, "13-storage-download-url");
    await storage.DownloadCommand.ExecuteAsync(null);
    await Settle(800);
    if (!File.ReadAllText(MockLog()).Contains("download-url")) throw new Exception("download-url wurde nicht aufgerufen");

    await Tab(window, 2);
    await storage.LoadTemplatesCommand.ExecuteAsync(null);
    await Settle();
    await Shot(window, "14-storage-lxc-vorlagen");

    session.CreateVmCommand.Execute(null);
    await Settle(1500);
    var create = (CreateGuestViewModel)session.CurrentDetail!;
    create.Name = "neue-vm";
    await Shot(window, "15-vm-erstellen");
    await create.CreateCommand.ExecuteAsync(null);
    await Settle(800);
    if (!File.ReadAllText(MockLog()).Contains("POST /nodes/pve1/qemu ")) throw new Exception("VM-Erstellung wurde nicht aufgerufen");

    session.CreateContainerCommand.Execute(null);
    await Settle(1500);
    await Shot(window, "16-ct-erstellen");

    // Gast-Aktion: VM 101 starten
    session.Select("qemu/101");
    await Settle(800);
    var guest = (GuestViewModel)session.CurrentDetail!;
    await guest.StartCommand.ExecuteAsync(null);
    if (!File.ReadAllText(MockLog()).Contains("POST /nodes/pve1/qemu/101/status/start")) throw new Exception("Start wurde nicht aufgerufen");

    // Schritt-für-Schritt-Anleitungen „Erste VM“ und „Erster Container“
    session.Select("storage/pve1/local");
    await Settle(1200);
    await Tab(window, 1);
    storage = (StorageViewModel)session.CurrentDetail!;
    storage.DownloadUrl = "https://cdimage.debian.org/debian-cd/current/amd64/iso-cd/debian-13.2.0-amd64-netinst.iso";
    await storage.QueryUrlCommand.ExecuteAsync(null);
    await Settle();
    await Shot(window, "40-erste-vm-iso-laden");
    await Tab(window, 0);
    await Shot(window, "41-erste-vm-iso-vorhanden");

    session.CreateVmCommand.Execute(null);
    await Settle(1500);
    create = (CreateGuestViewModel)session.CurrentDetail!;
    create.Name = "debian-test";
    create.Iso = create.Isos.FirstOrDefault(i => i.Contains("debian-13")) ?? create.Iso;
    create.Cores = 2;
    create.MemoryMb = 2048;
    create.DiskGb = 32;
    create.StartAfterCreate = true;
    await Shot(window, "42-erste-vm-formular");
    await ScrollDetail(window);
    await Shot(window, "42b-erste-vm-formular-netz");

    session.Select("qemu/101");
    await Settle(1200);
    await Shot(window, "43-erste-vm-uebersicht");
    await Tab(window, 1);
    await Shot(window, "44-erste-vm-hardware");

    session.Select("storage/pve1/local");
    await Settle(1200);
    await Tab(window, 2);
    storage = (StorageViewModel)session.CurrentDetail!;
    await storage.LoadTemplatesCommand.ExecuteAsync(null);
    await Settle();
    await Shot(window, "45-erster-ct-vorlage");

    session.CreateContainerCommand.Execute(null);
    await Settle(1500);
    var ct = (CreateGuestViewModel)session.CurrentDetail!;
    ct.Name = "debian-ct";
    ct.CtTemplate = ct.CtTemplates.FirstOrDefault(t => t.Contains("debian-13")) ?? ct.CtTemplate;
    ct.Password = "Geheim!123";
    ct.IpCidr = "dhcp";
    await Shot(window, "46-erster-ct-formular");
    await ScrollDetail(window);
    await Shot(window, "46b-erster-ct-formular-netz");

    session.Select("lxc/200");
    await Settle(1200);
    await Shot(window, "47-erster-ct-uebersicht");

    session.Select("node/pve1");
    await Settle(1200);
    await Tab(window, 1);
    await Shot(window, "48-node-netzwerk-vmbr0");

    // Hilfe- und Lizenzfenster
    foreach (var (idx, name) in new[] { (0, "30-hilfe-ueberblick"), (9, "31-hilfe-iso-download"), (11, "32-hilfe-vm-erstellen"), (19, "34-hilfe-erste-vm"), (20, "35-hilfe-erster-ct") })
    {
        var help = InfoWindows.CreateHelpWindow(idx);
        help.Show();
        await Shot(help, name);
        help.Close();
    }
    var lic = InfoWindows.CreateLicenseWindow();
    lic.Show();
    await Shot(lic, "33-lizenz");
    lic.Close();
    if (!window.Title!.Contains("(c) R.Hecker")) throw new Exception("Copyright fehlt im Titel");

    window.Close();
}

string MockLog() => Path.Combine(AppContext.BaseDirectory, "../../../../../tools/mock-pve/mock_requests.log");

async Task Settle(int ms = 300)
{
    var end = DateTime.UtcNow.AddMilliseconds(ms);
    while (DateTime.UtcNow < end)
    {
        Dispatcher.UIThread.RunJobs();
        await Task.Delay(30);
    }
}

async Task Tab(Window w, int index)
{
    var detail = w.GetVisualDescendants().OfType<ContentControl>()
        .Last(c => c.Content is DetailViewModel);
    var tabs = detail.GetVisualDescendants().OfType<TabControl>().First();
    tabs.SelectedIndex = index;
    await Settle(500);
}

async Task ScrollDetail(Window w)
{
    var detail = w.GetVisualDescendants().OfType<ContentControl>().Last(c => c.Content is DetailViewModel);
    var sv = detail.GetVisualDescendants().OfType<ScrollViewer>().First();
    sv.Offset = new Vector(0, sv.Extent.Height);
    await Settle(400);
}

async Task Shot(Window w, string name)
{
    await Settle(200);
    AvaloniaHeadlessPlatform.ForceRenderTimerTick();
    var frame = w.CaptureRenderedFrame();
    frame?.Save(Path.Combine(outDir, name + ".png"));
    Console.WriteLine($"Screenshot {name}");
}
