Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'
$size = 1024
$bmp = New-Object System.Drawing.Bitmap $size, $size
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
$g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality

function New-RoundedPath([float]$x, [float]$y, [float]$w, [float]$h, [float]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

$full = New-Object System.Drawing.Rectangle 0, 0, $size, $size
$bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush $full, ([System.Drawing.Color]::FromArgb(255, 116, 30, 44)), ([System.Drawing.Color]::FromArgb(255, 48, 13, 20)), 135
$bgPath = New-RoundedPath 0 0 $size $size 190
$g.FillPath($bg, $bgPath)
$bgPath.Dispose(); $bg.Dispose()
$border = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(120, 255, 230, 225)), 18
$bp = New-RoundedPath 10 10 ($size-20) ($size-20) 180
$g.DrawPath($border, $bp); $bp.Dispose(); $border.Dispose()

$cream = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 247, 238, 234))
$dark = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 74, 17, 27))

# trash-can handle
$pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(255, 247, 238, 234)), 58
$pen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
$pen.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
$g.DrawArc($pen, 388, 132, 248, 178, 188, 164)
$pen.Dispose()

# lid
$lid = New-RoundedPath 170 258 684 108 54
$g.FillPath($cream, $lid); $lid.Dispose()

# can body
$body = New-RoundedPath 246 390 532 466 68
$g.FillPath($cream, $body); $body.Dispose()

# C inset on the can
$font = New-Object System.Drawing.Font('Segoe UI', 330, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
$sf = New-Object System.Drawing.StringFormat
$sf.Alignment = [System.Drawing.StringAlignment]::Center
$sf.LineAlignment = [System.Drawing.StringAlignment]::Center
$g.DrawString('C', $font, $dark, (New-Object System.Drawing.RectangleF 0, 398, $size, 430), $sf)
$font.Dispose(); $sf.Dispose(); $cream.Dispose(); $dark.Dispose()

$g.Dispose()
$png = Join-Path $PSScriptRoot '..\assets\cache-sluice-icon.png'
$bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)

# multi-size ICO (PNG-compressed entries) for taskbar/titlebar/exe
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$entries = @()
foreach ($s in $sizes) {
    $b = New-Object System.Drawing.Bitmap $s, $s
    $gg = [System.Drawing.Graphics]::FromImage($b)
    $gg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $gg.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $gg.DrawImage($bmp, 0, 0, $s, $s)
    $gg.Dispose()
    $ms = New-Object System.IO.MemoryStream
    $b.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $entries += ,@($s, $ms.ToArray())
    $ms.Dispose(); $b.Dispose()
}
$ico = Join-Path $PSScriptRoot '..\assets\cache-sluice-icon.ico'
$fs = [System.IO.File]::Create($ico)
$bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]$entries.Count)
$offset = 6 + 16 * $entries.Count
foreach ($e in $entries) {
    $s = [int]$e[0]; $data = [byte[]]$e[1]
    $dim = if ($s -ge 256) { 0 } else { $s }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([UInt16]1); $bw.Write([UInt16]32)
    $bw.Write([UInt32]$data.Length); $bw.Write([UInt32]$offset)
    $offset += $data.Length
}
foreach ($e in $entries) { $bw.Write([byte[]]$e[1]) }
$bw.Close(); $fs.Close(); $bmp.Dispose()
