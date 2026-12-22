# Runs all four CacheSluice test suites in-process and fails if any suite fails.
# Used by CI/release workflows. Set CACHESLUICE_PYTHON to a Python 3 with numpy
# and CACHESLUICE_REQUIRE_PYTHON=1 in CI so the content suite cannot silently SKIP.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$suites = @('Run-Tests.ps1', 'Run-DiscoveryTests.ps1', 'Run-CompressionTests.ps1', 'Run-ContentCnnTests.ps1')
$failed = @()
foreach ($s in $suites) {
    Write-Output ('===== ' + $s + ' =====')
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $s)
    $code = $LASTEXITCODE
    if ($code -ne 0) { $failed += ($s + ' (exit ' + $code + ')') }
}
if ($failed.Count -gt 0) { throw ('test suite(s) failed: ' + ($failed -join ', ')) }
Write-Output 'ALL TEST SUITES PASSED'
exit 0
