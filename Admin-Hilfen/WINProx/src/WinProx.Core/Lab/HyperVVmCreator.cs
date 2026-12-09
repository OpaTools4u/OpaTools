namespace WinProx.Core.Lab;

/// <summary>Legt eine eigene Hyper-V-VM aus einem Image der Bibliothek an.</summary>
public static class HyperVVmCreator
{
    /// <summary>Erstellt die VM und liefert ihre IP-Adresse, sofern bekannt.</summary>
    /// <param name="cloud">Nur bei Cloud-Images: Benutzer, Passwort, Netz.</param>
    public static async Task<string?> CreateAsync(HyperVVmSpec spec, LocalImage image, GuestCloudOptions? cloud, Action<string> log, CancellationToken ct)
    {
        if (HyperVVmSpec.ValidateName(spec.VmName) is { } nameError) throw new InvalidOperationException(nameError);
        if (!image.Exists) throw new InvalidOperationException($"Die Image-Datei {image.Path} fehlt.");
        if (!LabInstaller.IsHyperVInstalled) throw new InvalidOperationException("Hyper-V ist auf diesem PC nicht aktiviert.");
        if (File.Exists(spec.VhdxPath)) throw new InvalidOperationException($"{spec.VhdxPath} existiert bereits. Bitte einen anderen VM-Namen wählen.");
        Directory.CreateDirectory(spec.VmFolder);

        switch (image.Kind)
        {
            case ImageKind.CloudImage:
                if (cloud is null) throw new InvalidOperationException("Für ein Cloud-Image fehlen Benutzer und Passwort.");
                if (cloud.Validate() is { } err) throw new InvalidOperationException(err);
                var seed = Path.Combine(spec.VmFolder, "winprox-seed.iso");
                DiskImages.BuildSeedIso(seed, GuestCloudInit.Build(cloud));
                log($"Cloud-Init-Konfiguration: {seed}");
                spec.BaseDiskPath = image.Path;
                spec.SeedIsoPath = seed;
                spec.InstallerIsoPath = null;
                spec.SecureBoot = false;
                spec.WaitForIpMinutes = cloud.StaticIp is null ? 10 : 0;
                break;
            case ImageKind.Disk:
                spec.BaseDiskPath = image.Path;
                spec.SeedIsoPath = null;
                spec.InstallerIsoPath = null;
                spec.WaitForIpMinutes = 3;
                break;
            case ImageKind.InstallerIso:
                spec.BaseDiskPath = null;
                spec.SeedIsoPath = null;
                spec.InstallerIsoPath = image.Path;
                spec.OpenConsole = true;
                spec.WaitForIpMinutes = 0;
                break;
        }
        spec.Notes = $"Angelegt von WinProx aus {image.DisplayName}";

        var script = HyperVScript.Build(spec, Path.Combine(spec.VmFolder, "winprox-hyperv.log"));
        var ip = await HyperVRunner.RunElevatedAsync(script, spec.VmFolder, line =>
        {
            if (line.StartsWith("STEP:")) log("» " + line[5..]);
            else if (line.StartsWith("INFO:")) log(line[5..]);
            else if (line.StartsWith("IP:")) log("IP-Adresse: " + line[3..]);
            else if (line == "DONE") log("» VM läuft.");
        }, ct);
        return ip ?? cloud?.StaticIp;
    }
}
