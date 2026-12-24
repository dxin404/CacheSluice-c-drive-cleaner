# Build an unsigned MSIX package for Microsoft Store submission.
# Store re-signs the package; no local certificate is needed for submission.
# Local sideload testing requires a trusted development certificate (admin).
# The version comes from version.json (single source); the tracked msix/ folder
# and manifest are never modified in place (staging happens under TEMP).
param(
    [string]$Version = '',
    [string]$Output = ''
)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$versionFile = Join-Path $project 'version.json'
if (-not (Test-Path -LiteralPath $versionFile)) { throw "Missing version.json: $versionFile" }
$sourceVersion = ([System.IO.File]::ReadAllText($versionFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).version.Trim()
if ([string]::IsNullOrWhiteSpace($Version)) { $Version = $sourceVersion }
if ($Version -ne $sourceVersion) { throw "Version '$Version' does not match version.json '$sourceVersion'. Bump version.json and all source constants first." }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Version must be three-part semver for the MSIX manifest: $Version" }
$manifestVersion = "$Version.0"
$sourceManifest = Join-Path $project 'msix\Package.appxmanifest'
if (-not (Test-Path -LiteralPath $sourceManifest)) { throw "Missing $sourceManifest" }
$sourceManifestText = [System.IO.File]::ReadAllText($sourceManifest, [System.Text.Encoding]::UTF8)
if ($sourceManifestText -notmatch ('<Identity\s+[^>]*\bVersion="' + [regex]::Escape($manifestVersion) + '"')) {
    throw "Version drift: msix/Package.appxmanifest Identity Version does not match version.json '$manifestVersion'"
}
$dist = Join-Path $project 'dist'
$exe = Join-Path $dist 'CacheSluice.Gui.exe'
if (-not (Test-Path -LiteralPath $exe)) { throw "Missing $exe; run build-gui.ps1 first" }
$stage = Join-Path $project 'msix'
if ([string]::IsNullOrWhiteSpace($Output)) { $Output = Join-Path $dist "CacheSluice-$Version-x64.msix" }
$winapp = Get-Command winapp -ErrorAction SilentlyContinue
if (-not $winapp) { throw 'winapp CLI not found. Install with: winget install --id Microsoft.WinAppCli --source winget' }
$env:WINAPP_CLI_TELEMETRY_OPTOUT = '1'

# Work on a temporary copy so the tracked msix/ folder and manifest stay clean.
$tempStage = Join-Path ([System.IO.Path]::GetTempPath()) ('CacheSluiceMsix-' + [guid]::NewGuid().ToString('N'))
try {
    Copy-Item -LiteralPath $stage -Destination $tempStage -Recurse -Force
    $manifest = Join-Path $tempStage 'Package.appxmanifest'
    Get-ChildItem -LiteralPath $tempStage -Filter '*.exe' -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Copy-Item -LiteralPath $exe -Destination (Join-Path $tempStage 'CacheSluice.Gui.exe') -Force

    $text = [System.IO.File]::ReadAllText($manifest, [System.Text.Encoding]::UTF8)
    $text = [regex]::Replace($text, '(<Identity\s+[^>]*\bVersion=")[^"]+(")', '${1}' + $manifestVersion + '${2}')
    [System.IO.File]::WriteAllText($manifest, $text, (New-Object System.Text.UTF8Encoding($false)))

    # Refresh assets from the source icon into the temporary stage only.
    # winapp may print progress/update notices to stderr; under Windows
    # PowerShell 5.1 native stderr becomes an ErrorRecord, so temporarily relax
    # $ErrorActionPreference and decide success by $LASTEXITCODE only.
    $savedEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $icon = Join-Path $project 'assets\cache-sluice-icon.png'
        if (Test-Path -LiteralPath $icon) {
            & $winapp.Source manifest update-assets $icon --manifest $manifest 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "manifest update-assets failed: $LASTEXITCODE" }
        }
        & $winapp.Source package $tempStage --no-sign --output $Output 2>&1 | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "winapp package failed: $LASTEXITCODE" }
    } finally {
        $ErrorActionPreference = $savedEap
    }
    if (-not (Test-Path -LiteralPath $Output)) { throw "MSIX not produced: $Output" }
} finally {
    try { if (Test-Path -LiteralPath $tempStage) { Remove-Item -LiteralPath $tempStage -Recurse -Force } } catch { }
}
Write-Output ("MSIX: $Output")
Write-Output ("Size: {0:N1} KB" -f ((Get-Item -LiteralPath $Output).Length / 1KB))
exit 0
