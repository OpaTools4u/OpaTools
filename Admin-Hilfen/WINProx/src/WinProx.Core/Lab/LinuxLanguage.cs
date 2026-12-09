namespace WinProx.Core.Lab;

/// <summary>Sprache und Tastaturbelegung für neu eingerichtete Linux-Systeme.</summary>
public sealed record LinuxLanguage(string Id, string Display, string Locale, string KeyboardLayout, string ProxmoxLanguage, string ProxmoxKeyboard)
{
    public static LinuxLanguage German { get; } = new("de", "Deutsch – deutsche Tastatur", "de_DE.UTF-8", "de", "de", "de");
    public static LinuxLanguage English { get; } = new("en", "English – US keyboard", "en_US.UTF-8", "us", "en", "en-us");

    public static IReadOnlyList<LinuxLanguage> All { get; } = [German, English];

    public static LinuxLanguage FromId(string? id) => All.FirstOrDefault(l => l.Id == id) ?? German;

    public override string ToString() => Display;

    /// <summary>Skript, das im Gast Sprache (Locale) und Tastatur (Konsole) setzt. Aufruf: Skript LOCALE LAYOUT.</summary>
    public const string Script = """
        #!/bin/sh
        # WinProx: Sprache und Tastaturbelegung setzen. Aufruf: winprox-language.sh de_DE.UTF-8 de
        LOC="$1"
        KB="$2"
        export DEBIAN_FRONTEND=noninteractive
        command -v locale-gen >/dev/null 2>&1 || apt-get install -y locales
        grep -q "^$LOC " /etc/locale.gen 2>/dev/null || echo "$LOC UTF-8" >> /etc/locale.gen
        locale-gen
        update-locale LANG="$LOC"
        cat > /etc/default/keyboard <<EOF
        XKBMODEL="pc105"
        XKBLAYOUT="$KB"
        XKBVARIANT=""
        XKBOPTIONS=""
        BACKSPACE="guess"
        EOF
        command -v setupcon >/dev/null 2>&1 || apt-get install -y console-setup
        setupcon --force --save || true
        echo "Sprache $LOC, Tastatur $KB"
        """;

    public const string ScriptPath = "/usr/local/sbin/winprox-language.sh";
}
