param([string]$OutIco, [string]$PreviewPng)
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$xaml = @'
<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="256" Height="256">
  <Ellipse Margin="10,14,10,6" Opacity="0.35">
    <Ellipse.Fill>
      <RadialGradientBrush><GradientStop Color="#FF003A66" Offset="0.7"/><GradientStop Color="#00003A66" Offset="1"/></RadialGradientBrush>
    </Ellipse.Fill>
  </Ellipse>
  <Ellipse Margin="14,10,14,18" Stroke="#FF0A5FA8" StrokeThickness="4">
    <Ellipse.Fill>
      <RadialGradientBrush GradientOrigin="0.5,0.85" Center="0.5,0.7" RadiusX="0.75" RadiusY="0.75">
        <GradientStop Color="#FF9BF27A" Offset="0"/>
        <GradientStop Color="#FF3FC0F0" Offset="0.45"/>
        <GradientStop Color="#FF0A7FD0" Offset="0.85"/>
        <GradientStop Color="#FF0860AE" Offset="1"/>
      </RadialGradientBrush>
    </Ellipse.Fill>
  </Ellipse>
  <Path Data="M 74,128 L 112,166 L 186,88" Stroke="#40003050" StrokeThickness="30"
        StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Margin="0,6,0,0"/>
  <Path Data="M 74,128 L 112,166 L 186,88" Stroke="White" StrokeThickness="28"
        StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
  <Ellipse Margin="44,20,44,128">
    <Ellipse.Fill>
      <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
        <GradientStop Color="#E6FFFFFF" Offset="0"/>
        <GradientStop Color="#10FFFFFF" Offset="1"/>
      </LinearGradientBrush>
    </Ellipse.Fill>
  </Ellipse>
</Grid>
'@
$root = [Windows.Markup.XamlReader]::Parse($xaml)
$root.Measure((New-Object System.Windows.Size(256, 256)))
$root.Arrange((New-Object System.Windows.Rect(0, 0, 256, 256)))
$big = New-Object System.Windows.Media.Imaging.RenderTargetBitmap(256, 256, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
$big.Render($root)

function Get-Png($src, [int]$size) {
    $s = $size / 256.0
    $scaled = New-Object System.Windows.Media.Imaging.TransformedBitmap($src, (New-Object System.Windows.Media.ScaleTransform($s, $s)))
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create([System.Windows.Media.Imaging.BitmapSource]$scaled))
    $ms = New-Object System.IO.MemoryStream
    $enc.Save($ms)
    , $ms.ToArray()
}

$sizes = 256, 64, 48, 32, 24, 16
$pngs = foreach ($sz in $sizes) { , (Get-Png $big $sz) }

$ms = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter($ms)
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($k = 0; $k -lt $sizes.Count; $k++) {
    $sz = $sizes[$k]; $data = $pngs[$k]
    $bw.Write([byte]$(if ($sz -ge 256) { 0 } else { $sz }))
    $bw.Write([byte]$(if ($sz -ge 256) { 0 } else { $sz }))
    $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32)
    $bw.Write([uint32]$data.Length); $bw.Write([uint32]$offset)
    $offset += $data.Length
}
foreach ($data in $pngs) { $bw.Write([byte[]]$data) }
$bw.Flush()
[System.IO.File]::WriteAllBytes($OutIco, $ms.ToArray())
[System.IO.File]::WriteAllBytes($PreviewPng, $pngs[0])
