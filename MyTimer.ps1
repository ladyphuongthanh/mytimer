Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class MyTimerFocusState {
  [DllImport("shell32.dll")]
  public static extern int SHQueryUserNotificationState(out int state);
}
public static class MyTimerInputState {
  [StructLayout(LayoutKind.Sequential)]
  public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")]
  public static extern bool GetLastInputInfo(ref LASTINPUTINFO lastInputInfo);
  public static uint GetIdleMilliseconds() {
    LASTINPUTINFO info = new LASTINPUTINFO();
    info.cbSize = (uint)Marshal.SizeOf(info);
    GetLastInputInfo(ref info);
    return unchecked((uint)Environment.TickCount - info.dwTime);
  }
}
'@

$script:settingsFolder = Join-Path $env:LOCALAPPDATA 'MyTimer'
$script:settingsPath = Join-Path $script:settingsFolder 'settings.json'

function Get-SavedSettings {
  $defaults = [pscustomobject]@{
    rhythmMinutes = 45
    stayQuietDuringPresentations = $true
  }
  try {
    if (Test-Path $script:settingsPath) {
      $saved = Get-Content -Raw $script:settingsPath | ConvertFrom-Json
      $minutes = [int]$saved.rhythmMinutes
      if ($minutes -ge 30 -and $minutes -le 60 -and ($minutes % 5 -eq 0)) { $defaults.rhythmMinutes = $minutes }
      if ($null -ne $saved.stayQuietDuringPresentations) { $defaults.stayQuietDuringPresentations = [bool]$saved.stayQuietDuringPresentations }
    }
  } catch { }
  return $defaults
}

function Save-Rhythm {
  try {
    if (-not (Test-Path $script:settingsFolder)) { New-Item -ItemType Directory -Path $script:settingsFolder -Force | Out-Null }
    @{
      rhythmMinutes = $script:rhythmMinutes
      stayQuietDuringPresentations = $script:stayQuietDuringPresentations
    } | ConvertTo-Json | Set-Content -Path $script:settingsPath -Encoding UTF8
  } catch { }
}

$savedSettings = Get-SavedSettings
$script:rhythmMinutes = $savedSettings.rhythmMinutes
$script:stayQuietDuringPresentations = $savedSettings.stayQuietDuringPresentations
$script:nextReset = [DateTime]::Now.AddMinutes($script:rhythmMinutes)
$script:headsUpShown = $false
$script:restEnds = $null
$script:restLabel = $null
$script:restPromptLabel = $null
$script:restTitleLabel = $null
$script:restEndButton = $null
$script:restDurationSeconds = 0
$script:activeRestPrompt = $null
$script:cardShowsLiveCountdown = $false
$script:waitingForReturn = $false
$script:isDemo = $false
$script:quietUntil = $null
$script:pendingReset = $false
$script:quietWasActive = $false
$script:startupRegistryPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$script:startupRegistryName = 'MyTimer'
$script:resetPrompts = @(
  'How about a gentle stretch before you sit back down?',
  'Take a moment to let your shoulders drop.',
  'Try looking across the room for a little while.',
  'How about a few sips of water?',
  'If someone is nearby, how about saying hello?',
  'Let''s take a minute by the window.',
  'If you can, look up at the sky for a moment.',
  'Let''s put both feet on the floor and sit up tall.',
  'How about four slow breaths? There is no rush.',
  'If it feels comfortable, close your eyes for a few seconds.',
  'Let your eyes rest closed for a moment, then look somewhere far away.',
  'Let''s walk to another room and back.',
  'How about refilling your water before you sit back down?',
  'If you are hungry, how about a small snack?',
  'Let''s give your neck and shoulders a gentle stretch.',
  'Lift your shoulders up, then let them soften down.',
  'Slowly look left, then right. Keep it comfortable.',
  'Let''s reach your arms overhead and take a long breath.',
  'Try opening and closing your hands a few times.',
  'Let''s stand up, move around a little, and stretch your arms overhead.',
  'Give your hands a rest too. Let them fall by your sides.',
  'Let''s relax your face and unclench your jaw.',
  'If you feel like it, tidy one small thing on your desk.',
  'How about leaving your phone alone for one minute?',
  'If you use eye drops, this might be a good time.',
  'If someone is nearby, how about checking in with them?',
  'How about stepping away from your desk for a moment?',
  'A warm drink might feel nice right now.',
  'Let''s take the longer way back to your desk.',
  'You have been focused. Take one slow breath before you return.',
  'Take a look around. What is beyond your screen?'
)
$script:recentPrompts = @()

function Get-ResetPrompt {
  $prompts = @($script:resetPrompts)
  $hour = (Get-Date).Hour
  if ($hour -ge 5 -and $hour -lt 11) {
    $prompts += 'How about a little daylight before you go back?'
    $prompts += 'How about enjoying coffee or tea away from the screen?'
  } elseif ($hour -ge 11 -and $hour -lt 17) {
    $prompts += 'If you are hungry, maybe have a small snack.'
    $prompts += 'How about a quick walk before you sit back down?'
  } elseif ($hour -ge 17 -and $hour -lt 22) {
    $prompts += 'How about a quiet stretch before you go back?'
    $prompts += 'How about making the room a little softer before you go back?'
  } else {
    $prompts += 'It''s late. Let''s keep this break easy.'
    $prompts += 'How about turning down the light a little?'
  }
  $available = @($prompts | Where-Object { $_ -notin $script:recentPrompts })
  if ($available.Count -eq 0) {
    $script:recentPrompts = @()
    $available = $prompts
  }
  $choice = Get-Random -InputObject $available
  $script:recentPrompts += $choice
  if ($script:recentPrompts.Count -gt 28) { $script:recentPrompts = @($script:recentPrompts | Select-Object -Last 28) }
  return $choice
}
$script:card = $null
$script:overlay = $null
$script:autoHideTimer = $null
$script:trayMenu = $null

$iconPath = Join-Path $PSScriptRoot 'desktop\assets\mytimer-tray-rgb.ico'
$dimLogoPath = Join-Path $PSScriptRoot 'desktop\assets\mytimer.png'
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = New-Object System.Drawing.Icon($iconPath)
$tray.Text = "MyTimer - $($script:rhythmMinutes) min until your break"
$tray.Visible = $true

function Update-Tray {
  if ($script:waitingForReturn) { $tray.Text = 'MyTimer - waiting for your return'; return }
  if ($script:restEnds) { $tray.Text = 'MyTimer - taking a screen rest'; return }
  if ($script:quietUntil -and $script:quietUntil -gt [DateTime]::Now) {
    if ($script:quietUntil -eq [DateTime]::MaxValue) { $tray.Text = 'MyTimer - reminders paused' } else { $tray.Text = "MyTimer - quiet until $($script:quietUntil.ToString('h:mm tt'))" }
    return
  }
  if ($script:stayQuietDuringPresentations -and (Test-SystemQuiet)) { $tray.Text = 'MyTimer - staying quiet for your presentation'; return }
  $tray.Text = "MyTimer - $(Get-CountdownText) until your break"
}

function Test-SystemQuiet {
  # QUNS_BUSY = 2; QUNS_RUNNING_D3D_FULL_SCREEN = 3; QUNS_PRESENTATION_MODE = 4.
  # Teams does not always report its call state to Windows, so this only relies on system-wide states.
  $state = 0
  try {
    [void][MyTimerFocusState]::SHQueryUserNotificationState([ref]$state)
    return ($state -eq 2 -or $state -eq 3 -or $state -eq 4)
  } catch { return $false }
}

function Test-Quiet {
  return (($script:quietUntil -and $script:quietUntil -gt [DateTime]::Now) -or ($script:stayQuietDuringPresentations -and (Test-SystemQuiet)))
}

function Start-Quiet([int]$Minutes) {
  $script:quietUntil = [DateTime]::Now.AddMinutes($Minutes)
  $script:quietWasActive = $true
  Update-Tray
}

function Stop-Quiet {
  $script:quietUntil = $null
  # A manual pause is intentional: discard the overdue break and start a fresh rhythm now.
  $script:pendingReset = $false
  $script:quietWasActive = $false
  $script:isDemo = $false
  Set-NextReset $script:rhythmMinutes
}

function Pause-Reminders {
  # DateTime.MaxValue means the person, not a timer, decides when to resume.
  $script:quietUntil = [DateTime]::MaxValue
  $script:quietWasActive = $true
  Update-Tray
}

function Test-StartWithWindows {
  try {
    return [bool](Get-ItemProperty -Path $script:startupRegistryPath -Name $script:startupRegistryName -ErrorAction SilentlyContinue)
  } catch { return $false }
}

function Set-StartWithWindows([bool]$Enabled) {
  try {
    if ($Enabled) {
      $launcher = Join-Path $PSScriptRoot 'Start MyTimer.vbs'
      Set-ItemProperty -Path $script:startupRegistryPath -Name $script:startupRegistryName -Value ('wscript.exe "{0}"' -f $launcher)
    } else {
      Remove-ItemProperty -Path $script:startupRegistryPath -Name $script:startupRegistryName -ErrorAction SilentlyContinue
    }
  } catch { }
}

function Get-CountdownText {
  $seconds = [Math]::Max(0, [Math]::Ceiling(($script:nextReset - [DateTime]::Now).TotalSeconds))
  return ('{0}:{1:D2}' -f [Math]::Floor($seconds / 60), ($seconds % 60))
}

function Get-RestLabel([int]$Seconds) {
  $time = ('{0}:{1:D2}' -f [Math]::Floor($Seconds / 60), ($Seconds % 60))
  return "Your break ends in $time."
}

function Get-StatusMessage {
  if ($script:quietUntil -and $script:quietUntil -gt [DateTime]::Now) { return 'Reminders are paused.' }
  if ($script:stayQuietDuringPresentations -and (Test-SystemQuiet)) { return 'Staying quiet for your presentation.' }
  return "$(Get-CountdownText) until your break"
}

function Set-Rhythm([int]$Minutes) {
  $script:rhythmMinutes = $Minutes
  $script:isDemo = $false
  Save-Rhythm
  Set-NextReset $Minutes
}

function Set-NextReset([int]$Minutes) {
  $script:nextReset = [DateTime]::Now.AddMinutes($Minutes)
  $script:headsUpShown = $false
  Update-Tray
}

function Close-MyTimer {
  $script:timer.Stop()
  if ($script:card) { $script:card.Close() }
  if ($script:overlay) { $script:overlay.Close() }
  $tray.Visible = $false
  $tray.Dispose()
  [System.Windows.Threading.Dispatcher]::CurrentDispatcher.InvokeShutdown()
}

function New-Card {
  [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ShowInTaskbar="False" Topmost="True" ResizeMode="NoResize"
        UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display" TextOptions.TextRenderingMode="ClearType">
  <Window.Resources>
    <Style x:Key="ChoiceButton" TargetType="Button">
      <Setter Property="Margin" Value="0,5,0,0"/><Setter Property="Height" Value="26"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/><Setter Property="Padding" Value="10,0"/>
      <Setter Property="Background" Value="#FFFCF7"/><Setter Property="BorderBrush" Value="#D9D8CE"/>
      <Setter Property="Foreground" Value="#24342E"/><Setter Property="FontFamily" Value="Segoe UI Variable Text"/><Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Surface" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8" SnapsToDevicePixels="True">
              <ContentPresenter Margin="{TemplateBinding Padding}" VerticalAlignment="Center" HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Background" Value="#EAF1EC"/><Setter TargetName="Surface" Property="BorderBrush" Value="#527A69"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Surface" Property="Background" Value="#DFEAE2"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="IconButton" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="12" Width="27" Height="27">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Background" Value="#EAF1EC"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="QuietButton" TargetType="Button" BasedOn="{StaticResource ChoiceButton}">
      <Setter Property="Height" Value="26"/><Setter Property="Padding" Value="10,0"/><Setter Property="FontSize" Value="10"/>
    </Style>
    <Style x:Key="PreferenceCheck" TargetType="CheckBox">
      <Setter Property="Margin" Value="0,8,0,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#65736B"/><Setter Property="FontFamily" Value="Segoe UI Variable Text"/><Setter Property="FontSize" Value="11"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal">
              <Border x:Name="Box" Width="16" Height="16" CornerRadius="3" BorderBrush="#B7C3BA" BorderThickness="1" Background="#FFFCF7" VerticalAlignment="Center">
                <Viewbox Width="11" Height="11" HorizontalAlignment="Center" VerticalAlignment="Center">
                  <Path x:Name="CheckMark" Data="M 2,6 L 4.6,8.6 L 9.5,3.2" Stroke="Transparent" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
                </Viewbox>
              </Border>
              <ContentPresenter Margin="8,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Box" Property="Background" Value="#527A69"/><Setter TargetName="Box" Property="BorderBrush" Value="#527A69"/>
                <Setter TargetName="CheckMark" Property="Stroke" Value="#FFFFFF"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="#527A69"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="TextAction" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#527A69"/><Setter Property="FontFamily" Value="Segoe UI Variable Text"/><Setter Property="FontSize" Value="10"/>
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Left"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button"><ContentPresenter/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="RhythmSlider" TargetType="Slider">
      <Setter Property="Height" Value="24"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Slider">
            <Grid Margin="2,0">
              <Track x:Name="PART_Track" VerticalAlignment="Center" Height="26">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="Slider.DecreaseLarge" Background="#527A69" BorderThickness="0" Height="6" VerticalAlignment="Center" IsTabStop="False"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="Slider.IncreaseLarge" Background="#E3E8E2" BorderThickness="0" Height="6" VerticalAlignment="Center" IsTabStop="False"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="20" Height="20">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Grid>
                          <Ellipse x:Name="ThumbSurface" Fill="#527A69" Stroke="Transparent" StrokeThickness="2"/>
                          <Ellipse Width="4" Height="4" Fill="#FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbSurface" Property="Stroke" Value="#345548"/></Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid>
    <Border x:Name="CardSurface" Background="#FFFCF7" BorderBrush="#D9D8CE" BorderThickness="1" CornerRadius="16" Padding="14">
    <Grid>
      <Grid.RowDefinitions><RowDefinition x:Name="HeaderRow" Height="27"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <Grid x:Name="HeaderBar" Column="0" Grid.Row="0">
        <Grid.ColumnDefinitions><ColumnDefinition Width="25"/><ColumnDefinition Width="*"/><ColumnDefinition Width="30"/><ColumnDefinition Width="30"/></Grid.ColumnDefinitions>
        <Viewbox Grid.Column="0" Width="21" Height="17" VerticalAlignment="Center" Margin="0,0,0,4">
          <Canvas Width="24" Height="20">
            <Ellipse Canvas.Left="2" Canvas.Top="1" Width="20" Height="18" Fill="#527A69"/>
            <Line X1="7" Y1="15" X2="7" Y2="6" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
            <Line X1="7" Y1="6" X2="12" Y2="12" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            <Line X1="12" Y1="12" X2="17" Y2="6" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            <Line X1="17" Y1="6" X2="17" Y2="15" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
          </Canvas>
        </Viewbox>
        <TextBlock Grid.Column="1" Text="MYTIMER" Foreground="#527A69" FontFamily="Segoe UI Variable Text" FontSize="12" FontWeight="SemiBold" VerticalAlignment="Center" Margin="5,0,0,4"/>
        <Button x:Name="Gear" Grid.Column="2" Style="{StaticResource IconButton}" ToolTip="Settings">
          <Viewbox Width="17" Height="17">
            <Canvas Width="20" Height="20">
              <Line X1="3" Y1="5" X2="17" Y2="5" Stroke="#527A69" StrokeThickness="1.4"/>
              <Line X1="3" Y1="10" X2="17" Y2="10" Stroke="#527A69" StrokeThickness="1.4"/>
              <Line X1="3" Y1="15" X2="17" Y2="15" Stroke="#527A69" StrokeThickness="1.4"/>
              <Ellipse Canvas.Left="7" Canvas.Top="2.2" Width="5.5" Height="5.5" Fill="#FFFCF7" Stroke="#527A69" StrokeThickness="1.4"/>
              <Ellipse Canvas.Left="11" Canvas.Top="7.2" Width="5.5" Height="5.5" Fill="#FFFCF7" Stroke="#527A69" StrokeThickness="1.4"/>
              <Ellipse Canvas.Left="5" Canvas.Top="12.2" Width="5.5" Height="5.5" Fill="#FFFCF7" Stroke="#527A69" StrokeThickness="1.4"/>
            </Canvas>
          </Viewbox>
        </Button>
        <Button x:Name="CloseSettings" Grid.Column="2" Style="{StaticResource IconButton}" ToolTip="Hide controls" Visibility="Collapsed">
          <Viewbox Width="15" Height="15">
            <Canvas Width="20" Height="20">
              <Line X1="4" Y1="13" X2="10" Y2="7" Stroke="#65736B" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="10" Y1="7" X2="16" Y2="13" Stroke="#65736B" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            </Canvas>
          </Viewbox>
        </Button>
        <Button x:Name="HeaderQuit" Grid.Column="3" Style="{StaticResource IconButton}" ToolTip="Quit MyTimer" Visibility="Collapsed">
          <Viewbox Width="17" Height="17">
            <Canvas Width="20" Height="20">
              <Ellipse Canvas.Left="4" Canvas.Top="4" Width="12" Height="12" Stroke="#65736B" StrokeThickness="1.4"/>
              <Line X1="10" Y1="2" X2="10" Y2="10" Stroke="#65736B" StrokeThickness="1.8"/>
            </Canvas>
          </Viewbox>
        </Button>
      </Grid>
      <Grid Grid.Row="1">
        <StackPanel x:Name="StatusPanel" VerticalAlignment="Center" Margin="0,3,0,0">
          <TextBlock x:Name="StatusText" Foreground="#24342E" FontFamily="Segoe UI Variable Text" FontSize="16" FontWeight="Normal" TextWrapping="Wrap" MaxWidth="215" Typography.NumeralAlignment="Tabular"/>
          <Button x:Name="Delay" Content="Delay 10 min" Style="{StaticResource QuietButton}" HorizontalAlignment="Left" Margin="0,10,0,0" Visibility="Collapsed"/>
        </StackPanel>
        <StackPanel x:Name="CompactStatusPanel" Orientation="Horizontal" VerticalAlignment="Center" Visibility="Collapsed">
          <Viewbox Width="22" Height="20" VerticalAlignment="Center" Margin="0,0,9,0">
            <Canvas Width="24" Height="20">
              <Ellipse Canvas.Left="2" Canvas.Top="1" Width="20" Height="18" Fill="#527A69"/>
              <Line X1="7" Y1="15" X2="7" Y2="6" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
              <Line X1="7" Y1="6" X2="12" Y2="12" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="12" Y1="12" X2="17" Y2="6" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="17" Y1="6" X2="17" Y2="15" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
            </Canvas>
          </Viewbox>
          <TextBlock x:Name="CompactStatusText" Foreground="#24342E" FontFamily="Segoe UI Variable Text" FontSize="16" FontWeight="Medium" VerticalAlignment="Center" Margin="0,0,4,0" Typography.NumeralAlignment="Tabular"/>
          <Button x:Name="CompactGear" Style="{StaticResource IconButton}" ToolTip="Show controls">
            <Viewbox Width="16" Height="16">
              <Canvas Width="20" Height="20">
                <Line X1="4" Y1="7" X2="10" Y2="13" Stroke="#65736B" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                <Line X1="10" Y1="13" X2="16" Y2="7" Stroke="#65736B" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              </Canvas>
            </Viewbox>
          </Button>
          <Button x:Name="CompactQuit" Style="{StaticResource IconButton}" ToolTip="Exit MyTimer" Margin="1,0,0,0">
            <Viewbox Width="15" Height="15">
              <Canvas Width="20" Height="20">
                <Ellipse Canvas.Left="4" Canvas.Top="4" Width="12" Height="12" Stroke="#65736B" StrokeThickness="1.4"/>
                <Line X1="10" Y1="2" X2="10" Y2="10" Stroke="#65736B" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
              </Canvas>
            </Viewbox>
          </Button>
        </StackPanel>
        <StackPanel x:Name="CountdownPanel" Orientation="Horizontal" VerticalAlignment="Center" Visibility="Collapsed">
          <Viewbox Width="21" Height="17" VerticalAlignment="Center" Margin="0,0,8,0">
            <Canvas Width="24" Height="20">
              <Ellipse Canvas.Left="2" Canvas.Top="1" Width="20" Height="18" Fill="#527A69"/>
              <Line X1="7" Y1="15" X2="7" Y2="6" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
              <Line X1="7" Y1="6" X2="12" Y2="12" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="12" Y1="12" X2="17" Y2="6" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="17" Y1="6" X2="17" Y2="15" Stroke="#FFFFFF" StrokeThickness="1.8" StrokeStartLineCap="Round"/>
            </Canvas>
          </Viewbox>
          <TextBlock x:Name="CountdownText" Foreground="#24342E" FontFamily="Segoe UI Variable Text" FontSize="15" FontWeight="Normal" VerticalAlignment="Center" Margin="0,0,12,0" Typography.NumeralAlignment="Tabular"/>
          <Button x:Name="DelayCountdown" Content="Later (10 min)" Style="{StaticResource QuietButton}" VerticalAlignment="Center" Margin="0"/>
        </StackPanel>
        <StackPanel x:Name="SettingsPanel" Visibility="Collapsed" Width="230" Margin="0,4,0,0">
          <TextBlock Foreground="#24342E" FontFamily="Segoe UI Variable Text" FontSize="15" Margin="0,5,0,8"><Run Text="Break every "/><Run x:Name="RhythmValue" Text="45"/><Run Text=" min"/></TextBlock>
          <Slider x:Name="RhythmSlider" Style="{StaticResource RhythmSlider}" Minimum="30" Maximum="60" TickFrequency="5" IsSnapToTickEnabled="True" SmallChange="5" LargeChange="5" Value="45"/>
          <Grid Margin="0,8,0,0"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <Button x:Name="Demo" Content="Run 15-sec demo" Style="{StaticResource TextAction}" FontWeight="SemiBold"/>
            <TextBlock Grid.Column="1" Text="45 min recommended" Foreground="#65736B" FontFamily="Segoe UI Variable Text" FontSize="9" FontStyle="Italic" VerticalAlignment="Center"/>
          </Grid>
          <Border Height="1" Background="#E3E8E2" Margin="0,12,0,2"/>
          <CheckBox x:Name="StartWithWindows" Content="Start with Windows" Style="{StaticResource PreferenceCheck}"/>
          <CheckBox x:Name="StayQuietDuringPresentations" Content="Respect Windows presentation mode" Style="{StaticResource PreferenceCheck}"/>
          <CheckBox x:Name="PauseReminders" Content="Pause timer" Style="{StaticResource PreferenceCheck}"/>
        </StackPanel>
      </Grid>
    </Grid>
    </Border>
  </Grid>
</Window>
'@
  $reader = New-Object System.Xml.XmlNodeReader $xaml
  $window = [Windows.Markup.XamlReader]::Load($reader)
  $gear = $window.FindName('Gear')
  $gear.Add_Click({
    param($sender, $event)
    $parent = [System.Windows.Window]::GetWindow($sender)
    if ($parent.FindName('SettingsPanel').Visibility -eq 'Visible') {
      Save-Rhythm
      $parent.Hide()
    } else {
      Expand-Settings $parent
    }
  })
  $window.FindName('CloseSettings').Add_Click({
    param($sender, $event)
    Save-Rhythm
    Show-Card (Get-StatusMessage) $false $true $true
  })
  $window.FindName('HeaderQuit').Add_Click({ Close-MyTimer })
  $window.FindName('CompactGear').Add_Click({ param($sender, $event) Expand-Settings ([System.Windows.Window]::GetWindow($sender)) })
  $window.FindName('CompactQuit').Add_Click({ Close-MyTimer })
  $rhythmSlider = $window.FindName('RhythmSlider')
  $rhythmSlider.Value = $script:rhythmMinutes
  $rhythmSlider.Add_ValueChanged({
    param($sender, $event)
    $minutes = [int][Math]::Round($sender.Value)
    if ($minutes -ne $script:rhythmMinutes) {
      Set-Rhythm $minutes
      ([System.Windows.Window]::GetWindow($sender)).FindName('RhythmValue').Text = [string]$minutes
    }
  })
  $window.FindName('Demo').Add_Click({ param($sender, $event) $script:isDemo = $true; $script:nextReset = [DateTime]::Now.AddSeconds(15); $script:headsUpShown = $true; Update-Tray; ([System.Windows.Window]::GetWindow($sender)).Hide() })
  $pauseToggle = $window.FindName('PauseReminders')
  $pauseToggle.IsChecked = [bool]($script:quietUntil -and $script:quietUntil -gt [DateTime]::Now)
  $pauseToggle.Add_Click({
    param($sender, $event)
    if ($sender.IsChecked) { Pause-Reminders } else { Stop-Quiet }
  })
  $presentationToggle = $window.FindName('StayQuietDuringPresentations')
  $presentationToggle.IsChecked = $script:stayQuietDuringPresentations
  $presentationToggle.Add_Click({
    param($sender, $event)
    $script:stayQuietDuringPresentations = [bool]$sender.IsChecked
    Save-Rhythm
    Update-Tray
  })
  $startupButton = $window.FindName('StartWithWindows')
  $startupButton.IsChecked = Test-StartWithWindows
  $startupButton.Add_Click({
    param($sender, $event)
    Set-StartWithWindows ([bool]$sender.IsChecked)
  })
  $window.FindName('Delay').Add_Click({ param($sender, $event) Set-NextReset 10; ([System.Windows.Window]::GetWindow($sender)).Hide() })
  $window.FindName('DelayCountdown').Add_Click({ param($sender, $event) Set-NextReset 10; ([System.Windows.Window]::GetWindow($sender)).Hide() })
  $window.Add_Deactivated({
    param($sender, $event)
    if ($sender.FindName('SettingsPanel').Visibility -eq 'Visible') {
      Save-Rhythm
      $sender.Hide()
    }
  })
  return $window
}

function Expand-Settings($Window) {
  if (-not $Window) { return }
  if ($script:autoHideTimer) { $script:autoHideTimer.Stop() }
  $Window.FindName('StatusPanel').Visibility = 'Collapsed'
  $Window.FindName('CompactStatusPanel').Visibility = 'Collapsed'
  $Window.FindName('CountdownPanel').Visibility = 'Collapsed'
  $Window.FindName('SettingsPanel').Visibility = 'Visible'
  $Window.FindName('HeaderBar').Visibility = 'Visible'
  $Window.FindName('HeaderRow').Height = [System.Windows.GridLength]::new(27)
  $Window.FindName('Gear').Visibility = 'Collapsed'
  $Window.FindName('CloseSettings').Visibility = 'Visible'
  $Window.FindName('HeaderQuit').Visibility = 'Visible'
  $Window.FindName('CardSurface').Padding = New-Object System.Windows.Thickness(14)
  $Window.FindName('CardSurface').CornerRadius = New-Object System.Windows.CornerRadius(16)
  $Window.InvalidateMeasure()
  $Window.UpdateLayout()
  $Window.Left = [System.Windows.SystemParameters]::WorkArea.Right - $Window.ActualWidth - 18
  $Window.Top = [System.Windows.SystemParameters]::WorkArea.Bottom - $Window.ActualHeight - 14
}

function Show-Card([string]$Message, [bool]$Countdown, [bool]$AutoHide, [bool]$Force = $false) {
  if (-not $Force -and (Test-Quiet)) { return }
  if (-not $script:card) { $script:card = New-Card }
  $script:card.FindName('StatusText').Text = $Message
  $script:card.FindName('StatusText').FontSize = 17
  $script:card.FindName('HeaderBar').Visibility = 'Collapsed'
  $script:card.FindName('HeaderRow').Height = [System.Windows.GridLength]::new(0)
  $script:card.FindName('StatusPanel').Visibility = 'Collapsed'
  $script:card.FindName('CompactStatusPanel').Visibility = $(if ($Countdown) { 'Collapsed' } else { 'Visible' })
  $script:card.FindName('CountdownPanel').Visibility = $(if ($Countdown) { 'Visible' } else { 'Collapsed' })
  $script:card.FindName('CompactStatusText').Text = $Message
  $script:card.FindName('CountdownText').Text = $Message
  # Only the normal "Next reset" bubble is a live clock. Other short messages
  # should remain readable instead of being replaced one second later.
  $script:cardShowsLiveCountdown = (-not $Countdown -and $Message -like '* until your break')
  $script:card.FindName('SettingsPanel').Visibility = 'Collapsed'
  $script:card.FindName('CardSurface').Padding = New-Object System.Windows.Thickness(12,10,12,10)
  $script:card.FindName('CardSurface').CornerRadius = New-Object System.Windows.CornerRadius(14)
  $script:card.FindName('Gear').Visibility = 'Visible'
  $script:card.FindName('CloseSettings').Visibility = 'Collapsed'
  $script:card.FindName('HeaderQuit').Visibility = 'Collapsed'
  $script:card.FindName('Delay').Visibility = 'Collapsed'
  $script:card.Opacity = 1.0
  if (-not $script:card.IsVisible) { $script:card.Show() }
  $script:card.UpdateLayout()
  $script:card.Left = [System.Windows.SystemParameters]::WorkArea.Right - $script:card.ActualWidth - 18
  $script:card.Top = [System.Windows.SystemParameters]::WorkArea.Bottom - $script:card.ActualHeight - 14
  if ($AutoHide) {
    if (-not $script:autoHideTimer) {
      $script:autoHideTimer = New-Object System.Windows.Threading.DispatcherTimer
      $script:autoHideTimer.Interval = [TimeSpan]::FromSeconds(5)
      $script:autoHideTimer.Add_Tick({ $script:autoHideTimer.Stop(); if ($script:card) { $script:card.Hide() } })
    }
    $script:autoHideTimer.Stop(); $script:autoHideTimer.Start()
  }
}

function Start-Rest {
  if (Test-Quiet) {
    $script:pendingReset = $true
    $script:nextReset = [DateTime]::Now.AddMinutes(1)
    return
  }
  if ($script:card) { $script:card.Hide() }
  $durationSeconds = if ($script:isDemo) { 15 } else { 5 * 60 }
  $script:restDurationSeconds = $durationSeconds
  $script:waitingForReturn = $false
  $script:restEnds = [DateTime]::Now.AddSeconds($durationSeconds)
  Update-Tray
  if (-not $script:overlay) {
    $script:overlay = New-Object System.Windows.Window
    $script:overlay.WindowStyle = 'None'
    $script:overlay.WindowState = 'Maximized'
    $script:overlay.ShowInTaskbar = $false
    $script:overlay.Topmost = $true
    $script:overlay.Background = [System.Windows.Media.Brushes]::Transparent

    $grid = New-Object System.Windows.Controls.Grid
    $dim = New-Object System.Windows.Controls.Border
    $dim.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#101714')
    $dim.Opacity = 0.96
    $grid.Children.Add($dim) | Out-Null

    $panel = New-Object System.Windows.Controls.Border
    $panel.Background = [System.Windows.Media.Brushes]::Transparent
    $panel.BorderThickness = New-Object System.Windows.Thickness(0)
    $panel.Padding = New-Object System.Windows.Thickness(20)
    $panel.Width = 400
    $panel.HorizontalAlignment = 'Center'
    $panel.VerticalAlignment = 'Center'

    $stack = New-Object System.Windows.Controls.StackPanel
    $brand = New-Object System.Windows.Controls.StackPanel
    $brand.Orientation = 'Horizontal'
    $brand.HorizontalAlignment = 'Center'
    $mark = New-Object System.Windows.Controls.Image
    $mark.Width = 24
    $mark.Height = 24
    $mark.VerticalAlignment = 'Center'
    $markBitmap = New-Object System.Windows.Media.Imaging.BitmapImage
    $markBitmap.BeginInit()
    $markBitmap.UriSource = New-Object System.Uri($dimLogoPath)
    $markBitmap.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $markBitmap.EndInit()
    $mark.Source = $markBitmap
    $brand.Children.Add($mark) | Out-Null
    $wordmark = New-Object System.Windows.Controls.TextBlock
    $wordmark.Text = 'MyTimer'
    $wordmark.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Text')
    $wordmark.FontSize = 14
    $wordmark.FontWeight = 'SemiBold'
    $wordmark.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#A9D9C2')
    $wordmark.VerticalAlignment = 'Center'
    $wordmark.Margin = New-Object System.Windows.Thickness(6,0,0,0)
    $brand.Children.Add($wordmark) | Out-Null
    $stack.Children.Add($brand) | Out-Null

    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = 'Time to reset.'
    $title.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Text')
    $title.FontSize = 20
    $title.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#E5ECE7')
    $title.HorizontalAlignment = 'Center'
    $title.Margin = New-Object System.Windows.Thickness(0, 7, 0, 0)
    $title.Visibility = 'Collapsed'
    $stack.Children.Add($title) | Out-Null
    $script:restTitleLabel = $title

    $label = New-Object System.Windows.Controls.TextBlock
    $label.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Text')
    $label.FontSize = 18
    $label.FontWeight = 'Medium'
    $label.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#D9E7DE')
    $label.HorizontalAlignment = 'Center'
    $label.Margin = New-Object System.Windows.Thickness(0, 18, 0, 13)
    $stack.Children.Add($label) | Out-Null
    $script:restLabel = $label

    $prompt = New-Object System.Windows.Controls.TextBlock
    $prompt.MaxWidth = 360
    $prompt.TextAlignment = 'Center'
    $prompt.TextWrapping = 'Wrap'
    $prompt.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Text')
    $prompt.FontSize = 19
    $prompt.LineHeight = 27
    $prompt.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#F5FAF6')
    $prompt.Margin = New-Object System.Windows.Thickness(0, 1, 0, 24)
    $stack.Children.Add($prompt) | Out-Null
    $script:restPromptLabel = $prompt

    $end = New-Object System.Windows.Controls.Border
    $end.Padding = New-Object System.Windows.Thickness(15, 7, 15, 7)
    $end.Background = [System.Windows.Media.Brushes]::Transparent
    $end.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#6A8E7A')
    $end.BorderThickness = New-Object System.Windows.Thickness(1)
    $end.CornerRadius = New-Object System.Windows.CornerRadius(8)
    $end.HorizontalAlignment = 'Center'
    $end.Cursor = [System.Windows.Input.Cursors]::Hand
    $endText = New-Object System.Windows.Controls.TextBlock
    $endText.Text = 'End early'
    $endText.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Variable Text')
    $endText.FontSize = 12
    $endText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#D9E7DE')
    $end.Child = $endText
    $end.Add_MouseEnter({
      param($sender, $event)
      $sender.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#24372F')
      $sender.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#A9D9C2')
      $sender.Child.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFFFFF')
    })
    $end.Add_MouseLeave({
      param($sender, $event)
      $sender.Background = [System.Windows.Media.Brushes]::Transparent
      $sender.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#6A8E7A')
      $sender.Child.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#D9E7DE')
    })
    $end.Add_MouseLeftButtonUp({ End-Rest })
    $stack.Children.Add($end) | Out-Null
    $script:restEndButton = $endText

    $panel.Child = $stack
    $grid.Children.Add($panel) | Out-Null
    $script:overlay.Content = $grid
  }
  $script:activeRestPrompt = Get-ResetPrompt
  $script:restLabel.Text = Get-RestLabel $durationSeconds
  $script:restPromptLabel.Text = $script:activeRestPrompt
  $script:restPromptLabel.Visibility = 'Visible'
  $script:restEndButton.Text = 'End break'
  $script:overlay.Show()
}

function Wait-ForReturn {
  $script:restEnds = $null
  $script:waitingForReturn = $true
  $script:restLabel.Text = 'Your reset is complete.'
  $script:restPromptLabel.Text = 'Move your mouse or press a key when you''re ready to come back.'
  $script:restPromptLabel.Visibility = 'Visible'
  $script:restEndButton.Text = 'End break'
  Update-Tray
}

function End-Rest {
  if ($script:overlay) { $script:overlay.Hide() }
  $script:restEnds = $null
  $script:waitingForReturn = $false
  $script:restDurationSeconds = 0
  $script:activeRestPrompt = $null
  $script:isDemo = $false
  Set-Rhythm $script:rhythmMinutes
}

function Show-TrayMenu {
  if ($script:trayMenu) {
    try { $script:trayMenu.Close() } catch { }
    $script:trayMenu = $null
  }
  [xml]$menuXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ShowInTaskbar="False" Topmost="True" ResizeMode="NoResize"
        UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
    <Style x:Key="TrayAction" TargetType="Button">
      <Setter Property="Height" Value="30"/><Setter Property="Padding" Value="10,0"/>
      <Setter Property="Background" Value="Transparent"/><Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Foreground" Value="#24342E"/><Setter Property="FontFamily" Value="Segoe UI Variable Text"/><Setter Property="FontSize" Value="12"/>
      <Setter Property="HorizontalContentAlignment" Value="Left"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="5"><ContentPresenter Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Background" Value="#EAF1EC"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <Border Background="#FFFCF7" BorderBrush="#D9D8CE" BorderThickness="1" CornerRadius="8" Padding="3">
    <StackPanel Width="120">
      <Button x:Name="MenuSettings" Content="Settings" Style="{StaticResource TrayAction}"/>
      <Border Height="1" Background="#E3E8E2" Margin="4,1"/>
      <Button x:Name="MenuExit" Content="Exit" Style="{StaticResource TrayAction}"/>
    </StackPanel>
  </Border>
</Window>
'@
  $reader = New-Object System.Xml.XmlNodeReader $menuXaml
  $window = [Windows.Markup.XamlReader]::Load($reader)
  $window.FindName('MenuSettings').Add_Click({
    param($sender, $event)
    ([System.Windows.Window]::GetWindow($sender)).Close()
    Show-Card (Get-StatusMessage) $false $false $true
    Expand-Settings $script:card
  })
  $window.FindName('MenuExit').Add_Click({ Close-MyTimer })
  $script:trayMenu = $window
  $window.Show()
  $window.UpdateLayout()
  $cursor = [System.Windows.Forms.Cursor]::Position
  $workArea = [System.Windows.SystemParameters]::WorkArea
  $window.Left = [Math]::Max($workArea.Left, [Math]::Min(($cursor.X - ($window.ActualWidth / 2)), ($workArea.Right - $window.ActualWidth - 8)))
  $window.Top = [Math]::Max($workArea.Top + 8, ($cursor.Y - $window.ActualHeight - 5))
}

$tray.Add_MouseClick({
  param($sender, $event)
  if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
    if ($script:card -and $script:card.IsVisible) {
      if ($script:autoHideTimer) { $script:autoHideTimer.Stop() }
      $script:card.Hide()
    } else {
      Show-Card (Get-StatusMessage) $false $true $true
    }
  }
})

# Windows can handle a right click on a notification-area icon differently from
# a normal MouseClick. Listening on MouseUp makes the small tray menu reliable.
$tray.Add_MouseUp({
  param($sender, $event)
  if ($event.Button -eq [System.Windows.Forms.MouseButtons]::Right) {
    Show-TrayMenu
  }
})

$script:timer = New-Object System.Windows.Threading.DispatcherTimer
$script:timer.Interval = [TimeSpan]::FromSeconds(1)
$script:timer.Add_Tick({
  if ($script:waitingForReturn) {
    if ([MyTimerInputState]::GetIdleMilliseconds() -le 2000) { End-Rest }
    return
  }
  if ($script:restEnds) {
    $remaining = [Math]::Max(0, [Math]::Ceiling(($script:restEnds - [DateTime]::Now).TotalSeconds))
    if ($script:restLabel) { $script:restLabel.Text = Get-RestLabel $remaining }
    if ($remaining -le 0) {
      $idleForRest = [MyTimerInputState]::GetIdleMilliseconds() -ge (($script:restDurationSeconds - 1) * 1000)
      # Demo mode uses a shorter rest duration, but it should preserve the
      # same "wait until you return" behavior as a normal five-minute reset.
      if ($idleForRest) { Wait-ForReturn } else { End-Rest }
    }
    return
  }
  if (Test-Quiet) {
    if ($script:nextReset -le [DateTime]::Now) { $script:pendingReset = $true }
    $script:quietWasActive = $true
    Update-Tray
    return
  }
  if ($script:quietWasActive) {
    $script:quietWasActive = $false
    if ($script:pendingReset -or $script:nextReset -le [DateTime]::Now) {
      $script:pendingReset = $false
      $waitSeconds = if ($script:isDemo) { 5 } else { 2 * 60 }
      $script:nextReset = [DateTime]::Now.AddSeconds($waitSeconds)
      $script:headsUpShown = $true
      $waitMessage = if ($script:isDemo) { 'Your reset waited. Starting in 5 sec.' } else { 'Your reset waited. Starting in 2 min.' }
      Show-Card $waitMessage $false $true
    }
  }
  $seconds = [Math]::Ceiling(($script:nextReset - [DateTime]::Now).TotalSeconds)
  if ($script:cardShowsLiveCountdown -and $script:card -and $script:card.IsVisible -and $script:card.FindName('CompactStatusPanel').Visibility -eq 'Visible') {
    $script:card.FindName('CompactStatusText').Text = Get-StatusMessage
    $script:card.UpdateLayout()
  }
  if ($seconds -le 600 -and -not $script:headsUpShown) { $script:headsUpShown = $true; Show-Card 'A small reset in 10 min.' $false $true }
  if ($seconds -le 15 -and $seconds -gt 0) {
    $countdownMessage = "Break starts in $seconds sec"
    if ($script:card -and $script:card.IsVisible -and $script:card.FindName('CountdownPanel').Visibility -eq 'Visible') {
      $script:card.FindName('CountdownText').Text = $countdownMessage
      $script:card.UpdateLayout()
    } else {
      Show-Card $countdownMessage $true $false
    }
  }
  if ($seconds -le 0) { Start-Rest }
  Update-Tray
})
$script:timer.Start()
$startupBubble = New-Object System.Windows.Threading.DispatcherTimer
$startupBubble.Interval = [TimeSpan]::FromMilliseconds(350)
$startupBubble.Add_Tick({
  $startupBubble.Stop()
  Show-Card "$(Get-CountdownText) until your break" $false $true
})
$startupBubble.Start()
[System.Windows.Threading.Dispatcher]::Run()
