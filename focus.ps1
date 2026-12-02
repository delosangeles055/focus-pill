# Focus - one step at a time, in a glossy pill at the top of the screen.
#   Launcher : make a new workflow, or pick one from your history
#   Pill     : click = done/next, drag = move, scroll = resize, hover = details,
#              right-click = menu (back, restart, colors, size, edit, workflows)
param([string]$Snapshot)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
Remove-TypeData System.Array -ErrorAction SilentlyContinue   # PS 5.1 JSON array fix

$dir          = if ($FocusDir) { $FocusDir } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$dataFile     = Join-Path $dir 'workflows.json'
$settingsFile = Join-Path $dir 'settings.json'
$logFile      = Join-Path $dir 'error.log'

# ---------- single instance ----------
if (-not $Snapshot) {
    $script:mutex = New-Object System.Threading.Mutex($false, 'Local\FocusPillApp')
    $owned = $false
    try { $owned = $script:mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { exit }
}

$app = New-Object System.Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
$app.Add_DispatcherUnhandledException({
    param($s, $e)
    Add-Content -Path $logFile -Value ("[{0}] {1}" -f (Get-Date), $e.Exception)
    $e.Handled = $true
})

# ---------- colors ----------
$Themes = [ordered]@{
    'Aqua'      = @('#8FE6FF', '#0A7FD0')
    'Leaf'      = @('#D2FA8C', '#2F9E3A')
    'Sunshine'  = @('#FFF7A8', '#F2B200')
    'Bubblegum' = @('#FFC8EE', '#D93E97')
    'Grape'     = @('#DCC6FF', '#6A3BCF')
    'Graphite'  = @('#9AA6B2', '#1C242D')
}
function ConvertTo-Color([string]$hex) { [System.Windows.Media.ColorConverter]::ConvertFromString($hex) }
function New-Brush([string]$hex) { New-Object System.Windows.Media.SolidColorBrush (ConvertTo-Color $hex) }
function Join-Color($a, $b, [double]$t) {
    [System.Windows.Media.Color]::FromRgb(
        [byte][math]::Round($a.R + ($b.R - $a.R) * $t),
        [byte][math]::Round($a.G + ($b.G - $a.G) * $t),
        [byte][math]::Round($a.B + ($b.B - $a.B) * $t))
}
function New-Vertical([object[]]$stops) {
    # stops: color, offset, color, offset ...  (colors may be hex strings or Color)
    $g = New-Object System.Windows.Media.LinearGradientBrush
    $g.StartPoint = New-Object System.Windows.Point(0, 0)
    $g.EndPoint   = New-Object System.Windows.Point(0, 1)
    for ($k = 0; $k -lt $stops.Count; $k += 2) {
        $c = $stops[$k]; if ($c -is [string]) { $c = ConvertTo-Color $c }
        $g.GradientStops.Add((New-Object System.Windows.Media.GradientStop($c, [double]$stops[$k + 1])))
    }
    $g
}
function Get-Theme([string]$name) {
    if ($name -eq 'Custom' -and $script:settings.custom) {
        $b = ConvertTo-Color $script:settings.custom
        $t = Join-Color $b ([System.Windows.Media.Colors]::White) 0.55
    } else {
        if (-not $Themes.Contains($name)) { $name = 'Aqua' }
        $t = ConvertTo-Color $Themes[$name][0]; $b = ConvertTo-Color $Themes[$name][1]
    }
    $lum  = (0.2126 * $b.R + 0.7152 * $b.G + 0.0722 * $b.B) / 255
    $text = if ($lum -gt 0.6) { ConvertTo-Color '#FF1B2B3A' } else { [System.Windows.Media.Colors]::White }
    if ($script:settings.textColor) { try { $text = ConvertTo-Color $script:settings.textColor } catch {} }
    # Dark = the text is dark (so its soft shadow should be light)
    $dark = ((0.2126 * $text.R + 0.7152 * $text.G + 0.0722 * $text.B) / 255) -lt 0.5
    @{ Top = $t; Bottom = $b; Text = $text; Dark = $dark }
}

# ---------- settings + data ----------
$script:settings = [pscustomobject]@{ theme = 'Aqua'; custom = $null; scale = 1.0; activeId = $null; textColor = $null }
if (Test-Path $settingsFile) {
    try {
        $s = Get-Content $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in 'theme', 'custom', 'scale', 'activeId', 'textColor') { if ($s.PSObject.Properties[$p]) { $script:settings.$p = $s.$p } }
    } catch {}
}
function Write-FileAtomic([string]$path, [string]$text) {
    # write a temp file next to the target, then swap it in, so a crash mid-save never leaves a half-written file
    if ($Snapshot) { return }   # -Snapshot is read-only
    $tmp = $path + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $text, (New-Object System.Text.UTF8Encoding($false)))
    if ([System.IO.File]::Exists($path)) {
        try { [System.IO.File]::Replace($tmp, $path, $null) }
        catch { [System.IO.File]::Copy($tmp, $path, $true); [System.IO.File]::Delete($tmp) }
    } else { [System.IO.File]::Move($tmp, $path) }
}
function Save-Settings { Write-FileAtomic $settingsFile ($script:settings | ConvertTo-Json) }

$script:workflows = New-Object System.Collections.ArrayList
# together = runs at the same time as the step above.  pos = "x,y" when this step's small pill is detached.
function New-Step($title, $details, $together, $pos) {
    [pscustomobject]@{ title = [string]$title; details = [string]$details; together = ($together -eq $true); pos = [string]$pos }
}
# current = start of the step (or together-group) in progress.  ticked = steps ticked off out of order
# (inside a group, or pinned ones).  pinned = steps shown on the side right now, outside the normal order.
function New-Workflow($name, $steps) {
    [pscustomobject]@{ id = [guid]::NewGuid().ToString(); name = [string]$name; steps = @($steps)
                       created = (Get-Date).ToString('o'); lastRun = $null; current = 0; done = $false; timers = @()
                       ticked = @(); pinned = @(); hideExtras = $false; runSeconds = 0.0; startedAt = $null; finishedAt = $null }
}
function Set-Default($o, [string]$name, $value) { if (-not $o.PSObject.Properties[$name]) { $o | Add-Member -NotePropertyName $name -NotePropertyValue $value } }
function ConvertTo-IntList($list) { @($list) | Where-Object { $null -ne $_ } | ForEach-Object { [int]$_ } }
function Get-Group($wf, [int]$i) {
    # the together-group holding step i, as @(first, last)
    $st = @($wf.steps); $a = $i; $b = $i
    while ($a -gt 0 -and $st[$a].together) { $a-- }
    while ($b + 1 -lt $st.Count -and $st[$b + 1].together) { $b++ }
    @($a, $b)
}
function Get-View($wf) {
    # works out what is on screen now, without changing anything:
    #   main = step on the big pill (-1 if only pinned steps are left), extras = small pills
    # plain loops and sets, no pipelines: this runs every second while a timer is on screen
    $n = @($wf.steps).Count
    $pinSet = [System.Collections.Generic.SortedSet[int]]::new()
    foreach ($x in @($wf.pinned)) { if ($null -ne $x) { $k = [int]$x; if ($k -ge 0 -and $k -lt $n) { [void]$pinSet.Add($k) } } }
    $tickList = [System.Collections.Generic.List[int]]::new()
    foreach ($x in @($wf.ticked)) { if ($null -ne $x) { $tickList.Add([int]$x) } }
    $tickSet = [System.Collections.Generic.HashSet[int]]::new($tickList)
    $cur = [math]::Max(0, [math]::Min([int]$wf.current, $n))
    if ($cur -lt $n) { $cur = (Get-Group $wf $cur)[0] }
    $main = -1; $open = [System.Collections.Generic.List[int]]::new()
    while ($cur -lt $n) {
        $g = Get-Group $wf $cur
        $open.Clear()
        for ($k = $g[0]; $k -le $g[1]; $k++) { if (-not $tickSet.Contains($k) -and -not $pinSet.Contains($k)) { $open.Add($k) } }
        if ($open.Count) { $main = $open[0]; break }
        $cur = $g[1] + 1
    }
    $extraSet = [System.Collections.Generic.SortedSet[int]]::new($pinSet)
    for ($k = 1; $k -lt $open.Count; $k++) { [void]$extraSet.Add($open[$k]) }
    $doneCount = 0
    for ($k = 0; $k -lt $n; $k++) { if (-not $pinSet.Contains($k) -and ($k -lt $cur -or $tickSet.Contains($k))) { $doneCount++ } }
    $tickedOut = [System.Collections.Generic.List[int]]::new()
    foreach ($k in $tickList) { if ($k -ge $cur -and $k -lt $n) { $tickedOut.Add($k) } }
    @{ n = $n; cur = $cur; main = $main; extras = [int[]]@($extraSet); doneCount = $doneCount
       done = ($main -lt 0 -and $pinSet.Count -eq 0)
       ticked = [int[]]@($tickedOut); pinned = [int[]]@($pinSet) }
}
function Format-Duration([double]$sec) {
    $s = [int][math]::Round([math]::Max(0, $sec))
    if ($s -lt 60) { "$s s" }
    elseif ($s -lt 3600) { '{0} min' -f [int][math]::Round($s / 60) }
    else { $m = [int][math]::Round($s / 60); '{0} h {1} min' -f [math]::Floor($m / 60), ($m % 60) }
}
# A timer covers a range of steps ("all", "3", "1-4"). mode = 'timer' (countdown) or 'stopwatch'.
function New-Timer($steps, $mode, $minutes, $id) {
    if (-not $id) { $id = [guid]::NewGuid().ToString() }
    $m = if ($mode -eq 'stopwatch') { 'stopwatch' } else { 'timer' }
    [pscustomobject]@{ id = [string]$id; steps = [string]$steps; mode = $m; minutes = [double]$minutes
                       elapsed = 0.0; paused = $false; alerted = $false }
}
function Get-Range([string]$spec, [int]$n) {
    # "all" / "" -> whole workflow, "3" -> step 3, "1-4" / "#1-#4" / "1 to 4" -> steps 1..4.  Returns @(from, to) or $null.
    $s = (($spec -replace '[#\s]', '') -replace '[\u2013\u2014]', '-' -replace '(?i)to', '-').ToLower()
    if (-not $s -or $s -eq 'all') { return @(1, $n) }
    if ($s -match '^(\d+)$') { $a = [int]$matches[1]; $b = $a }
    elseif ($s -match '^(\d+)-(\d+)$') { $a = [int]$matches[1]; $b = [int]$matches[2]; if ($a -gt $b) { $a, $b = $b, $a } }
    else { return $null }
    @($a, $b)
}
function Format-Range([string]$spec, [int]$n) {
    $r = Get-Range $spec $n
    if (-not $r) { return $spec }
    $a = [math]::Max(1, $r[0]); $b = [math]::Min($n, $r[1])
    if ($a -le 1 -and $b -ge $n) { 'the whole workflow' } elseif ($a -eq $b) { "step $a" } else { "steps $a-$b" }
}
function Get-StepTimer($wf) {
    # the timer whose range holds the step on the big pill (or $null)
    if (-not $wf -or $wf.done) { return $null }
    $v = Get-View $wf; if ($v.main -lt 0) { return $null }
    $n = $v.n; $cur = $v.main + 1
    foreach ($t in @($wf.timers)) {
        if (-not $t) { continue }
        $r = Get-Range $t.steps $n
        if ($r -and $cur -ge $r[0] -and $cur -le $r[1]) { return $t }
    }
    $null
}
function Reset-Timers($wf) { foreach ($t in @($wf.timers)) { if ($t) { $t.elapsed = 0.0; $t.paused = $false; $t.alerted = $false } } }
function Format-Clock([double]$sec) {
    $s = [int][math]::Floor([math]::Max(0, $sec))
    $h = [math]::Floor($s / 3600); $m = [math]::Floor(($s % 3600) / 60); $x = $s % 60
    if ($h -gt 0) { '{0}:{1:00}:{2:00}' -f $h, $m, $x } else { '{0}:{1:00}' -f $m, $x }
}
function Save-Data { Write-FileAtomic $dataFile (ConvertTo-Json -InputObject @($script:workflows) -Depth 6) }
function Read-Data {
    $script:workflows.Clear()
    if (Test-Path $dataFile) {
        $raw = Get-Content $dataFile -Raw -Encoding UTF8
        if ($raw -and $raw.Trim()) {
            (ConvertFrom-Json $raw) | ForEach-Object {
                $wf = $_
                $wf.steps = @(@($wf.steps) | Where-Object { $_ } | ForEach-Object { New-Step $_.title $_.details $_.together $_.pos })
                if ($wf.steps.Count) { $wf.steps[0].together = $false }
                Set-Default $wf 'ticked' @(); Set-Default $wf 'pinned' @(); Set-Default $wf 'hideExtras' $false
                Set-Default $wf 'runSeconds' 0.0; Set-Default $wf 'startedAt' $null; Set-Default $wf 'finishedAt' $null
                $wf.ticked = @(ConvertTo-IntList $wf.ticked); $wf.pinned = @(ConvertTo-IntList $wf.pinned)
                $wf.hideExtras = [bool]$wf.hideExtras; $wf.runSeconds = [double]$wf.runSeconds
                $tl = @()
                if ($wf.PSObject.Properties['timers']) {
                    $tl = @(@($wf.timers) | Where-Object { $_ } | ForEach-Object {
                        $t = New-Timer $_.steps $_.mode $_.minutes $_.id
                        $t.elapsed = [double]$_.elapsed; $t.paused = [bool]$_.paused; $t.alerted = [bool]$_.alerted
                        $t
                    })
                    $wf.timers = $tl
                } else { $wf | Add-Member -NotePropertyName timers -NotePropertyValue $tl }
                [void]$script:workflows.Add($wf)
            }
        }
        return
    }
    # first run: bring over the old one-file task list if it exists
    $old = Join-Path $dir 'tasks.txt'
    if (Test-Path $old) {
        $lines = @(Get-Content $old -Encoding UTF8 | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($lines.Count) {
            $wf = New-Workflow 'Video edit workflow' ($lines | ForEach-Object { New-Step $_ '' })
            [void]$script:workflows.Add($wf)
        }
    }
    Save-Data
}
function Find-Workflow($id) { foreach ($w in $script:workflows) { if ($w.id -eq $id) { return $w } }; $null }
function Get-Active { if ($script:settings.activeId) { Find-Workflow $script:settings.activeId } }
function Format-When($when) {
    if (-not $when) { return 'never' }
    try { $d = [datetime]$when } catch { return '' }
    $span = (Get-Date) - $d
    if ($span.TotalMinutes -lt 1) { 'just now' }
    elseif ($span.TotalHours -lt 1) { '{0} min ago' -f [int]$span.TotalMinutes }
    elseif ($span.TotalDays -lt 1 -and $d.Date -eq (Get-Date).Date) { 'today ' + $d.ToString('h:mm tt') }
    elseif ($span.TotalDays -lt 2) { 'yesterday ' + $d.ToString('h:mm tt') }
    else { $d.ToString('MMM d, h:mm tt') }
}
function Get-SortKey($wf) {
    $w = if ($wf.lastRun) { $wf.lastRun } else { $wf.created }
    try { [datetime]$w } catch { [datetime]::MinValue }
}
$dot = ' ' + [char]0x00B7 + ' '
$check = [string][char]0x2713

# =====================================================================
#  LAUNCHER WINDOW
# =====================================================================
$launcherXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Focus" Width="680" Height="740" MinWidth="540" MinHeight="540"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="CanResizeWithGrip" WindowStartupLocation="CenterScreen" FontFamily="Segoe UI">
  <Window.Resources>
    <Style x:Key="Aero" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Padding" Value="16,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="BorderBrush" Value="#AA0A4F8A"/>
      <Setter Property="Background">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#FF7FDCFF" Offset="0"/>
            <GradientStop Color="#FF1E93E2" Offset="0.5"/>
            <GradientStop Color="#FF0B72C8" Offset="0.51"/>
            <GradientStop Color="#FF35B0F5" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border Name="Bg" CornerRadius="14" Background="{TemplateBinding Background}"
                      BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1">
                <Border.Effect><DropShadowEffect BlurRadius="6" ShadowDepth="1.5" Direction="270" Opacity="0.3" Color="#00203A"/></Border.Effect>
              </Border>
              <Border CornerRadius="13,13,5,5" Margin="2,1,2,0" VerticalAlignment="Top" Height="11" IsHitTestVisible="False">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Color="#D0FFFFFF" Offset="0"/>
                    <GradientStop Color="#18FFFFFF" Offset="1"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <Border Name="Hover" CornerRadius="14" Background="#30FFFFFF" Opacity="0" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Hover" Property="Opacity" Value="1"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bg" Property="Opacity" Value="0.75"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="AeroGreen" TargetType="Button" BasedOn="{StaticResource Aero}">
      <Setter Property="BorderBrush" Value="#AA2A7A1A"/>
      <Setter Property="Background">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#FFC4F78A" Offset="0"/>
            <GradientStop Color="#FF5CC23A" Offset="0.5"/>
            <GradientStop Color="#FF3B9F24" Offset="0.51"/>
            <GradientStop Color="#FF72D64C" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Glass" TargetType="Button" BasedOn="{StaticResource Aero}">
      <Setter Property="Foreground" Value="#FF0B3A5C"/>
      <Setter Property="FontWeight" Value="Normal"/>
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="BorderBrush" Value="#9038A0E0"/>
      <Setter Property="Background">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
            <GradientStop Color="#FFFFFFFF" Offset="0"/>
            <GradientStop Color="#E0E4F5FF" Offset="0.5"/>
            <GradientStop Color="#E0D2EEFF" Offset="0.51"/>
            <GradientStop Color="#F0F2FBFF" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="GlassDanger" TargetType="Button" BasedOn="{StaticResource Glass}">
      <Setter Property="Foreground" Value="#FFC0392B"/>
    </Style>
    <Style x:Key="Round" TargetType="Button">
      <Setter Property="Width" Value="28"/>
      <Setter Property="Height" Value="28"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Ellipse Name="Bg" Stroke="#CCFFFFFF" StrokeThickness="1">
                <Ellipse.Fill>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Color="#90FFFFFF" Offset="0"/>
                    <GradientStop Color="#30FFFFFF" Offset="0.5"/>
                    <GradientStop Color="#10FFFFFF" Offset="0.51"/>
                    <GradientStop Color="#40FFFFFF" Offset="1"/>
                  </LinearGradientBrush>
                </Ellipse.Fill>
              </Ellipse>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bg" Property="Fill" Value="#80FF5A4A"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Field" TargetType="TextBox">
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Padding" Value="8,6"/>
      <Setter Property="Foreground" Value="#FF0B3A5C"/>
      <Setter Property="Background" Value="#E6FFFFFF"/>
      <Setter Property="BorderBrush" Value="#AA38A0E0"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
  </Window.Resources>

  <Grid Margin="10">
    <Border CornerRadius="20" Background="#FF2B9BEA">
      <Border.Effect><DropShadowEffect BlurRadius="18" ShadowDepth="4" Direction="270" Opacity="0.45" Color="#00243F"/></Border.Effect>
    </Border>
    <Border CornerRadius="20" BorderThickness="1" BorderBrush="#E6FFFFFF">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#FF1F8FE6" Offset="0"/>
          <GradientStop Color="#FF6CCBFF" Offset="0.32"/>
          <GradientStop Color="#FFD9F4FF" Offset="0.72"/>
          <GradientStop Color="#FFB9EC8E" Offset="0.9"/>
          <GradientStop Color="#FF58B94A" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Grid Name="Inner">
        <Canvas Name="Bubbles" ClipToBounds="True" IsHitTestVisible="False" Margin="8"/>
        <Ellipse Width="420" Height="260" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="-120,-110,0,0" IsHitTestVisible="False">
          <Ellipse.Fill>
            <RadialGradientBrush>
              <GradientStop Color="#70FFFFFF" Offset="0"/>
              <GradientStop Color="#00FFFFFF" Offset="1"/>
            </RadialGradientBrush>
          </Ellipse.Fill>
        </Ellipse>
        <Border CornerRadius="19,19,0,0" Height="90" VerticalAlignment="Top" IsHitTestVisible="False">
          <Border.Background>
            <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
              <GradientStop Color="#55FFFFFF" Offset="0"/>
              <GradientStop Color="#00FFFFFF" Offset="1"/>
            </LinearGradientBrush>
          </Border.Background>
        </Border>

        <Grid Margin="24,12,24,20">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
          </Grid.RowDefinitions>

          <!-- title bar -->
          <Grid Name="TitleBar" Background="Transparent" Height="36">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <Grid Width="20" Height="20" Margin="0,0,8,0">
                <Ellipse Stroke="#E6FFFFFF" StrokeThickness="1">
                  <Ellipse.Fill>
                    <RadialGradientBrush GradientOrigin="0.35,0.3">
                      <GradientStop Color="#FFFFFFFF" Offset="0"/>
                      <GradientStop Color="#FF7FE0FF" Offset="0.45"/>
                      <GradientStop Color="#FF2FB04A" Offset="1"/>
                    </RadialGradientBrush>
                  </Ellipse.Fill>
                </Ellipse>
              </Grid>
              <TextBlock Text="Focus" Foreground="White" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
              <Button Name="MinBtn" Style="{StaticResource Round}" Content="&#x2013;" Margin="0,0,8,0" ToolTip="Minimize"/>
              <Button Name="CloseBtn" Style="{StaticResource Round}" Content="&#x2715;" ToolTip="Close this window"/>
            </StackPanel>
          </Grid>

          <!-- heading -->
          <StackPanel Grid.Row="1" Margin="2,10,0,16">
            <TextBlock Name="Heading" Foreground="White" FontSize="28" FontWeight="Light">
              <TextBlock.Effect><DropShadowEffect BlurRadius="6" ShadowDepth="1" Direction="270" Opacity="0.45" Color="#003A66"/></TextBlock.Effect>
            </TextBlock>
            <TextBlock Name="SubHeading" Foreground="#F2FFFFFF" FontSize="13.5" Margin="1,4,0,0">
              <TextBlock.Effect><DropShadowEffect BlurRadius="4" ShadowDepth="1" Direction="270" Opacity="0.4" Color="#003A66"/></TextBlock.Effect>
            </TextBlock>
          </StackPanel>

          <!-- HOME VIEW -->
          <Grid Name="HomeView" Grid.Row="2">
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
              <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>
            <DockPanel LastChildFill="False">
              <Button Name="NewBtn" DockPanel.Dock="Left" Style="{StaticResource AeroGreen}" FontSize="15" Padding="22,8" Content="+  New workflow"/>
              <TextBlock DockPanel.Dock="Right" VerticalAlignment="Bottom" Text="Your workflows" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" Margin="0,0,6,0"/>
            </DockPanel>
            <Border Grid.Row="1" CornerRadius="16" Padding="12" Margin="0,12,0,12" Background="#59FFFFFF" BorderBrush="#C0FFFFFF" BorderThickness="1">
              <Grid>
                <ScrollViewer VerticalScrollBarVisibility="Auto">
                  <StackPanel Name="List"/>
                </ScrollViewer>
                <TextBlock Name="Empty" Visibility="Collapsed" HorizontalAlignment="Center" VerticalAlignment="Center" TextAlignment="Center"
                           Foreground="#FF2E5A7C" FontSize="14" TextWrapping="Wrap"
                           Text="No workflows yet.&#x0a;Click  + New workflow  to make your first one."/>
              </Grid>
            </Border>
            <Border Grid.Row="2" CornerRadius="14" Padding="14,8" Background="#8CFFFFFF" BorderBrush="#D0FFFFFF" BorderThickness="1">
              <DockPanel>
                <TextBlock Text="Pill color" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Center" Margin="0,0,10,0"/>
                <Button Name="CustomBtn" DockPanel.Dock="Right" Style="{StaticResource Glass}" Content="Custom color..."/>
                <Button Name="TextColorBtn" DockPanel.Dock="Right" Style="{StaticResource Glass}" Content="Text color..." Margin="0,0,6,0"/>
                <StackPanel Name="Swatches" Orientation="Horizontal" VerticalAlignment="Center"/>
              </DockPanel>
            </Border>
          </Grid>

          <!-- EDIT VIEW -->
          <Grid Name="EditView" Grid.Row="2" Visibility="Collapsed">
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>
            <TextBlock Text="Workflow name" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" Margin="2,0,0,5"/>
            <TextBox Name="NameBox" Grid.Row="1" Style="{StaticResource Field}"/>
            <DockPanel Grid.Row="2" Margin="0,14,0,6" LastChildFill="False">
              <TextBlock DockPanel.Dock="Left" Text="Steps" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Bottom" Margin="2,0,0,2"/>
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                <Button Name="PasteBtn" Style="{StaticResource Glass}" Content="Paste list" ToolTip="One step per line. Use  Step | details  to add details."/>
                <Button Name="TogetherBtn" Style="{StaticResource Glass}" Content="Together" Margin="6,0,0,0"
                        ToolTip="Make the selected steps run at the same time (click again to split them)"/>
                <Button Name="UpBtn" Style="{StaticResource Glass}" Content="&#x25B2;" Margin="6,0,0,0" ToolTip="Move selected step up"/>
                <Button Name="DownBtn" Style="{StaticResource Glass}" Content="&#x25BC;" Margin="6,0,0,0" ToolTip="Move selected step down"/>
                <Button Name="RemoveBtn" Style="{StaticResource GlassDanger}" Content="Remove" Margin="6,0,0,0" ToolTip="Remove selected steps"/>
              </StackPanel>
            </DockPanel>
            <Border Grid.Row="3" CornerRadius="12" Padding="4" Background="#A6FFFFFF" BorderBrush="#D0FFFFFF" BorderThickness="1">
              <DataGrid Name="StepsGrid" AutoGenerateColumns="False" CanUserAddRows="True" CanUserDeleteRows="True"
                        CanUserSortColumns="False" CanUserReorderColumns="False" CanUserResizeRows="False"
                        GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="#3338A0E0"
                        Background="Transparent" RowBackground="#E6FFFFFF" AlternatingRowBackground="#D9EEF8FF"
                        BorderThickness="0" FontSize="13" SelectionMode="Extended" Foreground="#FF0B3A5C"
                        HeadersVisibility="All" RowHeaderWidth="30">
                <DataGrid.RowHeaderStyle>
                  <Style TargetType="DataGridRowHeader">
                    <Setter Property="Background" Value="#00FFFFFF"/>
                    <Setter Property="Foreground" Value="#FF5A7A94"/>
                    <Setter Property="FontSize" Value="12"/>
                    <Setter Property="HorizontalContentAlignment" Value="Center"/>
                    <Setter Property="BorderThickness" Value="0"/>
                  </Style>
                </DataGrid.RowHeaderStyle>
                <DataGrid.ColumnHeaderStyle>
                  <Style TargetType="DataGridColumnHeader">
                    <Setter Property="Background" Value="#00FFFFFF"/>
                    <Setter Property="Foreground" Value="#FF0B3A5C"/>
                    <Setter Property="FontWeight" Value="SemiBold"/>
                    <Setter Property="Padding" Value="8,6"/>
                    <Setter Property="BorderThickness" Value="0,0,0,1"/>
                    <Setter Property="BorderBrush" Value="#5538A0E0"/>
                  </Style>
                </DataGrid.ColumnHeaderStyle>
                <DataGrid.Columns>
                  <DataGridTextColumn Header="Step" Binding="{Binding Step}" Width="*" MinWidth="180">
                    <DataGridTextColumn.ElementStyle>
                      <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Margin" Value="6,5"/></Style>
                    </DataGridTextColumn.ElementStyle>
                  </DataGridTextColumn>
                  <DataGridTextColumn Header="Details (shows on hover)" Binding="{Binding Details}" Width="1.4*" MinWidth="220">
                    <DataGridTextColumn.ElementStyle>
                      <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Margin" Value="6,5"/></Style>
                    </DataGridTextColumn.ElementStyle>
                    <DataGridTextColumn.EditingElementStyle>
                      <Style TargetType="TextBox"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="AcceptsReturn" Value="True"/></Style>
                    </DataGridTextColumn.EditingElementStyle>
                  </DataGridTextColumn>
                  <DataGridTemplateColumn Header="With above" Width="92" MinWidth="92">
                    <DataGridTemplateColumn.CellTemplate>
                      <DataTemplate>
                        <CheckBox IsChecked="{Binding Together, UpdateSourceTrigger=PropertyChanged}" HorizontalAlignment="Center" VerticalAlignment="Center"
                                  Margin="0,5" ToolTip="Runs at the same time as the step above"/>
                      </DataTemplate>
                    </DataGridTemplateColumn.CellTemplate>
                  </DataGridTemplateColumn>
                </DataGrid.Columns>
              </DataGrid>
            </Border>
            <TextBlock Grid.Row="4" Foreground="#FF1E4A2A" FontSize="12" TextWrapping="Wrap" Margin="2,8,0,0"
                       Text="Type each step in the empty row at the bottom (double-click a cell to edit). Details are optional - they show in small text when you hover the pill."/>
            <Border Grid.Row="5" CornerRadius="12" Padding="10,8,10,8" Margin="0,10,0,0" Background="#A6FFFFFF" BorderBrush="#D0FFFFFF" BorderThickness="1">
              <StackPanel>
                <DockPanel LastChildFill="False">
                  <TextBlock DockPanel.Dock="Left" Text="Timers &amp; stopwatches" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Center" Margin="2,0,0,0"/>
                  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                    <Button Name="AddTimerBtn" Style="{StaticResource Glass}" Content="+ Timer"
                            ToolTip="Count down over the selected steps (or the whole workflow if none are selected)"/>
                    <Button Name="AddWatchBtn" Style="{StaticResource Glass}" Content="+ Stopwatch" Margin="6,0,0,0"
                            ToolTip="Count up over the selected steps (or the whole workflow if none are selected)"/>
                  </StackPanel>
                </DockPanel>
                <TextBlock Name="TimersEmpty" Foreground="#FF2E5A7C" FontSize="11.5" TextWrapping="Wrap" Margin="2,6,0,0"
                           Text="None yet. Select steps above (Shift or Ctrl-click for a group), then add a timer or stopwatch. Steps can be typed too: 1-4, 3, or all."/>
                <ScrollViewer MaxHeight="112" VerticalScrollBarVisibility="Auto">
                  <StackPanel Name="TimerRows"/>
                </ScrollViewer>
              </StackPanel>
            </Border>
            <StackPanel Grid.Row="6" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
              <Button Name="CancelBtn" Style="{StaticResource Glass}" Content="Cancel"/>
              <Button Name="SaveBtn" Style="{StaticResource Glass}" Content="Save" Margin="8,0,0,0"/>
              <Button Name="SaveStartBtn" Style="{StaticResource AeroGreen}" Content="Save &amp; start" FontSize="14" Padding="20,7" Margin="8,0,0,0"/>
            </StackPanel>
          </Grid>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@
$launcher = [Windows.Markup.XamlReader]::Parse($launcherXaml)
foreach ($n in 'TitleBar','MinBtn','CloseBtn','Heading','SubHeading','HomeView','EditView','NewBtn','List','Empty',
               'Swatches','CustomBtn','NameBox','PasteBtn','UpBtn','DownBtn','RemoveBtn','StepsGrid','CancelBtn',
               'SaveBtn','SaveStartBtn','Bubbles','Inner','AddTimerBtn','AddWatchBtn','TimersEmpty','TimerRows',
               'TogetherBtn','TextColorBtn') {
    Set-Variable -Name ('L_' + $n) -Value $launcher.FindName($n) -Scope Script
}

# keep glows and bubbles inside the rounded frame
$L_Inner.Add_SizeChanged({
    $L_Inner.Clip = New-Object System.Windows.Media.RectangleGeometry(
        (New-Object System.Windows.Rect(0, 0, $L_Inner.ActualWidth, $L_Inner.ActualHeight)), 19, 19)
})

# floating bubbles: one controllable storyboard, capped at 24 fps, paused while the launcher is hidden or minimized
$bubbleSb = New-Object System.Windows.Media.Animation.Storyboard
[System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($bubbleSb, 24)
$script:bubblesStarted = $false
$rand = New-Object System.Random 7
for ($k = 0; $k -lt 12; $k++) {
    $d = $rand.Next(22, 120)
    $e = New-Object System.Windows.Shapes.Ellipse
    $e.Width = $d; $e.Height = $d
    $rg = New-Object System.Windows.Media.RadialGradientBrush
    $rg.GradientOrigin = New-Object System.Windows.Point(0.33, 0.28)
    $rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop((ConvertTo-Color '#C0FFFFFF'), 0)))
    $rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop((ConvertTo-Color '#14FFFFFF'), 0.62)))
    $rg.GradientStops.Add((New-Object System.Windows.Media.GradientStop((ConvertTo-Color '#50FFFFFF'), 1)))
    $e.Fill = $rg; $e.Stroke = New-Brush '#60FFFFFF'; $e.StrokeThickness = 1
    $x = $rand.Next(0, 620); $y = $rand.Next(60, 660)
    [System.Windows.Controls.Canvas]::SetLeft($e, $x); [System.Windows.Controls.Canvas]::SetTop($e, $y)
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation($y, ($y - $rand.Next(25, 70)), (New-Object System.Windows.Duration([TimeSpan]::FromSeconds($rand.Next(5, 12)))))
    $a.AutoReverse = $true
    $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $ease = New-Object System.Windows.Media.Animation.SineEase; $ease.EasingMode = 'EaseInOut'; $a.EasingFunction = $ease
    [System.Windows.Media.Animation.Storyboard]::SetTarget($a, $e)
    [System.Windows.Media.Animation.Storyboard]::SetTargetProperty($a, (New-Object System.Windows.PropertyPath([System.Windows.Controls.Canvas]::TopProperty)))
    $bubbleSb.Children.Add($a)
    [void]$L_Bubbles.Children.Add($e)
}
function Update-Bubbles {
    $run = $launcher.IsVisible -and $launcher.WindowState -ne 'Minimized'
    if ($run) {
        if (-not $script:bubblesStarted) { $bubbleSb.Begin($L_Bubbles, $true); $script:bubblesStarted = $true }
        else { $bubbleSb.Resume($L_Bubbles) }
    } elseif ($script:bubblesStarted) { $bubbleSb.Pause($L_Bubbles) }
}
$launcher.Add_IsVisibleChanged({ Update-Bubbles })
$launcher.Add_StateChanged({ Update-Bubbles })

# steps table
$stepsTable = New-Object System.Data.DataTable
[void]$stepsTable.Columns.Add('Step', [string])
[void]$stepsTable.Columns.Add('Details', [string])
$stepsTable.Columns.Add('Together', [bool]).DefaultValue = $false
$stepsTable.Columns.Add('Pos', [string]).DefaultValue = ''   # not shown: keeps a detached pill's spot
$L_StepsGrid.ItemsSource = $stepsTable.DefaultView
$script:editingId = $null

# step numbers in the row headers (so timer ranges like 1-4 are easy to read)
function Update-RowNumbers {
    $gen = $L_StepsGrid.ItemContainerGenerator
    for ($k = 0; $k -lt $L_StepsGrid.Items.Count; $k++) {
        $row = $gen.ContainerFromIndex($k)
        if ($row) { $row.Header = $(if ($L_StepsGrid.Items[$k] -is [System.Data.DataRowView]) { [string]($k + 1) } else { '' }) }
    }
}
$L_StepsGrid.Add_LoadingRow({
    param($s, $e)
    $k = $e.Row.GetIndex()
    $e.Row.Header = $(if ($e.Row.Item -is [System.Data.DataRowView]) { [string]($k + 1) } else { '' })
})
$stepsTable.Add_RowDeleted({ [void]$L_StepsGrid.Dispatcher.BeginInvoke([action]{ Update-RowNumbers }, 'Background') })
$L_StepsGrid.Add_InitializingNewItem({ [void]$L_StepsGrid.Dispatcher.BeginInvoke([action]{ Update-RowNumbers }, 'Background') })

# ---------- timer rows in the editor ----------
$script:timerRows = New-Object System.Collections.ArrayList
function Update-TimersEmpty { $L_TimersEmpty.Visibility = $(if ($script:timerRows.Count) { 'Collapsed' } else { 'Visible' }) }
function Add-TimerRow($spec, [string]$mode, $minutes, $id) {
    $row = @{ id = $id }
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'; $sp.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)

    $lbl = New-Tb 'Steps' 12.5 '#FF0B3A5C'; $lbl.VerticalAlignment = 'Center'; $lbl.Margin = New-Object System.Windows.Thickness(2, 0, 6, 0)
    $rng = New-Object System.Windows.Controls.TextBox
    $rng.Text = [string]$spec; $rng.Width = 70; $rng.FontSize = 13; $rng.Padding = New-Object System.Windows.Thickness(5, 3, 5, 3)
    $rng.ToolTip = 'Which steps: 1-4, 3, or all'

    $cb = New-Object System.Windows.Controls.ComboBox
    [void]$cb.Items.Add('Timer'); [void]$cb.Items.Add('Stopwatch')
    $cb.SelectedIndex = $(if ($mode -eq 'stopwatch') { 1 } else { 0 })
    $cb.Width = 104; $cb.FontSize = 13; $cb.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0); $cb.VerticalContentAlignment = 'Center'

    $mins = New-Object System.Windows.Controls.TextBox
    $mins.Text = $(if ($minutes) { [string]$minutes } else { '25' }); $mins.Width = 52; $mins.FontSize = 13
    $mins.Padding = New-Object System.Windows.Thickness(5, 3, 5, 3); $mins.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0)
    $mins.HorizontalContentAlignment = 'Right'; $mins.ToolTip = 'Minutes to count down from'
    $minLbl = New-Tb 'min' 12.5 '#FF0B3A5C'; $minLbl.VerticalAlignment = 'Center'; $minLbl.Margin = New-Object System.Windows.Thickness(5, 0, 0, 0)

    $rm = New-Object System.Windows.Controls.Button
    $rm.Content = 'Remove'; $rm.Style = $launcher.FindResource('GlassDanger'); $rm.Margin = New-Object System.Windows.Thickness(12, 0, 0, 0)

    foreach ($c in $lbl, $rng, $cb, $mins, $minLbl, $rm) { [void]$sp.Children.Add($c) }
    $row.panel = $sp; $row.range = $rng; $row.mode = $cb; $row.mins = $mins; $row.minLbl = $minLbl
    $cb.Tag = $row; $rm.Tag = $row
    $cb.Add_SelectionChanged({
        $r = $this.Tag; $v = $(if ($this.SelectedIndex -eq 1) { 'Collapsed' } else { 'Visible' })
        $r.mins.Visibility = $v; $r.minLbl.Visibility = $v
    })
    $rm.Add_Click({ $r = $this.Tag; $L_TimerRows.Children.Remove($r.panel); $script:timerRows.Remove($r); Update-TimersEmpty })
    if ($mode -eq 'stopwatch') { $mins.Visibility = 'Collapsed'; $minLbl.Visibility = 'Collapsed' }

    [void]$script:timerRows.Add($row)
    [void]$L_TimerRows.Children.Add($sp)
    Update-TimersEmpty
    $row
}
function Get-SelectedRange {
    # selected step rows -> "3" or "1-4" (first to last selected); nothing selected -> "all"
    $idx = @(foreach ($it in $L_StepsGrid.SelectedItems) { if ($it -is [System.Data.DataRowView]) { $L_StepsGrid.Items.IndexOf($it) + 1 } }) | Sort-Object
    if (-not $idx.Count) { return 'all' }
    if ($idx[0] -eq $idx[-1]) { "$($idx[0])" } else { "$($idx[0])-$($idx[-1])" }
}
function Add-TimerFromSelection([string]$mode) {
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $r = Add-TimerRow (Get-SelectedRange) $mode 25 $null
    if ($mode -ne 'stopwatch') { [void]$r.mins.Focus(); $r.mins.SelectAll() }
}

function New-Tb([string]$text, [double]$size, [string]$color, [string]$weight = 'Normal') {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontSize = $size; $t.Foreground = New-Brush $color
    $t.FontWeight = [System.Windows.FontWeights]::$weight
    $t.TextTrimming = 'CharacterEllipsis'
    $t
}
function New-Btn($content, [string]$style, $tag, [scriptblock]$onClick) {
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $content; $b.Style = $launcher.FindResource($style); $b.Tag = $tag
    $b.Margin = New-Object System.Windows.Thickness(6, 0, 0, 0)
    $b.Add_Click($onClick)
    $b
}
function New-ProgressBar([int]$doneCount, [int]$total, [bool]$finished) {
    $track = New-Object System.Windows.Controls.Border
    $track.Height = 5; $track.CornerRadius = New-Object System.Windows.CornerRadius(2.5)
    $track.Background = New-Brush '#3338A0E0'
    $track.Margin = New-Object System.Windows.Thickness(0, 8, 30, 0)
    $g = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength([math]::Max(0, $doneCount), 'Star')
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = New-Object System.Windows.GridLength([math]::Max(0, $total - $doneCount), 'Star')
    $g.ColumnDefinitions.Add($c0); $g.ColumnDefinitions.Add($c1)
    $fill = New-Object System.Windows.Controls.Border
    $fill.CornerRadius = New-Object System.Windows.CornerRadius(2.5)
    $fill.Background = if ($finished) { New-Vertical @('#FFB5F27A', 0, '#FF3EA526', 1) } else { New-Vertical @('#FF8FE6FF', 0, '#FF0B72C8', 1) }
    [void]$g.Children.Add($fill)
    $track.Child = $g
    $track
}

function Update-List {
    $L_List.Children.Clear()
    $sorted = @($script:workflows | Sort-Object -Property @{ Expression = { Get-SortKey $_ }; Descending = $true })
    $L_Empty.Visibility = if ($sorted.Count) { 'Collapsed' } else { 'Visible' }
    foreach ($wf in $sorted) {
        $steps = @($wf.steps); $n = $steps.Count
        $v = Get-View $wf
        $i = $v.main; $finished = [bool]$wf.done -and $n -gt 0

        $card = New-Object System.Windows.Controls.Border
        $card.CornerRadius = New-Object System.Windows.CornerRadius(14)
        $card.Padding = New-Object System.Windows.Thickness(16, 11, 12, 12)
        $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
        $card.Background = New-Vertical @('#F2FFFFFF', 0, '#B8FFFFFF', 1)
        $card.BorderBrush = New-Brush '#FFFFFFFF'; $card.BorderThickness = New-Object System.Windows.Thickness(1)
        $sh = New-Object System.Windows.Media.Effects.DropShadowEffect
        $sh.BlurRadius = 8; $sh.ShadowDepth = 1.5; $sh.Direction = 270; $sh.Opacity = 0.22; $sh.Color = ConvertTo-Color '#003A66'
        $card.Effect = $sh

        $g = New-Object System.Windows.Controls.Grid
        $c0 = New-Object System.Windows.Controls.ColumnDefinition; $c0.Width = New-Object System.Windows.GridLength(1, 'Star')
        $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = [System.Windows.GridLength]::Auto
        $g.ColumnDefinitions.Add($c0); $g.ColumnDefinitions.Add($c1)

        $left = New-Object System.Windows.Controls.StackPanel
        [void]$left.Children.Add((New-Tb $wf.name 16 '#FF0B3A5C' 'SemiBold'))
        if ($finished) {
            $status = "Finished $check" + $dot + "$n steps"
            if ([double]$wf.runSeconds -ge 1) { $status += $dot + 'took ' + (Format-Duration (Get-RunSeconds $wf)) }
            $status += $dot + (Format-When $wf.lastRun)
        }
        elseif ($wf.lastRun -and $i -ge 0) { $status = "Step $($i + 1) of $n" + $dot + 'last worked on ' + (Format-When $wf.lastRun) }
        elseif ($wf.lastRun) { $status = "$($v.extras.Count) pinned left" + $dot + 'last worked on ' + (Format-When $wf.lastRun) }
        else { $status = "$n steps" + $dot + 'not started yet' }
        $tc = @($wf.timers | Where-Object { $_ }).Count
        if ($tc) { $status += $dot + $(if ($tc -eq 1) { '1 timer' } else { "$tc timers" }) }
        $st = New-Tb $status 12 '#FF2E5A7C'; $st.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
        [void]$left.Children.Add($st)
        if (-not $finished -and $wf.lastRun -and $i -ge 0) {
            $nowTxt = 'Now: ' + $steps[$i].title
            if ($v.extras.Count) { $nowTxt += "  (+$($v.extras.Count) alongside)" }
            $now = New-Tb $nowTxt 12 '#FF0B72C8' 'SemiBold'
            $now.Margin = New-Object System.Windows.Thickness(0, 3, 0, 0)
            [void]$left.Children.Add($now)
        }
        [void]$left.Children.Add((New-ProgressBar $v.doneCount $n $finished))
        [void]$g.Children.Add($left)

        $right = New-Object System.Windows.Controls.StackPanel
        $right.Orientation = 'Horizontal'; $right.VerticalAlignment = 'Center'
        $primary = if ($finished) { 'Start again' } elseif ($wf.lastRun -and $v.doneCount -gt 0) { 'Resume' } else { 'Start' }
        [void]$right.Children.Add((New-Btn $primary 'Aero' $wf.id { Start-Workflow $this.Tag }))
        [void]$right.Children.Add((New-Btn 'Edit' 'Glass' $wf.id { Show-Editor $this.Tag }))
        [void]$right.Children.Add((New-Btn 'Copy' 'Glass' $wf.id { Copy-Workflow $this.Tag }))
        [void]$right.Children.Add((New-Btn 'Delete' 'GlassDanger' $wf.id { Remove-Workflow $this.Tag }))
        [System.Windows.Controls.Grid]::SetColumn($right, 1)
        [void]$g.Children.Add($right)

        $card.Child = $g
        [void]$L_List.Children.Add($card)
    }
}

function Update-Swatches {
    $L_Swatches.Children.Clear()
    $names = @($Themes.Keys)
    if ($script:settings.custom) { $names += 'Custom' }
    foreach ($nm in $names) {
        $th = Get-Theme $nm
        $sel = ($nm -eq $script:settings.theme)
        $b = New-Object System.Windows.Controls.Border
        $b.Width = 28; $b.Height = 28; $b.CornerRadius = New-Object System.Windows.CornerRadius(14)
        $b.Margin = New-Object System.Windows.Thickness(3, 0, 3, 0)
        $b.Cursor = [System.Windows.Input.Cursors]::Hand
        $b.Tag = $nm; $b.ToolTip = $nm
        $b.Background = New-Vertical @($th.Top, 0, $th.Bottom, 1)
        $b.BorderBrush = if ($sel) { New-Brush '#FF0B3A5C' } else { New-Brush '#F0FFFFFF' }
        $b.BorderThickness = New-Object System.Windows.Thickness($(if ($sel) { 2.5 } else { 1.5 }))
        $gl = New-Object System.Windows.Controls.Border
        $gl.Height = 11; $gl.VerticalAlignment = 'Top'
        $gl.CornerRadius = New-Object System.Windows.CornerRadius(12, 12, 5, 5)
        $gl.Margin = New-Object System.Windows.Thickness(2, 1, 2, 0)
        $gl.Background = New-Vertical @('#D0FFFFFF', 0, '#10FFFFFF', 1)
        $b.Child = $gl
        $b.Add_MouseLeftButtonUp({ Set-ThemeName $this.Tag })
        [void]$L_Swatches.Children.Add($b)
    }
}

function Show-Home {
    $L_EditView.Visibility = 'Collapsed'; $L_HomeView.Visibility = 'Visible'
    $L_Heading.Text = 'What are we focusing on today?'
    $L_SubHeading.Text = 'Start a new workflow, or pick one you have done before.'
    Update-List; Update-Swatches
}
function Show-Launcher {
    Show-Home
    if (-not $launcher.IsVisible) { $launcher.Show() }
    if ($launcher.WindowState -eq 'Minimized') { $launcher.WindowState = 'Normal' }
    [void]$launcher.Activate()
}
function Show-Editor($id) {
    $script:editingId = $id
    $stepsTable.Rows.Clear()
    $script:timerRows.Clear(); $L_TimerRows.Children.Clear()
    if ($id) {
        $wf = Find-Workflow $id
        $L_NameBox.Text = $wf.name
        foreach ($s in @($wf.steps)) {
            $r = $stepsTable.NewRow(); $r['Step'] = $s.title; $r['Details'] = $s.details
            $r['Together'] = [bool]$s.together; $r['Pos'] = [string]$s.pos
            $stepsTable.Rows.Add($r)
        }
        foreach ($t in @($wf.timers)) { if ($t) { [void](Add-TimerRow $t.steps $t.mode $t.minutes $t.id) } }
        $L_Heading.Text = 'Edit workflow'
    } else {
        $L_NameBox.Text = ''
        $L_Heading.Text = 'New workflow'
    }
    $L_SubHeading.Text = 'Name it, list the steps in order, then start. You will only see one step at a time.'
    Update-TimersEmpty
    $L_HomeView.Visibility = 'Collapsed'; $L_EditView.Visibility = 'Visible'
    [void]$L_NameBox.Focus()
}
function Read-TimerRows([int]$n, $oldTimers) {
    # editor rows -> timer objects; shows a message and returns $null if something doesn't add up
    $list = @()
    foreach ($row in $script:timerRows) {
        $spec = $row.range.Text.Trim()
        $r = Get-Range $spec $n
        if (-not $r -or $r[0] -lt 1 -or $r[1] -gt $n) {
            [void][System.Windows.MessageBox]::Show("Timer steps `"$spec`" don't fit this workflow. Use a step number from 1 to $n, a range like 1-$n, or all.", 'Focus')
            return $null
        }
        $mode = if ($row.mode.SelectedIndex -eq 1) { 'stopwatch' } else { 'timer' }
        $min = 0.0
        if ($mode -eq 'timer') {
            # "12.5" works everywhere; "12,5" works too on comma-decimal systems
            $txtMin = $row.mins.Text.Trim(); $fl = [System.Globalization.NumberStyles]::Float
            $ok = [double]::TryParse($txtMin, $fl, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$min)
            if (-not $ok) { $ok = [double]::TryParse($txtMin, $fl, [System.Globalization.CultureInfo]::CurrentCulture, [ref]$min) }
            if (-not $ok -or [double]::IsNaN($min) -or [double]::IsInfinity($min) -or $min -le 0) {
                [void][System.Windows.MessageBox]::Show("How many minutes for the timer on $(Format-Range $spec $n)? Type a number like 15 or 50.", 'Focus')
                return $null
            }
        }
        $norm = if ($r[0] -le 1 -and $r[1] -ge $n -and ($spec -eq '' -or $spec -match '(?i)^all$')) { 'all' } elseif ($r[0] -eq $r[1]) { "$($r[0])" } else { "$($r[0])-$($r[1])" }
        $t = New-Timer $norm $mode $min $row.id
        foreach ($o in @($oldTimers)) {   # keep time already counted when editing an existing timer
            if ($o -and $row.id -and $o.id -eq $row.id) { $t.elapsed = Get-Elapsed $o; $t.paused = [bool]$o.paused; $t.alerted = [bool]$o.alerted -and $mode -eq 'timer' -and $min * 60 -le $t.elapsed }
        }
        $list += , @{ t = $t; a = $r[0]; b = $r[1] }
    }
    $sorted = @($list | Sort-Object { $_.a })
    for ($k = 1; $k -lt $sorted.Count; $k++) {
        if ($sorted[$k].a -le $sorted[$k - 1].b) {
            [void][System.Windows.MessageBox]::Show("Two timers both cover step $($sorted[$k].a). Each step can only be in one timer or stopwatch.", 'Focus')
            return $null
        }
    }
    , @($sorted | ForEach-Object { $_.t })
}
function Save-Editor([switch]$Start) {
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $steps = @(foreach ($r in $stepsTable.Rows) {
        if ($r.RowState -eq 'Deleted') { continue }
        $t = ([string]$r['Step']).Trim()
        if ($t) { New-Step $t (([string]$r['Details']).Trim()) ($r['Together'] -eq $true) ([string]$r['Pos']) }
    })
    if ($steps.Count) { $steps[0].together = $false }
    if (-not $steps.Count) {
        [void][System.Windows.MessageBox]::Show('Add at least one step first.', 'Focus')
        return
    }
    $old = if ($script:editingId) { @((Find-Workflow $script:editingId).timers) } else { @() }
    $timers = Read-TimerRows $steps.Count $old
    if ($null -eq $timers) { return }
    $name = $L_NameBox.Text.Trim()
    if (-not $name) { $name = 'Workflow ' + (Get-Date).ToString('MMM d, h:mm tt') }
    if ($script:editingId) {
        $wf = Find-Workflow $script:editingId
        if ($script:settings.activeId -eq $wf.id) { Stop-Clock }
        $wf.name = $name; $wf.steps = $steps; $wf.timers = @($timers)
        if ([int]$wf.current -gt $steps.Count) { $wf.current = $steps.Count }
        $wf.ticked = @(@($wf.ticked) | Where-Object { $_ -lt $steps.Count })
        $wf.pinned = @(@($wf.pinned) | Where-Object { $_ -lt $steps.Count })
        $wasDone = [bool]$wf.done
        $wf.done = (Get-View $wf).done
        if ($wf.done -and -not $wasDone) {   # the edit finished it (e.g. the open steps were deleted)
            $wf.finishedAt = (Get-Date).ToString('o')
            if ($script:runWf -and $script:runWf.id -eq $wf.id) { Stop-Run }
        } elseif (-not $wf.done) { $wf.finishedAt = $null }
    } else {
        $wf = New-Workflow $name $steps
        $wf.timers = @($timers)
        [void]$script:workflows.Add($wf)
    }
    Save-Data
    if ($Start) { Start-Workflow $wf.id; Show-Home }
    else {
        Show-Home
        if ($script:settings.activeId -eq $wf.id -and $pillWin.IsVisible) { Clear-Detached; Set-PillTheme; Update-Pill }
    }
}
function Move-StepRow([int]$delta) {
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $v = $stepsTable.DefaultView
    $idx = $L_StepsGrid.SelectedIndex; $j = $idx + $delta
    if ($idx -lt 0 -or $idx -ge $v.Count -or $j -lt 0 -or $j -ge $v.Count) { return }
    $a = $v[$idx].Row; $b = $v[$j].Row
    foreach ($c in 'Step', 'Details', 'Together', 'Pos') { $tmp = $a[$c]; $a[$c] = $b[$c]; $b[$c] = $tmp }
    $L_StepsGrid.SelectedIndex = $j
}
function Switch-Together {
    # selected steps 3..5 -> 4 and 5 run "with above"; if they already do, split them again
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $idx = @(foreach ($it in $L_StepsGrid.SelectedItems) { if ($it -is [System.Data.DataRowView]) { $L_StepsGrid.Items.IndexOf($it) } }) | Sort-Object
    $idx = @($idx)
    if ($idx.Count -lt 2 -or ($idx[-1] - $idx[0] + 1) -ne $idx.Count) {
        [void][System.Windows.MessageBox]::Show('Select two or more steps next to each other (click the first, then Shift-click the last), then click Together. They will show at the same time, and the workflow moves on once all of them are ticked off.', 'Focus')
        return
    }
    $v = $stepsTable.DefaultView
    $range = ($idx[0] + 1)..$idx[-1]
    $all = $true; foreach ($k in $range) { if ($v[$k].Row['Together'] -ne $true) { $all = $false } }
    foreach ($k in $range) { $v[$k].Row['Together'] = -not $all }
}
function Remove-SelectedSteps {
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $rows = @(foreach ($it in $L_StepsGrid.SelectedItems) { if ($it -is [System.Data.DataRowView]) { $it.Row } })
    foreach ($r in $rows) { $r.Delete() }
}
function Add-PastedSteps {
    $txt = [System.Windows.Clipboard]::GetText()
    if (-not $txt) { [void][System.Windows.MessageBox]::Show('Copy a list of steps first (one per line).', 'Focus'); return }
    foreach ($line in ($txt -split "`r?`n")) {
        $l = $line.Trim()
        if (-not $l) { continue }
        $l = $l -replace '^\s*(?:[-*\u2022]|\d+[.)])\s+', ''
        $parts = $l -split '\s*\|\s*', 2
        $r = $stepsTable.NewRow(); $r['Step'] = $parts[0]; $r['Details'] = $(if ($parts.Count -gt 1) { $parts[1] } else { '' })
        $stepsTable.Rows.Add($r)
    }
}
function Copy-Workflow($id) {
    $wf = Find-Workflow $id
    $copy = New-Workflow ($wf.name + ' (copy)') (@($wf.steps) | ForEach-Object { New-Step $_.title $_.details $_.together $_.pos })
    $copy.timers = @(@($wf.timers) | Where-Object { $_ } | ForEach-Object { New-Timer $_.steps $_.mode $_.minutes $null })
    [void]$script:workflows.Add($copy)
    Save-Data; Update-List
}
function Remove-Workflow($id) {
    $wf = Find-Workflow $id
    $ans = [System.Windows.MessageBox]::Show("Delete `"$($wf.name)`"? This can't be undone.", 'Focus', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    for ($k = 0; $k -lt $script:workflows.Count; $k++) { if ($script:workflows[$k].id -eq $id) { $script:workflows.RemoveAt($k); break } }
    if ($script:settings.activeId -eq $id) {
        Stop-Clock; Stop-Run; $script:settings.activeId = $null; Save-Settings; $pillWin.Hide(); $clockTick.Stop(); Clear-Detached
    }
    Save-Data; Update-List
}
function Start-Workflow($id) {
    $wf = Find-Workflow $id
    if (-not $wf) { return }
    Stop-Clock; Stop-Run
    if ($wf.done -or (Get-View $wf).done) { Reset-Run $wf }
    if (-not $wf.startedAt) { $wf.startedAt = (Get-Date).ToString('o') }
    $wf.lastRun = (Get-Date).ToString('o')
    $script:settings.activeId = $id
    Save-Settings; Save-Data
    $launcher.Hide()
    Show-Pill
}
function Set-ThemeName($nm) {
    $script:settings.theme = $nm
    Save-Settings; Update-Swatches; Set-PillTheme; Update-Extras
}
function Show-ColorDialog($cd) {
    # Owned by the window it was opened from, so it always shows above it, even above the always-on-top pill
    # (the pill never becomes the active window, so Windows wouldn't pick it as the owner by itself).
    $from = $(if ($launcher.IsVisible -and $launcher.IsActive) { $launcher } elseif ($pillWin.IsVisible) { $pillWin } else { $launcher })
    $own = New-Object System.Windows.Forms.NativeWindow
    Set-TopPause $true   # and keep the pill from jumping over it
    try {
        $h = Get-Hwnd $from; if ($h -ne [IntPtr]::Zero) { $own.AssignHandle($h) }
        $cd.ShowDialog($own) -eq [System.Windows.Forms.DialogResult]::OK
    } finally { $own.ReleaseHandle(); Set-TopPause $false }
}
function Set-TextColor($hex) {
    if ($hex -eq 'pick') {
        $cd = New-Object System.Windows.Forms.ColorDialog
        $cd.FullOpen = $true
        if ($script:settings.textColor) { $c = ConvertTo-Color $script:settings.textColor; $cd.Color = [System.Drawing.Color]::FromArgb($c.R, $c.G, $c.B) }
        if (-not (Show-ColorDialog $cd)) { return }
        $hex = '#{0:X2}{1:X2}{2:X2}' -f $cd.Color.R, $cd.Color.G, $cd.Color.B
    }
    $script:settings.textColor = $(if ($hex) { $hex } else { $null })
    Save-Settings; Set-PillTheme; Update-Extras
}
$TextColors = [ordered]@{ 'Automatic' = ''; 'White' = '#FFFFFF'; 'Black' = '#141A20'; 'Navy' = '#0B2A4A' }
function Add-TextColorItems($parent) {
    foreach ($nm in $TextColors.Keys) { [void](Add-Mi $parent $nm { Set-TextColor $this.Tag } $TextColors[$nm]) }
    [void](Add-Mi $parent 'Custom text color...' { Set-TextColor 'pick' } 'pick')
}
function Update-TextColorChecks($parent) {
    $cur = [string]$script:settings.textColor
    $known = @($TextColors.Values) -contains $cur
    foreach ($mi in $parent.Items) { $mi.IsChecked = $(if ($mi.Tag -eq 'pick') { -not $known } else { $mi.Tag -eq $cur }) }
}
function Select-CustomColor {
    $cd = New-Object System.Windows.Forms.ColorDialog
    $cd.FullOpen = $true
    if ($script:settings.custom) { $c = ConvertTo-Color $script:settings.custom; $cd.Color = [System.Drawing.Color]::FromArgb($c.R, $c.G, $c.B) }
    if (Show-ColorDialog $cd) {
        $script:settings.custom = '#{0:X2}{1:X2}{2:X2}' -f $cd.Color.R, $cd.Color.G, $cd.Color.B
        Set-ThemeName 'Custom'
    }
}

# pause the bubbles while dragging: redrawing them every frame is what made the window trail the mouse
$L_TitleBar.Add_MouseLeftButtonDown({
    if ($script:bubblesStarted) { $bubbleSb.Pause($L_Bubbles) }
    try { $launcher.DragMove() } catch {}
    Update-Bubbles
})
$L_MinBtn.Add_Click({ $launcher.WindowState = 'Minimized' })
$L_CloseBtn.Add_Click({ $launcher.Close() })
$L_NewBtn.Add_Click({ Show-Editor $null })
$L_CustomBtn.Add_Click({ Select-CustomColor })
$L_PasteBtn.Add_Click({ Add-PastedSteps })
$L_TogetherBtn.Add_Click({ Switch-Together })
$L_TextColorBtn.Add_Click({
    $cm = New-Object System.Windows.Controls.ContextMenu
    Add-TextColorItems $cm; Update-TextColorChecks $cm
    $cm.PlacementTarget = $L_TextColorBtn; $cm.Placement = 'Top'; $cm.IsOpen = $true
})
$L_UpBtn.Add_Click({ Move-StepRow -1 })
$L_DownBtn.Add_Click({ Move-StepRow 1 })
$L_RemoveBtn.Add_Click({ Remove-SelectedSteps })
$L_AddTimerBtn.Add_Click({ Add-TimerFromSelection 'timer' })
$L_AddWatchBtn.Add_Click({ Add-TimerFromSelection 'stopwatch' })
$L_CancelBtn.Add_Click({ Show-Home })
$L_SaveBtn.Add_Click({ Save-Editor })
$L_SaveStartBtn.Add_Click({ Save-Editor -Start })

# =====================================================================
#  PILL WINDOW
# =====================================================================
$pillXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" ShowActivated="False"
        SizeToContent="WidthAndHeight" Title="Focus pill" FontFamily="Segoe UI">
  <StackPanel Name="Root" Margin="14,6,14,18">
    <Border Name="Pill" CornerRadius="22" BorderThickness="1.5" RenderTransformOrigin="0.5,0.5" HorizontalAlignment="Center">
      <Border.BorderBrush>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#F5FFFFFF" Offset="0"/>
          <GradientStop Color="#70FFFFFF" Offset="1"/>
        </LinearGradientBrush>
      </Border.BorderBrush>
      <Border.Effect><DropShadowEffect BlurRadius="16" ShadowDepth="4" Direction="270" Opacity="0.42" Color="#002A4A"/></Border.Effect>
      <Grid>
        <Border CornerRadius="20,20,60,60" Height="20" VerticalAlignment="Top" Margin="4,2,4,0" IsHitTestVisible="False">
          <Border.Background>
            <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
              <GradientStop Color="#D2FFFFFF" Offset="0"/>
              <GradientStop Color="#10FFFFFF" Offset="1"/>
            </LinearGradientBrush>
          </Border.Background>
        </Border>
        <Ellipse Height="16" VerticalAlignment="Bottom" Margin="40,0,40,1" IsHitTestVisible="False" Opacity="0.6">
          <Ellipse.Fill>
            <RadialGradientBrush>
              <GradientStop Color="#B0FFFFFF" Offset="0"/>
              <GradientStop Color="#00FFFFFF" Offset="1"/>
            </RadialGradientBrush>
          </Ellipse.Fill>
        </Ellipse>
        <!-- slow shine: a soft light band sweeps across, then rests (driven by $shineTimer in code) -->
        <Rectangle Name="Shine" RadiusX="20" RadiusY="20" IsHitTestVisible="False">
          <Rectangle.Fill>
            <LinearGradientBrush StartPoint="0,0" EndPoint="1,0.35">
              <LinearGradientBrush.RelativeTransform>
                <TranslateTransform X="-1"/>
              </LinearGradientBrush.RelativeTransform>
              <GradientStop Color="#00FFFFFF" Offset="0.28"/>
              <GradientStop Color="#0CFFFFFF" Offset="0.36"/>
              <GradientStop Color="#2CFFFFFF" Offset="0.43"/>
              <GradientStop Color="#55FFFFFF" Offset="0.5"/>
              <GradientStop Color="#2CFFFFFF" Offset="0.57"/>
              <GradientStop Color="#0CFFFFFF" Offset="0.64"/>
              <GradientStop Color="#00FFFFFF" Offset="0.72"/>
            </LinearGradientBrush>
          </Rectangle.Fill>
        </Rectangle>
        <StackPanel Margin="9,7,22,9">
          <StackPanel Name="Row" Orientation="Horizontal" HorizontalAlignment="Left">
            <Border CornerRadius="11" Padding="8,1,8,2" Margin="0,0,10,0" VerticalAlignment="Center"
                    BorderThickness="1" BorderBrush="#C0FFFFFF" Background="#45FFFFFF">
              <TextBlock Name="Count" FontSize="12" FontWeight="SemiBold"/>
            </Border>
            <Border Name="Extra" Visibility="Collapsed" CornerRadius="11" Padding="7,1,7,2" Margin="0,0,10,0" VerticalAlignment="Center"
                    BorderThickness="1" BorderBrush="#C0FFFFFF" Background="#30FFFFFF" Cursor="Hand">
              <TextBlock Name="ExtraText" FontSize="12" FontWeight="SemiBold"/>
            </Border>
            <TextBlock Name="Title" FontSize="18" FontWeight="SemiBold" VerticalAlignment="Center"
                       MaxWidth="760" TextTrimming="CharacterEllipsis"/>
            <Border Name="Clock" Visibility="Collapsed" CornerRadius="11" Padding="7,1,9,2" Margin="12,0,0,0" VerticalAlignment="Center"
                    BorderThickness="1" BorderBrush="#C0FFFFFF" Background="#45FFFFFF" Cursor="Hand" ToolTip="Click to pause or resume">
              <StackPanel Orientation="Horizontal">
                <TextBlock Name="ClockIcon" FontFamily="Segoe UI Symbol" FontSize="12" VerticalAlignment="Center" Margin="0,0,5,0"/>
                <TextBlock Name="ClockText" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
              </StackPanel>
            </Border>
          </StackPanel>
          <Border Height="4" CornerRadius="2" Background="#40FFFFFF" Margin="2,7,2,0">
            <Grid Name="Prog">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="0*"/>
                <ColumnDefinition Width="1*"/>
              </Grid.ColumnDefinitions>
              <Border CornerRadius="2" Background="#F0FFFFFF"/>
            </Grid>
          </Border>
        </StackPanel>
        <Thumb Name="Grip" Width="16" Height="16" HorizontalAlignment="Right" VerticalAlignment="Bottom"
               Margin="0,0,5,3" Cursor="SizeNWSE" Visibility="Hidden" ToolTip="Drag to resize">
          <Thumb.Template>
            <ControlTemplate TargetType="Thumb">
              <Grid Background="Transparent">
                <Path Data="M 13,3 L 3,13 M 13,8 L 8,13" Stroke="{TemplateBinding Foreground}" StrokeThickness="1.5" Opacity="0.8"/>
              </Grid>
            </ControlTemplate>
          </Thumb.Template>
        </Thumb>
      </Grid>
    </Border>

    <!-- small pills for steps running alongside (together-groups and pinned steps) -->
    <StackPanel Name="Extras" Visibility="Collapsed" HorizontalAlignment="Center" Margin="0,6,0,0"/>

    <!-- hover card: always takes its space (Hidden, not Collapsed) so the window never resizes on hover -->
    <Border Name="More" Visibility="Hidden" HorizontalAlignment="Center" Margin="0,6,0,0"
            Width="{Binding ActualWidth, ElementName=Pill}" MinWidth="380"
            CornerRadius="14" Padding="14,10,14,10" BorderThickness="1.5">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#FAFFFFFF" Offset="0"/>
          <GradientStop Color="#EAE8F5FF" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Border.Effect><DropShadowEffect BlurRadius="12" ShadowDepth="3" Direction="270" Opacity="0.3" Color="#002A4A"/></Border.Effect>
      <StackPanel>
        <TextBlock Name="Details" FontSize="13" TextWrapping="Wrap" Foreground="#FF0B3A5C"/>
        <TextBlock Name="Next" FontSize="12" Margin="0,7,0,0" TextWrapping="Wrap" Foreground="#FF1A6FB0" FontWeight="SemiBold"/>
        <TextBlock Name="ClockInfo" FontSize="11.5" Margin="0,6,0,0" TextWrapping="Wrap" Foreground="#FF8A5300" Visibility="Collapsed"/>
        <TextBlock Name="RunInfo" FontSize="11.5" Margin="0,6,0,0" TextWrapping="Wrap" Foreground="#FF2E5A7C" Visibility="Collapsed"/>
        <TextBlock Name="Hint" FontSize="10.5" Margin="0,7,0,0" TextWrapping="Wrap" Foreground="#FF5A7A94"
                   Text="Click = done   &#183;   Middle-click = back   &#183;   Drag = move   &#183;   Scroll = resize   &#183;   Right-click = menu"/>
      </StackPanel>
    </Border>
  </StackPanel>
</Window>
'@
$pillWin = [Windows.Markup.XamlReader]::Parse($pillXaml)
foreach ($n in 'Root','Pill','Row','Count','Title','Prog','More','Details','Next','Hint','Grip','Clock','ClockIcon','ClockText','ClockInfo','Shine',
               'Extra','ExtraText','Extras','RunInfo') {
    Set-Variable -Name ('P_' + $n) -Value $pillWin.FindName($n) -Scope Script
}

# shine: a one-shot 6.7 s sweep every 20 s. Between sweeps nothing animates, so WPF stops
# redrawing the transparent pill window during the rest. Stopped while the pill is hidden.
$shineTf = $P_Shine.Fill.RelativeTransform
function Start-Shine {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteDoubleKeyFrame(-1.0, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::Zero))))
    $spline = New-Object System.Windows.Media.Animation.KeySpline(0.45, 0, 0.55, 1)
    [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineDoubleKeyFrame(1.0, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromSeconds(6.7)), $spline)))
    $a.FillBehavior = 'Stop'   # snaps back to X=-1 (off the pill) when done
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, 30)
    $shineTf.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $a)
}
$shineTimer = New-Object System.Windows.Threading.DispatcherTimer
$shineTimer.Interval = [TimeSpan]::FromSeconds(20)
$shineTimer.Add_Tick({ Start-Shine })
$pillWin.Add_IsVisibleChanged({
    if ($pillWin.IsVisible) { Start-Shine; $shineTimer.Start() }
    else { $shineTimer.Stop(); $shineTf.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null) }
})
$iconFile = Join-Path $dir 'focus.ico'
if (Test-Path $iconFile) {
    $ico = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$iconFile)
    $launcher.Icon = $ico; $pillWin.Icon = $ico
}
$scaleTf = New-Object System.Windows.Media.ScaleTransform(1, 1)
$P_Root.LayoutTransform = $scaleTf
$popTf = New-Object System.Windows.Media.ScaleTransform(1, 1)
$P_Pill.RenderTransform = $popTf
$titleShadow = New-Object System.Windows.Media.Effects.DropShadowEffect
$titleShadow.BlurRadius = 3; $titleShadow.ShadowDepth = 1; $titleShadow.Direction = 270; $titleShadow.Opacity = 0.45
$P_Title.Effect = $titleShadow

function Set-Scale([double]$v, [switch]$NoSave) {
    $v = [math]::Round([math]::Min(2.5, [math]::Max(0.6, $v)), 2)
    $script:settings.scale = $v
    $scaleTf.ScaleX = $v; $scaleTf.ScaleY = $v
    if (-not $NoSave) { Save-Settings }
}
$script:pillShowsDone = $false
function Set-PillTheme {
    $wf = Get-Active
    $script:pillShowsDone = [bool]($wf -and $wf.done)   # Update-Pill compares against this
    $name = if ($script:pillShowsDone) { 'Leaf' } else { $script:settings.theme }
    $th = Get-Theme $name
    $script:pillBg = New-Vertical @($th.Top, 0, (Join-Color $th.Top $th.Bottom 0.6), 0.5, $th.Bottom, 1)
    $P_Pill.Background = $script:pillBg
    $tb = New-Object System.Windows.Media.SolidColorBrush($th.Text)
    foreach ($el in $P_Title, $P_Count, $P_ClockIcon, $P_ClockText, $P_ExtraText) { $el.Foreground = $tb }
    $script:themeDark = $th.Dark
    $script:themeText = $tb
    $script:clockOver = $null   # re-apply clock colours on next tick
    $P_Grip.Foreground = $tb
    $P_More.BorderBrush = New-Vertical @($th.Top, 0, $th.Bottom, 1)
    $titleShadow.Color = if ($th.Dark) { [System.Windows.Media.Colors]::White } else { ConvertTo-Color '#FF002A4A' }
}
function Start-Pop {
    $dur = New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds(280))
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation(1.08, 1.0, $dur)
    $ease = New-Object System.Windows.Media.Animation.BackEase; $ease.EasingMode = 'EaseOut'; $a.EasingFunction = $ease
    $popTf.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $a)
    $popTf.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $a)
}
function Update-Pill([switch]$Pop) {
    $wf = Get-Active
    if (-not $wf) { return }
    $steps = @($wf.steps)
    $v = Get-View $wf; $n = $v.n; $i = $v.main
    $wf.current = $v.cur; $wf.ticked = @($v.ticked); $wf.pinned = @($v.pinned)
    $wasDone = [bool]$wf.done
    $wf.done = $v.done
    if ($wf.done -and -not $wasDone) { $wf.finishedAt = (Get-Date).ToString('o') }
    Sync-Run
    $P_Details.FontStyle = 'Normal'; $P_Details.Opacity = 1
    if ($wf.done) {
        $P_Count.Text = $check
        $P_Title.Text = 'All done!'
        $took = Get-RunSeconds $wf
        $P_Details.Text = 'You finished "' + $wf.name + '"' + $(if ($took -ge 1) { ' in ' + (Format-Duration $took) } else { '' }) + '. Nice work.'
        $P_Next.Text = 'Click to pick your next workflow, or right-click > Restart this workflow.'
    } elseif ($i -lt 0) {
        # the normal steps are finished; only pinned ones are left
        $P_Count.Text = "$($v.extras.Count) left"
        $P_Title.Text = 'Pinned steps left'
        $P_Details.Text = 'Tick off the small pills to finish this workflow.'
        $P_Next.Text = ''
    } else {
        $P_Count.Text = "$($i + 1)/$n"
        $P_Title.Text = $steps[$i].title
        if ($steps[$i].details) {
            $P_Details.Text = $steps[$i].details
        } else {
            $P_Details.Text = 'No details for this step yet. Right-click > Edit this workflow to add some.'
            $P_Details.FontStyle = 'Italic'; $P_Details.Opacity = 0.7
        }
        $lines = @()
        if ($v.extras.Count) { $lines += 'Also now: ' + ((@($v.extras) | ForEach-Object { $steps[$_].title }) -join $dot) }
        $g = Get-Group $wf $v.cur; $nx = -1
        for ($k = $g[1] + 1; $k -lt $n; $k++) { if ($v.ticked -notcontains $k -and $v.pinned -notcontains $k) { $nx = $k; break } }
        $lines += $(if ($nx -ge 0) { 'Next: ' + $steps[$nx].title } else { 'This is the last step!' })
        $P_Next.Text = $lines -join "`n"
    }
    $P_Prog.ColumnDefinitions[0].Width = New-Object System.Windows.GridLength($v.doneCount, 'Star')
    $P_Prog.ColumnDefinitions[1].Width = New-Object System.Windows.GridLength(($n - $v.doneCount), 'Star')
    # compare with what the pill shows, not with $wasDone: Restart clears done before calling this
    if ($script:pillShowsDone -ne [bool]$wf.done) { Set-PillTheme }
    Update-Extras
    Sync-Clock
    Save-Data
    if ($Pop) { Start-Pop }
}

# ---------- total time on a workflow ----------
# Counts while the workflow is active and not finished (and Focus is running). Time the PC spends asleep is left out.
$script:runWf = $null; $script:runFrom = $null
function Get-RunSeconds($wf) {
    $s = [double]$wf.runSeconds
    if ($script:runWf -and $script:runWf.id -eq $wf.id -and $script:runFrom) { $s += ((Get-Date) - $script:runFrom).TotalSeconds }
    $s
}
function Stop-Run {
    if ($script:runWf) { $script:runWf.runSeconds = Get-RunSeconds $script:runWf }
    $script:runWf = $null; $script:runFrom = $null
}
function Sync-Run {
    $wf = Get-Active
    Stop-Run
    if ($wf -and -not $wf.done) { $script:runWf = $wf; $script:runFrom = Get-Date }
}
function Reset-Run($wf) {
    $wf.current = 0; $wf.done = $false; $wf.ticked = @(); $wf.pinned = @()
    Reset-Timers $wf
    $wf.runSeconds = 0.0; $wf.startedAt = (Get-Date).ToString('o'); $wf.finishedAt = $null
}

# ---------- steps running alongside: together-groups and pinned steps ----------
# Docked small pills sit under the big pill. Dragging one out detaches it into its own little window,
# which remembers its spot (step.pos) for next time.
$script:detWins = @{}
$script:miniDrag = $null
function New-Mini($wf, [int]$i, [bool]$detached) {
    $steps = @($wf.steps); $st = $steps[$i]
    $pinned = @($wf.pinned) -contains $i
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = New-Object System.Windows.CornerRadius(15)
    $b.BorderThickness = New-Object System.Windows.Thickness(1.2)
    $b.BorderBrush = New-Vertical @('#F5FFFFFF', 0, '#70FFFFFF', 1)
    $b.Background = $script:pillBg
    $b.Padding = New-Object System.Windows.Thickness(7, 3, 13, 4)
    $b.Margin = $(if ($detached) { New-Object System.Windows.Thickness(10, 6, 10, 12) } else { New-Object System.Windows.Thickness(0, 0, 0, 5) })
    $b.HorizontalAlignment = 'Center'
    $b.Cursor = [System.Windows.Input.Cursors]::Hand
    $sh = New-Object System.Windows.Media.Effects.DropShadowEffect
    $sh.BlurRadius = 9; $sh.ShadowDepth = 2.5; $sh.Direction = 270; $sh.Opacity = 0.35; $sh.Color = ConvertTo-Color '#FF002A4A'
    $b.Effect = $sh
    $g = New-Object System.Windows.Controls.Grid
    $gl = New-Object System.Windows.Controls.Border
    $gl.Height = 11; $gl.VerticalAlignment = 'Top'; $gl.IsHitTestVisible = $false
    $gl.CornerRadius = New-Object System.Windows.CornerRadius(13, 13, 40, 40)
    $gl.Margin = New-Object System.Windows.Thickness(-4, -2, -10, 0)
    $gl.Background = New-Vertical @('#C8FFFFFF', 0, '#10FFFFFF', 1)
    [void]$g.Children.Add($gl)
    $sp = New-Object System.Windows.Controls.StackPanel; $sp.Orientation = 'Horizontal'
    $chip = New-Object System.Windows.Controls.Border
    $chip.CornerRadius = New-Object System.Windows.CornerRadius(9)
    $chip.Padding = New-Object System.Windows.Thickness(6, 0, 6, 1); $chip.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
    $chip.BorderThickness = New-Object System.Windows.Thickness(1); $chip.BorderBrush = New-Brush '#C0FFFFFF'; $chip.Background = New-Brush '#45FFFFFF'
    $chip.VerticalAlignment = 'Center'
    $ct = New-Object System.Windows.Controls.TextBlock
    $ct.Text = $(if ($pinned) { $glyphPin + ' ' } else { '' }) + "$($i + 1)/$($steps.Count)"
    $ct.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI Symbol')
    $ct.FontSize = 11; $ct.FontWeight = 'SemiBold'; $ct.Foreground = $script:themeText
    $chip.Child = $ct
    $tt = New-Object System.Windows.Controls.TextBlock
    $tt.Text = $st.title; $tt.FontSize = 14; $tt.FontWeight = 'SemiBold'; $tt.Foreground = $script:themeText
    $tt.MaxWidth = 460; $tt.TextTrimming = 'CharacterEllipsis'; $tt.VerticalAlignment = 'Center'
    [void]$sp.Children.Add($chip); [void]$sp.Children.Add($tt)
    [void]$g.Children.Add($sp)
    $b.Child = $g
    $tip = $(if ($st.details) { $st.details + "`n`n" } else { '' }) + $(if ($pinned) { 'Pinned step. ' } else { 'Runs together with the big pill. ' }) +
           'Click = done' + $dot + $(if ($detached) { 'Drag = move' } else { 'Drag out = detach' }) + $dot + 'Right-click = menu'
    $b.ToolTip = $tip
    $b.Tag = $i

    $cm = New-Object System.Windows.Controls.ContextMenu
    [void](Add-Mi $cm 'Done' { Complete-Step $this.Tag } $i)
    if ($pinned) { [void](Add-Mi $cm 'Unpin' { Set-Pin $this.Tag $false } $i) }
    if ($detached) { [void](Add-Mi $cm 'Dock back under the pill' { Set-Docked $this.Tag } $i) }
    else { [void](Add-Mi $cm 'Detach' { Set-Detached $this.Tag $null } $i) }
    Add-Sep $cm
    [void](Add-Mi $cm 'Hide the small pills' { Switch-Extras })
    $cm.Add_Opened({ Enter-Menu $this }); $cm.Add_Closed({ Exit-Menu $this })
    $b.ContextMenu = $cm

    if (-not $detached) {
        # click = done; drag it away = detach it into its own window
        $b.Add_MouseLeftButtonDown({
            param($s, $e)
            $e.Handled = $true
            $p = [System.Windows.Forms.Cursor]::Position; $o = $e.GetPosition($s)
            $script:miniDrag = @{ el = $s; x = $p.X; y = $p.Y; ox = $o.X; oy = $o.Y }
            [void]$s.CaptureMouse()
        })
        $b.Add_MouseMove({
            param($s, $e)
            $d = $script:miniDrag; if (-not $d -or $d.el -ne $s) { return }
            $p = [System.Windows.Forms.Cursor]::Position
            if ([math]::Abs($p.X - $d.x) -gt 6 -or [math]::Abs($p.Y - $d.y) -gt 6) {
                $script:miniDrag = $null; $s.ReleaseMouseCapture()
                Set-Detached $s.Tag $d
            }
        })
        $b.Add_MouseLeftButtonUp({
            param($s, $e)
            $d = $script:miniDrag; if (-not $d -or $d.el -ne $s) { return }
            $script:miniDrag = $null; $s.ReleaseMouseCapture(); $e.Handled = $true
            Complete-Step $s.Tag
        })
        $b.Add_LostMouseCapture({ param($s, $e) if ($script:miniDrag -and $script:miniDrag.el -eq $s) { $script:miniDrag = $null } })   # e.g. alt-tab mid-press
    }
    $b
}
function Format-Pos([double]$x, [double]$y) { [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0},{1:0}', $x, $y) }
function Set-OnScreen($w, [double]$x, [double]$y) {
    # keep a window's top-left inside the desktop (all monitors)
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft; $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth; $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
    $w.Left = [math]::Min([math]::Max($x, $vl - 40), $vl + $vw - 80)
    $w.Top  = [math]::Min([math]::Max($y, $vt), $vt + $vh - 40)
}
function New-DetachedWin([string]$key, [int]$i, [string]$pos) {
    $w = New-Object System.Windows.Window
    $w.WindowStyle = 'None'; $w.AllowsTransparency = $true; $w.Background = [System.Windows.Media.Brushes]::Transparent
    $w.Topmost = $true; $w.ShowInTaskbar = $false; $w.ResizeMode = 'NoResize'; $w.SizeToContent = 'WidthAndHeight'
    $w.ShowActivated = $false; $w.Title = 'Focus step'; $w.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
    $root = New-Object System.Windows.Controls.Grid
    $root.LayoutTransform = $scaleTf
    $w.Content = $root
    $w.Tag = @{ key = $key; i = $i; root = $root }
    $xy = @($pos -split ','); $x = 0.0; $y = 0.0
    $inv = [System.Globalization.CultureInfo]::InvariantCulture; $any = [System.Globalization.NumberStyles]::Float
    if (-not ($xy.Count -eq 2 -and [double]::TryParse($xy[0], $any, $inv, [ref]$x) -and [double]::TryParse($xy[1], $any, $inv, [ref]$y))) {
        # a bad saved spot (hand-edited file): put it beside the pill instead
        $x = $pillWin.Left + $pillWin.ActualWidth + 6; $y = $pillWin.Top + 6 + 46 * [double]$script:settings.scale * $script:detWins.Count
    }
    Set-OnScreen $w $x $y
    $w.Add_MouseLeftButtonDown({
        param($s, $e)
        $l = $s.Left; $t = $s.Top
        $script:dragging = $true
        try { $s.DragMove() } catch {} finally { $script:dragging = $false }
        if ([math]::Abs($s.Left - $l) -gt 3 -or [math]::Abs($s.Top - $t) -gt 3) { Save-DetachedPos $s }
        else { Complete-Step $s.Tag.i }
    })
    $w.Add_StateChanged({ param($s, $e) if ($s.WindowState -ne 'Normal') { $s.WindowState = 'Normal' } })
    $w.Add_Closing({ param($s, $e) if (-not $script:quitting -and $script:detWins.ContainsKey($s.Tag.key)) { $e.Cancel = $true } })   # Alt+F4: only Dock back / Done remove it
    $script:detWins[$key] = $w
    $w
}
function Save-DetachedPos($w) {
    $wf = Get-Active; if (-not $wf) { return }
    $st = @($wf.steps)[$w.Tag.i]; if (-not $st) { return }
    $st.pos = Format-Pos $w.Left $w.Top
    Save-Data
}
function Close-DetachedWin([string]$key) {
    $w = $script:detWins[$key]; $script:detWins.Remove($key)
    if ($w) { Unregister-Top $w; $w.Close() }
}
function Clear-Detached { foreach ($k in @($script:detWins.Keys)) { Close-DetachedWin $k } }
function Update-Extras {
    $wf = Get-Active
    $P_Extras.Children.Clear()
    $want = @{}; $count = 0; $hide = $false
    if (($wf -and -not $wf.done -and $pillWin.IsVisible) -or ($wf -and $Snapshot)) {
        $v = Get-View $wf; $hide = [bool]$wf.hideExtras; $count = $v.extras.Count
        foreach ($i in $v.extras) {
            $st = @($wf.steps)[$i]
            if ($st.pos) { $want["$($wf.id)|$i"] = $i }
            elseif (-not $hide) { [void]$P_Extras.Children.Add((New-Mini $wf $i $false)) }
        }
    }
    $P_Extras.Visibility = $(if ($P_Extras.Children.Count) { 'Visible' } else { 'Collapsed' })
    $P_Extra.Visibility = $(if ($count) { 'Visible' } else { 'Collapsed' })
    $P_ExtraText.Text = "+$count"
    $P_Extra.Opacity = $(if ($hide) { 0.55 } else { 1.0 })
    $P_Extra.ToolTip = $(if ($hide) { "Show the $count step(s) running alongside" } else { "Hide the $count step(s) running alongside" })
    foreach ($k in @($script:detWins.Keys)) { if (-not $want.ContainsKey($k)) { Close-DetachedWin $k } }
    foreach ($k in @($want.Keys)) {
        $i = $want[$k]
        $w = $script:detWins[$k]
        if (-not $w) { $w = New-DetachedWin $k $i (@($wf.steps)[$i].pos) }
        $w.Tag.root.Children.Clear()
        [void]$w.Tag.root.Children.Add((New-Mini $wf $i $true))
        if ($hide) { $w.Hide() } elseif (-not $w.IsVisible -and -not $Snapshot) { $w.Show(); Register-Top $w }
    }
}
function Complete-Step([int]$i) {
    $wf = Get-Active; if (-not $wf) { return }
    if (@($wf.pinned) -contains $i) {
        $wf.pinned = @(@($wf.pinned) | Where-Object { $_ -ne $i })
        if ($i -ge [int]$wf.current) { $wf.ticked = @(@($wf.ticked) + $i) }
    } else { $wf.ticked = @(@($wf.ticked) + $i) }
    $wf.lastRun = (Get-Date).ToString('o')
    Update-Pill -Pop
}
function Set-Pin([int]$i, [bool]$on) {
    $wf = Get-Active; if (-not $wf) { return }
    if ($on) {
        $wf.pinned = @(@($wf.pinned) + $i); $wf.ticked = @(@($wf.ticked) | Where-Object { $_ -ne $i })
        $wf.hideExtras = $false
    } else { $wf.pinned = @(@($wf.pinned) | Where-Object { $_ -ne $i }) }
    Update-Pill   # also switches the colour back from "done" green if a pin reopens a finished workflow
}
function Set-Detached([int]$i, $drag) {
    # $drag: the mouse-down info when it was dragged out of the pill; $null = from the menu
    $wf = Get-Active; if (-not $wf) { return }
    $st = @($wf.steps)[$i]
    $m = [System.Windows.PresentationSource]::FromVisual($pillWin).CompositionTarget.TransformFromDevice
    $sc = [double]$script:settings.scale
    if ($drag) {
        $p = [System.Windows.Forms.Cursor]::Position
        $x = $p.X * $m.M11 - (10 + $drag.ox) * $sc; $y = $p.Y * $m.M22 - (6 + $drag.oy) * $sc
    } else {
        $x = $pillWin.Left + $pillWin.ActualWidth + 6; $y = $pillWin.Top + 6 + 46 * $sc * $script:detWins.Count
    }
    $st.pos = Format-Pos $x $y
    $wf.hideExtras = $false
    Update-Extras
    Save-Data
    $w = $script:detWins["$($wf.id)|$i"]
    if ($drag -and $w -and [System.Windows.Input.Mouse]::LeftButton -eq 'Pressed') {
        $script:dragging = $true
        try { $w.DragMove() } catch {} finally { $script:dragging = $false }
        Save-DetachedPos $w
    }
}
function Set-Docked([int]$i) {
    $wf = Get-Active; if (-not $wf) { return }
    @($wf.steps)[$i].pos = ''
    Update-Extras; Save-Data
}
function Switch-Extras {
    $wf = Get-Active; if (-not $wf) { return }
    $wf.hideExtras = -not [bool]$wf.hideExtras
    Update-Extras; Save-Data
}

# ---------- timers on the pill ----------
# One clock runs at a time: the timer whose steps hold the current step. Time is kept in
# timer.elapsed (seconds) plus the live run since $script:runStart.
$script:clock = $null; $script:runStart = $null; $script:clockOver = $null; $script:saveTicks = 0
$glyphTimer = [string][char]0x231B; $glyphWatch = [string][char]0x23F1; $glyphPause = [string][char]0x23F8
$glyphPin = [char]::ConvertFromUtf32(0x1F4CC)
function Get-Elapsed($t) {
    $e = [double]$t.elapsed
    if ($script:clock -and $script:clock.id -eq $t.id -and $script:runStart) { $e += ((Get-Date) - $script:runStart).TotalSeconds }
    $e
}
function Stop-Clock {
    if ($script:clock) { $script:clock.elapsed = Get-Elapsed $script:clock }
    $script:clock = $null; $script:runStart = $null
}
function Sync-Clock {
    # start/stop the clock to match the current step
    $wf = Get-Active
    $t = Get-StepTimer $wf
    if ($script:clock -and (-not $t -or $t.id -ne $script:clock.id -or $t.paused)) { Stop-Clock }
    if ($t -and -not $t.paused -and -not $script:clock) { $script:clock = $t; $script:runStart = Get-Date }
    if ($t -and -not $t.paused) { $clockTick.Start() } else { $clockTick.Stop() }   # nothing changes while paused
    Update-Clock
}
function Set-ClockOver([bool]$over) {
    if ($script:clockOver -eq $over) { return }
    $script:clockOver = $over
    if ($over) {
        $P_Clock.Background = New-Vertical @('#FFFF8A80', 0, '#FFD8322A', 1)
        $P_Clock.BorderBrush = New-Brush '#F0FFFFFF'
        $P_ClockText.Foreground = New-Brush '#FFFFFFFF'; $P_ClockIcon.Foreground = New-Brush '#FFFFFFFF'
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation(1.0, 0.45, (New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds(700))))
        # pulse 6 times (~8 s) then stay solid red - a never-ending pulse costs real CPU on a transparent window
        $a.AutoReverse = $true; $a.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior(6.0)
        $a.FillBehavior = 'Stop'
        [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, 30)
        $P_Clock.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
    } else {
        $P_Clock.Background = New-Brush '#45FFFFFF'
        $P_Clock.BorderBrush = New-Brush '#C0FFFFFF'
        $P_ClockText.Foreground = $script:themeText; $P_ClockIcon.Foreground = $script:themeText
        $P_Clock.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    }
}
function Update-Clock {
    $wf = Get-Active
    if ($wf -and $wf.done) {
        # finished: the chip shows the total time it took
        $took = Get-RunSeconds $wf
        $P_ClockInfo.Visibility = 'Collapsed'
        if ($took -lt 1) { $P_Clock.Visibility = 'Collapsed'; return }
        Set-ClockOver $false
        $P_Clock.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null); $P_Clock.Opacity = 1.0
        $P_ClockIcon.Text = $glyphWatch; $P_ClockText.Text = Format-Clock $took
        $P_Clock.Cursor = [System.Windows.Input.Cursors]::Arrow; $P_Clock.ToolTip = 'Total time on this workflow'
        $P_Clock.Visibility = 'Visible'
        return
    }
    $P_Clock.Cursor = [System.Windows.Input.Cursors]::Hand; $P_Clock.ToolTip = 'Click to pause or resume'
    $t = Get-StepTimer $wf
    if (-not $t) { $P_Clock.Visibility = 'Collapsed'; $P_ClockInfo.Visibility = 'Collapsed'; return }
    $n = @($wf.steps).Count
    $e = Get-Elapsed $t
    $where = Format-Range $t.steps $n
    if ($t.mode -eq 'stopwatch') {
        $txt = Format-Clock $e
        $over = $false
        $info = "Stopwatch for $where" + $dot + (Format-Clock $e) + ' so far'
    } else {
        $left = [double]$t.minutes * 60 - $e
        $over = $left -lt 0
        $txt = if ($over) { '+' + (Format-Clock (-$left)) } else { Format-Clock ([math]::Ceiling($left)) }
        $info = "Timer for $where" + $dot + ('{0:0.#} min' -f [double]$t.minutes) + $dot +
                $(if ($over) { (Format-Clock (-$left)) + ' over' } else { (Format-Clock ([math]::Ceiling($left))) + ' left' })
        if ($over -and -not $t.alerted -and $script:clock) {
            $t.alerted = $true
            [System.Media.SystemSounds]::Exclamation.Play()
            Start-Pop
            Save-Data
        }
    }
    if ($t.paused) { $info += $dot + 'paused - click the clock to resume' } else { $info += $dot + 'click the clock to pause' }
    $P_ClockIcon.Text = if ($t.paused) { $glyphPause } elseif ($t.mode -eq 'stopwatch') { $glyphWatch } else { $glyphTimer }
    $P_ClockText.Text = $txt
    Set-ClockOver $over
    # base opacity: dimmed while paused (also in overtime, cancelling any pulse); a running pulse animates over this
    if ($t.paused -and $over) { $P_Clock.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null) }
    $P_Clock.Opacity = $(if ($t.paused) { 0.6 } else { 1.0 })
    $P_Clock.Visibility = 'Visible'
    $P_ClockInfo.Text = $info; $P_ClockInfo.Visibility = 'Visible'
}
function Switch-ClockPause {
    $t = Get-StepTimer (Get-Active); if (-not $t) { return }
    if ($t.paused) { $t.paused = $false } else { Stop-Clock; $t.paused = $true }
    Sync-Clock; Save-Data
}
function Reset-Clock {
    $t = Get-StepTimer (Get-Active); if (-not $t) { return }
    Stop-Clock; $t.elapsed = 0.0; $t.alerted = $false
    Sync-Clock; Save-Data
}
function Add-ClockMinutes([double]$m) {
    $t = Get-StepTimer (Get-Active); if (-not $t -or $t.mode -ne 'timer') { return }
    $t.minutes = [double]$t.minutes + $m
    if ([double]$t.minutes * 60 -gt (Get-Elapsed $t)) { $t.alerted = $false }
    Update-Clock; Save-Data
}
$clockTick = New-Object System.Windows.Threading.DispatcherTimer
$clockTick.Interval = [TimeSpan]::FromSeconds(1)
$clockTick.Add_Tick({
    Update-Clock
    # wake again just after the next whole second, so the display never skips or lags a second
    $next = 1.0
    if ($script:clock) { $e = Get-Elapsed $script:clock; $next = 1.0 - ($e - [math]::Floor($e)) + 0.03 }
    $clockTick.Interval = [TimeSpan]::FromSeconds($next)
    $script:saveTicks++
    if ($script:saveTicks -ge 30 -and $script:clock) {   # checkpoint every 30 s so a crash loses little
        $script:saveTicks = 0
        $script:clock.elapsed = Get-Elapsed $script:clock; $script:runStart = Get-Date
        Save-Data
    }
})
$P_Clock.Add_MouseLeftButtonDown({ param($s, $e) $wf = Get-Active; if ($wf -and $wf.done) { return }; $e.Handled = $true; Switch-ClockPause })
$script:moved = $false
function Set-Center {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $pillWin.Left = $wa.Left + ($wa.Width - $pillWin.ActualWidth) / 2
    $pillWin.Top  = $wa.Top
}
function Show-Pill {
    Set-Scale $script:settings.scale -NoSave
    Set-PillTheme
    Update-Pill
    if (-not $pillWin.IsVisible) { $pillWin.Show(); Register-Top $pillWin }
    Update-Extras   # detached small pills only appear once the big pill is up
    Set-Center
}
function Step-Forward {
    # tick off the step on the big pill
    $wf = Get-Active; if (-not $wf) { return }
    if ($wf.done) { Show-Launcher; return }
    $v = Get-View $wf
    if ($v.main -lt 0) { if ($wf.hideExtras) { Switch-Extras }; return }   # only pinned steps left: they are ticked on their own pills
    $wf.ticked = @(@($wf.ticked) + $v.main)
    $wf.lastRun = (Get-Date).ToString('o')
    Update-Pill -Pop
}
function Step-Back {
    $wf = Get-Active; if (-not $wf) { return }
    $v = Get-View $wf
    $tk = @($v.ticked)
    if (-not $v.done -and $v.main -ge 0) {
        # inside a together-group: un-tick the one ticked most recently
        $g = Get-Group $wf $v.cur
        for ($k = $tk.Count - 1; $k -ge 0; $k--) {
            if ($tk[$k] -ge $g[0] -and $tk[$k] -le $g[1]) {
                $wf.ticked = @(for ($j = 0; $j -lt $tk.Count; $j++) { if ($j -ne $k) { $tk[$j] } })
                Update-Pill -Pop; return
            }
        }
        if ($v.cur -le 0) { return }   # already at step 1: no pop, no save
    }
    # go back to the previous step (or the whole previous group, all un-ticked)
    $c = $v.cur
    while ($c -gt 0) {
        $g = Get-Group $wf ($c - 1); $c = $g[0]
        $tk = @($tk | Where-Object { $_ -lt $g[0] -or $_ -gt $g[1] })
        $open = @($g[0]..$g[1] | Where-Object { $v.pinned -notcontains $_ })
        if ($open.Count) { break }
    }
    $wf.current = $c; $wf.ticked = $tk
    Update-Pill -Pop
}
function Restart-Active {
    $wf = Get-Active; if (-not $wf) { return }
    Stop-Clock; Stop-Run; Reset-Run $wf
    $wf.lastRun = (Get-Date).ToString('o')
    Update-Pill -Pop
}
function Show-More([bool]$on) {
    $hideTimer.Stop()
    $v = if ($on) { 'Visible' } else { 'Hidden' }
    if ($on) {
        $wf = Get-Active
        $took = $(if ($wf) { Get-RunSeconds $wf } else { 0 })
        if ($wf -and -not $wf.done -and $took -ge 60) {
            $P_RunInfo.Text = 'Time on this workflow so far: ' + (Format-Duration $took); $P_RunInfo.Visibility = 'Visible'
        } else { $P_RunInfo.Visibility = 'Collapsed' }
    }
    $P_More.Visibility = $v; $P_Grip.Visibility = $v
}
# small delay before hiding, so moving from the pill onto the card doesn't close it
$hideTimer = New-Object System.Windows.Threading.DispatcherTimer
$hideTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$hideTimer.Add_Tick({ $hideTimer.Stop(); if (-not $pillWin.IsMouseOver -and -not $pillMenu.IsOpen) { Show-More $false } })

$script:dragging = $false
$pillWin.Add_SizeChanged({ if (-not $script:moved -and -not $script:dragging) { Set-Center } })
$pillWin.Add_MouseEnter({ Show-More $true })
$pillWin.Add_MouseLeave({ if (-not $pillMenu.IsOpen) { $hideTimer.Stop(); $hideTimer.Start() } })
# resize live while scrolling, but save once ~300 ms after the wheel stops
$wheelSave = New-Object System.Windows.Threading.DispatcherTimer
$wheelSave.Interval = [TimeSpan]::FromMilliseconds(300)
$wheelSave.Add_Tick({ $wheelSave.Stop(); Save-Settings })
$pillWin.Add_MouseWheel({
    param($s, $e)
    Set-Scale ($script:settings.scale + [math]::Sign($e.Delta) * 0.1) -NoSave
    $wheelSave.Stop(); $wheelSave.Start()
})
$pillWin.Add_MouseLeftButtonDown({
    $l = $pillWin.Left; $t = $pillWin.Top
    # no shine redraws and no re-centring while the window is being dragged
    $script:dragging = $true; $shineTimer.Stop(); $shineTf.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null)
    try { $pillWin.DragMove() } catch {}
    $script:dragging = $false; $shineTimer.Start()
    if ([math]::Abs($pillWin.Left - $l) -gt 3 -or [math]::Abs($pillWin.Top - $t) -gt 3) { $script:moved = $true }
    else { Step-Forward }
})
# middle-click = back one step; the mouse's side buttons work too (back / forward)
$pillWin.Add_MouseDown({
    param($s, $e)
    switch ($e.ChangedButton) {
        'Middle'   { $e.Handled = $true; Step-Back }
        'XButton1' { $e.Handled = $true; Step-Back }
        'XButton2' { $e.Handled = $true; Step-Forward }
    }
})
$P_Extra.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true; Switch-Extras })
$P_Grip.Add_DragDelta({ param($s, $e) Set-Scale ($script:settings.scale + ($e.HorizontalChange + $e.VerticalChange) / 300) -NoSave })
$P_Grip.Add_DragCompleted({ Save-Settings })
$P_More.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })

# right-click menu
$pillMenu = New-Object System.Windows.Controls.ContextMenu
function Add-Mi($parent, $header, [scriptblock]$action, $tag) {
    $m = New-Object System.Windows.Controls.MenuItem
    $m.Header = $header
    if ($null -ne $tag) { $m.Tag = $tag }
    if ($action) { $m.Add_Click($action) }
    [void]$parent.Items.Add($m)
    $m
}
function Add-Sep($parent) { [void]$parent.Items.Add((New-Object System.Windows.Controls.Separator)) }
[void](Add-Mi $pillMenu 'Back one step' { Step-Back })
[void](Add-Mi $pillMenu 'Skip to next step' { Step-Forward })
[void](Add-Mi $pillMenu 'Restart this workflow' { Restart-Active })
$pinMenu = Add-Mi $pillMenu 'Pin a step alongside' $null
[void]$pinMenu.Items.Add('(filled in when the menu opens)')
$miExtras = Add-Mi $pillMenu 'Hide the small pills' { Switch-Extras }
$timerMenu = Add-Mi $pillMenu 'Timer' $null
$miPause = Add-Mi $timerMenu 'Pause' { Switch-ClockPause }
$miPlus5 = Add-Mi $timerMenu 'Add 5 minutes' { Add-ClockMinutes 5 }
[void](Add-Mi $timerMenu 'Reset this timer' { Reset-Clock })
Add-Sep $pillMenu
$colorMenu = Add-Mi $pillMenu 'Pill color' $null
foreach ($nm in $Themes.Keys) { [void](Add-Mi $colorMenu $nm { Set-ThemeName $this.Tag } $nm) }
[void](Add-Mi $colorMenu 'Custom color...' { Select-CustomColor } 'Custom')
$textMenu = Add-Mi $pillMenu 'Text color' $null
Add-TextColorItems $textMenu
$sizeMenu = Add-Mi $pillMenu 'Size' $null
[void](Add-Mi $sizeMenu 'Bigger' { Set-Scale ($script:settings.scale + 0.15) })
[void](Add-Mi $sizeMenu 'Smaller' { Set-Scale ($script:settings.scale - 0.15) })
[void](Add-Mi $sizeMenu 'Normal size' { Set-Scale 1 })
[void](Add-Mi $pillMenu 'Snap back to top-center' { $script:moved = $false; Set-Center })
Add-Sep $pillMenu
[void](Add-Mi $pillMenu 'Edit this workflow...' { $wf = Get-Active; if ($wf) { Show-Launcher; Show-Editor $wf.id } })
[void](Add-Mi $pillMenu 'All workflows...' { Show-Launcher })
Add-Sep $pillMenu
[void](Add-Mi $pillMenu 'Close Focus' { Exit-App })
$pillMenu.Add_Opened({
    Enter-Menu $pillMenu
    foreach ($mi in $colorMenu.Items) { $mi.IsChecked = ($mi.Tag -eq $script:settings.theme) }
    Update-TextColorChecks $textMenu
    # pin list: every step except the one on the big pill; ticked = pinned now (click again to unpin)
    $wf = Get-Active
    $pinMenu.Items.Clear()
    if ($wf) {
        $v = Get-View $wf; $steps = @($wf.steps)
        for ($k = 0; $k -lt $steps.Count; $k++) {
            $hdr = New-Object System.Windows.Controls.TextBlock; $hdr.Text = "$($k + 1).  $($steps[$k].title)"   # TextBlock: keeps underscores
            $mi = Add-Mi $pinMenu $hdr { Set-Pin $this.Tag (-not $this.IsChecked) } $k
            $mi.IsChecked = $v.pinned -contains $k
            $mi.IsEnabled = ($k -ne $v.main)
        }
        $miExtras.Visibility = $(if ($v.extras.Count -and -not $wf.done) { 'Visible' } else { 'Collapsed' })
        $miExtras.Header = $(if ($wf.hideExtras) { "Show the small pills (+$($v.extras.Count))" } else { 'Hide the small pills' })
    }
    $t = Get-StepTimer (Get-Active)
    $timerMenu.Visibility = $(if ($t) { 'Visible' } else { 'Collapsed' })
    if ($t) {
        $timerMenu.Header = $(if ($t.mode -eq 'stopwatch') { 'Stopwatch' } else { 'Timer' })
        $miPause.Header = $(if ($t.paused) { 'Resume' } else { 'Pause' })
        $miPlus5.Visibility = $(if ($t.mode -eq 'timer') { 'Visible' } else { 'Collapsed' })
    }
})
$pillMenu.Add_Closed({ Exit-Menu $this; if (-not $pillWin.IsMouseOver) { Show-More $false } })
$pillWin.ContextMenu = $pillMenu

# ---------- staying on top ----------
# Windows can drop an always-on-top window behind others (full-screen apps, alt-tab, Show desktop).
# So whenever another window comes to the front, the pill (and any detached small pills) are put back on top.
$script:topNative = $false; $script:topPaused = $false
if (-not $Snapshot) {
    try {
        # Focus.exe already contains this class; only compile it when focus.ps1 runs on its own
        if (-not ([System.Management.Automation.PSTypeName]'FocusTop').Type) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class FocusTop {
    delegate void WinEventProc(IntPtr hook, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time);
    [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint evMin, uint evMax, IntPtr mod, WinEventProc proc, uint pid, uint tid, uint flags);
    [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr hook);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    static readonly List<IntPtr> wins = new List<IntPtr>();
    static WinEventProc proc;   // kept in a field so it is never garbage-collected
    static IntPtr hook = IntPtr.Zero;
    public static bool Paused;
    [DllImport("user32.dll", EntryPoint = "GetWindowLong")] static extern int GetWindowLong32(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint = "SetWindowLong")] static extern int SetWindowLong32(IntPtr h, int i, int v);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtr")] static extern IntPtr GetWindowLongPtr64(IntPtr h, int i);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtr")] static extern IntPtr SetWindowLongPtr64(IntPtr h, int i, IntPtr v);
    // WS_EX_NOACTIVATE: clicking or dragging the window doesn't take focus from the app underneath (games, full-screen apps)
    public static void NoActivate(IntPtr h) {
        const int GWL_EXSTYLE = -20; const long WS_EX_NOACTIVATE = 0x08000000;
        if (IntPtr.Size == 8) SetWindowLongPtr64(h, GWL_EXSTYLE, new IntPtr(GetWindowLongPtr64(h, GWL_EXSTYLE).ToInt64() | WS_EX_NOACTIVATE));
        else SetWindowLong32(h, GWL_EXSTYLE, (int)(GetWindowLong32(h, GWL_EXSTYLE) | WS_EX_NOACTIVATE));
    }
    // Since the pill never takes focus, its menus can't see clicks outside them; focus.ps1 polls this instead.
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    public static bool ButtonDown() {
        return (GetAsyncKeyState(1) & 0x8000) != 0 || (GetAsyncKeyState(2) & 0x8000) != 0 || (GetAsyncKeyState(4) & 0x8000) != 0;
    }
    // true if the mouse is over one of this app's menu popups (any window of ours except the pills and the launcher)
    public static bool OverOwnPopup(IntPtr launcher) {
        POINT p; if (!GetCursorPos(out p)) return false;
        IntPtr h = GetAncestor(WindowFromPoint(p), 2);   // GA_ROOT
        if (h == IntPtr.Zero || h == launcher || wins.Contains(h)) return false;
        uint pid; GetWindowThreadProcessId(h, out pid);
        return pid == selfPid;
    }
    static readonly uint selfPid = (uint)System.Diagnostics.Process.GetCurrentProcess().Id;
    public static bool KeyDown(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
    // only the pill and the detached small pills are registered here, never the launcher
    public static void Add(IntPtr h) { if (h != IntPtr.Zero && !wins.Contains(h)) { wins.Add(h); NoActivate(h); } }
    public static void Remove(IntPtr h) { wins.Remove(h); }
    public static void Start() {
        if (hook != IntPtr.Zero) return;
        proc = OnEvent;
        hook = SetWinEventHook(3, 3, IntPtr.Zero, proc, 0, 0, 0);   // EVENT_SYSTEM_FOREGROUND, out of context
    }
    public static void Stop() { if (hook != IntPtr.Zero) { UnhookWinEvent(hook); hook = IntPtr.Zero; } }
    static void OnEvent(IntPtr hk, uint ev, IntPtr hwnd, int o, int c, uint t, uint tm) { if (wins.Contains(hwnd)) return; Raise(); }
    public static void Raise() {
        if (Paused) return;
        foreach (IntPtr h in wins.ToArray())
            if (IsWindowVisible(h))   // HWND_TOPMOST; NOSIZE | NOMOVE | NOACTIVATE | NOOWNERZORDER
                SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010 | 0x0200);
    }
}
'@
        }
        [FocusTop]::Start()
        $script:topNative = $true
    } catch {
        Add-Content -Path $logFile -Value ("[{0}] keep-on-top helper unavailable, using the fallback: {1}" -f (Get-Date), $_)
    }
}
function Get-Hwnd($w) { (New-Object System.Windows.Interop.WindowInteropHelper($w)).Handle }
function Register-Top($w) { if ($script:topNative) { [FocusTop]::Add((Get-Hwnd $w)) } }
function Unregister-Top($w) { if ($script:topNative) { [FocusTop]::Remove((Get-Hwnd $w)) } }
function Set-TopPause([bool]$p) { $script:topPaused = $p; if ($script:topNative) { [FocusTop]::Paused = $p } }
# The pill never takes focus (WS_EX_NOACTIVATE), so a game or full-screen app keeps it when you click the pill.
# A side effect: a menu opened from it can't tell when you click somewhere else, because it never has focus.
# So while a menu is open, a mouse press outside it or Esc closes it (checked every 25 ms).
$script:topMenu = $script:topNative -and [bool]([FocusTop].GetMethod('OverOwnPopup'))   # an older Focus.exe lacks it
$script:topEsc = $script:topNative -and [bool]([FocusTop].GetMethod('KeyDown'))
$script:openMenu = $null; $script:menuWasDown = $false
$menuWatch = New-Object System.Windows.Threading.DispatcherTimer
$menuWatch.Interval = [TimeSpan]::FromMilliseconds(25)
$menuWatch.Add_Tick({
    $cm = $script:openMenu
    if (-not $cm -or -not $cm.IsOpen) { $menuWatch.Stop(); return }
    if ($script:topEsc -and [FocusTop]::KeyDown(0x1B)) { $cm.IsOpen = $false; return }
    $down = [FocusTop]::ButtonDown()
    # a new press that isn't on the menu (or one of its submenus) closes it, like a normal menu
    if ($down -and -not $script:menuWasDown -and -not [FocusTop]::OverOwnPopup((Get-Hwnd $launcher))) { $cm.IsOpen = $false }
    $script:menuWasDown = $down
})
function Enter-Menu($cm) {
    Set-TopPause $true
    $script:openMenu = $cm
    if (-not $script:topMenu) { return }
    $script:menuWasDown = [FocusTop]::ButtonDown()   # the right-click that opened it may still be held
    $menuWatch.Start()
}
# Only the menu that is open now may end the watch: opening a second menu can close the first one
# after the second has already opened, and that late Closed must not stop the watch for the new one.
function Exit-Menu($cm) {
    if ($script:openMenu -and -not [object]::ReferenceEquals($script:openMenu, $cm)) { return }
    Set-TopPause $false; $script:openMenu = $null; $menuWatch.Stop()
}
function Invoke-KeepOnTop {
    if ($script:topPaused -or $script:dragging) { return }
    if ($pillWin.IsMouseOver) { return }   # it's clearly visible, and this keeps its tooltips in front
    foreach ($w in @($script:detWins.Values)) { if ($w.IsVisible -and $w.IsMouseOver) { return } }   # same for detached small pills
    if ($script:topNative) { [FocusTop]::Raise(); return }
    foreach ($w in @($pillWin) + @($script:detWins.Values)) { if ($w.IsVisible) { $w.Topmost = $false; $w.Topmost = $true } }
}
$pillWin.Add_StateChanged({ if ($pillWin.WindowState -ne 'Normal') { $pillWin.WindowState = 'Normal' } })   # Win+M etc. can't hide it
# every 2 s: back on top, back on screen, and keep the total-time count honest
$script:lastGuard = Get-Date; $script:guardTicks = 0
$guard = New-Object System.Windows.Threading.DispatcherTimer
$guard.Interval = [TimeSpan]::FromSeconds(2)
$guard.Add_Tick({
    $now = Get-Date; $gap = ($now - $script:lastGuard).TotalSeconds; $script:lastGuard = $now
    if ($gap -gt 60) {   # PC was asleep: don't count that, in the total or in a running step timer
        if ($script:runFrom) { $script:runFrom = $script:runFrom.AddSeconds($gap - 2) }
        if ($script:clock -and $script:runStart) { $script:runStart = $script:runStart.AddSeconds($gap - 2) }
    }
    if (-not $pillWin.IsVisible) { return }
    Invoke-KeepOnTop
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft; $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth; $vh = [System.Windows.SystemParameters]::VirtualScreenHeight
    if (-not $script:dragging -and ($pillWin.Left + $pillWin.ActualWidth -lt $vl + 40 -or $pillWin.Left -gt $vl + $vw - 40 -or
        $pillWin.Top -lt $vt - 20 -or $pillWin.Top -gt $vt + $vh - 30)) { $script:moved = $false; Set-Center }   # a monitor went away
    if (-not $script:dragging) {
        foreach ($w in @($script:detWins.Values)) {
            if ($w.IsVisible -and ($w.Left -lt $vl - 40 -or $w.Left -gt $vl + $vw - 80 -or $w.Top -lt $vt -or $w.Top -gt $vt + $vh - 40)) {
                Set-OnScreen $w $w.Left $w.Top; Save-DetachedPos $w
            }
        }
    }
    $script:guardTicks++
    if ($script:guardTicks -ge 30 -and $script:runWf) {   # save the total time about once a minute
        $script:guardTicks = 0
        $script:runWf.runSeconds = Get-RunSeconds $script:runWf; $script:runFrom = Get-Date
        Save-Data
    }
})
$pillWin.Add_IsVisibleChanged({ if ($pillWin.IsVisible) { $script:lastGuard = Get-Date; $guard.Start() } else { $guard.Stop() } })

# ---------- closing ----------
$script:quitting = $false
function Exit-App {
    $script:quitting = $true; $wheelSave.Stop(); $guard.Stop()
    if ($script:topNative) { [FocusTop]::Stop() }
    Stop-Clock; Stop-Run; Save-Data; Save-Settings; $app.Shutdown()
}
$launcher.Add_Closing({
    param($s, $e)
    if ($script:quitting) { return }
    $e.Cancel = $true
    $launcher.Hide()
    if (-not $pillWin.IsVisible) { Exit-App }
})
$pillWin.Add_Closing({
    param($s, $e)
    if ($script:quitting) { return }
    $e.Cancel = $true
    Exit-App
})

# =====================================================================
Read-Data

if ($Snapshot) {
    function Save-Png($el, [double]$w, [double]$h, [string]$path) {
        if ($w -eq [double]::PositiveInfinity) { $h = [double]::PositiveInfinity }
        $el.InvalidateMeasure(); $el.InvalidateArrange()
        $el.Measure((New-Object System.Windows.Size($w, $h)))
        if ($w -eq [double]::PositiveInfinity) { $w = [math]::Ceiling($el.DesiredSize.Width); $h = [math]::Ceiling($el.DesiredSize.Height) }
        $el.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
        $el.UpdateLayout()
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]$w, [int]$h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($el)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
        $fs = [System.IO.File]::Create($path); $enc.Save($fs); $fs.Close()
    }
    Show-Home
    Save-Png $launcher.Content 680 740 (Join-Path $Snapshot 'launcher.png')
    if ($script:workflows.Count) {
        Show-Editor $script:workflows[0].id
        Save-Png $launcher.Content 680 740 (Join-Path $Snapshot 'editor.png')
        $script:settings.activeId = $script:workflows[0].id
        Set-PillTheme; Update-Pill
        $P_Row.Measure((New-Object System.Windows.Size([double]::PositiveInfinity, [double]::PositiveInfinity)))
        Save-Png $pillWin.Content ([double]::PositiveInfinity) 0 (Join-Path $Snapshot 'pill.png')
        $P_More.Visibility = 'Visible'; $P_Grip.Visibility = 'Visible'
        Save-Png $pillWin.Content ([double]::PositiveInfinity) 0 (Join-Path $Snapshot 'pill_hover.png')
    }
    exit
}

Show-Launcher
[void]$app.Run()
