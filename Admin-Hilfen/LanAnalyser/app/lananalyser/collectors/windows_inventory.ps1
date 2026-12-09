# LanAnalyser – Windows-Inventar
# Liest nur. Läuft lokal (start durch LanAnalyser) oder remote per PowerShell-Remoting (WinRM).
# Ausgabe: ein JSON-Objekt auf stdout. Jeder Abschnitt ist einzeln abgesichert: schlägt einer fehl
# (z. B. fehlende Adminrechte), steht der Grund unter "errors" und der Rest wird trotzdem geliefert.
param([switch]$MissingUpdates)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$result = [ordered]@{ collector_version = 1; collected_at = (Get-Date).ToUniversalTime().ToString('o'); errors = [ordered]@{} }

function Section([string]$name, [scriptblock]$block) {
    try { $result[$name] = & $block }
    catch { $result.errors[$name] = $_.Exception.Message }
}
function Iso($d) { if ($d) { try { return ([datetime]$d).ToString('yyyy-MM-ddTHH:mm:ss') } catch { return $null } } }
function DecodeChars($arr) { if ($arr) { return (($arr | Where-Object { $_ -ne 0 } | ForEach-Object { [char]$_ }) -join '').Trim() } }

$isAdmin = $false
try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $isAdmin = (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
} catch {}
$result.run_as = [ordered]@{ user = [Environment]::UserName; admin = $isAdmin }

# ------------------------------------------------------------------ System & Hardware
Section 'system' {
    $cs = Get-CimInstance Win32_ComputerSystem
    $prod = Get-CimInstance Win32_ComputerSystemProduct
    $encl = Get-CimInstance Win32_SystemEnclosure | Select-Object -First 1
    [ordered]@{
        name = $cs.Name; domain = $cs.Domain; part_of_domain = $cs.PartOfDomain; workgroup = $cs.Workgroup
        manufacturer = $cs.Manufacturer; model = $cs.Model; system_family = $cs.SystemFamily
        serial = $prod.IdentifyingNumber; uuid = $prod.UUID; chassis_serial = $encl.SerialNumber
        chassis_types = @($encl.ChassisTypes); total_ram_bytes = $cs.TotalPhysicalMemory
        current_user = $cs.UserName
    }
}
Section 'bios' {
    $b = Get-CimInstance Win32_BIOS
    $mb = Get-CimInstance Win32_BaseBoard
    [ordered]@{
        vendor = $b.Manufacturer; version = $b.SMBIOSBIOSVersion; release_date = (Iso $b.ReleaseDate); serial = $b.SerialNumber
        board_vendor = $mb.Manufacturer; board_product = $mb.Product; board_serial = $mb.SerialNumber; board_version = $mb.Version
    }
}
Section 'cpu' {
    @(Get-CimInstance Win32_Processor | ForEach-Object {
        [ordered]@{ name = ($_.Name -replace '\s+', ' ').Trim(); max_mhz = $_.MaxClockSpeed; cores = $_.NumberOfCores
                    threads = $_.NumberOfLogicalProcessors; socket = $_.SocketDesignation; manufacturer = $_.Manufacturer }
    })
}
Section 'memory' {
    $types = @{ 20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 34 = 'DDR5'; 30 = 'LPDDR4'; 35 = 'LPDDR5' }
    $arr = Get-CimInstance Win32_PhysicalMemoryArray | Where-Object { $_.Use -eq 3 }
    [ordered]@{
        slots_total = ($arr | Measure-Object -Property MemoryDevices -Sum).Sum
        modules = @(Get-CimInstance Win32_PhysicalMemory | ForEach-Object {
            [ordered]@{ slot = $_.DeviceLocator; bank = $_.BankLabel; size_gb = [math]::Round($_.Capacity / 1GB, 1)
                        speed_mhz = $_.Speed; configured_mhz = $_.ConfiguredClockSpeed
                        type = $types[[int]$_.SMBIOSMemoryType]; manufacturer = $_.Manufacturer
                        part_number = ("$($_.PartNumber)").Trim(); serial = $_.SerialNumber }
        })
    }
}
Section 'disks' {
    $phys = @{}
    try { Get-PhysicalDisk | ForEach-Object { $phys["$($_.DeviceId)"] = $_ } } catch {}
    @(Get-CimInstance Win32_DiskDrive | ForEach-Object {
        $p = $phys["$($_.Index)"]
        $d = [ordered]@{ model = $_.Model; size_gb = [math]::Round($_.Size / 1GB); serial = ("$($_.SerialNumber)").Trim()
                         interface = $_.InterfaceType; firmware = $_.FirmwareRevision; status = $_.Status
                         media = $(if ($p) { "$($p.MediaType)" }); bus = $(if ($p) { "$($p.BusType)" })
                         health = $(if ($p) { "$($p.HealthStatus)" }) }
        if ($p) {
            try {
                $r = $p | Get-StorageReliabilityCounter
                $d.temperature_c = $r.Temperature; $d.wear_percent = $r.Wear; $d.power_on_hours = $r.PowerOnHours
                $d.read_errors = $r.ReadErrorsUncorrected
            } catch {}
        }
        $d
    })
}
Section 'smart' {
    @(Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictStatus | ForEach-Object {
        [ordered]@{ instance = $_.InstanceName; predict_failure = $_.PredictFailure; reason = $_.Reason }
    })
}
Section 'volumes' {
    @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        [ordered]@{ drive = $_.DeviceID; label = $_.VolumeName; fs = $_.FileSystem
                    size_gb = [math]::Round($_.Size / 1GB, 1); free_gb = [math]::Round($_.FreeSpace / 1GB, 1) }
    })
}
Section 'gpu' {
    @(Get-CimInstance Win32_VideoController | ForEach-Object {
        [ordered]@{ name = $_.Name; driver = $_.DriverVersion; driver_date = (Iso $_.DriverDate)
                    resolution = $(if ($_.CurrentHorizontalResolution) { "$($_.CurrentHorizontalResolution) x $($_.CurrentVerticalResolution)" })
                    refresh_hz = $_.CurrentRefreshRate }
    })
}
Section 'monitors' {
    @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorID | ForEach-Object {
        [ordered]@{ manufacturer = (DecodeChars $_.ManufacturerName); model = (DecodeChars $_.UserFriendlyName)
                    product_code = (DecodeChars $_.ProductCodeID); serial = (DecodeChars $_.SerialNumberID)
                    year = $_.YearOfManufacture; week = $_.WeekOfManufacture; active = $_.Active }
    })
}
Section 'peripherals' {
    @(Get-CimInstance Win32_PnPEntity | Where-Object {
        $_.Present -ne $false -and $_.PNPClass -in @('Keyboard', 'Mouse', 'Image', 'Camera', 'Printer', 'Bluetooth', 'Media', 'WPD', 'SmartCardReader', 'Biometric', 'AudioEndpoint', 'USB') -and $_.Status -eq 'OK'
    } | ForEach-Object {
        [ordered]@{ class = $_.PNPClass; name = $_.Name; manufacturer = $_.Manufacturer; id = $_.PNPDeviceID }
    } | Where-Object { $_.class -ne 'USB' -or $_.name -notmatch 'Root Hub|Host Controller|Composite|Hub|Stammhub|Hostcontroller|Verbundgerät' })
}

# ------------------------------------------------------------------ Betriebssystem
Section 'os' {
    $os = Get-CimInstance Win32_OperatingSystem
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    [ordered]@{
        caption = $os.Caption; version = $os.Version; build = $os.BuildNumber; ubr = $cv.UBR
        display_version = $(if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId })
        edition = $cv.EditionID; architecture = $os.OSArchitecture; language = $os.MUILanguages -join ', '
        service_pack = $os.ServicePackMajorVersion; install_date = (Iso $os.InstallDate)
        last_boot = (Iso $os.LastBootUpTime); registered_owner = $os.RegisteredUser; system_drive = $os.SystemDrive
    }
}
Section 'network' {
    @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' | ForEach-Object {
        [ordered]@{ name = $_.Description; mac = $_.MACAddress; dhcp = $_.DHCPEnabled
                    ip = @($_.IPAddress); subnet = @($_.IPSubnet); gateway = @($_.DefaultIPGateway); dns = @($_.DNSServerSearchOrder) }
    })
}
Section 'nics' {
    @(Get-NetAdapter -Physical | ForEach-Object {
        [ordered]@{ name = $_.Name; description = $_.InterfaceDescription; mac = $_.MacAddress; status = "$($_.Status)"
                    speed = $_.LinkSpeed; driver = $_.DriverVersionString }
    })
}
Section 'connections' {
    $procs = @{}
    Get-Process | ForEach-Object { $procs[$_.Id] = $_.ProcessName }
    @(Get-NetTCPConnection -State Established | Where-Object { $_.RemoteAddress -notin @('127.0.0.1', '::1') } |
        Select-Object -First 100 | ForEach-Object {
            [ordered]@{ local = "$($_.LocalAddress):$($_.LocalPort)"; remote = "$($_.RemoteAddress):$($_.RemotePort)"; process = $procs[[int]$_.OwningProcess] }
        })
}

# ------------------------------------------------------------------ Software & Updates
Section 'software' {
    $paths = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
               'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
               'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')
    $seen = @{}
    @(foreach ($p in $paths) {
        Get-ItemProperty $p -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName } | ForEach-Object {
            $key = "$($_.DisplayName)|$($_.DisplayVersion)"
            if (-not $seen.ContainsKey($key)) {
                $seen[$key] = 1
                [ordered]@{ name = $_.DisplayName; version = $_.DisplayVersion; publisher = $_.Publisher
                            install_date = $_.InstallDate; location = $_.InstallLocation
                            size_mb = $(if ($_.EstimatedSize) { [math]::Round($_.EstimatedSize / 1024) })
                            scope = $(if ($p -like 'HKCU*') { 'Benutzer' } elseif ($p -like '*WOW6432*') { '32-Bit' } else { '64-Bit' }) }
            }
        }
    }) | Sort-Object { $_.name }
}
Section 'hotfixes' {
    @(Get-HotFix | ForEach-Object {
        [ordered]@{ id = $_.HotFixID; description = $_.Description; installed_on = (Iso $_.InstalledOn) }
    }) | Sort-Object { $_.installed_on } -Descending
}
Section 'update_history' {
    $s = New-Object -ComObject Microsoft.Update.Session
    $searcher = $s.CreateUpdateSearcher()
    $n = $searcher.GetTotalHistoryCount()
    @($searcher.QueryHistory(0, [math]::Min($n, 60)) | Where-Object { $_.Title } | ForEach-Object {
        [ordered]@{ title = $_.Title; date = (Iso $_.Date); result = @{1 = 'läuft'; 2 = 'erfolgreich'; 3 = 'mit Fehlern'; 4 = 'fehlgeschlagen'; 5 = 'abgebrochen' }[[int]$_.ResultCode] }
    })
}
if ($MissingUpdates) {
    Section 'missing_updates' {
        $s = New-Object -ComObject Microsoft.Update.Session
        $r = $s.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
        @($r.Updates | ForEach-Object {
            [ordered]@{ title = $_.Title; kb = (@($_.KBArticleIDs) -join ', '); severity = $_.MsrcSeverity
                        security = [bool]($_.Categories | Where-Object { $_.Name -match 'Security|Sicherheit' }) }
        })
    }
}

# ------------------------------------------------------------------ Lizenzen
function Decode-ProductKey([byte[]]$id) {
    if (-not $id -or $id.Length -lt 67) { return $null }
    $key = $id[52..66]
    $isWin8 = [int]($key[14] / 6) -band 1
    $key[14] = ($key[14] -band 0xF7) -bor (($isWin8 -band 2) * 4)
    $chars = 'BCDFGHJKMPQRTVWXY2346789'
    $out = ''
    for ($i = 24; $i -ge 0; $i--) {
        $cur = 0
        for ($j = 14; $j -ge 0; $j--) {
            $cur = $cur * 256 -bxor $key[$j]
            $key[$j] = [math]::Floor([double]($cur / 24))
            $cur = $cur % 24
        }
        $out = $chars[$cur] + $out
        $last = $cur
    }
    if ($isWin8 -eq 1) {
        $out = $out.Substring(1, $last) + 'N' + $out.Substring($last + 1)
    }
    return ($out.Substring(0, 5), $out.Substring(5, 5), $out.Substring(10, 5), $out.Substring(15, 5), $out.Substring(20, 5)) -join '-'
}
Section 'licenses' {
    $sls = Get-CimInstance SoftwareLicensingService
    $prods = @(Get-CimInstance SoftwareLicensingProduct -Filter "PartialProductKey IS NOT NULL" | ForEach-Object {
        [ordered]@{ name = $_.Name; description = $_.Description; partial_key = $_.PartialProductKey
                    status = @{0 = 'nicht lizenziert'; 1 = 'lizenziert'; 2 = 'Kulanzzeit'; 3 = 'Kulanzzeit'; 4 = 'nicht echt'; 5 = 'Benachrichtigung'; 6 = 'erweiterte Kulanzzeit' }[[int]$_.LicenseStatus]
                    channel = $_.ProductKeyChannel }
    })
    $dpid = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name DigitalProductId -ErrorAction SilentlyContinue).DigitalProductId
    [ordered]@{
        windows_oem_key = $sls.OA3xOriginalProductKey
        windows_registry_key = (Decode-ProductKey $dpid)
        products = $prods
    }
}

# ------------------------------------------------------------------ Sicherheit
Section 'antivirus' {
    @(Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct | ForEach-Object {
        $hex = '{0:X6}' -f $_.productState
        [ordered]@{ name = $_.displayName; enabled = ($hex.Substring(2, 2) -in @('10', '11'))
                    up_to_date = ($hex.Substring(4, 2) -eq '00'); exe = $_.pathToSignedProductExe }
    })
}
Section 'defender' {
    $d = Get-MpComputerStatus
    [ordered]@{ realtime = $d.RealTimeProtectionEnabled; antivirus = $d.AntivirusEnabled
                signature_version = $d.AntivirusSignatureVersion; signature_age_days = $d.AntivirusSignatureAge
                last_quick_scan = (Iso $d.QuickScanEndTime); last_full_scan = (Iso $d.FullScanEndTime); tamper_protection = $d.IsTamperProtected }
}
Section 'firewall' {
    @(Get-NetFirewallProfile | ForEach-Object {
        [ordered]@{ profile = "$($_.Name)"; enabled = [bool]$_.Enabled; inbound = "$($_.DefaultInboundAction)"; outbound = "$($_.DefaultOutboundAction)" }
    })
}
Section 'bitlocker' {
    @(Get-BitLockerVolume | ForEach-Object {
        [ordered]@{ drive = $_.MountPoint; protection = "$($_.ProtectionStatus)"; status = "$($_.VolumeStatus)"
                    method = "$($_.EncryptionMethod)"; percent = $_.EncryptionPercentage
                    recovery_keys = @($_.KeyProtector | Where-Object { $_.KeyProtectorType -eq 'RecoveryPassword' } |
                                      ForEach-Object { [ordered]@{ id = $_.KeyProtectorId; key = $_.RecoveryPassword } }) }
    })
}
Section 'tpm' {
    $t = Get-Tpm
    [ordered]@{ present = $t.TpmPresent; ready = $t.TpmReady; enabled = $t.TpmEnabled; version = (Get-CimInstance -Namespace root\cimv2\security\microsofttpm -ClassName Win32_Tpm).SpecVersion }
}
Section 'secure_boot' { Confirm-SecureBootUEFI }

# ------------------------------------------------------------------ Autostart & Dienste
Section 'autostart' {
    @(Get-CimInstance Win32_StartupCommand | ForEach-Object {
        [ordered]@{ name = $_.Name; command = $_.Command; location = $_.Location; user = $_.User }
    })
}
Section 'services' {
    @(Get-CimInstance Win32_Service | ForEach-Object {
        [ordered]@{ name = $_.Name; display = $_.DisplayName; state = $_.State; start = $_.StartMode; account = $_.StartName }
    }) | Sort-Object { $_.display }
}

# ------------------------------------------------------------------ Benutzer
Section 'logged_on' {
    $users = @()
    try {
        $users = @(quser 2>$null | Select-Object -Skip 1 | ForEach-Object {
            $p = ($_.Trim() -replace '^>', '') -split '\s{2,}'
            [ordered]@{ user = $p[0]; session = $p[1]; state = $p[-3]; logon = $p[-1] }
        })
    } catch {}
    if (-not $users) {
        $u = (Get-CimInstance Win32_ComputerSystem).UserName
        if ($u) { $users = @([ordered]@{ user = $u }) }
    }
    $users
}
Section 'profiles' {
    @(Get-CimInstance Win32_UserProfile | Where-Object { -not $_.Special } | ForEach-Object {
        $name = $null
        try { $name = (New-Object Security.Principal.SecurityIdentifier($_.SID)).Translate([Security.Principal.NTAccount]).Value } catch { $name = $_.SID }
        [ordered]@{ user = $name; path = $_.LocalPath; last_use = (Iso $_.LastUseTime); loaded = $_.Loaded }
    }) | Sort-Object { $_.last_use } -Descending
}
Section 'local_users' {
    @(Get-LocalUser | ForEach-Object {
        [ordered]@{ name = $_.Name; full_name = $_.FullName; enabled = $_.Enabled; last_logon = (Iso $_.LastLogon)
                    password_last_set = (Iso $_.PasswordLastSet); description = $_.Description }
    })
}
Section 'local_groups' {
    @(Get-LocalGroup | ForEach-Object {
        $members = @()
        try { $members = @(Get-LocalGroupMember -Group $_.Name | ForEach-Object { $_.Name }) }
        catch {
            try { $members = @(([ADSI]"WinNT://./$($_.Name),group").psbase.Invoke('Members') | ForEach-Object { $_.GetType().InvokeMember('Name', 'GetProperty', $null, $_, $null) }) } catch {}
        }
        [ordered]@{ name = $_.Name; members = $members }
    } | Where-Object { $_.members.Count -gt 0 })
}

# ------------------------------------------------------------------ Ereignisse
Section 'events' {
    @(Get-WinEvent -FilterHashtable @{ LogName = @('System', 'Application'); Level = @(1, 2, 3); StartTime = (Get-Date).AddDays(-7) } -MaxEvents 150 |
        ForEach-Object {
            $msg = "$($_.Message)"
            [ordered]@{ time = (Iso $_.TimeCreated); log = $_.LogName; level = $_.LevelDisplayName; id = $_.Id
                        source = $_.ProviderName; message = $(if ($msg.Length -gt 300) { $msg.Substring(0, 300) + '…' } else { $msg }) }
        })
}

[Console]::OutputEncoding = [Text.Encoding]::UTF8
$result | ConvertTo-Json -Depth 6 -Compress
