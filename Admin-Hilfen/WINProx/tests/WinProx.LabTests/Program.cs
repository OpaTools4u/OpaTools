using WinProx.Core.Lab;

// Erzeugt alle Lab-Artefakte in einen Ordner, damit sie mit Linux-Werkzeugen geprüft werden können.
var outDir = args.Length > 0 ? args[0] : "lab-out";
Directory.CreateDirectory(outDir);

Console.WriteLine("crypt:" + Sha512Crypt.Hash("Geheim!123", "abcdefgh12345678"));
Console.WriteLine("crypt2:" + Sha512Crypt.Hash("ein sehr langes passwort mit über 64 zeichen ÄÖÜ äöü ß 0123456789 abcdefghij", "saltsalt"));

foreach (var mode in new[] { LabNetworkMode.Nat, LabNetworkMode.External })
{
    var o = new LabOptions { RootPassword = "Geheim!123", BaseFolder = "/tmp", NetworkMode = mode, SshPublicKey = "ssh-ed25519 AAAAC3Nza test@pc" };
    var err = o.Validate();
    if (err is not null) throw new Exception(err);
    var dir = Path.Combine(outDir, mode.ToString().ToLowerInvariant());
    Directory.CreateDirectory(dir);
    var files = CloudInitBuilder.Build(o);
    foreach (var (n, c) in files) File.WriteAllText(Path.Combine(dir, n), c);
    DiskImages.BuildSeedIso(Path.Combine(dir, "seed.iso"), files);
    File.WriteAllText(Path.Combine(dir, "hyperv.ps1"), HyperVScript.Build(o, @"C:\Lab\_cache\debian.vhd", @"C:\Lab\WinProx-PVE\seed.iso", @"C:\Lab\WinProx-PVE\install.log"));
}
File.WriteAllText(Path.Combine(outDir, "stage1.sh"), PveInstallScripts.Stage1Script);
File.WriteAllText(Path.Combine(outDir, "stage2.sh"), PveInstallScripts.Stage2Script);
File.WriteAllText(Path.Combine(outDir, "grubfix.sh"), GuestCloudInit.GrubFix);
File.WriteAllText(Path.Combine(outDir, "language.sh"), LinuxLanguage.Script);
File.WriteAllText(Path.Combine(outDir, "postiso.sh"), PveInstallScripts.PostIsoScript);
Console.WriteLine("postiso cmd: " + PveInstallScripts.PostIsoCommand("10.77.0", "10.77.0.1", LinuxLanguage.German));
File.WriteAllText(Path.Combine(outDir, "existing.env"), new PveInstallEnv(PveInstallMode.Existing, null, null, true).ToEnvFile());

// Eigene VMs: Cloud-Image (DHCP und feste IP), ISO, eigene Festplatte
var guestDir = Path.Combine(outDir, "guest");
Directory.CreateDirectory(guestDir);
foreach (var (name, ip) in new[] { ("dhcp", (string?)null), ("static", "10.77.0.10") })
{
    var g = new GuestCloudOptions { Language = ip is null ? LinuxLanguage.English : LinuxLanguage.German, Hostname = "linux-vm-1", UserName = "admin", Password = "Geheim!123", SshPublicKey = "ssh-ed25519 AAAAC3Nza test@pc", StaticIp = ip, Gateway = ip is null ? null : "10.77.0.1" };
    if (g.Validate() is { } e) throw new Exception(e);
    var d = Path.Combine(guestDir, name);
    Directory.CreateDirectory(d);
    foreach (var (n, c) in GuestCloudInit.Build(g)) File.WriteAllText(Path.Combine(d, n), c);
}
var specs = new (string, HyperVVmSpec)[]
{
    ("cloud-default", new HyperVVmSpec { VmName = "Linux-VM-1", VmFolder = @"C:\Lab\Linux-VM-1", BaseDiskPath = @"C:\Lab\_cache\debian-13-generic-amd64.vhd", SeedIsoPath = @"C:\Lab\Linux-VM-1\seed.iso", DynamicMemory = true, WaitForIpMinutes = 10 }),
    ("iso-nat", new HyperVVmSpec { VmName = "PVE ISO", VmFolder = @"C:\Lab\PVE ISO", InstallerIsoPath = @"C:\Lab\_cache\proxmox-ve_9.1-1.iso", SwitchMode = VmSwitchMode.WinProxNat, NestedVirtualization = true, MacAddressSpoofing = true, SecureBoot = true, OpenConsole = true }),
    ("disk-external", new HyperVVmSpec { VmName = "O'Brien", VmFolder = @"C:\Lab\O'Brien", BaseDiskPath = @"D:\vm\my.vhdx", SwitchMode = VmSwitchMode.External, ExternalAdapter = "Ethernet 2", WaitForIpMinutes = 3 }),
};
foreach (var (n, sp) in specs) File.WriteAllText(Path.Combine(guestDir, n + ".ps1"), HyperVScript.Build(sp, sp.VmFolder + @"\winprox-hyperv.log"));

// Natürliche Sortierung für die neueste Version
var sorted = new[] { "ubuntu-24.04.9-live-server-amd64.iso", "ubuntu-24.04.10-live-server-amd64.iso", "ubuntu-24.04-live-server-amd64.iso" }.OrderByDescending(x => x, NaturalComparer.Instance).First();
Console.WriteLine("neueste: " + sorted);
foreach (var c in ImageLibrary.Catalog)
    Console.WriteLine($"{c.Id}: {System.Text.RegularExpressions.Regex.IsMatch(c.Id switch { "debian-13-cloud" => "debian-13-generic-amd64.raw", "debian-12-cloud" => "debian-12-generic-amd64.raw", "debian-13-netinst" => "debian-13.2.0-amd64-netinst.iso", "ubuntu-2404-server" => "ubuntu-24.04.4-live-server-amd64.iso", _ => "proxmox-ve_9.1-1.iso" }, c.FilePattern)}");


var raw = Path.Combine(outDir, "disk.vhd");
File.WriteAllBytes(raw, new byte[3 * 1024 * 1024 + 4096]);
DiskImages.ConvertRawToFixedVhd(raw);
Console.WriteLine("vhd footer: " + DiskImages.HasVhdFooter(raw) + " size " + new FileInfo(raw).Length);

// Bibliothek: altes Image aus 0.3 erkennen, eigene Datei aufnehmen
var libDir = Path.Combine(outDir, "lib");
Directory.CreateDirectory(libDir);
File.Copy(raw, Path.Combine(libDir, "debian-13-generic-amd64.vhd"), true);
File.WriteAllText(Path.Combine(libDir, "debian-13-generic-amd64.vhd.sha512"), "abc");
File.WriteAllText(Path.Combine(libDir, "eigen.iso"), "x");
var lib = new ImageLibrary(libDir);
lib.AddCustom(Path.Combine(libDir, "eigen.iso"));
File.WriteAllText(Path.Combine(libDir, "proxmox-ve_9.1-1.iso"), "x");
lib.AddCustom(Path.Combine(libDir, "proxmox-ve_9.1-1.iso"));
foreach (var i in lib.Load()) Console.WriteLine($"lib: {i.Kind} {i.CatalogId} {i.DisplayName} {i.Size} usable={LabSource.IsUsable(i)} proxmoxIso={LabSource.LooksLikeProxmoxIso(i)}");
foreach (var i in lib.Load().Where(i => i.Kind == ImageKind.InstallerIso))
    foreach (var mode in new[] { LabNetworkMode.Nat, LabNetworkMode.External })
    {
        var lo = new LabOptions { BaseFolder = libDir, RootPassword = "geheim123", SourceImage = i, NetworkMode = mode };
        Console.WriteLine($"-- Hinweise {Path.GetFileName(i.Path)} {mode}: manual={lo.IsManualIso} proxmox={lo.IsProxmoxIso} validate={lo.Validate() ?? "ok"}");
        foreach (var h in LabInstaller.ManualIsoHints(lo)) Console.WriteLine("   • " + h);
    }

if (args.Length > 1 && args[1] == "remote")
{
    // remote <host> <port> <user> <password>: Vorprüfung per SSH (inkl. sudo über stdin)
    var conn = new WinProx.Core.Ssh.SshConnectionInfo { Host = args[2], Port = int.Parse(args[3]), User = args[4], Password = args[5] };
    var inst = new PveRemoteInstaller(conn, new SyncProgress(p => Console.WriteLine($"[{p.Step}] {p.Detail}{p.LogLine}")));
    var info = await inst.CheckAsync(CancellationToken.None);
    Console.WriteLine("UID=" + info.Get("UID") + " codename=" + info.Get("CODENAME") + " iface=" + info.Interface + " addr=" + info.Address);
    foreach (var b in info.Blockers) Console.WriteLine("BLOCKER: " + b);
    foreach (var w in info.Warnings) Console.WriteLine("HINWEIS: " + w);
    try { await inst.PostIsoSetupAsync(LabStep.ProxmoxInstall, "10.77.0", "10.77.0.1", LinuxLanguage.German, CancellationToken.None); }
    catch (Exception ex) { Console.WriteLine("PostIso: " + ex.GetType().Name + ": " + ex.Message); }
    try { await inst.UploadAndStartAsync(new PveInstallEnv(PveInstallMode.Existing, "pve1", "home.lan", false), CancellationToken.None); }
    catch (Exception ex) { Console.WriteLine("Upload/Start: " + ex.Message); }
}

sealed class SyncProgress(Action<LabProgress> a) : IProgress<LabProgress>
{
    public void Report(LabProgress value) => a(value);
}
