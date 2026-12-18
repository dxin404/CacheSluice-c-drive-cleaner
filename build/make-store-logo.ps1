Add-Type -AssemblyName System.Drawing
$src = Join-Path $PSScriptRoot '..\assets\cache-sluice-icon.png'
$dst = Join-Path $PSScriptRoot '..\assets\cache-sluice-logo-300.png'
$img = [System.Drawing.Image]::FromFile((Resolve-Path $src))
$bmp = New-Object System.Drawing.Bitmap 300, 300
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g.DrawImage($img, 0, 0, 300, 300)
$g.Dispose(); $img.Dispose()
$bmp.Save($dst, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
