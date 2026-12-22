# Build the CacheSluice GUI prototype (single WinForms exe, .NET Framework 4.x + in-process Windows PowerShell runspace).
# The existing console CacheSluice.exe / Store package are intentionally untouched.
param(
    [string]$Output = '',
    [string]$Version = ''
)
$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
$versionFile = Join-Path $project 'version.json'
if (-not (Test-Path -LiteralPath $versionFile)) { throw "Missing version.json: $versionFile" }
$sourceVersion = ([System.IO.File]::ReadAllText($versionFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).version.Trim()
if ([string]::IsNullOrWhiteSpace($Version)) { $Version = $sourceVersion }
if ($Version -ne $sourceVersion) { throw "Version '$Version' does not match version.json '$sourceVersion'. Bump version.json and all source constants first." }
$defaultOutput = Join-Path $project 'dist\CacheSluice.Gui.exe'
if ([string]::IsNullOrWhiteSpace($Output)) { $Output = $defaultOutput }
if ($Version -notmatch '^\d+\.\d+\.\d+([-.][0-9A-Za-z.-]+)?$') { throw "Version must look like 1.2.3 or 1.2.3-rc.1: $Version" }
$guiHostSource = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'GuiHost.cs'), [System.Text.Encoding]::UTF8)
if (-not $guiHostSource.Contains('private const string AppVersion = "' + $Version + '";')) { throw "Version drift: build/GuiHost.cs AppVersion does not match version.json '$Version'" }
$distDir = Split-Path -Parent $Output
if (-not [string]::IsNullOrWhiteSpace($distDir)) { [void][System.IO.Directory]::CreateDirectory($distDir) }

$parts = @()
$parts += 'param([string]$ScriptRoot, [string]$Action = ''scan'', [string]$SelectionFile = '''')'
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\PathGuard.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Classifier.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\ContentClassifier.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Compression.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Handlers.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Discovery.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'gui.ps1'), [System.Text.Encoding]::UTF8)
$combined = ($parts -join "`r`n`r`n") + "`r`n"
$combinedPath = Join-Path $PSScriptRoot 'CacheSluiceGui.ps1'
[System.IO.File]::WriteAllText($combinedPath, $combined, (New-Object System.Text.UTF8Encoding($false)))

$asm = @"
using System.Reflection;
using System.Runtime.InteropServices;

[assembly: AssemblyTitle("CacheSluice")]
[assembly: AssemblyDescription("Open-source Windows drive cache cleaner with read-only preview")]
[assembly: AssemblyProduct("CacheSluice")]
[assembly: AssemblyCompany("CacheSluice Contributors")]
[assembly: AssemblyCopyright("Copyright (c) 2026 CacheSluice Contributors")]
[assembly: AssemblyVersion("$Version.0")]
[assembly: AssemblyFileVersion("$Version.0")]
[assembly: AssemblyInformationalVersion("$Version")]
[assembly: ComVisible(false)]
"@
$asmPath = Join-Path $PSScriptRoot 'AssemblyInfo.generated.cs'
[System.IO.File]::WriteAllText($asmPath, $asm, (New-Object System.Text.UTF8Encoding($false)))

$cscCandidates = @(
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'csc.exe (.NET Framework 4.x) was not found' }
$smaCandidates = @(
    'C:\Windows\Microsoft.Net\assembly\GAC_MSIL\System.Management.Automation\v4.0_3.0.0.0__31bf3856ad364e35\System.Management.Automation.dll',
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\System.Management.Automation.dll'),
    (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\System.Management.Automation.dll')
)
$sma = $smaCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $sma) { throw 'System.Management.Automation.dll was not found (Windows PowerShell 5.1 required)' }
$hostCs = Join-Path $PSScriptRoot 'GuiHost.cs'
$ntfsCs = Join-Path $PSScriptRoot 'NtfsCompression.cs'
$cnnCs = Join-Path $PSScriptRoot 'ContentCnn.cs'
$rules = Join-Path $project 'config\app-rules.json'
$classifier = Join-Path $project 'config\cache-classifier.json'
$contentModel = Join-Path $project 'config\cache-content-cnn.json'
if (-not (Test-Path -LiteralPath $contentModel)) { throw "Missing content model: $contentModel (run ml/train_content_cnn.py)" }
$manifest = Join-Path $PSScriptRoot 'app.manifest'
if (Test-Path -LiteralPath $Output) { Remove-Item -LiteralPath $Output -Force }
$icon = Join-Path $PSScriptRoot '..\assets\cache-sluice-icon.ico'
if (-not (Test-Path -LiteralPath $icon)) { throw "Icon not found: $icon (run build/make-icon.ps1)" }

& $csc /nologo /target:winexe "/out:$Output" "/win32manifest:$manifest" "/win32icon:$icon" `
    '/r:System.Windows.Forms.dll' '/r:System.Drawing.dll' '/r:System.Web.Extensions.dll' '/r:System.Core.dll' "/r:$sma" `
    "/resource:$combinedPath,CacheSluiceGui.ps1" `
    "/resource:$rules,app-rules.json" `
    "/resource:$classifier,cache-classifier.json" `
    "/resource:$contentModel,cache-content-cnn.json" `
    "$hostCs" "$ntfsCs" "$cnnCs" "$asmPath"
if ($LASTEXITCODE -ne 0) { throw "csc failed: $LASTEXITCODE" }
$info = (Get-Item -LiteralPath $Output).VersionInfo
if ($info.ProductName -ne 'CacheSluice') { throw "ProductName is '$($info.ProductName)', expected 'CacheSluice'" }
if ($info.ProductVersion -ne $Version) { throw "ProductVersion is '$($info.ProductVersion)', expected '$Version'" }
$size = (Get-Item -LiteralPath $Output).Length
Write-Output ("Built: $Output")
Write-Output ("Version: $($info.ProductName) $($info.ProductVersion)")
Write-Output ("Size: {0:N1} KB ({1:N2} MB)" -f ($size / 1KB), ($size / 1MB))
$rootCopy = Join-Path (Split-Path $PSScriptRoot -Parent) 'CacheSluice.Gui.exe'
$isDefaultOutput = ([System.IO.Path]::GetFullPath($Output) -ieq [System.IO.Path]::GetFullPath($defaultOutput))
if ($Version -eq $sourceVersion -and $isDefaultOutput) {
    Copy-Item -LiteralPath $Output -Destination $rootCopy -Force
    Write-Output ("Root copy: $rootCopy")
} else {
    Write-Output "Root copy skipped (only the current version.json default build updates the repository-root exe)."
}
