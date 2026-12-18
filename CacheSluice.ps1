<#
.SYNOPSIS
  CacheSluice - safe, auditable C: drive cache cleaner with zero external subprocesses.

.DESCRIPTION
  Default is a read-only scan. Deletion requires -Apply and an explicit confirmation.
  Core cleanup runs inside this PowerShell process using .NET / built-in cmdlets only.
  It never starts external tools (DISM, cleanmgr, powercfg, nvidia-smi, cmd, ...),
  never elevates itself, never kills processes and never touches user workspaces
  (QQ/WeChat chat data, Jianying drafts, game saves, browser identities, ...).

  Profiles:
    standard  S tier only (safe regenerable caches)
    deep      S + D tier (offline data / old versions / updater installers / logs / ...)
                D items marked sensitive are confirmed interactively together; under
                -Yes they are skipped unless explicitly selected with -Include.

.EXAMPLE
  .\CacheSluice.ps1
  Read-only scan of the standard profile.

.EXAMPLE
  .\CacheSluice.ps1 -Profile deep
  Read-only scan including deep optional items.

.EXAMPLE
  .\CacheSluice.ps1 -Apply
  Scan, show a single confirmation preview, then delete standard items.

.EXAMPLE
  .\CacheSluice.ps1 -Apply -Yes
  Unattended standard cleanup (for a planned task). Sensitive D rules are skipped
  unless listed in -Include.

.EXAMPLE
  .\CacheSluice.ps1 -Audit
  Read-only large-directory audit; never deletes anything.
#>
[CmdletBinding()]
param(
    [ValidateSet('standard', 'deep')]
    [string]$Profile = 'standard',

    [switch]$Apply,

    [switch]$Yes,

    [string[]]$Include = @(),

    [string[]]$Exclude = @(),

    [switch]$EmptyRecycleBin,

    [switch]$Audit,

    [string]$Config = '',

    [string]$ReportDir = '',

    [string]$LogDir = '',

    [switch]$Manifest,

    [switch]$Json,

    [switch]$Quiet,

    [switch]$NoColor
)

$ErrorActionPreference = 'Stop'

$scriptRoot = $PSScriptRoot
try {
    . (Join-Path $scriptRoot 'lib\PathGuard.ps1')
    . (Join-Path $scriptRoot 'lib\Classifier.ps1')
    . (Join-Path $scriptRoot 'lib\Handlers.ps1')
    . (Join-Path $scriptRoot 'lib\Engine.ps1')
    $raw = @(Invoke-CacheSluiceMain `
        -ScriptRoot $scriptRoot `
        -Profile $Profile `
        -Apply:$Apply `
        -Yes:$Yes `
        -Include $Include `
        -Exclude $Exclude `
        -EmptyRecycleBin:$EmptyRecycleBin `
        -Audit:$Audit `
        -Config $Config `
        -ReportDir $ReportDir `
        -LogDir $LogDir `
        -Manifest:$Manifest `
        -Json:$Json `
        -Quiet:$Quiet `
        -NoColor:$NoColor `
        -ProfileSpecified:($PSBoundParameters.ContainsKey('Profile')) `
        -ReportDirSpecified:($PSBoundParameters.ContainsKey('ReportDir')) `
        -LogDirSpecified:($PSBoundParameters.ContainsKey('LogDir')))
    $code = 0
    $body = @($raw)
    if ($body.Count -gt 0) {
        $last = $body[$body.Count - 1]
        if ($last -is [int] -or $last -is [long]) {
            $code = [int]$last
            if ($body.Count -gt 1) { $body = @($body[0..($body.Count - 2)]) } else { $body = @() }
        }
    }
    foreach ($item in $body) { Write-Output $item }
} catch {
    Write-Output ("ERROR: " + $_.Exception.Message)
    $code = 2
}

if ($env:CACHESLUICE_TEST_HARNESS -eq '1') {
    $global:LASTEXITCODE = $code
    return
}
exit $code
