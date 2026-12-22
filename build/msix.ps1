# Build an unsigned MSIX package for Microsoft Store submission.
# Store re-signs the package; no local certificate is needed for submission.
# Local sideload testing requires a trusted development certificate (admin).
param(
    [string]$Version = '1.3.0',
    [string]$Output = ''
)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must be three-part semver for the MSIX manifest: $Version" }
$dist = Join-Path $project 'dist'
$exe = Join-Path $dist 'CacheSluice.Gui.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "Missing $exe; run build-gui.ps1 first" }
$stage = Join-Path $project 'msix'
$manifest = Join-Path $stage 'Package.appxmanifest'
if (-not (Test-Path -LiteralPath $manifest)) { throw "Missing $manifest" }
if ([string]::IsNullOrWhiteSpace($Output)) { $Output = Join-Path $dist "CacheSluice-$Version-x64.msix" }
$winapp = Get-Command winapp -ErrorAction SilentlyContinue
if (-not $winapp) { throw 'winapp CLI not found. Install with: winget install --id Microsoft.WinAppCli --source winget' }
$env:WINAPP_CLI_TELEMETRY_OPTOUT = '1'

# Keep the staged executable in sync; exe is git-ignored. Remove stale console/GUI builds first.
Get-ChildItem -LiteralPath $stage -Filter '*.exe' -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
Copy-Item -LiteralPath $exe -Destination (Join-Path $stage 'CacheSluice.Gui.exe') -Force

# Keep the four-part MSIX Identity Version aligned with the requested app version.
$text = [System.IO.File]::ReadAllText($manifest, [System.Text.Encoding]::UTF8)
$manifestVersion = "$Version.0"
$text = [regex]::Replace($text, '(<Identity\s+[^>]*\bVersion=")[^"]+(")', '${1}' + $manifestVersion + '${2}')
[System.IO.File]::WriteAllText($manifest, $text, (New-Object System.Text.UTF8Encoding($false)))

# Refresh assets from the source icon if it exists.
$icon = Join-Path $project 'assets\cache-sluice-icon.png'
if (Test-Path -LiteralPath $icon) {
    & $winapp.Source manifest update-assets $icon --manifest $manifest 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "manifest update-assets failed: $LASTEXITCODE" }
}

& $winapp.Source package $stage --no-sign --output $Output 2>&1 | Out-Host
if ($LASTEXITCODE -ne 0) { throw "winapp package failed: $LASTEXITCODE" }
if (-not (Test-Path -LiteralPath $Output)) { throw "MSIX not produced: $Output" }
Write-Output ("MSIX: $Output")
Write-Output ("Size: {0:N1} KB" -f ((Get-Item -LiteralPath $Output).Length / 1KB))
