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
    $dark = $lum -gt 0.6
    $text = if ($dark) { ConvertTo-Color '#FF1B2B3A' } else { [System.Windows.Media.Colors]::White }
    @{ Top = $t; Bottom = $b; Text = $text; Dark = $dark }
}

# ---------- settings + data ----------
$script:settings = [pscustomobject]@{ theme = 'Aqua'; custom = $null; scale = 1.0; activeId = $null }
if (Test-Path $settingsFile) {
    try {
        $s = Get-Content $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in 'theme', 'custom', 'scale', 'activeId') { if ($s.PSObject.Properties[$p]) { $script:settings.$p = $s.$p } }
    } catch {}
}
function Save-Settings { $script:settings | ConvertTo-Json | Set-Content -Path $settingsFile -Encoding UTF8 }

$script:workflows = New-Object System.Collections.ArrayList
function New-Step($title, $details) { [pscustomobject]@{ title = [string]$title; details = [string]$details } }
function New-Workflow($name, $steps) {
    [pscustomobject]@{ id = [guid]::NewGuid().ToString(); name = [string]$name; steps = @($steps)
                       created = (Get-Date).ToString('o'); lastRun = $null; current = 0; done = $false }
}
function Save-Data { ConvertTo-Json -InputObject @($script:workflows) -Depth 6 | Set-Content -Path $dataFile -Encoding UTF8 }
function Read-Data {
    $script:workflows.Clear()
    if (Test-Path $dataFile) {
        $raw = Get-Content $dataFile -Raw -Encoding UTF8
        if ($raw -and $raw.Trim()) {
            (ConvertFrom-Json $raw) | ForEach-Object {
                $wf = $_
                $wf.steps = @(@($wf.steps) | Where-Object { $_ } | ForEach-Object { New-Step $_.title $_.details })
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
            </Grid.RowDefinitions>
            <TextBlock Text="Workflow name" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" Margin="2,0,0,5"/>
            <TextBox Name="NameBox" Grid.Row="1" Style="{StaticResource Field}"/>
            <DockPanel Grid.Row="2" Margin="0,14,0,6" LastChildFill="False">
              <TextBlock DockPanel.Dock="Left" Text="Steps" Foreground="#FF0B3A5C" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Bottom" Margin="2,0,0,2"/>
              <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                <Button Name="PasteBtn" Style="{StaticResource Glass}" Content="Paste list" ToolTip="One step per line. Use  Step | details  to add details."/>
                <Button Name="UpBtn" Style="{StaticResource Glass}" Content="&#x25B2;" Margin="6,0,0,0" ToolTip="Move selected step up"/>
                <Button Name="DownBtn" Style="{StaticResource Glass}" Content="&#x25BC;" Margin="6,0,0,0" ToolTip="Move selected step down"/>
                <Button Name="RemoveBtn" Style="{StaticResource GlassDanger}" Content="Remove" Margin="6,0,0,0" ToolTip="Remove selected step"/>
              </StackPanel>
            </DockPanel>
            <Border Grid.Row="3" CornerRadius="12" Padding="4" Background="#A6FFFFFF" BorderBrush="#D0FFFFFF" BorderThickness="1">
              <DataGrid Name="StepsGrid" AutoGenerateColumns="False" CanUserAddRows="True" CanUserDeleteRows="True"
                        CanUserSortColumns="False" CanUserReorderColumns="False" CanUserResizeRows="False"
                        HeadersVisibility="Column" GridLinesVisibility="Horizontal" HorizontalGridLinesBrush="#3338A0E0"
                        Background="Transparent" RowBackground="#E6FFFFFF" AlternatingRowBackground="#D9EEF8FF"
                        BorderThickness="0" FontSize="13" SelectionMode="Single" Foreground="#FF0B3A5C">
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
                </DataGrid.Columns>
              </DataGrid>
            </Border>
            <TextBlock Grid.Row="4" Foreground="#FF1E4A2A" FontSize="12" TextWrapping="Wrap" Margin="2,8,0,0"
                       Text="Type each step in the empty row at the bottom (double-click a cell to edit). Details are optional - they show in small text when you hover the pill."/>
            <StackPanel Grid.Row="5" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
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
               'SaveBtn','SaveStartBtn','Bubbles','Inner') {
    Set-Variable -Name ('L_' + $n) -Value $launcher.FindName($n) -Scope Script
}

# keep glows and bubbles inside the rounded frame
$L_Inner.Add_SizeChanged({
    $L_Inner.Clip = New-Object System.Windows.Media.RectangleGeometry(
        (New-Object System.Windows.Rect(0, 0, $L_Inner.ActualWidth, $L_Inner.ActualHeight)), 19, 19)
})

# floating bubbles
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
    $e.BeginAnimation([System.Windows.Controls.Canvas]::TopProperty, $a)
    [void]$L_Bubbles.Children.Add($e)
}

# steps table
$stepsTable = New-Object System.Data.DataTable
[void]$stepsTable.Columns.Add('Step', [string])
[void]$stepsTable.Columns.Add('Details', [string])
$L_StepsGrid.ItemsSource = $stepsTable.DefaultView
$script:editingId = $null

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
        $i = [math]::Min([int]$wf.current, $n); $finished = [bool]$wf.done -and $n -gt 0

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
        if ($finished) { $status = "Finished $check" + $dot + "$n steps" + $dot + (Format-When $wf.lastRun) }
        elseif ($wf.lastRun) { $status = "Step $($i + 1) of $n" + $dot + 'last worked on ' + (Format-When $wf.lastRun) }
        else { $status = "$n steps" + $dot + 'not started yet' }
        $st = New-Tb $status 12 '#FF2E5A7C'; $st.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
        [void]$left.Children.Add($st)
        if (-not $finished -and $wf.lastRun -and $i -lt $n) {
            $now = New-Tb ('Now: ' + $steps[$i].title) 12 '#FF0B72C8' 'SemiBold'
            $now.Margin = New-Object System.Windows.Thickness(0, 3, 0, 0)
            [void]$left.Children.Add($now)
        }
        [void]$left.Children.Add((New-ProgressBar $i $n $finished))
        [void]$g.Children.Add($left)

        $right = New-Object System.Windows.Controls.StackPanel
        $right.Orientation = 'Horizontal'; $right.VerticalAlignment = 'Center'
        $primary = if ($finished) { 'Start again' } elseif ($wf.lastRun -and $i -gt 0) { 'Resume' } else { 'Start' }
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
    if ($id) {
        $wf = Find-Workflow $id
        $L_NameBox.Text = $wf.name
        foreach ($s in @($wf.steps)) { $r = $stepsTable.NewRow(); $r['Step'] = $s.title; $r['Details'] = $s.details; $stepsTable.Rows.Add($r) }
        $L_Heading.Text = 'Edit workflow'
    } else {
        $L_NameBox.Text = ''
        $L_Heading.Text = 'New workflow'
    }
    $L_SubHeading.Text = 'Name it, list the steps in order, then start. You will only see one step at a time.'
    $L_HomeView.Visibility = 'Collapsed'; $L_EditView.Visibility = 'Visible'
    [void]$L_NameBox.Focus()
}
function Save-Editor([switch]$Start) {
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $steps = @(foreach ($r in $stepsTable.Rows) {
        if ($r.RowState -eq 'Deleted') { continue }
        $t = ([string]$r['Step']).Trim()
        if ($t) { New-Step $t (([string]$r['Details']).Trim()) }
    })
    if (-not $steps.Count) {
        [void][System.Windows.MessageBox]::Show('Add at least one step first.', 'Focus')
        return
    }
    $name = $L_NameBox.Text.Trim()
    if (-not $name) { $name = 'Workflow ' + (Get-Date).ToString('MMM d, h:mm tt') }
    if ($script:editingId) {
        $wf = Find-Workflow $script:editingId
        $wf.name = $name; $wf.steps = $steps
        if ([int]$wf.current -gt $steps.Count) { $wf.current = $steps.Count }
        $wf.done = ([int]$wf.current -ge $steps.Count)
    } else {
        $wf = New-Workflow $name $steps
        [void]$script:workflows.Add($wf)
    }
    Save-Data
    if ($Start) { Start-Workflow $wf.id; Show-Home }
    else {
        Show-Home
        if ($script:settings.activeId -eq $wf.id -and $pillWin.IsVisible) { Set-PillTheme; Update-Pill }
    }
}
function Move-StepRow([int]$delta) {
    [void]$L_StepsGrid.CommitEdit([System.Windows.Controls.DataGridEditingUnit]::Row, $true)
    $v = $stepsTable.DefaultView
    $idx = $L_StepsGrid.SelectedIndex; $j = $idx + $delta
    if ($idx -lt 0 -or $idx -ge $v.Count -or $j -lt 0 -or $j -ge $v.Count) { return }
    $a = $v[$idx].Row; $b = $v[$j].Row
    foreach ($c in 'Step', 'Details') { $tmp = $a[$c]; $a[$c] = $b[$c]; $b[$c] = $tmp }
    $L_StepsGrid.SelectedIndex = $j
}
function Add-PastedSteps {
    $txt = [System.Windows.Clipboard]::GetText()
    if (-not $txt) { [void][System.Windows.MessageBox]::Show('Copy a list of steps first (one per line).', 'Focus'); return }
    foreach ($line in ($txt -split "`r?`n")) {
        $l = $line.Trim()
        if (-not $l) { continue }
        $l = $l -replace '^\s*(?:[-*•]|\d+[.)])\s+', ''
        $parts = $l -split '\s*\|\s*', 2
        $r = $stepsTable.NewRow(); $r['Step'] = $parts[0]; $r['Details'] = $(if ($parts.Count -gt 1) { $parts[1] } else { '' })
        $stepsTable.Rows.Add($r)
    }
}
function Copy-Workflow($id) {
    $wf = Find-Workflow $id
    $copy = New-Workflow ($wf.name + ' (copy)') (@($wf.steps) | ForEach-Object { New-Step $_.title $_.details })
    [void]$script:workflows.Add($copy)
    Save-Data; Update-List
}
function Remove-Workflow($id) {
    $wf = Find-Workflow $id
    $ans = [System.Windows.MessageBox]::Show("Delete `"$($wf.name)`"? This can't be undone.", 'Focus', 'YesNo', 'Question')
    if ($ans -ne 'Yes') { return }
    for ($k = 0; $k -lt $script:workflows.Count; $k++) { if ($script:workflows[$k].id -eq $id) { $script:workflows.RemoveAt($k); break } }
    if ($script:settings.activeId -eq $id) { $script:settings.activeId = $null; Save-Settings; $pillWin.Hide() }
    Save-Data; Update-List
}
function Start-Workflow($id) {
    $wf = Find-Workflow $id
    if (-not $wf) { return }
    if ($wf.done -or [int]$wf.current -ge @($wf.steps).Count) { $wf.current = 0; $wf.done = $false }
    $wf.lastRun = (Get-Date).ToString('o')
    $script:settings.activeId = $id
    Save-Settings; Save-Data
    $launcher.Hide()
    Show-Pill
}
function Set-ThemeName($nm) {
    $script:settings.theme = $nm
    Save-Settings; Update-Swatches; Set-PillTheme
}
function Select-CustomColor {
    $cd = New-Object System.Windows.Forms.ColorDialog
    $cd.FullOpen = $true
    if ($script:settings.custom) { $c = ConvertTo-Color $script:settings.custom; $cd.Color = [System.Drawing.Color]::FromArgb($c.R, $c.G, $c.B) }
    if ($cd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:settings.custom = '#{0:X2}{1:X2}{2:X2}' -f $cd.Color.R, $cd.Color.G, $cd.Color.B
        Set-ThemeName 'Custom'
    }
}

$L_TitleBar.Add_MouseLeftButtonDown({ try { $launcher.DragMove() } catch {} })
$L_MinBtn.Add_Click({ $launcher.WindowState = 'Minimized' })
$L_CloseBtn.Add_Click({ $launcher.Close() })
$L_NewBtn.Add_Click({ Show-Editor $null })
$L_CustomBtn.Add_Click({ Select-CustomColor })
$L_PasteBtn.Add_Click({ Add-PastedSteps })
$L_UpBtn.Add_Click({ Move-StepRow -1 })
$L_DownBtn.Add_Click({ Move-StepRow 1 })
$L_RemoveBtn.Add_Click({
    $it = $L_StepsGrid.SelectedItem
    if ($it -is [System.Data.DataRowView]) { $it.Row.Delete() }
})
$L_CancelBtn.Add_Click({ Show-Home })
$L_SaveBtn.Add_Click({ Save-Editor })
$L_SaveStartBtn.Add_Click({ Save-Editor -Start })

# =====================================================================
#  PILL WINDOW
# =====================================================================
$pillXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize"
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
        <!-- slow shine: a soft light band sweeps across every ~9s, then rests -->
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
          <Rectangle.Triggers>
            <EventTrigger RoutedEvent="FrameworkElement.Loaded">
              <BeginStoryboard>
                <Storyboard RepeatBehavior="Forever">
                  <DoubleAnimationUsingKeyFrames
                      Storyboard.TargetProperty="(Shape.Fill).(Brush.RelativeTransform).(TranslateTransform.X)">
                    <DiscreteDoubleKeyFrame KeyTime="0:0:0" Value="-1"/>
                    <SplineDoubleKeyFrame KeyTime="0:0:6.7" Value="1" KeySpline="0.45,0,0.55,1"/>
                    <DiscreteDoubleKeyFrame KeyTime="0:0:20" Value="1"/>
                  </DoubleAnimationUsingKeyFrames>
                </Storyboard>
              </BeginStoryboard>
            </EventTrigger>
          </Rectangle.Triggers>
        </Rectangle>
        <StackPanel Margin="9,7,22,9">
          <StackPanel Name="Row" Orientation="Horizontal" HorizontalAlignment="Left">
            <Border CornerRadius="11" Padding="8,1,8,2" Margin="0,0,10,0" VerticalAlignment="Center"
                    BorderThickness="1" BorderBrush="#C0FFFFFF" Background="#45FFFFFF">
              <TextBlock Name="Count" FontSize="12" FontWeight="SemiBold"/>
            </Border>
            <TextBlock Name="Title" FontSize="18" FontWeight="SemiBold" VerticalAlignment="Center"
                       MaxWidth="760" TextTrimming="CharacterEllipsis"/>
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
        <TextBlock Name="Hint" FontSize="10.5" Margin="0,7,0,0" TextWrapping="Wrap" Foreground="#FF5A7A94"
                   Text="Click = done   &#183;   Drag = move   &#183;   Scroll = resize   &#183;   Right-click = menu"/>
      </StackPanel>
    </Border>
  </StackPanel>
</Window>
'@
$pillWin = [Windows.Markup.XamlReader]::Parse($pillXaml)
foreach ($n in 'Root','Pill','Row','Count','Title','Prog','More','Details','Next','Hint','Grip') {
    Set-Variable -Name ('P_' + $n) -Value $pillWin.FindName($n) -Scope Script
}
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
function Set-PillTheme {
    $wf = Get-Active
    $name = if ($wf -and $wf.done) { 'Leaf' } else { $script:settings.theme }
    $th = Get-Theme $name
    $P_Pill.Background = New-Vertical @($th.Top, 0, (Join-Color $th.Top $th.Bottom 0.6), 0.5, $th.Bottom, 1)
    $tb = New-Object System.Windows.Media.SolidColorBrush($th.Text)
    foreach ($el in $P_Title, $P_Count) { $el.Foreground = $tb }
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
    $steps = @($wf.steps); $n = $steps.Count; $i = [int]$wf.current
    if ($i -lt 0) { $i = 0 }; if ($i -gt $n) { $i = $n }
    $wf.current = $i
    $wasDone = [bool]$wf.done
    $wf.done = ($i -ge $n)
    if ($wf.done) {
        $P_Count.Text = $check
        $P_Title.Text = 'All done!'
        $P_Details.Text = 'You finished "' + $wf.name + '". Nice work.'
        $P_Details.FontStyle = 'Normal'; $P_Details.Opacity = 1
        $P_Next.Text = 'Click to pick your next workflow, or right-click > Restart this workflow.'
    } else {
        $P_Count.Text = "$($i + 1)/$n"
        $P_Title.Text = $steps[$i].title
        if ($steps[$i].details) {
            $P_Details.Text = $steps[$i].details; $P_Details.FontStyle = 'Normal'; $P_Details.Opacity = 1
        } else {
            $P_Details.Text = 'No details for this step yet. Right-click > Edit this workflow to add some.'
            $P_Details.FontStyle = 'Italic'; $P_Details.Opacity = 0.7
        }
        $P_Next.Text = if ($i + 1 -lt $n) { 'Next: ' + $steps[$i + 1].title } else { 'This is the last step!' }
    }
    $P_Prog.ColumnDefinitions[0].Width = New-Object System.Windows.GridLength($i, 'Star')
    $P_Prog.ColumnDefinitions[1].Width = New-Object System.Windows.GridLength(($n - $i), 'Star')
    if ($wasDone -ne $wf.done) { Set-PillTheme }
    Save-Data
    if ($Pop) { Start-Pop }
}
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
    if (-not $pillWin.IsVisible) { $pillWin.Show() }
    Set-Center
}
function Step-Forward {
    $wf = Get-Active; if (-not $wf) { return }
    if ($wf.done) { Show-Launcher; return }
    $wf.current = [int]$wf.current + 1
    $wf.lastRun = (Get-Date).ToString('o')
    Update-Pill -Pop
}
function Step-Back {
    $wf = Get-Active; if (-not $wf) { return }
    $wf.current = [int]$wf.current - 1
    Update-Pill -Pop
}
function Restart-Active {
    $wf = Get-Active; if (-not $wf) { return }
    $wf.current = 0; $wf.lastRun = (Get-Date).ToString('o')
    Update-Pill -Pop
}
function Show-More([bool]$on) {
    $hideTimer.Stop()
    $v = if ($on) { 'Visible' } else { 'Hidden' }
    $P_More.Visibility = $v; $P_Grip.Visibility = $v
}
# small delay before hiding, so moving from the pill onto the card doesn't close it
$hideTimer = New-Object System.Windows.Threading.DispatcherTimer
$hideTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$hideTimer.Add_Tick({ $hideTimer.Stop(); if (-not $pillWin.IsMouseOver -and -not $pillMenu.IsOpen) { Show-More $false } })

$pillWin.Add_SizeChanged({ if (-not $script:moved) { Set-Center } })
$pillWin.Add_MouseEnter({ Show-More $true })
$pillWin.Add_MouseLeave({ if (-not $pillMenu.IsOpen) { $hideTimer.Stop(); $hideTimer.Start() } })
$pillWin.Add_MouseWheel({ param($s, $e) Set-Scale ($script:settings.scale + [math]::Sign($e.Delta) * 0.1) })
$pillWin.Add_MouseLeftButtonDown({
    $l = $pillWin.Left; $t = $pillWin.Top
    try { $pillWin.DragMove() } catch {}
    if ([math]::Abs($pillWin.Left - $l) -gt 3 -or [math]::Abs($pillWin.Top - $t) -gt 3) { $script:moved = $true }
    else { Step-Forward }
})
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
Add-Sep $pillMenu
$colorMenu = Add-Mi $pillMenu 'Pill color' $null
foreach ($nm in $Themes.Keys) { [void](Add-Mi $colorMenu $nm { Set-ThemeName $this.Tag } $nm) }
[void](Add-Mi $colorMenu 'Custom color...' { Select-CustomColor } 'Custom')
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
$pillMenu.Add_Opened({ foreach ($mi in $colorMenu.Items) { $mi.IsChecked = ($mi.Tag -eq $script:settings.theme) } })
$pillMenu.Add_Closed({ if (-not $pillWin.IsMouseOver) { Show-More $false } })
$pillWin.ContextMenu = $pillMenu

# ---------- closing ----------
$script:quitting = $false
function Exit-App { $script:quitting = $true; Save-Data; Save-Settings; $app.Shutdown() }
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
