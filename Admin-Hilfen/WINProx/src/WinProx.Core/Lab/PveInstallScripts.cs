using System.Text;

namespace WinProx.Core.Lab;

/// <summary>Art des Zielsystems für die Proxmox-Installation.</summary>
public enum PveInstallMode
{
    /// <summary>Hyper-V-VM im WinProx-NAT-Netz (feste IP, Windows ist Gateway).</summary>
    Nat,

    /// <summary>Hyper-V-VM am externen vSwitch (Adresse vom Router).</summary>
    External,

    /// <summary>Ein schon vorhandenes Debian 13 (beliebiger Rechner oder VM), per SSH.</summary>
    Existing,
}

/// <summary>Variablen für die Installationsskripte (landen in /etc/winprox/lab.env).</summary>
public sealed record PveInstallEnv(PveInstallMode Mode, string? HostShort, string? Domain, bool GuestDhcp)
{
    /// <summary>Sprache/Tastatur der Proxmox-Weboberfläche und der VM-Konsole (null = unverändert).</summary>
    public LinuxLanguage? Language { get; init; }

    public string ToEnvFile()
    {
        var sb = new StringBuilder();
        sb.Append($"MODE={Mode switch { PveInstallMode.Nat => "nat", PveInstallMode.External => "external", _ => "existing" }}\n");
        sb.Append($"HOST_SHORT={HostShort ?? string.Empty}\n");
        sb.Append($"DOMAIN={Domain ?? string.Empty}\n");
        sb.Append($"GUEST_DHCP={(GuestDhcp ? "yes" : "no")}\n");
        sb.Append($"PVE_LANGUAGE={Language?.ProxmoxLanguage ?? string.Empty}\n");
        sb.Append($"PVE_KEYBOARD={Language?.ProxmoxKeyboard ?? string.Empty}\n");
        return sb.ToString();
    }
}

/// <summary>
/// Die Skripte, die aus einem Debian 13 einen Proxmox-VE-9-Server machen (offizielle Anleitung
/// „Install Proxmox VE on Debian 13 Trixie“). Sie laufen im Server selbst, sind wiederholbar
/// (Fortsetzen nach einem Fehler) und werden sowohl per Cloud-Init als auch per SSH verwendet.
/// </summary>
public static class PveInstallScripts
{
    public const string InstallLog = "/var/log/winprox-install.log";
    public const string DoneMarker = "/etc/winprox/done";
    public const string EnvPath = "/etc/winprox/lab.env";
    public const string Stage1Path = "/usr/local/sbin/winprox-stage1.sh";
    public const string Stage2Path = "/usr/local/sbin/winprox-stage2.sh";
    public const string Stage2UnitPath = "/etc/systemd/system/winprox-stage2.service";

    /// <summary>Gemeinsame Hilfsfunktionen beider Stufen.</summary>
    private const string Common = """
        export DEBIAN_FRONTEND=noninteractive
        APT_OPTS=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
        step() { echo "### $(date '+%H:%M:%S') $*"; }
        fail() { echo "### FEHLER: $*"; exit 1; }

        # GRUB für BIOS (grub-pc): Zielfestplatte auf die echte Systemplatte setzen.
        # Cloud-Images bringen hier das Gerät aus ihrer Bauumgebung mit – dann bricht jedes GRUB-Update ab.
        grub_target_fix() {
          dpkg-query -W -f='${Status}' grub-pc 2>/dev/null | grep -q "install ok installed" || return 0
          local src disk path l
          src=$(findmnt -no SOURCE /)
          disk=$(lsblk -rnso NAME,TYPE "$src" 2>/dev/null | awk '$2=="disk" {print $1; exit}')
          [ -n "$disk" ] || return 0
          path=/dev/$disk
          for l in /dev/disk/by-id/*; do
            case "$l" in *-part*) continue ;; esac
            if [ "$(readlink -f "$l")" = "/dev/$disk" ]; then path=$l; break; fi
          done
          echo "grub-pc grub-pc/install_devices multiselect $path" | debconf-set-selections
          echo "grub-pc grub-pc/install_devices_empty boolean false" | debconf-set-selections
          echo "GRUB-Zielfestplatte: $path"
        }

        # Notlösung, falls grub-install trotzdem scheitert: Unter UEFI wird der BIOS-Bootsektor nicht gebraucht.
        grub_target_skip() {
          [ -d /sys/firmware/efi ] || return 1
          echo "GRUB (BIOS) lässt sich nicht installieren – System startet per UEFI, BIOS-Bootsektor wird übersprungen."
          echo "grub-pc grub-pc/install_devices multiselect " | debconf-set-selections
          echo "grub-pc grub-pc/install_devices_empty boolean true" | debconf-set-selections
        }

        # Halb konfigurierte Pakete (z. B. nach einem Abbruch) abschließen.
        dpkg_finish() {
          dpkg --configure -a && return 0
          grub_target_skip || return 1
          dpkg --configure -a
        }

        apt_run() {
          if apt-get "${APT_OPTS[@]}" "$@"; then return 0; fi
          echo "apt meldet einen Fehler – zweiter Versuch"
          dpkg_finish || return 1
          apt-get "${APT_OPTS[@]}" "$@"
        }
        """;

    /// <summary>Stufe 1: System prüfen, Netz ermitteln, Hostname, Paketquelle, Update, Proxmox-Kernel, Neustart.</summary>
    public static readonly string Stage1Script = """
        #!/bin/bash
        # WinProx – Stufe 1: Debian vorbereiten und Proxmox-Kernel installieren
        set -euo pipefail
        exec >>/var/log/winprox-install.log 2>&1
        # shellcheck disable=SC1091
        . /etc/winprox/lab.env
        trap 'echo "### FEHLER in Stufe 1 (Zeile $LINENO)"' ERR

        """ + Common + """


        step "Stufe 1/2: System prüfen"
        # shellcheck disable=SC1091
        . /etc/os-release
        echo "System: ${PRETTY_NAME:-unbekannt}, Kernel $(uname -r), $(dpkg --print-architecture)"
        [ "${VERSION_CODENAME:-}" = "trixie" ] || fail "Proxmox VE 9 braucht Debian 13 (trixie). Gefunden: ${PRETTY_NAME:-unbekannt}"
        [ "$(dpkg --print-architecture)" = "amd64" ] || fail "Proxmox VE gibt es nur für 64-Bit-x86 (amd64)."

        step "Netzwerk ermitteln"
        for _ in $(seq 1 60); do
          ip -o -4 route show to default | grep -q . && break
          sleep 2
        done
        IFACE=$(ip -o -4 route show to default | awk '{print $5; exit}')
        GW=$(ip -o -4 route show to default | awk '{print $3; exit}')
        [ -n "$IFACE" ] || fail "Keine Standardroute gefunden – hat der Server Netzwerk?"
        ADDR=$(ip -o -4 addr show dev "$IFACE" | awk '{print $4; exit}')
        IP=${ADDR%/*}
        NET_DONE=0
        if [ "$IFACE" = "vmbr0" ]; then
          NET_DONE=1
          echo "Bridge vmbr0 ist schon eingerichtet – Netzwerk bleibt unverändert."
        elif [ -d "/sys/class/net/$IFACE/wireless" ]; then
          fail "Die Standardverbindung läuft über WLAN ($IFACE). Eine Proxmox-Bridge funktioniert nur mit kabelgebundenem Netzwerk."
        fi
        DNS=""
        if [ "$MODE" = "nat" ]; then DNS="1.1.1.1 9.9.9.9"; fi
        if [ -z "$DNS" ] && command -v resolvectl >/dev/null 2>&1; then
          DNS=$(resolvectl dns 2>/dev/null | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | grep -v '^127\.' | awk '!seen[$0]++' | head -n 3 | tr '\n' ' ' || true)
        fi
        if [ -z "$DNS" ]; then
          DNS=$(awk '/^nameserver/ {print $2}' /etc/resolv.conf | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' | grep -v '^127\.' | head -n 3 | tr '\n' ' ' || true)
        fi
        [ -n "$DNS" ] || DNS="1.1.1.1 9.9.9.9"
        DNS=${DNS% }

        [ -n "${HOST_SHORT:-}" ] || HOST_SHORT=$(hostname -s)
        [ -n "${DOMAIN:-}" ] || DOMAIN=$(hostname -d 2>/dev/null || true)
        [ -n "${DOMAIN:-}" ] || DOMAIN=winprox.lan
        FQDN="$HOST_SHORT.$DOMAIN"
        cat > /etc/winprox/net.env <<EOF
        IFACE=$IFACE
        GW=$GW
        ADDR=$ADDR
        IP=$IP
        DNS="$DNS"
        FQDN=$FQDN
        NET_DONE=$NET_DONE
        EOF
        echo "Interface $IFACE, Adresse $ADDR, Gateway $GW, DNS $DNS"

        step "Hostname $FQDN setzen"
        [ -f /etc/winprox/hosts.orig ] || cp /etc/hosts /etc/winprox/hosts.orig
        hostnamectl set-hostname "$HOST_SHORT"
        cat > /etc/hosts <<EOF
        127.0.0.1 localhost
        $IP $FQDN $HOST_SHORT

        ::1 localhost ip6-localhost ip6-loopback
        ff02::1 ip6-allnodes
        ff02::2 ip6-allrouters
        EOF
        hostname --ip-address

        step "Bootloader prüfen"
        grub_target_fix
        dpkg_finish || fail "Unvollständig installierte Pakete lassen sich nicht abschließen (dpkg --configure -a)."

        step "Proxmox-Paketquelle einrichten"
        command -v wget >/dev/null 2>&1 || { apt-get update; apt_run install wget ca-certificates; }
        wget -q https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg -O /usr/share/keyrings/proxmox-archive-keyring.gpg
        cat > /etc/apt/sources.list.d/pve-install-repo.sources <<EOF
        Types: deb
        URIs: http://download.proxmox.com/debian/pve
        Suites: trixie
        Components: pve-no-subscription
        Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
        EOF

        step "System aktualisieren"
        apt-get update
        apt_run full-upgrade

        step "Proxmox-Kernel installieren"
        apt_run install proxmox-default-kernel

        systemctl daemon-reload
        systemctl enable winprox-stage2.service
        step "Neustart in den Proxmox-Kernel"
        sync
        systemctl --no-block reboot
        """;

    /// <summary>Stufe 2 (nach dem Neustart per systemd): Proxmox VE installieren, Netzwerk auf vmbr0 umstellen, Neustart.</summary>
    public static readonly string Stage2Script = """
        #!/bin/bash
        # WinProx – Stufe 2: Proxmox VE installieren und Netzwerk-Bridge einrichten
        set -euo pipefail
        exec >>/var/log/winprox-install.log 2>&1
        # shellcheck disable=SC1091
        . /etc/winprox/lab.env
        # shellcheck disable=SC1091
        . /etc/winprox/net.env
        trap 'echo "### FEHLER in Stufe 2 (Zeile $LINENO)"' ERR

        """ + Common + """


        step "Stufe 2/2: läuft mit Kernel $(uname -r)"
        grub_target_fix
        dpkg_finish || fail "Unvollständig installierte Pakete lassen sich nicht abschließen (dpkg --configure -a)."

        step "Proxmox VE installieren (dauert einige Minuten)"
        echo "postfix postfix/main_mailer_type select Local only" | debconf-set-selections
        echo "postfix postfix/mailname string $FQDN" | debconf-set-selections
        apt-get update
        apt_run install proxmox-ve postfix open-iscsi chrony

        step "Speicher local für VM-Festplatten und Container freigeben"
        # Ohne Proxmox-Installer gibt es kein LVM „pve“: local-lvm wäre nur ein toter Eintrag,
        # und auf „local“ dürften keine Disks liegen. Dann könnte man keine VM anlegen.
        if ! vgs pve >/dev/null 2>&1; then pvesm remove local-lvm 2>/dev/null || true; fi
        pvesm set local --content iso,vztmpl,backup,snippets,images,rootdir,import 2>/dev/null \
          || pvesm set local --content iso,vztmpl,backup,snippets,images,rootdir || true
        pvesm status || true

        if [ -n "${PVE_LANGUAGE:-}" ]; then
          step "Sprache der Proxmox-Oberfläche: ${PVE_LANGUAGE}, Konsolen-Tastatur: ${PVE_KEYBOARD}"
          pvesh set /cluster/options --language "${PVE_LANGUAGE}" --keyboard "${PVE_KEYBOARD}" || true
        fi

        step "Debian-Kernel und os-prober entfernen"
        mapfile -t OLD_KERNELS < <(dpkg-query -W -f='${Package} ${Status}\n' 'linux-image-*' 2>/dev/null | awk '/install ok installed/ {print $1}' | grep -v -- '-pve' || true)
        if [ "${#OLD_KERNELS[@]}" -gt 0 ]; then apt-get "${APT_OPTS[@]}" remove "${OLD_KERNELS[@]}" || true; fi
        apt-get "${APT_OPTS[@]}" remove os-prober || true
        update-grub

        if [ "$GUEST_DHCP" = "yes" ]; then
          NAT_NET=${IP%.*}
          step "DHCP-Server für Gäste einrichten (${NAT_NET}.100–${NAT_NET}.199)"
          apt_run install dnsmasq
          cat > /etc/dnsmasq.d/winprox.conf <<EOF
        # WinProx: DHCP für VMs und Container an vmbr0 (kein DNS-Dienst)
        port=0
        interface=vmbr0
        bind-interfaces
        dhcp-range=${NAT_NET}.100,${NAT_NET}.199,12h
        dhcp-option=option:router,${GW}
        dhcp-option=option:dns-server,${DNS// /,}
        EOF
          systemctl enable dnsmasq
        fi

        if [ "$NET_DONE" = "1" ]; then
          step "Bridge vmbr0 ist vorhanden – Netzwerk bleibt unverändert"
        else
          step "Netzwerk auf Bridge vmbr0 umstellen"
          [ -f /etc/winprox/interfaces.orig ] || cp /etc/network/interfaces /etc/winprox/interfaces.orig 2>/dev/null || true
          cat > /etc/network/interfaces <<EOF
        auto lo
        iface lo inet loopback

        iface ${IFACE} inet manual

        auto vmbr0
        iface vmbr0 inet static
                address ${ADDR}
                gateway ${GW}
                bridge-ports ${IFACE}
                bridge-stp off
                bridge-fd 0

        source /etc/network/interfaces.d/*
        EOF
          mkdir -p /etc/network/interfaces.d /etc/winprox/netplan-backup
          # ifupdown2 legt bei der Installation eine interfaces.new ab; Proxmox (pvenetcommit) würde sie beim
          # nächsten Start über die Bridge-Konfiguration kopieren – dann hat der Server kein Netz mehr.
          rm -f /etc/network/interfaces.new
          rm -f /etc/network/interfaces.d/50-cloud-init*
          if compgen -G "/etc/netplan/*.yaml" > /dev/null; then mv /etc/netplan/*.yaml /etc/winprox/netplan-backup/; fi
          rm -f /run/systemd/network/10-netplan-* || true
          if [ -d /etc/cloud ]; then
            mkdir -p /etc/cloud/cloud.cfg.d
            echo 'network: {config: disabled}' > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg
            touch /etc/cloud/cloud-init.disabled
          fi
          if systemctl is-enabled NetworkManager.service >/dev/null 2>&1; then
            echo "NetworkManager wird deaktiviert (Proxmox verwaltet das Netzwerk selbst)."
            systemctl disable NetworkManager.service || true
          fi
          systemctl disable systemd-networkd.service systemd-networkd.socket systemd-networkd-wait-online.service 2>/dev/null || true
          systemctl disable systemd-resolved.service 2>/dev/null || true
          rm -f /etc/resolv.conf
          {
            echo "search ${FQDN#*.}"
            for d in $DNS; do echo "nameserver $d"; done
          } > /etc/resolv.conf
          systemctl enable networking.service
        fi

        rm -f /etc/network/interfaces.new
        grep -q "iface vmbr0" /etc/network/interfaces || fail "/etc/network/interfaces enthält keine Bridge vmbr0 – Neustart abgebrochen, damit das Netz erhalten bleibt."

        step "Aufräumen"
        systemctl disable winprox-stage2.service
        apt-get "${APT_OPTS[@]}" autoremove || true
        touch /etc/winprox/done
        step "FERTIG – Proxmox VE startet neu und ist danach unter https://${IP}:8006 erreichbar"
        sync
        systemctl --no-block reboot
        """;

    public const string Stage2Unit = """
        [Unit]
        Description=WinProx: Proxmox VE installieren (Stufe 2)
        After=network-online.target
        Wants=network-online.target
        ConditionPathExists=!/etc/winprox/done

        [Service]
        Type=oneshot
        ExecStart=/usr/local/sbin/winprox-stage2.sh
        TimeoutStartSec=0
        RemainAfterExit=yes

        [Install]
        WantedBy=multi-user.target
        """;

    /// <summary>
    /// Nacharbeiten nach einer Installation von Hand mit dem Proxmox-ISO: Enterprise-Paketquellen
    /// abschalten, „no-subscription“ eintragen, optional DHCP für Gäste im NAT-Netz, Sprache der Weboberfläche.
    /// Variablen: NAT_NET (z. B. 10.77.0, leer = kein DHCP), GW, PVE_LANGUAGE, PVE_KEYBOARD.
    /// </summary>
    public const string PostIsoScript = """
        set -u
        export DEBIAN_FRONTEND=noninteractive
        step() { echo "### $*"; }
        command -v pveversion >/dev/null 2>&1 || { echo "### FEHLER: Auf diesem System ist kein Proxmox VE installiert."; exit 1; }
        . /etc/os-release
        CODENAME=${VERSION_CODENAME:-trixie}

        step "Paketquellen: Enterprise aus, no-subscription ein ($CODENAME)"
        for f in /etc/apt/sources.list.d/pve-enterprise.sources /etc/apt/sources.list.d/ceph.sources; do
          [ -f "$f" ] || continue
          if grep -q '^Enabled:' "$f"; then sed -i 's/^Enabled:.*/Enabled: no/' "$f"; else echo 'Enabled: no' >> "$f"; fi
        done
        for f in /etc/apt/sources.list.d/pve-enterprise.list /etc/apt/sources.list.d/ceph.list; do
          [ -f "$f" ] && sed -i 's/^deb /# deb /' "$f"
        done
        if ! grep -rqs 'pve-no-subscription' /etc/apt/sources.list /etc/apt/sources.list.d/; then
          {
            echo "Types: deb"
            echo "URIs: http://download.proxmox.com/debian/pve"
            echo "Suites: $CODENAME"
            echo "Components: pve-no-subscription"
            if [ -f /usr/share/keyrings/proxmox-archive-keyring.gpg ]; then echo "Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg"; fi
          } > /etc/apt/sources.list.d/proxmox.sources
        fi
        apt-get update || echo "Hinweis: apt-get update meldete Fehler (Internet/DNS prüfen)."

        if [ -n "$NAT_NET" ]; then
          step "DHCP-Server für Gäste einrichten (${NAT_NET}.100–${NAT_NET}.199)"
          mkdir -p /etc/dnsmasq.d
          cat > /etc/dnsmasq.d/winprox.conf <<EOF
        # WinProx: DHCP für VMs und Container an vmbr0 (kein DNS-Dienst)
        port=0
        interface=vmbr0
        bind-interfaces
        dhcp-range=${NAT_NET}.100,${NAT_NET}.199,12h
        dhcp-option=option:router,${GW}
        dhcp-option=option:dns-server,1.1.1.1,9.9.9.9
        EOF
          apt-get install -y -o Dpkg::Options::=--force-confold dnsmasq || { echo "### FEHLER: dnsmasq konnte nicht installiert werden."; exit 1; }
          systemctl enable dnsmasq
          systemctl restart dnsmasq
        fi

        if [ -n "$PVE_LANGUAGE" ]; then
          step "Sprache der Weboberfläche: $PVE_LANGUAGE, Tastatur der VM-Konsole: $PVE_KEYBOARD"
          pvesh set /cluster/options --language "$PVE_LANGUAGE" --keyboard "$PVE_KEYBOARD" || true
        fi
        step "FERTIG"
        """;

    /// <summary>Befehl für <see cref="PostIsoScript"/> mit gesetzten Variablen.</summary>
    public static string PostIsoCommand(string? natNetwork, string? gateway, LinuxLanguage? language)
    {
        static string Q(string? v) => "'" + (v ?? string.Empty).Replace("'", "'\\''") + "'";
        return $"NAT_NET={Q(natNetwork)} GW={Q(gateway)} PVE_LANGUAGE={Q(language?.ProxmoxLanguage)} PVE_KEYBOARD={Q(language?.ProxmoxKeyboard)} bash -s";
    }

    /// <summary>Alle Dateien, die im Server liegen müssen (Pfad, Rechte, Inhalt).</summary>
    public static IEnumerable<(string Path, string Mode, string Content)> Files(PveInstallEnv env) =>
    [
        (EnvPath, "0600", env.ToEnvFile()),
        (Stage1Path, "0755", Stage1Script),
        (Stage2Path, "0755", Stage2Script),
        (Stage2UnitPath, "0644", Stage2Unit),
    ];
}
