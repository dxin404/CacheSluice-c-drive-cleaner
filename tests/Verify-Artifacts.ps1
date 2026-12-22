# Build-artifact smoke checks for CI/release workflows (no desktop interaction).
# Verifies PE metadata/hash and launches the built CLI for a basic menu-exit smoke;
# when -MsixPath is given, verifies the MSIX contains the same GUI exe and the
# version.json-derived manifest version.
param(
    [string]$Version = '',
    [string]$ProjectRoot = '',
    [string]$MsixPath = ''
)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }
$ProjectRoot = [System.IO.Path]::GetFullPath($ProjectRoot)
function Fail([string]$Message) { throw ('artifact verification failed: ' + $Message) }
function Get-Sha256([string]$Path) { return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = ([System.IO.File]::ReadAllText((Join-Path $ProjectRoot 'version.json'), [System.Text.Encoding]::UTF8) | ConvertFrom-Json).version.Trim()
}

# ---- console CLI ----
$cli = Join-Path $ProjectRoot 'dist\CacheSluice.exe'
if (-not (Test-Path -LiteralPath $cli)) { Fail "missing $cli" }
$cliInfo = (Get-Item -LiteralPath $cli).VersionInfo
if ($cliInfo.ProductName -ne 'CacheSluice') { Fail "CLI ProductName is '$($cliInfo.ProductName)'" }
if ($cliInfo.ProductVersion -ne $Version) { Fail "CLI ProductVersion is '$($cliInfo.ProductVersion)', expected '$Version'" }
$cliHash = Get-Sha256 $cli
Write-Output ("CLI_OK name=$($cliInfo.ProductName) version=$($cliInfo.ProductVersion) sha256=$cliHash")

# Smoke: start the single-file host, read the interactive menu, choose 4 (exit).
$menuOut = @('4' | & $cli 2>&1)
if ($LASTEXITCODE -ne 0) { Fail "CLI menu smoke exited $LASTEXITCODE" }
$menuText = ($menuOut | Out-String)
if ($menuText -notmatch 'CacheSluice') { Fail 'CLI menu smoke produced no CacheSluice banner' }
if ($menuText -notmatch '4') { Fail 'CLI menu smoke produced no menu items' }
Write-Output 'CLI_MENU_SMOKE_OK'

# ---- GUI (optional: only needed where the GUI was built) ----
$gui = Join-Path $ProjectRoot 'dist\CacheSluice.Gui.exe'
if (Test-Path -LiteralPath $gui) {
    $guiInfo = (Get-Item -LiteralPath $gui).VersionInfo
    if ($guiInfo.ProductName -ne 'CacheSluice') { Fail "GUI ProductName is '$($guiInfo.ProductName)'" }
    if ($guiInfo.ProductVersion -ne $Version) { Fail "GUI ProductVersion is '$($guiInfo.ProductVersion)', expected '$Version'" }
    $guiLen = (Get-Item -LiteralPath $gui).Length
    if ($guiLen -lt 50000) { Fail "GUI exe is unexpectedly small ($guiLen bytes)" }
    $guiHash = Get-Sha256 $gui
    Write-Output ("GUI_OK name=$($guiInfo.ProductName) version=$($guiInfo.ProductVersion) bytes=$guiLen sha256=$guiHash")
    $rootGui = Join-Path $ProjectRoot 'CacheSluice.Gui.exe'
    if (Test-Path -LiteralPath $rootGui) {
        $rootHash = Get-Sha256 $rootGui
        if ($rootHash -ne $guiHash) { Write-Output ("NOTE repository-root GUI hash differs from fresh build (expected if PE build metadata differs): $rootHash") }
    }
}

# ---- MSIX (optional) ----
if (-not [string]::IsNullOrWhiteSpace($MsixPath)) {
    if (-not (Test-Path -LiteralPath $MsixPath)) { Fail "missing MSIX $MsixPath" }
    if (-not (Test-Path -LiteralPath $gui)) { Fail 'MSIX verification requires dist\CacheSluice.Gui.exe' }
    $guiHash = Get-Sha256 $gui
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead([System.IO.Path]::GetFullPath($MsixPath))
    try {
        $names = @($zip.Entries | ForEach-Object { $_.FullName })
        if ($names -notcontains 'CacheSluice.Gui.exe') { Fail 'MSIX has no CacheSluice.Gui.exe' }
        if ($names -notcontains 'AppxManifest.xml') { Fail 'MSIX has no AppxManifest.xml' }
        $guiEntry = $zip.Entries | Where-Object { $_.FullName -eq 'CacheSluice.Gui.exe' } | Select-Object -First 1
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $stream = $guiEntry.Open()
        try { $entryHash = ([System.BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant() } finally { $stream.Dispose(); $sha.Dispose() }
        if ($entryHash -ne $guiHash) { Fail "MSIX GUI exe hash $entryHash != dist GUI hash $guiHash" }
        $manEntry = $zip.Entries | Where-Object { $_.FullName -eq 'AppxManifest.xml' } | Select-Object -First 1
        $reader = New-Object System.IO.StreamReader($manEntry.Open(), [System.Text.Encoding]::UTF8)
        try { $manifestText = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($manifestText -notmatch ('<Identity\s+[^>]*\bVersion="' + [regex]::Escape($Version + '.0') + '"')) { Fail "MSIX manifest Identity Version does not match $Version.0" }
    } finally {
        $zip.Dispose()
    }
    $msixHash = Get-Sha256 $MsixPath
    Write-Output ("MSIX_OK version=$Version.0 sha256=$msixHash")
}
Write-Output 'ARTIFACT_VERIFICATION_OK'
exit 0
