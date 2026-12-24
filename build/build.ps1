# Build CacheSluice.exe (single file, .NET Framework 4.x + in-process Windows PowerShell runspace).
# Only build tools are used at build time; the produced exe launches no external programs.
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
$defaultOutput = Join-Path $project 'dist\CacheSluice.exe'
if ([string]::IsNullOrWhiteSpace($Output)) { $Output = $defaultOutput }
if ($Version -notmatch '^\d+\.\d+\.\d+([-.][0-9A-Za-z.-]+)?$') { throw "Version must look like 1.2.3 or 1.2.3-rc.1: $Version" }
$engineSource = [System.IO.File]::ReadAllText((Join-Path $project 'lib\Engine.ps1'), [System.Text.Encoding]::UTF8)
if (-not $engineSource.Contains("`$script:CacheSluiceToolVersion = '$Version'")) { throw "Version drift: lib/Engine.ps1 CacheSluiceToolVersion does not match version.json '$Version'" }
$build = $PSScriptRoot
$distDir = Split-Path -Parent $Output
if (-not [string]::IsNullOrWhiteSpace($distDir)) { [void][System.IO.Directory]::CreateDirectory($distDir) }

$parts = @()
$parts += 'param([string]$ScriptRoot)'
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\PathGuard.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Classifier.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\ContentClassifier.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Compression.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Handlers.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $project 'lib\Engine.ps1'), [System.Text.Encoding]::UTF8)
$parts += [System.IO.File]::ReadAllText((Join-Path $build 'menu.ps1'), [System.Text.Encoding]::UTF8)
$combined = ($parts -join "`r`n`r`n") + "`r`n"
$combinedPath = Join-Path $build 'CacheSluiceMenu.ps1'
[System.IO.File]::WriteAllText($combinedPath, $combined, (New-Object System.Text.UTF8Encoding($false)))

# Generate assembly metadata so the PE has stable ProductName / ProductVersion for SignPath.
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
$asmPath = Join-Path $build 'AssemblyInfo.generated.cs'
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
$hostCs = Join-Path $build 'Host.cs'
$ntfsCs = Join-Path $build 'NtfsCompression.cs'
$cnnCs = Join-Path $build 'ContentCnn.cs'
$rules = Join-Path $project 'config\rules.json'
$guidance = Join-Path $project 'config\guidance.json'
if (Test-Path -LiteralPath $Output) { Remove-Item -LiteralPath $Output -Force }

& $csc /nologo /target:exe "/out:$Output" "/r:$sma" `
    "/resource:$combinedPath,CacheSluiceMenu.ps1" `
    "/resource:$rules,rules.json" `
    "/resource:$guidance,guidance.json" `
    "$hostCs" "$ntfsCs" "$cnnCs" "$asmPath"
if ($LASTEXITCODE -ne 0) { throw "csc failed: $LASTEXITCODE" }
$info = (Get-Item -LiteralPath $Output).VersionInfo
if ($info.ProductName -ne 'CacheSluice') { throw "ProductName is '$($info.ProductName)', expected 'CacheSluice'" }
if ($info.ProductVersion -ne $Version) { throw "ProductVersion is '$($info.ProductVersion)', expected '$Version'" }
$size = (Get-Item -LiteralPath $Output).Length
Write-Output ("Built: $Output")
Write-Output ("Version: $($info.ProductName) $($info.ProductVersion)")
Write-Output ("Size: {0:N1} KB ({1:N2} MB)" -f ($size / 1KB), ($size / 1MB))
$rootCopy = Join-Path $project 'CacheSluice.exe'
$isDefaultOutput = ([System.IO.Path]::GetFullPath($Output) -ieq [System.IO.Path]::GetFullPath($defaultOutput))
if ($Version -eq $sourceVersion -and $isDefaultOutput) {
    Copy-Item -LiteralPath $Output -Destination $rootCopy -Force
    Write-Output ("Root copy: $rootCopy")
} else {
    Write-Output "Root copy skipped (only the current version.json default build updates the repository-root console exe)."
}
