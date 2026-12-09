# =====================================================================
#  HyperV-Linux-Installer - Oberflaeche (WPF)
#  Start: Start-HyperV-Linux-Installer.cmd (fordert Administratorrechte an)
# =====================================================================

# --- Als Administrator und im STA-Modus neu starten, falls noetig ---
$isAdmin = (New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    $verb = if ($isAdmin) { 'Open' } else { 'RunAs' }
    Start-Process -FilePath 'powershell.exe' -Verb $verb -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`""
    exit
}

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
Import-Module (Join-Path $PSScriptRoot 'lib\HvLinux.psm1') -Force
$script:Paths = Get-HvlPaths

if (-not ('HvlPkgRow' -as [type])) {
Add-Type -TypeDefinition @'
public class HvlPkgRow { public bool Selected { get; set; } public string Category { get; set; } public string Name { get; set; } public string Description { get; set; } public string Status { get; set; } public string Id { get; set; } public string PkgName { get; set; } public bool Installed { get; set; } public bool Available { get; set; } }
public class HvlVmRow { public string Name { get; set; } public string State { get; set; } public string Distro { get; set; } public string User { get; set; } public string Ip { get; set; } public string Status { get; set; } public string Key { get; set; } }
public class HvlCmdRow { public string Category { get; set; } public string Command { get; set; } public string Description { get; set; } public string Parameters { get; set; } }
'@
}

# ---------------------------------------------------------------------
#  XAML
# ---------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Hyper-V Linux-Installer  -  (c) R.Hecker" Width="1180" Height="820" MinWidth="980" MinHeight="640"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13" Background="#F4F6F8">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="Margin" Value="0,0,8,6"/>
      <Setter Property="MinWidth" Value="90"/>
    </Style>
    <Style TargetType="GroupBox">
      <Setter Property="Margin" Value="0,0,0,10"/>
      <Setter Property="Padding" Value="8"/>
      <Setter Property="Background" Value="White"/>
    </Style>
    <Style TargetType="TextBox"><Setter Property="Padding" Value="3"/><Setter Property="Margin" Value="0,2,0,2"/></Style>
    <Style TargetType="PasswordBox"><Setter Property="Padding" Value="3"/><Setter Property="Margin" Value="0,2,0,2"/></Style>
    <Style TargetType="ComboBox"><Setter Property="Margin" Value="0,2,0,2"/></Style>
    <Style TargetType="CheckBox"><Setter Property="Margin" Value="0,3,0,3"/></Style>
    <Style TargetType="Label"><Setter Property="VerticalAlignment" Value="Center"/></Style>
  </Window.Resources>
  <DockPanel>
    <Border DockPanel.Dock="Top" Background="#1F3A5F" Padding="16,10">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="btnHelp" Content="? Hilfe" Margin="0,0,8,0" MinWidth="70"/>
          <Button x:Name="btnPdf" Content="Anleitung (PDF)" Margin="0,0,8,0"/>
          <Button x:Name="btnLicense" Content="Lizenz" Margin="0,0,16,0" MinWidth="60"/>
          <TextBlock Text="(c) R.Hecker" Foreground="White" FontSize="14" FontWeight="SemiBold" VerticalAlignment="Center"/>
        </StackPanel>
        <StackPanel>
          <TextBlock Text="Hyper-V Linux-Installer" Foreground="White" FontSize="20" FontWeight="SemiBold"/>
          <TextBlock Text="Linux-VMs automatisch installieren, per SSH verwalten, aktualisieren und mit Paketen ausstatten" Foreground="#C9D6E8"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="#E3E8EE" Padding="10,4">
      <DockPanel>
        <TextBlock DockPanel.Dock="Right" Text="Version 1.0  -  (c) R.Hecker" Foreground="#555"/>
        <TextBlock x:Name="txtStatus" Text="Bereit."/>
      </DockPanel>
    </Border>
    <TabControl x:Name="tabs" Margin="8">

      <!-- ===================== SYSTEM ===================== -->
      <TabItem Header="  1. System &amp; Hyper-V  ">
        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel Margin="10">
            <GroupBox Header="Systemprüfung">
              <StackPanel>
                <TextBlock x:Name="txtSysInfo" FontFamily="Consolas" TextWrapping="Wrap" Margin="0,0,0,10"/>
                <WrapPanel>
                  <Button x:Name="btnSysRefresh" Content="Erneut prüfen"/>
                  <Button x:Name="btnEnableHv" Content="Hyper-V aktivieren / installieren"/>
                  <Button x:Name="btnInstallSshClient" Content="OpenSSH-Client installieren"/>
                  <Button x:Name="btnHvManager" Content="Hyper-V-Manager öffnen"/>
                  <Button x:Name="btnOpenFolder" Content="Tool-Ordner öffnen"/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="Virtuelle Switches (Netzwerk der VMs)">
              <StackPanel>
                <TextBlock x:Name="txtSwitches" FontFamily="Consolas" TextWrapping="Wrap" Margin="0,0,0,8"/>
                <TextBlock TextWrapping="Wrap" Foreground="#555" Margin="0,0,0,6"
                  Text="Windows 11 bringt den 'Default Switch' (NAT, VMs sind vom PC aus erreichbar) mit. Windows Server hat keinen - dort einen externen Switch an der Netzwerkkarte anlegen. Achtung: Beim Anlegen ist das Netzwerk des Hosts kurz unterbrochen."/>
                <WrapPanel>
                  <Label Content="Netzwerkkarte:"/>
                  <ComboBox x:Name="cmbNics" Width="320"/>
                  <Label Content="Name:" Margin="10,0,0,0"/>
                  <TextBox x:Name="txtNewSwitch" Width="160" Text="LAN-Extern"/>
                  <Button x:Name="btnNewSwitch" Content="Externen Switch anlegen" Margin="10,0,0,0"/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
          </StackPanel>
        </ScrollViewer>
      </TabItem>

      <!-- ===================== NEUE VM ===================== -->
      <TabItem Header="  2. Neue Linux-VM  ">
        <Grid Margin="10">
          <Grid.ColumnDefinitions><ColumnDefinition Width="330"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <DockPanel Grid.Column="0" Margin="0,0,10,0">
            <TextBlock DockPanel.Dock="Top" Text="Distribution wählen" FontWeight="SemiBold" Margin="0,0,0,4"/>
            <Border DockPanel.Dock="Bottom" Background="White" BorderBrush="#CCD" BorderThickness="1" Padding="8" Margin="0,8,0,0">
              <TextBlock x:Name="txtDistroDesc" TextWrapping="Wrap" MinHeight="90"/>
            </Border>
            <ListBox x:Name="lstDistros"/>
          </DockPanel>
          <ScrollViewer Grid.Column="1" VerticalScrollBarVisibility="Auto">
            <StackPanel>
              <GroupBox Header="Installationsmedium (ISO)">
                <StackPanel>
                  <TextBlock x:Name="txtIsoStatus" TextWrapping="Wrap" Margin="0,0,0,6"/>
                  <WrapPanel>
                    <Button x:Name="btnIsoCheck" Content="Online auf neueste Version prüfen"/>
                    <Button x:Name="btnIsoDownload" Content="Jetzt herunterladen"/>
                    <Button x:Name="btnIsoCustom" Content="Eigene ISO wählen..."/>
                    <Button x:Name="btnIsoClear" Content="Eigene ISO entfernen" MinWidth="0"/>
                  </WrapPanel>
                  <TextBlock x:Name="txtCustomIso" Foreground="#1F3A5F" TextWrapping="Wrap"/>
                </StackPanel>
              </GroupBox>
              <GroupBox Header="Hyper-V-Einstellungen (Vorschläge passend zur Distribution)">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="170"/><ColumnDefinition Width="230"/><ColumnDefinition Width="170"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
                  <Label Grid.Row="0" Grid.Column="0" Content="VM-Name:"/>
                  <TextBox Grid.Row="0" Grid.Column="1" x:Name="txtVmName"/>
                  <Label Grid.Row="0" Grid.Column="2" Content="  Hostname (Linux):"/>
                  <TextBox Grid.Row="0" Grid.Column="3" x:Name="txtHostname"/>
                  <Label Grid.Row="1" Grid.Column="0" Content="Arbeitsspeicher (MB):"/>
                  <ComboBox Grid.Row="1" Grid.Column="1" x:Name="cmbRam" IsEditable="True"/>
                  <CheckBox Grid.Row="1" Grid.Column="3" x:Name="chkDynMem" Content="Dynamischer Arbeitsspeicher" VerticalAlignment="Center"/>
                  <Label Grid.Row="2" Grid.Column="0" Content="Virtuelle Prozessoren:"/>
                  <ComboBox Grid.Row="2" Grid.Column="1" x:Name="cmbCpu"/>
                  <Label Grid.Row="2" Grid.Column="2" Content="  Festplatte (GB):"/>
                  <ComboBox Grid.Row="2" Grid.Column="3" x:Name="cmbDisk" IsEditable="True" Width="120" HorizontalAlignment="Left"/>
                  <Label Grid.Row="3" Grid.Column="0" Content="Virtueller Switch:"/>
                  <ComboBox Grid.Row="3" Grid.Column="1" x:Name="cmbSwitch"/>
                  <Label Grid.Row="3" Grid.Column="2" Content="  Boot-Wartezeit (s):"/>
                  <TextBox Grid.Row="3" Grid.Column="3" x:Name="txtBootWait" Width="60" HorizontalAlignment="Left" Text="12" ToolTip="Sekunden bis das Installationsmenü erscheint. Bei langsamen Systemen erhöhen."/>
                  <Label Grid.Row="4" Grid.Column="0" Content="VM-Speicherort:"/>
                  <DockPanel Grid.Row="4" Grid.Column="1" Grid.ColumnSpan="3">
                    <Button DockPanel.Dock="Right" x:Name="btnVmPath" Content="..." MinWidth="30" Margin="6,2,0,2" Padding="6,2"/>
                    <TextBox x:Name="txtVmPath"/>
                  </DockPanel>
                  <StackPanel Grid.Row="5" Grid.Column="0" Grid.ColumnSpan="4" Orientation="Horizontal" Margin="4,4,0,0">
                    <TextBlock Text="Generation 2 (UEFI)" VerticalAlignment="Center" Margin="0,0,20,0" Foreground="#555"/>
                    <CheckBox x:Name="chkSecureBoot" Content="Secure Boot (Vorlage: Microsoft UEFI CA)" Margin="0,0,20,0"/>
                    <CheckBox x:Name="chkNoAutoCp" Content="Automatische Prüfpunkte aus" IsChecked="True"/>
                  </StackPanel>
                </Grid>
              </GroupBox>
              <GroupBox Header="Sprache und Region">
                <WrapPanel>
                  <Label Content="Sprache:"/><ComboBox x:Name="cmbLocale" Width="140"/>
                  <Label Content="  Tastatur:"/><ComboBox x:Name="cmbKeyboard" Width="140"/>
                  <Label Content="  Zeitzone:"/><ComboBox x:Name="cmbTimezone" Width="150"/>
                </WrapPanel>
              </GroupBox>
              <GroupBox Header="Benutzerkonto in Linux">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="170"/><ColumnDefinition Width="230"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Grid.RowDefinitions><RowDefinition/><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
                  <Label Grid.Row="0" Content="Benutzername:"/>
                  <TextBox Grid.Row="0" Grid.Column="1" x:Name="txtUser"/>
                  <TextBlock Grid.Row="0" Grid.Column="2" Margin="10,0,0,0" VerticalAlignment="Center" Foreground="#666" Text="Kleinbuchstaben, z. B. robert"/>
                  <Label Grid.Row="1" Content="Passwort:"/>
                  <PasswordBox Grid.Row="1" Grid.Column="1" x:Name="pwd1"/>
                  <Label Grid.Row="2" Content="Passwort wiederholen:"/>
                  <PasswordBox Grid.Row="2" Grid.Column="1" x:Name="pwd2"/>
                  <TextBlock Grid.Row="1" Grid.RowSpan="2" Grid.Column="2" Margin="10,0,0,0" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="#666"
                    Text="Das Passwort wird nur als SHA-512-Hash an den Installer übergeben und nicht gespeichert."/>
                </Grid>
              </GroupBox>
              <GroupBox Header="SSH und Automatisierung">
                <StackPanel>
                  <CheckBox x:Name="chkSsh" Content="SSH-Server installieren (empfohlen, für alle Fernfunktionen nötig)" IsChecked="True"/>
                  <CheckBox x:Name="chkSshKey" Content="SSH-Schlüssel erzeugen und hinterlegen (Login aus dem Tool ohne Passwort)" IsChecked="True"/>
                  <CheckBox x:Name="chkNoPwSudo" Content="sudo ohne Passwort für diesen Benutzer (nötig für automatische Updates per Windows-Aufgabe)" IsChecked="True"/>
                  <CheckBox x:Name="chkAutoUpd" Content="Automatische Sicherheitsupdates in der VM aktivieren (unattended-upgrades / dnf-automatic)" IsChecked="True"/>
                  <CheckBox x:Name="chkRdp" Content="Remote-Desktop (xrdp) einrichten: Linux-Desktop später direkt aus dem Tool öffnen, ohne Hyper-V-Fenster" IsChecked="False"/>
                  <CheckBox x:Name="chkConsole" Content="Hyper-V-Konsole während der Installation öffnen" IsChecked="True"/>
                  <CheckBox x:Name="chkOpenSsh" Content="Nach der Installation automatisch per SSH anmelden" IsChecked="True"/>
                </StackPanel>
              </GroupBox>
              <Button x:Name="btnCreate" Content="VM erstellen und Linux installieren" FontSize="15" FontWeight="SemiBold" Padding="20,10" HorizontalAlignment="Left" Background="#2E7D32" Foreground="White"/>
              <TextBlock Foreground="#666" TextWrapping="Wrap" Margin="0,4,0,10"
                Text="Die Installation läuft in einem eigenen Fenster mit Fortschrittsanzeige. Du kannst dieses Tool währenddessen weiter benutzen."/>
            </StackPanel>
          </ScrollViewer>
        </Grid>
      </TabItem>

      <!-- ===================== VMS ===================== -->
      <TabItem Header="  3. VMs, SSH &amp; Updates  ">
        <DockPanel Margin="10">
          <StackPanel DockPanel.Dock="Bottom">
            <GroupBox Header="Automatische Updates per Windows-Aufgabe (alle registrierten VMs mit SSH-Schlüssel)">
              <StackPanel>
                <TextBlock x:Name="txtTaskStatus" Margin="0,0,0,6"/>
                <WrapPanel>
                  <Label Content="Wann:"/><ComboBox x:Name="cmbTaskDay" Width="110"/>
                  <Label Content="  Uhrzeit:"/><TextBox x:Name="txtTaskTime" Width="60" Text="03:00"/>
                  <CheckBox x:Name="chkTaskStart" Content="Ausgeschaltete VMs dafür starten und danach wieder herunterfahren" Margin="12,6,12,0"/>
                </WrapPanel>
                <WrapPanel Margin="0,6,0,0">
                  <Button x:Name="btnTaskCreate" Content="Aufgabe anlegen / ändern"/>
                  <Button x:Name="btnTaskRemove" Content="Aufgabe entfernen"/>
                  <Button x:Name="btnUpdateAll" Content="Jetzt alle VMs aktualisieren"/>
                  <Button x:Name="btnOpenLogs" Content="Update-Logs öffnen"/>
                </WrapPanel>
              </StackPanel>
            </GroupBox>
            <GroupBox Header="VM registrieren / bearbeiten (z. B. manuell installierte VMs)">
              <WrapPanel>
                <Label Content="VM:"/><ComboBox x:Name="cmbRegVm" Width="170"/>
                <Label Content="  Distribution:"/><ComboBox x:Name="cmbRegDistro" Width="230"/>
                <Label Content="  Benutzer:"/><TextBox x:Name="txtRegUser" Width="110"/>
                <Label Content="  Hostname:"/><TextBox x:Name="txtRegHost" Width="110"/>
                <Button x:Name="btnRegSave" Content="Speichern" Margin="10,0,8,0"/>
                <Button x:Name="btnKeyPush" Content="SSH-Schlüssel erzeugen + übertragen"/>
              </WrapPanel>
            </GroupBox>
          </StackPanel>
          <WrapPanel DockPanel.Dock="Top" Margin="0,0,0,6">
            <Button x:Name="btnVmRefresh" Content="Liste aktualisieren"/>
            <Button x:Name="btnVmStart" Content="Starten"/>
            <Button x:Name="btnVmStop" Content="Herunterfahren"/>
            <Button x:Name="btnVmConsole" Content="Hyper-V-Konsole"/>
            <Button x:Name="btnVmSsh" Content="SSH-Login (Admin-Terminal)" FontWeight="SemiBold"/>
            <Button x:Name="btnVmRdp" Content="Desktop öffnen (RDP)" FontWeight="SemiBold"/>
            <CheckBox x:Name="chkRdpFull" Content="Vollbild" VerticalAlignment="Center" Margin="0,0,10,0"/>
            <Button x:Name="btnVmRdpSetup" Content="RDP einrichten"/>
            <Button x:Name="btnVmIp" Content="IP ermitteln"/>
            <Button x:Name="btnVmUpdate" Content="Jetzt updaten"/>
            <Button x:Name="btnVmAutoUpd" Content="Auto-Updates in VM einrichten"/>
            <Button x:Name="btnVmHostKey" Content="Host-Key zurücksetzen"/>
            <Button x:Name="btnVmUnreg" Content="Aus Tool-Liste entfernen"/>
          </WrapPanel>
          <DataGrid x:Name="dgVms" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Single" HeadersVisibility="Column" Background="White" AlternatingRowBackground="#F7F9FB">
            <DataGrid.Columns>
              <DataGridTextColumn Header="VM" Binding="{Binding Name}" Width="160"/>
              <DataGridTextColumn Header="Zustand" Binding="{Binding State}" Width="90"/>
              <DataGridTextColumn Header="Distribution" Binding="{Binding Distro}" Width="220"/>
              <DataGridTextColumn Header="Benutzer" Binding="{Binding User}" Width="100"/>
              <DataGridTextColumn Header="IP" Binding="{Binding Ip}" Width="120"/>
              <DataGridTextColumn Header="SSH-Schlüssel" Binding="{Binding Key}" Width="100"/>
              <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="*"/>
            </DataGrid.Columns>
          </DataGrid>
        </DockPanel>
      </TabItem>

      <!-- ===================== PAKETE ===================== -->
      <TabItem Header="  4. Pakete (Must bis Nice-to-have)  ">
        <DockPanel Margin="10">
          <StackPanel DockPanel.Dock="Top">
            <WrapPanel>
              <Label Content="VM:"/><ComboBox x:Name="cmbPkgVm" Width="220"/>
              <Button x:Name="btnPkgStatus" Content="Installierte Pakete abfragen" Margin="10,0,8,0"/>
              <Button x:Name="btnPkgMust" Content="Alle 'Muss' auswählen"/>
              <Button x:Name="btnPkgRec" Content="+ 'Empfohlen' auswählen"/>
              <Button x:Name="btnPkgApply" Content="Änderungen anwenden" FontWeight="SemiBold"/>
            </WrapPanel>
            <TextBlock x:Name="txtPkgInfo" TextWrapping="Wrap" Foreground="#444" Margin="0,2,0,6"
              Text="Haken setzen = installieren, Haken entfernen bei installiertem Paket = deinstallieren. Installiert wird immer die aktuellste Version aus den offiziellen Paketquellen der Distribution."/>
          </StackPanel>
          <DataGrid x:Name="dgPkgs" AutoGenerateColumns="False" CanUserAddRows="False" IsReadOnly="True" HeadersVisibility="Column" Background="White" AlternatingRowBackground="#F7F9FB">
            <DataGrid.Columns>
              <DataGridTemplateColumn Header="Gewünscht" Width="80">
                <DataGridTemplateColumn.CellTemplate>
                  <DataTemplate>
                    <CheckBox IsChecked="{Binding Selected, UpdateSourceTrigger=PropertyChanged, Mode=TwoWay}" IsEnabled="{Binding Available}" HorizontalAlignment="Center"/>
                  </DataTemplate>
                </DataGridTemplateColumn.CellTemplate>
              </DataGridTemplateColumn>
              <DataGridTextColumn Header="Kategorie" Binding="{Binding Category}" Width="120" IsReadOnly="True"/>
              <DataGridTextColumn Header="Paket" Binding="{Binding Name}" Width="200" IsReadOnly="True"/>
              <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="130" IsReadOnly="True"/>
              <DataGridTextColumn Header="Was macht es?" Binding="{Binding Description}" Width="*" IsReadOnly="True">
                <DataGridTextColumn.ElementStyle><Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style></DataGridTextColumn.ElementStyle>
              </DataGridTextColumn>
              <DataGridTextColumn Header="Paketname" Binding="{Binding PkgName}" Width="190" IsReadOnly="True"/>
            </DataGrid.Columns>
          </DataGrid>
        </DockPanel>
      </TabItem>

      <!-- ===================== SSH-BEFEHLE ===================== -->
      <TabItem Header="  5. SSH-Befehle  ">
        <DockPanel Margin="10">
          <WrapPanel DockPanel.Dock="Top" Margin="0,0,0,6">
            <Label Content="Suchen:"/><TextBox x:Name="txtCmdSearch" Width="280"/>
            <Label Content="  Kategorie:"/><ComboBox x:Name="cmbCmdCat" Width="220"/>
            <Button x:Name="btnCmdCopy" Content="Befehl kopieren" Margin="10,0,8,0"/>
          </WrapPanel>
          <DataGrid x:Name="dgCmds" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Single" HeadersVisibility="Column" Background="White" AlternatingRowBackground="#F7F9FB">
            <DataGrid.Columns>
              <DataGridTextColumn Header="Kategorie" Binding="{Binding Category}" Width="150"/>
              <DataGridTextColumn Header="Befehl" Binding="{Binding Command}" Width="300">
                <DataGridTextColumn.ElementStyle><Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="FontFamily" Value="Consolas"/></Style></DataGridTextColumn.ElementStyle>
              </DataGridTextColumn>
              <DataGridTextColumn Header="Was macht er?" Binding="{Binding Description}" Width="*">
                <DataGridTextColumn.ElementStyle><Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style></DataGridTextColumn.ElementStyle>
              </DataGridTextColumn>
              <DataGridTextColumn Header="Sinnvolle Parameter / Beispiele" Binding="{Binding Parameters}" Width="*">
                <DataGridTextColumn.ElementStyle><Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/></Style></DataGridTextColumn.ElementStyle>
              </DataGridTextColumn>
            </DataGrid.Columns>
          </DataGrid>
        </DockPanel>
      </TabItem>

      <!-- ===================== HILFE ===================== -->
      <TabItem Header="  ? Hilfe  ">
        <Grid Margin="10">
          <Grid.ColumnDefinitions><ColumnDefinition Width="280"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <DockPanel Grid.Column="0" Margin="0,0,10,0">
            <TextBlock DockPanel.Dock="Top" Text="Kapitel" FontWeight="SemiBold" Margin="0,0,0,4"/>
            <Button DockPanel.Dock="Bottom" x:Name="btnLicense2" Content="Lizenz und Haftungsausschluss" Margin="0,6,0,0"/>
            <Button DockPanel.Dock="Bottom" x:Name="btnPdf2" Content="Anleitung als PDF öffnen" Margin="0,8,0,0"/>
            <ListBox x:Name="lstHelp"/>
          </DockPanel>
          <Border Grid.Column="1" Background="White" BorderBrush="#CCD" BorderThickness="1">
            <FlowDocumentScrollViewer x:Name="docHelp" VerticalScrollBarVisibility="Auto" IsToolBarVisible="False"/>
          </Border>
        </Grid>
      </TabItem>
    </TabControl>
  </DockPanel>
</Window>
'@

$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
$xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object {
    $n = $_.Attributes | Where-Object LocalName -eq 'Name' | Select-Object -ExpandProperty Value
    $ui[$n] = $win.FindName($n)
}

# ---------------------------------------------------------------------
#  Hilfsfunktionen
# ---------------------------------------------------------------------
$script:Actions = @{}
function New-Brush([string]$hex) { return (New-Object Windows.Media.BrushConverter).ConvertFromString($hex) }
function Set-Status([string]$t) { $ui.txtStatus.Text = $t; $win.Dispatcher.Invoke([action]{}, 'Render') }
function Show-Info([string]$t, [string]$title = 'Hyper-V Linux-Installer') { [void][Windows.MessageBox]::Show($win, $t, $title, 'OK', 'Information') }
function Show-Warn([string]$t) { [void][Windows.MessageBox]::Show($win, $t, 'Hinweis', 'OK', 'Warning') }
function Confirm-Ui([string]$t) { return ([Windows.MessageBox]::Show($win, $t, 'Bitte bestätigen', 'YesNo', 'Question') -eq 'Yes') }

function Invoke-UiAction([string]$name) {
    try {
        $win.Cursor = [Windows.Input.Cursors]::Wait
        & $script:Actions[$name]
    } catch {
        Set-Status 'Fehler.'
        [void][Windows.MessageBox]::Show($win, $_.Exception.Message, 'Fehler', 'OK', 'Error')
    } finally {
        $win.Cursor = $null
    }
}
function On-Click([string]$name, [scriptblock]$action) {
    $script:Actions[$name] = $action
    $ui[$name].Add_Click({ Invoke-UiAction $this.Name })
}

function Start-HvlConsoleScript([string]$Body, [string]$Title) {
    $mod = Join-Path $PSScriptRoot 'lib\HvLinux.psm1'
    $content = "`$Host.UI.RawUI.WindowTitle = '$Title'`r`nImport-Module '$mod' -Force`r`ntry {`r`n$Body`r`n} catch { Write-Host `$_.Exception.Message -ForegroundColor Red }`r`nRead-Host 'Enter zum Schliessen' | Out-Null`r`n"
    $tmp = Join-Path $script:Paths.Jobs ("console-{0}.ps1" -f ([guid]::NewGuid().ToString('N').Substring(0,8)))
    [IO.File]::WriteAllText($tmp, $content, (New-Object Text.UTF8Encoding($true)))
    Start-Process powershell.exe -ArgumentList "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$tmp`""
}

function Get-SelectedDistro {
    $it = $ui.lstDistros.SelectedItem
    if (-not $it -or -not $it.Tag) { return $null }
    return (Get-HvlDistro $it.Tag)
}

function Get-SelectedVmRow { return $ui.dgVms.SelectedItem }

function Get-VmContext {
    <# Liefert Registereintrag + IP der markierten VM #>
    param([switch]$NeedIp)
    $row = Get-SelectedVmRow
    if (-not $row) { throw 'Bitte zuerst eine VM in der Liste markieren.' }
    $e = Get-HvlRegistryEntry $row.Name
    if (-not $e) { throw "Die VM '$($row.Name)' ist nicht im Tool registriert. Bitte unten unter 'VM registrieren' Distribution und Benutzer angeben." }
    $ip = $null
    if ($NeedIp) {
        $vm = Get-VM -Name $row.Name
        if ($vm.State -ne 'Running') { throw "Die VM '$($row.Name)' läuft nicht. Bitte zuerst starten." }
        Set-Status "Ermittle IP-Adresse von $($row.Name) ..."
        $ip = Get-HvlVmIp -VmName $e.Name -Hostname $e.Hostname
        if (-not $ip -and $e.Ip) { $ip = $e.Ip }
        if (-not $ip) { throw 'Keine IP-Adresse gefunden. Läuft die VM vollständig und sind die Hyper-V-Gastdienste installiert?' }
        if ($ip -ne $e.Ip) { $e | Add-Member -NotePropertyName Ip -NotePropertyValue $ip -Force; Set-HvlRegistryEntry $e }
        Set-Status "$($e.Name): $ip"
    }
    return [pscustomobject]@{ Entry = $e; Ip = $ip }
}

# ---------------------------------------------------------------------
#  Tab 1: System
# ---------------------------------------------------------------------
function Update-SysInfo {
    Set-Status 'Prüfe System ...'
    $i = Get-HvlHostInfo
    $script:HostInfo = $i
    $lines = @(
        "Betriebssystem : $($i.Caption) (Build $($i.Build), $($i.Edition))"
        "Hyper-V        : $($i.HyperV)$(if ($i.HyperV -eq 'Installiert' -and -not $i.HyperVTools) { ' - Verwaltungstools fehlen!' })"
        "Hypervisor     : $(if ($i.HypervisorPresent) { 'aktiv' } else { 'nicht aktiv' })   Virtualisierung im BIOS: $(if ($i.VirtFirmware -or $i.HypervisorPresent) { 'ja' } else { 'NEIN - bitte im BIOS/UEFI aktivieren (Intel VT-x / AMD-V)' })"
        "CPU / RAM      : $($i.LogicalCpus) logische Prozessoren, $($i.RamGB) GB RAM"
        "OpenSSH-Client : $(if ($i.SshClient) { 'vorhanden' } else { 'fehlt - bitte installieren' })"
        "Tool-Ordner    : $($script:Paths.Root)"
    )
    if ($i.Hint) { $lines += "Hinweis        : $($i.Hint)" }
    $ui.txtSysInfo.Text = $lines -join "`n"
    $ui.btnEnableHv.IsEnabled = ($i.HyperV -ne 'Installiert' -and $i.Supported)
    $ui.btnInstallSshClient.IsEnabled = -not $i.SshClient

    $ui.cmbCpu.Items.Clear()
    1..[Math]::Max(1, $i.LogicalCpus) | ForEach-Object { [void]$ui.cmbCpu.Items.Add($_) }
    Update-Switches
    Set-Status 'Bereit.'
}

function Update-Switches {
    $sw = Get-HvlSwitches
    $ui.cmbSwitch.Items.Clear()
    foreach ($s in $sw) { [void]$ui.cmbSwitch.Items.Add($s.Name) }
    if ($ui.cmbSwitch.Items.Count) {
        $saved = (Get-HvlSettings).Switch
        if ($saved -and $ui.cmbSwitch.Items.Contains($saved)) { $ui.cmbSwitch.SelectedItem = $saved } else { $ui.cmbSwitch.SelectedIndex = 0 }
    }
    $ui.txtSwitches.Text = if ($sw) { ($sw | ForEach-Object { "{0,-28} {1}" -f $_.Name, $_.SwitchType }) -join "`n" } else { 'Keine virtuellen Switches vorhanden (oder Hyper-V noch nicht aktiv).' }
    $ui.cmbNics.Items.Clear()
    Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object Status -eq 'Up' | ForEach-Object { [void]$ui.cmbNics.Items.Add($_.Name) }
    if ($ui.cmbNics.Items.Count) { $ui.cmbNics.SelectedIndex = 0 }
}

On-Click 'btnSysRefresh' { Update-SysInfo }
On-Click 'btnEnableHv' {
    if (-not (Confirm-Ui 'Hyper-V jetzt aktivieren/installieren? Danach ist ein Neustart von Windows nötig.')) { return }
    Set-Status 'Aktiviere Hyper-V (das kann einige Minuten dauern) ...'
    $r = Enable-HvlHyperV
    if ($r.RestartNeeded) {
        if (Confirm-Ui 'Hyper-V wurde aktiviert. Jetzt neu starten? (Danach das Tool erneut öffnen.)') { Restart-Computer -Force }
    } else { Show-Info 'Hyper-V ist installiert.' }
    Update-SysInfo
}
On-Click 'btnInstallSshClient' { Set-Status 'Installiere OpenSSH-Client ...'; Install-HvlOpenSshClient; Update-SysInfo; Show-Info 'OpenSSH-Client installiert. Ggf. das Tool neu starten.' }
On-Click 'btnHvManager' { Start-Process virtmgmt.msc }
On-Click 'btnOpenFolder' { Start-Process explorer.exe $script:Paths.Root }
On-Click 'btnNewSwitch' {
    $nic = $ui.cmbNics.SelectedItem; $name = $ui.txtNewSwitch.Text.Trim()
    if (-not $nic -or -not $name) { throw 'Bitte Netzwerkkarte und Namen angeben.' }
    if (-not (Confirm-Ui "Externen Switch '$name' an '$nic' anlegen? Die Netzwerkverbindung des PCs ist dabei kurz unterbrochen.")) { return }
    Set-Status 'Lege Switch an ...'
    New-HvlExternalSwitch -Name $name -AdapterName $nic
    Update-Switches
    Show-Info "Switch '$name' wurde angelegt."
}

# ---------------------------------------------------------------------
#  Tab 2: Neue VM
# ---------------------------------------------------------------------
$script:CustomIso = $null
$lastGroup = ''
foreach ($d in Get-HvlDistros) {
    if ($d.group -ne $lastGroup) {
        $h = New-Object Windows.Controls.ListBoxItem
        $h.Content = $d.group; $h.IsEnabled = $false; $h.FontWeight = [Windows.FontWeights]::Bold; $h.Foreground = (New-Brush '#1F3A5F'); $h.Margin = (New-Object Windows.Thickness(0,6,0,0))
        [void]$ui.lstDistros.Items.Add($h); $lastGroup = $d.group
    }
    $it = New-Object Windows.Controls.ListBoxItem
    $badge = if ($d.installer -eq 'manual') { '   (manuell)' } else { '' }
    $it.Content = "   $($d.name)$badge"; $it.Tag = $d.id
    [void]$ui.lstDistros.Items.Add($it)
}
'1024','2048','4096','6144','8192','12288','16384' | ForEach-Object { [void]$ui.cmbRam.Items.Add($_) }
'20','32','40','48','64','80','100','128','200' | ForEach-Object { [void]$ui.cmbDisk.Items.Add($_) }
'de_DE.UTF-8','de_AT.UTF-8','de_CH.UTF-8','en_US.UTF-8','en_GB.UTF-8' | ForEach-Object { [void]$ui.cmbLocale.Items.Add($_) }
'de','ch','us','gb','fr' | ForEach-Object { [void]$ui.cmbKeyboard.Items.Add($_) }
'Europe/Berlin','Europe/Vienna','Europe/Zurich','UTC' | ForEach-Object { [void]$ui.cmbTimezone.Items.Add($_) }
$settings = Get-HvlSettings
$ui.cmbLocale.SelectedItem   = if ($settings.Locale)   { $settings.Locale }   else { 'de_DE.UTF-8' }
$ui.cmbKeyboard.SelectedItem = if ($settings.Keyboard) { $settings.Keyboard } else { 'de' }
$ui.cmbTimezone.SelectedItem = if ($settings.Timezone) { $settings.Timezone } else { 'Europe/Berlin' }
if ($settings.User) { $ui.txtUser.Text = $settings.User }
if ($settings.VmPath) { $ui.txtVmPath.Text = $settings.VmPath }
elseif (Get-Command Get-VMHost -ErrorAction SilentlyContinue) { try { $ui.txtVmPath.Text = (Get-VMHost).VirtualMachinePath } catch { } }

function Update-IsoLabel($st) {
    $ui.txtIsoStatus.Text = "Status: $($st.Status). $($st.Message)"
    $hex = switch ($st.Status) { { $_ -in 'Aktuell','Vorhanden','Ungeprueft' } { '#2E7D32' } { $_ -in 'Fehlt','Fehler' } { '#B71C1C' } default { '#8A6D00' } }
    $ui.txtIsoStatus.Foreground = New-Brush $hex
}

$ui.lstDistros.Add_SelectionChanged({
    $d = Get-SelectedDistro
    if (-not $d) { return }
    $mode = if ($d.installer -eq 'manual') { 'Manuelle Installation in der Hyper-V-Konsole.' } else { 'Vollautomatische Installation.' }
    $ui.txtDistroDesc.Text = "$($d.name)`n`n$($d.description)`n`n$mode"
    $ui.cmbRam.Text = [string]$d.ramMB
    $cpu = [Math]::Min([int]$d.cpu, [Math]::Max(1, $script:HostInfo.LogicalCpus))
    $ui.cmbCpu.SelectedItem = $cpu
    $ui.cmbDisk.Text = [string]$d.diskGB
    $ui.chkSecureBoot.IsChecked = [bool]$d.secureBoot
    $base = ($d.id -replace '[^a-z0-9]', '')
    $n = 1; while ((Get-Command Get-VM -ErrorAction SilentlyContinue) -and (Get-VM -Name ("$base-{0:D2}" -f $n) -ErrorAction SilentlyContinue)) { $n++ }
    $ui.txtVmName.Text = "$base-{0:D2}" -f $n
    $ui.txtHostname.Text = ("$base{0:D2}" -f $n).ToLower()
    $auto = ($d.installer -ne 'manual')
    foreach ($c in 'chkSshKey','chkNoPwSudo','chkAutoUpd','chkOpenSsh','chkSsh','chkRdp') { $ui[$c].IsEnabled = $auto }
    $ui.chkRdp.IsChecked = ($auto -and $d.desktop -ne 'none')
    $ui.txtUser.IsEnabled = $auto; $ui.pwd1.IsEnabled = $auto; $ui.pwd2.IsEnabled = $auto
    $script:CustomIso = $null; $ui.txtCustomIso.Text = ''
    Update-IsoLabel (Get-HvlIsoStatus $d)
})

On-Click 'btnIsoCheck' {
    $d = Get-SelectedDistro; if (-not $d) { throw 'Bitte zuerst eine Distribution wählen.' }
    Set-Status "Prüfe neueste Version von $($d.name) ..."
    Update-IsoLabel (Get-HvlIsoStatus $d -Online)
    Set-Status 'Bereit.'
}
On-Click 'btnIsoDownload' {
    $d = Get-SelectedDistro; if (-not $d) { throw 'Bitte zuerst eine Distribution wählen.' }
    Start-HvlConsoleScript -Title "Download $($d.name)" -Body "Save-HvlIso (Resolve-HvlIso '$($d.iso)') | Out-Null"
    Set-Status 'Download läuft im separaten Fenster. Danach "Online prüfen" klicken.'
}
On-Click 'btnIsoCustom' {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = 'ISO-Dateien (*.iso)|*.iso'; $dlg.InitialDirectory = $script:Paths.Iso
    if ($dlg.ShowDialog($win)) { $script:CustomIso = $dlg.FileName; $ui.txtCustomIso.Text = "Verwendet wird: $($dlg.FileName)" }
}
On-Click 'btnIsoClear' { $script:CustomIso = $null; $ui.txtCustomIso.Text = '' }
On-Click 'btnVmPath' {
    $f = New-Object System.Windows.Forms.FolderBrowserDialog
    $f.SelectedPath = $ui.txtVmPath.Text
    if ($f.ShowDialog() -eq 'OK') { $ui.txtVmPath.Text = $f.SelectedPath }
}

On-Click 'btnCreate' {
    if (-not (Test-HvlHyperVReady)) { throw 'Hyper-V ist nicht installiert oder noch nicht aktiv. Bitte im Reiter "System" aktivieren und neu starten.' }
    if (-not (Get-Command ssh.exe -ErrorAction SilentlyContinue)) { throw 'Der OpenSSH-Client fehlt. Bitte im Reiter "System" installieren.' }
    $d = Get-SelectedDistro; if (-not $d) { throw 'Bitte eine Distribution wählen.' }
    $auto = ($d.installer -ne 'manual')
    $vmName = $ui.txtVmName.Text.Trim(); $hostName = $ui.txtHostname.Text.Trim().ToLower(); $user = $ui.txtUser.Text.Trim()
    $errors = @()
    if ($vmName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$') { $errors += 'VM-Name: nur Buchstaben, Ziffern, Punkt, Minus, Unterstrich.' }
    elseif (Get-VM -Name $vmName -ErrorAction SilentlyContinue) { $errors += "Eine VM '$vmName' existiert bereits." }
    if ($hostName -notmatch '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$') { $errors += 'Hostname: nur Kleinbuchstaben, Ziffern und Minus.' }
    $ram = 0; if (-not [int]::TryParse($ui.cmbRam.Text, [ref]$ram) -or $ram -lt 1024) { $errors += 'Arbeitsspeicher: mindestens 1024 MB.' }
    $disk = 0; if (-not [int]::TryParse($ui.cmbDisk.Text, [ref]$disk) -or $disk -lt 20) { $errors += 'Festplatte: mindestens 20 GB.' }
    $bw = 0; if (-not [int]::TryParse($ui.txtBootWait.Text, [ref]$bw) -or $bw -lt 3) { $errors += 'Boot-Wartezeit: Zahl ab 3.' }
    if (-not $ui.cmbSwitch.SelectedItem) { $errors += 'Bitte einen virtuellen Switch wählen (ggf. im Reiter "System" anlegen).' }
    if (-not $ui.cmbCpu.SelectedItem) { $errors += 'Bitte Anzahl Prozessoren wählen.' }
    if ($auto) {
        $reserved = 'root','admin','daemon','bin','sys','sync','games','man','lp','mail','news','uucp','proxy','www-data','backup','list','irc','nobody','sudo','wheel','adm','users','ubuntu','debian','kali','test'
        if ($user -notmatch '^[a-z_][a-z0-9_-]{0,31}$') { $errors += 'Benutzername: mit Kleinbuchstaben beginnen, nur a-z, 0-9, - und _.' }
        elseif ($reserved -contains $user) { $errors += "Der Benutzername '$user' ist reserviert." }
        if (-not $ui.pwd1.Password) { $errors += 'Bitte ein Passwort eingeben.' }
        elseif ($ui.pwd1.Password -ne $ui.pwd2.Password) { $errors += 'Die Passwörter stimmen nicht überein.' }
        if ($ui.chkSshKey.IsChecked -and -not $ui.chkSsh.IsChecked) { $errors += 'Für den SSH-Schlüssel muss der SSH-Server installiert werden.' }
    }
    if ($errors) { throw ("Bitte korrigieren:`n`n- " + ($errors -join "`n- ")) }
    if ($auto -and $ui.pwd1.Password.Length -lt 8 -and -not (Confirm-Ui 'Das Passwort ist kürzer als 8 Zeichen. Trotzdem fortfahren?')) { return }
    if ($ram * 1MB -gt (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB -and -not (Confirm-Ui 'Der Host hat aktuell weniger freien Arbeitsspeicher als die VM bekommen soll. Trotzdem fortfahren?')) { return }

    $job = [ordered]@{
        DistroId = $d.id; DistroName = $d.name; VmName = $vmName; Hostname = $hostName
        User = $user; PasswordHash = $(if ($auto) { Get-HvlPasswordHash $ui.pwd1.Password } else { $null })
        Locale = [string]$ui.cmbLocale.SelectedItem; Keyboard = [string]$ui.cmbKeyboard.SelectedItem; Timezone = [string]$ui.cmbTimezone.SelectedItem
        RamMB = $ram; Cpu = [int]$ui.cmbCpu.SelectedItem; DiskGB = $disk; DynamicMemory = [bool]$ui.chkDynMem.IsChecked
        Switch = [string]$ui.cmbSwitch.SelectedItem; VmPath = $ui.txtVmPath.Text.Trim()
        SecureBoot = [bool]$ui.chkSecureBoot.IsChecked; DisableAutoCheckpoints = [bool]$ui.chkNoAutoCp.IsChecked
        InstallSsh = [bool]$ui.chkSsh.IsChecked; UseSshKey = ($auto -and [bool]$ui.chkSshKey.IsChecked)
        NoPasswdSudo = [bool]$ui.chkNoPwSudo.IsChecked; AutoUpdates = [bool]$ui.chkAutoUpd.IsChecked
        InstallRdp = ($auto -and [bool]$ui.chkRdp.IsChecked)
        OpenConsole = [bool]$ui.chkConsole.IsChecked; OpenSshWhenDone = [bool]$ui.chkOpenSsh.IsChecked
        BootWait = $bw; CustomIso = $script:CustomIso; IsoVersion = $null
    }
    $ui.pwd1.Clear(); $ui.pwd2.Clear()
    $jobFile = Join-Path $script:Paths.Jobs ("job-{0}.json" -f $vmName)
    Write-HvlJson $jobFile $job

    $s = Get-HvlSettings
    foreach ($k in 'Locale','Keyboard','Timezone','User','Switch','VmPath') { $s | Add-Member -NotePropertyName $k -NotePropertyValue $job[$k] -Force }
    Save-HvlSettings $s

    Start-Process powershell.exe -ArgumentList "-NoExit -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'lib\Worker.ps1')`" -JobFile `"$jobFile`""
    Set-Status "Installation von '$vmName' gestartet (separates Fenster)."
    Show-Info "Die Installation von '$vmName' läuft jetzt in einem eigenen Fenster.`n`nAutomatische Installationen dauern je nach Distribution 10-60 Minuten. Fertige VMs erscheinen im Reiter 'VMs, SSH & Updates'."
}

# ---------------------------------------------------------------------
#  Tab 3: VMs
# ---------------------------------------------------------------------
function Update-VmList {
    $rows = New-Object Collections.ObjectModel.ObservableCollection[HvlVmRow]
    $reg = Get-HvlRegistry
    $vms = if (Get-Command Get-VM -ErrorAction SilentlyContinue) { @(Get-VM) } else { @() }
    foreach ($vm in ($vms | Sort-Object Name)) {
        $e = $reg | Where-Object Name -eq $vm.Name | Select-Object -First 1
        $r = New-Object HvlVmRow
        $r.Name = $vm.Name; $r.State = [string]$vm.State
        if ($e) {
            $r.Distro = $e.Distro; $r.User = $e.User; $r.Ip = $e.Ip; $r.Status = $e.Status
            $r.Key = if ($e.KeyPath -and (Test-Path $e.KeyPath)) { 'ja' } else { 'nein' }
        } else { $r.Distro = '(nicht registriert)'; $r.Status = '' ; $r.Key = '' }
        $live = ($vm.NetworkAdapters | Select-Object -First 1).IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1
        if ($live) { $r.Ip = $live }
        $rows.Add($r)
    }
    $ui.dgVms.ItemsSource = $rows
    $ui.cmbRegVm.Items.Clear(); $ui.cmbPkgVm.Items.Clear()
    foreach ($vm in ($vms | Sort-Object Name)) { [void]$ui.cmbRegVm.Items.Add($vm.Name) }
    foreach ($e in ($reg | Sort-Object Name)) { if ($e.User -and ($vms | Where-Object Name -eq $e.Name)) { [void]$ui.cmbPkgVm.Items.Add($e.Name) } }
    Update-TaskStatus
}

function Update-TaskStatus {
    $t = Get-HvlUpdateTask
    if ($t) {
        $info = Get-ScheduledTaskInfo -TaskName $t.TaskName -ErrorAction SilentlyContinue
        $ui.txtTaskStatus.Text = "Aufgabe aktiv. Nächster Lauf: $($info.NextRunTime)   Letzter Lauf: $(if ($info.LastRunTime -and $info.LastRunTime.Year -gt 2000) { $info.LastRunTime } else { '-' })"
    } else { $ui.txtTaskStatus.Text = 'Keine automatische Update-Aufgabe eingerichtet.' }
}

On-Click 'btnVmRefresh' { Update-VmList; Set-Status 'VM-Liste aktualisiert.' }
On-Click 'btnVmStart'   { $r = Get-SelectedVmRow; if (-not $r) { throw 'Bitte eine VM markieren.' }; Start-VM -Name $r.Name; Start-Sleep 1; Update-VmList; Set-Status "$($r.Name) gestartet." }
On-Click 'btnVmStop'    { $r = Get-SelectedVmRow; if (-not $r) { throw 'Bitte eine VM markieren.' }; if (Confirm-Ui "'$($r.Name)' herunterfahren?") { Stop-VM -Name $r.Name -Force; Update-VmList } }
On-Click 'btnVmConsole' { $r = Get-SelectedVmRow; if (-not $r) { throw 'Bitte eine VM markieren.' }; Start-Process vmconnect.exe -ArgumentList "localhost `"$($r.Name)`"" }
On-Click 'btnVmIp'      { $c = Get-VmContext -NeedIp; Update-VmList; Show-Info "$($c.Entry.Name): $($c.Ip)" }
On-Click 'btnVmSsh'     { $c = Get-VmContext -NeedIp; Open-HvlTerminal -Entry $c.Entry -Ip $c.Ip; Set-Status "SSH-Terminal für $($c.Entry.Name) geöffnet." }
On-Click 'btnVmUpdate'  {
    $c = Get-VmContext -NeedIp
    Open-HvlTerminal -Entry $c.Entry -Ip $c.Ip -Script (Get-HvlUpdateScript $c.Entry.PkgFamily) -Title "Update $($c.Entry.Name)"
}
On-Click 'btnVmAutoUpd' {
    $c = Get-VmContext -NeedIp
    $d = Get-HvlDistro $c.Entry.DistroId
    if (-not $d) { $d = [pscustomobject]@{ pkgFamily = $c.Entry.PkgFamily } }
    $inner = Get-HvlAutoUpdateScript -Distro $d
    $remote = "sudo bash -s <<'HVLEOF'`n$inner`nHVLEOF`necho; echo '>>> Automatische Updates eingerichtet.'"
    Open-HvlTerminal -Entry $c.Entry -Ip $c.Ip -Script $remote -Title "Auto-Updates $($c.Entry.Name)"
}
function Start-RdpSetup($c) {
    $d = Get-HvlDistro $c.Entry.DistroId
    if ($d -and $d.desktop -eq 'none') {
        if (-not (Confirm-Ui "'$($c.Entry.Name)' hat keinen Desktop.`n`nFür den Remote-Desktop wird zusätzlich Xfce installiert (einige hundert MB). Fortfahren?")) { return }
    }
    $inner = Get-HvlRdpSetupScript
    $remote = "sudo bash -s <<'HVLEOF'`n$inner`nHVLEOF`necho; echo '>>> Fertig. Jetzt im Tool auf Desktop oeffnen (RDP) klicken.'"
    Open-HvlTerminal -Entry $c.Entry -Ip $c.Ip -Script $remote -Title "RDP einrichten $($c.Entry.Name)"
    Set-Status "Remote-Desktop wird in '$($c.Entry.Name)' eingerichtet (eigenes Fenster)."
}
On-Click 'btnVmRdpSetup' { $c = Get-VmContext -NeedIp; Start-RdpSetup $c }
On-Click 'btnVmRdp' {
    $c = Get-VmContext -NeedIp
    if (-not (Test-HvlTcp $c.Ip 3389 2500)) {
        if (Confirm-Ui "In '$($c.Entry.Name)' ist kein Remote-Desktop (xrdp) erreichbar.`n`nJetzt per SSH einrichten? Das dauert je nach Distribution 1-10 Minuten. Danach erneut auf 'Desktop öffnen (RDP)' klicken.") { Start-RdpSetup $c }
        return
    }
    $wa = [Windows.SystemParameters]::WorkArea
    $w = [int]([Math]::Floor($wa.Width * 0.9 / 8) * 8); $h = [int]($wa.Height * 0.9)
    if ($w -lt 1024) { $w = 1024 }; if ($h -lt 700) { $h = 700 }
    [void](Open-HvlRdp -Entry $c.Entry -Ip $c.Ip -FullScreen:([bool]$ui.chkRdpFull.IsChecked) -Width $w -Height $h)
    Set-Status "Remote-Desktop zu $($c.Entry.Name) ($($c.Ip)) geöffnet. Anmeldung mit Benutzer und Passwort der VM."
}
On-Click 'btnVmHostKey' { $c = Get-VmContext -NeedIp; Remove-HvlKnownHost $c.Ip; Show-Info "Gespeicherter Host-Key für $($c.Ip) wurde entfernt." }
On-Click 'btnVmUnreg'   {
    $r = Get-SelectedVmRow; if (-not $r) { throw 'Bitte eine VM markieren.' }
    if (Confirm-Ui "'$($r.Name)' aus der Tool-Liste entfernen? Die VM selbst bleibt unverändert in Hyper-V.") { Remove-HvlRegistryEntry $r.Name; Update-VmList }
}

# Registrierung
foreach ($d in Get-HvlDistros) { $i = New-Object Windows.Controls.ComboBoxItem; $i.Content = $d.name; $i.Tag = $d.id; [void]$ui.cmbRegDistro.Items.Add($i) }
$ui.dgVms.Add_SelectionChanged({
    $r = $ui.dgVms.SelectedItem; if (-not $r) { return }
    $ui.cmbRegVm.SelectedItem = $r.Name
    $e = Get-HvlRegistryEntry $r.Name
    if ($e) {
        $ui.txtRegUser.Text = $e.User; $ui.txtRegHost.Text = $e.Hostname
        foreach ($i in $ui.cmbRegDistro.Items) { if ($i.Tag -eq $e.DistroId) { $ui.cmbRegDistro.SelectedItem = $i } }
    } else { $ui.txtRegUser.Text = ''; $ui.txtRegHost.Text = '' }
})
On-Click 'btnRegSave' {
    $name = $ui.cmbRegVm.SelectedItem; $di = $ui.cmbRegDistro.SelectedItem; $user = $ui.txtRegUser.Text.Trim()
    if (-not $name -or -not $di -or -not $user) { throw 'Bitte VM, Distribution und Benutzer angeben.' }
    $d = Get-HvlDistro $di.Tag
    $old = Get-HvlRegistryEntry $name
    $key = Join-Path (Join-Path $script:Paths.Keys $name) 'id_ed25519'
    $entry = [ordered]@{
        Name = $name; DistroId = $d.id; Distro = $d.name; PkgFamily = $d.pkgFamily; PkgFlavor = $d.pkgFlavor
        User = $user; Hostname = $ui.txtRegHost.Text.Trim(); KeyPath = $(if (Test-Path $key) { $key } else { $null })
        Ip = $(if ($old) { $old.Ip } else { $null }); Created = $(if ($old) { $old.Created } else { Get-Date -Format s }); Status = 'Registriert'
    }
    Set-HvlRegistryEntry $entry
    Update-VmList
    Set-Status "'$name' gespeichert."
}
On-Click 'btnKeyPush' {
    $c = Get-VmContext -NeedIp
    $k = New-HvlSshKey -VmName $c.Entry.Name
    $c.Entry | Add-Member -NotePropertyName KeyPath -NotePropertyValue $k.PrivateKey -Force
    Set-HvlRegistryEntry $c.Entry
    $kh = $script:Paths.KnownHosts
    $body = @"
Write-Host 'Übertrage den öffentlichen Schlüssel. Bitte einmalig das Linux-Passwort von $($c.Entry.User) eingeben.' -ForegroundColor Cyan
Get-Content '$($k.PrivateKey).pub' | & ssh.exe -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$kh" '$($c.Entry.User)@$($c.Ip)' 'umask 077; mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys && echo Schluessel hinterlegt.'
"@
    Start-HvlConsoleScript -Title "Schlüssel übertragen: $($c.Entry.Name)" -Body $body
    Update-VmList
}

# Update-Aufgabe
$script:DayMap = [ordered]@{ 'Täglich'='Taeglich'; 'Montag'='Monday'; 'Dienstag'='Tuesday'; 'Mittwoch'='Wednesday'; 'Donnerstag'='Thursday'; 'Freitag'='Friday'; 'Samstag'='Saturday'; 'Sonntag'='Sunday' }
$script:DayMap.Keys | ForEach-Object { [void]$ui.cmbTaskDay.Items.Add($_) }
$ui.cmbTaskDay.SelectedItem = 'Sonntag'
On-Click 'btnTaskCreate' {
    $time = $ui.txtTaskTime.Text.Trim()
    if ($time -notmatch '^\d{1,2}:\d{2}$') { throw 'Uhrzeit bitte im Format HH:MM angeben.' }
    Register-HvlUpdateTask -Day $script:DayMap[[string]$ui.cmbTaskDay.SelectedItem] -Time $time -StartStopped:([bool]$ui.chkTaskStart.IsChecked)
    Update-TaskStatus
    Show-Info "Aufgabe angelegt. Sie aktualisiert alle registrierten VMs mit SSH-Schlüssel.`n`nVoraussetzung: 'sudo ohne Passwort' in der VM (bei neuen VMs standardmäßig aktiv). Logs: $($script:Paths.Logs)"
}
On-Click 'btnTaskRemove' { Unregister-HvlUpdateTask; Update-TaskStatus; Set-Status 'Update-Aufgabe entfernt.' }
On-Click 'btnUpdateAll' {
    Start-Process powershell.exe -ArgumentList "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'lib\Update-LinuxVMs.ps1')`" -Interactive$(if ($ui.chkTaskStart.IsChecked) { ' -StartStopped' })"
}
On-Click 'btnOpenLogs' { Start-Process explorer.exe $script:Paths.Logs }

# ---------------------------------------------------------------------
#  Tab 4: Pakete
# ---------------------------------------------------------------------
$script:PkgCatalog = Get-HvlPackages
function Update-PkgGrid {
    $name = $ui.cmbPkgVm.SelectedItem
    $rows = New-Object Collections.ObjectModel.ObservableCollection[HvlPkgRow]
    $e = if ($name) { Get-HvlRegistryEntry $name } else { $null }
    foreach ($p in $script:PkgCatalog) {
        $r = New-Object HvlPkgRow
        $r.Id = $p.id; $r.Category = $p.category; $r.Name = $p.name; $r.Description = $p.desc
        if ($e) {
            $r.PkgName = Get-HvlPkgName $p $e.PkgFamily $e.PkgFlavor
            $r.Available = [bool]$r.PkgName
            $r.Status = if ($r.Available) { '? (abfragen)' } else { 'nicht verfügbar' }
        } else { $r.Available = $false; $r.Status = '' }
        $rows.Add($r)
    }
    $ui.dgPkgs.ItemsSource = $rows
}
$ui.cmbPkgVm.Add_SelectionChanged({ Update-PkgGrid })

function Get-PkgContext {
    $name = $ui.cmbPkgVm.SelectedItem
    if (-not $name) { throw 'Bitte oben eine VM wählen.' }
    $ui.dgVms.SelectedItem = ($ui.dgVms.ItemsSource | Where-Object Name -eq $name | Select-Object -First 1)
    return (Get-VmContext -NeedIp)
}

On-Click 'btnPkgStatus' {
    $c = Get-PkgContext
    if (-not $c.Entry.KeyPath) { throw 'Für die automatische Abfrage wird ein SSH-Schlüssel benötigt (Reiter 3: "SSH-Schlüssel erzeugen + übertragen").' }
    $map = @{}
    foreach ($r in $ui.dgPkgs.ItemsSource) { if ($r.Available) { $map[$r.Id] = $r.PkgName } }
    Set-Status 'Frage installierte Pakete ab ...'
    $res = Invoke-HvlSsh -Entry $c.Entry -Ip $c.Ip -Script (Get-HvlPkgStatusScript -IdToPkg $map -PkgFamily $c.Entry.PkgFamily) -TimeoutSec 60
    if ($res.ExitCode -ne 0 -and -not $res.Output) { throw "SSH-Abfrage fehlgeschlagen: $($res.Error)" }
    $state = @{}
    foreach ($l in ($res.Output -split "`n")) { if ($l.Trim() -match '^([\w-]+)=([01])$') { $state[$Matches[1]] = ($Matches[2] -eq '1') } }
    foreach ($r in $ui.dgPkgs.ItemsSource) {
        if ($state.ContainsKey($r.Id)) {
            $r.Installed = $state[$r.Id]; $r.Selected = $r.Installed
            $r.Status = if ($r.Installed) { 'installiert' } else { 'nicht installiert' }
        }
    }
    $ui.dgPkgs.Items.Refresh()
    Set-Status "Paketstatus von $($c.Entry.Name) abgefragt."
}
On-Click 'btnPkgMust' { foreach ($r in $ui.dgPkgs.ItemsSource) { if ($r.Available -and $r.Category -like '1*') { $r.Selected = $true } }; $ui.dgPkgs.Items.Refresh() }
On-Click 'btnPkgRec'  { foreach ($r in $ui.dgPkgs.ItemsSource) { if ($r.Available -and $r.Category -like '2*') { $r.Selected = $true } }; $ui.dgPkgs.Items.Refresh() }
On-Click 'btnPkgApply' {
    $rows = @($ui.dgPkgs.ItemsSource)
    $inst = @($rows | Where-Object { $_.Available -and $_.Selected -and -not $_.Installed })
    $rem  = @($rows | Where-Object { $_.Available -and -not $_.Selected -and $_.Installed })
    if (-not $inst -and -not $rem) { throw 'Keine Änderungen ausgewählt.' }
    $msg = ''
    if ($inst) { $msg += "Installieren:`n  " + (($inst | ForEach-Object Name) -join "`n  ") + "`n`n" }
    if ($rem)  { $msg += "Deinstallieren:`n  " + (($rem | ForEach-Object Name) -join "`n  ") + "`n`n" }
    if ($rem | Where-Object Id -eq 'openssh') { $msg += "ACHTUNG: Ohne OpenSSH-Server funktionieren die Fernfunktionen des Tools nicht mehr!`n`n" }
    if (-not (Confirm-Ui ($msg + 'Fortfahren? Die Ausführung läuft in einem Terminal-Fenster.'))) { return }
    $c = Get-PkgContext
    $instPkgs = @($script:PkgCatalog | Where-Object { $inst.Id -contains $_.id })
    $remPkgs  = @($script:PkgCatalog | Where-Object { $rem.Id -contains $_.id })
    Open-HvlTerminal -Entry $c.Entry -Ip $c.Ip -Script (Get-HvlPkgChangeScript -Entry $c.Entry -Install $instPkgs -Remove $remPkgs) -Title "Pakete $($c.Entry.Name)"
    Set-Status 'Paketänderungen laufen im Terminal. Danach "Installierte Pakete abfragen" klicken.'
}

# ---------------------------------------------------------------------
#  Tab 5: SSH-Befehle
# ---------------------------------------------------------------------
$script:Cmds = Get-HvlSshCommands
[void]$ui.cmbCmdCat.Items.Add('Alle')
$script:Cmds | ForEach-Object category | Select-Object -Unique | ForEach-Object { [void]$ui.cmbCmdCat.Items.Add($_) }
$ui.cmbCmdCat.SelectedIndex = 0
function Update-CmdGrid {
    $q = $ui.txtCmdSearch.Text.Trim(); $cat = [string]$ui.cmbCmdCat.SelectedItem
    $rows = New-Object Collections.ObjectModel.ObservableCollection[HvlCmdRow]
    foreach ($c in $script:Cmds) {
        if ($cat -and $cat -ne 'Alle' -and $c.category -ne $cat) { continue }
        if ($q -and -not ("$($c.command) $($c.description) $($c.parameters)" -like "*$q*")) { continue }
        $r = New-Object HvlCmdRow; $r.Category = $c.category; $r.Command = $c.command; $r.Description = $c.description; $r.Parameters = $c.parameters
        $rows.Add($r)
    }
    $ui.dgCmds.ItemsSource = $rows
}
$ui.txtCmdSearch.Add_TextChanged({ Update-CmdGrid })
$ui.cmbCmdCat.Add_SelectionChanged({ Update-CmdGrid })
On-Click 'btnCmdCopy' {
    $r = $ui.dgCmds.SelectedItem; if (-not $r) { throw 'Bitte einen Befehl markieren.' }
    [Windows.Clipboard]::SetText($r.Command); Set-Status "Kopiert: $($r.Command)"
}

# ---------------------------------------------------------------------
#  Hilfe
# ---------------------------------------------------------------------
function New-HelpRuns([string]$text, $target) {
    # **fett** wird nicht verwendet; Text als Run einfuegen
    $target.Inlines.Add((New-Object Windows.Documents.Run($text)))
}
function Build-HelpDocument {
    $doc = New-Object Windows.Documents.FlowDocument
    $doc.FontFamily = New-Object Windows.Media.FontFamily('Segoe UI'); $doc.FontSize = 13.5
    $doc.PagePadding = New-Object Windows.Thickness(24, 16, 24, 24); $doc.LineHeight = 21
    $blue = New-Brush '#1F3A5F'
    $script:HelpAnchors = @()
    $file = Join-Path $script:Paths.Data 'hilfe.md'
    if (-not (Test-Path $file)) { return $doc }
    $lines = @(Get-Content $file -Encoding UTF8)
    $para = @(); $i = 0
    $flush = {
        if ($para.Count) { $p = New-Object Windows.Documents.Paragraph; $p.Margin = New-Object Windows.Thickness(0,0,0,8); New-HelpRuns ($para -join ' ') $p; $doc.Blocks.Add($p) }
        Set-Variable -Name para -Value @() -Scope 1
    }
    while ($i -lt $lines.Count) {
        $l = $lines[$i]
        if ($l -match '^# (.+)') {
            & $flush
            $p = New-Object Windows.Documents.Paragraph; $p.FontSize = 24; $p.FontWeight = [Windows.FontWeights]::SemiBold; $p.Foreground = $blue
            New-HelpRuns $Matches[1] $p; $doc.Blocks.Add($p); $i++; continue
        }
        if ($l -match '^(#{2,3}) (.+)') {
            & $flush
            $lvl = $Matches[1].Length; $t = $Matches[2]
            $p = New-Object Windows.Documents.Paragraph
            $p.FontSize = $(if ($lvl -eq 2) { 19 } else { 15.5 }); $p.FontWeight = [Windows.FontWeights]::SemiBold; $p.Foreground = $blue
            $p.Margin = New-Object Windows.Thickness(0, $(if ($lvl -eq 2) { 18 } else { 10 }), 0, 6)
            New-HelpRuns $t $p; $doc.Blocks.Add($p)
            $script:HelpAnchors += [pscustomobject]@{ Title = $(if ($lvl -eq 2) { $t } else { "      $t" }); Block = $p }
            $i++; continue
        }
        if ($l -match '^\| ') {
            & $flush
            $tbl = New-Object Windows.Documents.Table; $tbl.CellSpacing = 0; $tbl.BorderBrush = New-Brush '#C8D0DA'; $tbl.BorderThickness = New-Object Windows.Thickness(1)
            $grp = New-Object Windows.Documents.TableRowGroup; $tbl.RowGroups.Add($grp); $first = $true; $cols = 0
            while ($i -lt $lines.Count -and $lines[$i] -match '^\| ') {
                $cells = @($lines[$i].Trim().Trim('|').Split('|') | ForEach-Object { $_.Trim() })
                if ($first) { $cols = $cells.Count; 1..$cols | ForEach-Object { $tbl.Columns.Add((New-Object Windows.Documents.TableColumn)) } }
                $row = New-Object Windows.Documents.TableRow
                if ($first) { $row.Background = $blue; $row.Foreground = [Windows.Media.Brushes]::White; $row.FontWeight = [Windows.FontWeights]::SemiBold }
                foreach ($c in $cells) {
                    $cp = New-Object Windows.Documents.Paragraph; $cp.Margin = New-Object Windows.Thickness(6,3,6,3); New-HelpRuns $c $cp
                    $cell = New-Object Windows.Documents.TableCell($cp); $cell.BorderBrush = New-Brush '#C8D0DA'; $cell.BorderThickness = New-Object Windows.Thickness(0,0,1,1)
                    $row.Cells.Add($cell)
                }
                $grp.Rows.Add($row); $first = $false; $i++
            }
            $doc.Blocks.Add($tbl); continue
        }
        if ($l -match '^(- |\d+\. )') {
            & $flush
            $list = New-Object Windows.Documents.List
            $list.MarkerStyle = $(if ($l -match '^\d') { 'Decimal' } else { 'Disc' })
            $list.Margin = New-Object Windows.Thickness(0,0,0,8)
            while ($i -lt $lines.Count -and $lines[$i] -match '^(- |\d+\. )') {
                $lp = New-Object Windows.Documents.Paragraph; $lp.Margin = New-Object Windows.Thickness(0,0,0,3)
                New-HelpRuns ($lines[$i] -replace '^(- |\d+\. )', '') $lp
                $list.ListItems.Add((New-Object Windows.Documents.ListItem($lp))); $i++
            }
            $doc.Blocks.Add($list); continue
        }
        if ($l -match '^    (.+)') {
            & $flush
            $p = New-Object Windows.Documents.Paragraph; $p.FontFamily = New-Object Windows.Media.FontFamily('Consolas'); $p.FontSize = 12.5
            $p.Background = New-Brush '#EEF1F5'; $p.Padding = New-Object Windows.Thickness(8,4,8,4)
            New-HelpRuns $Matches[1] $p; $doc.Blocks.Add($p); $i++; continue
        }
        if (-not $l.Trim()) { & $flush; $i++; continue }
        $para += $l.Trim(); $i++
    }
    & $flush
    return $doc
}
try {
    $ui.docHelp.Document = Build-HelpDocument
    foreach ($a in $script:HelpAnchors) { [void]$ui.lstHelp.Items.Add($a.Title) }
} catch { }
$ui.lstHelp.Add_SelectionChanged({
    $idx = $ui.lstHelp.SelectedIndex
    if ($idx -ge 0) { $script:HelpAnchors[$idx].Block.BringIntoView() }
})
function Open-Pdf {
    $pdf = Join-Path $script:Paths.Root 'Anleitung.pdf'
    if (-not (Test-Path $pdf)) { throw "Anleitung.pdf nicht gefunden: $pdf" }
    Start-Process $pdf
}
On-Click 'btnHelp' { $ui.tabs.SelectedIndex = 5 }
On-Click 'btnPdf'  { Open-Pdf }
On-Click 'btnPdf2' { Open-Pdf }

function Show-License {
    $lic = Join-Path $script:Paths.Root 'LIZENZ.txt'
    if (-not (Test-Path $lic)) { throw "LIZENZ.txt nicht gefunden: $lic" }
    $w = New-Object Windows.Window
    $w.Title = 'Lizenz  -  Hyper-V Linux-Installer  -  (c) R.Hecker'
    $w.Width = 720; $w.Height = 640
    $w.Owner = $win
    $w.WindowStartupLocation = 'CenterOwner'
    $dp = New-Object Windows.Controls.DockPanel
    $dp.Margin = '10'
    $btn = New-Object Windows.Controls.Button
    $btn.Content = 'Schließen'; $btn.MinWidth = 90; $btn.Margin = '0,8,0,0'
    $btn.HorizontalAlignment = 'Right'; $btn.IsCancel = $true; $btn.IsDefault = $true
    [Windows.Controls.DockPanel]::SetDock($btn, 'Bottom')
    $tb = New-Object Windows.Controls.TextBox
    $tb.Text = [IO.File]::ReadAllText($lic, [Text.Encoding]::UTF8)
    $tb.IsReadOnly = $true
    $tb.FontFamily = 'Consolas'; $tb.FontSize = 12.5
    $tb.VerticalScrollBarVisibility = 'Auto'; $tb.HorizontalScrollBarVisibility = 'Auto'
    [void]$dp.Children.Add($btn)
    [void]$dp.Children.Add($tb)
    $w.Content = $dp
    [void]$w.ShowDialog()
}
On-Click 'btnLicense'  { Show-License }
On-Click 'btnLicense2' { Show-License }

# ---------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------
$win.Add_ContentRendered({
    try { Update-SysInfo } catch { Set-Status "Systemprüfung fehlgeschlagen: $($_.Exception.Message)" }
    try { Update-VmList } catch { }
    Update-CmdGrid
    if ($script:HostInfo -and $script:HostInfo.HyperV -ne 'Installiert') { $ui.tabs.SelectedIndex = 0 } else { $ui.tabs.SelectedIndex = 1 }
})
$ui.tabs.Add_SelectionChanged({ if ($_.Source -eq $ui.tabs -and $ui.tabs.SelectedIndex -eq 2) { try { Update-VmList } catch { } } })
[void]$win.ShowDialog()
