' LanAnalyser als Administrator starten (fuer BitLocker, SMART und Secure Boot). Windows fragt einmal nach der Freigabe.
' Beim ersten Start wird geprueft, ob Python vorhanden ist, und alles Noetige eingerichtet.
' Der Starter wird als Skriptblock geladen, damit keine Ausfuehrungsrichtlinie fuer .ps1-Dateien greift.
Set fso = CreateObject("Scripting.FileSystemObject")
app = fso.GetParentFolderName(WScript.ScriptFullName) & "\app"
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command ""$LA_APP='" & app & "'; & ([scriptblock]::Create([IO.File]::ReadAllText($LA_APP + '\launcher.ps1'))) -Admin"""
CreateObject("WScript.Shell").Run cmd, 0, False
