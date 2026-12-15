Add-Type -AssemblyName System.Drawing
$size = 1024
$bmp = New-Object System.Drawing.Bitmap $size, $size
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
$rect = New-Object System.Drawing.Rectangle 0, 0, $size, $size
$brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::FromArgb(255,47,107,255)), ([System.Drawing.Color]::FromArgb(255,123,61,255)), 45
$g.FillRectangle($brush, $rect)
$b = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255,255,255,255))
$font = New-Object System.Drawing.Font('Segoe UI', 560, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
$sf = New-Object System.Drawing.StringFormat
$sf.Alignment = [System.Drawing.StringAlignment]::Center
$sf.LineAlignment = [System.Drawing.StringAlignment]::Center
$g.DrawString('C', $font, $b, (New-Object System.Drawing.RectangleF 0, -40, $size, $size), $sf)
$g.Dispose()
$bmp.Save((Join-Path $PSScriptRoot '..\assets\cache-sluice-icon.png'), [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
