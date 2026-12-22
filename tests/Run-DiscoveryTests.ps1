# CacheSluice discovery tests - synthetic fixture under TEMP; never uses real user caches or real app inventory.
# Usage (from the project folder):
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-DiscoveryTests.ps1

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $scriptRoot 'lib\PathGuard.ps1')
. (Join-Path $scriptRoot 'lib\Classifier.ps1')
. (Join-Path $scriptRoot 'lib\Handlers.ps1')
. (Join-Path $scriptRoot 'lib\Discovery.ps1')

$script:Pass = 0
$script:Fail = 0
$script:Failures = New-Object System.Collections.Generic.List[string]

function Check {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Pass++; Write-Output ("PASS  " + $Message) }
    else { $script:Fail++; [void]$script:Failures.Add($Message); Write-Output ("FAIL  " + $Message) }
}

function Ensure-Dir { param([string]$Path) [void][System.IO.Directory]::CreateDirectory((ConvertTo-CacheSluiceExtendedPath $Path)) }
function Write-File { param([string]$Path, [string]$Text = 'x') Ensure-Dir ([System.IO.Path]::GetDirectoryName($Path)); [System.IO.File]::WriteAllText((ConvertTo-CacheSluiceExtendedPath $Path), $Text) }
function New-FakeApp {
    param([string]$Name, [string]$Publisher = '', [string]$ExeName = '', [string]$Signer = '', [string]$Source = 'registry')
    $exe = ''
    if ($ExeName) { $exe = 'C:\Fixture\Apps\' + $ExeName }
    return [pscustomobject]@{
        Name = $Name; Publisher = $Publisher; Version = '1.0'; Source = $Source;
        ExePath = $exe; ExeName = $ExeName; Signer = $Signer; InstallLocation = '';
        PackageName = ''; PackageFamilyName = ''
    }
}

$fixture = Join-Path $env:TEMP ('CacheSluiceDiscovery-' + [guid]::NewGuid().ToString('N'))
$saved = @{}
$envNames = @('LOCALAPPDATA', 'APPDATA', 'PROGRAMDATA', 'USERPROFILE', 'CACHESLUICE_TEST_HARNESS', 'CACHESLUICE_IGNORE_REAL_PROCESSES', 'CACHESLUICE_FAKE_PROCESSES', 'CACHESLUICE_TEST_STEAM_LIBRARIES', 'CACHESLUICE_TEST_FIXED_DRIVES')
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }

try {
    Ensure-Dir $fixture
    $env:USERPROFILE = Join-Path $fixture 'User'
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
    $env:PROGRAMDATA = Join-Path $fixture 'ProgramData'
    Ensure-Dir $env:LOCALAPPDATA; Ensure-Dir $env:APPDATA; Ensure-Dir $env:PROGRAMDATA; Ensure-Dir $env:USERPROFILE
    $env:CACHESLUICE_TEST_HARNESS = '1'
    $env:CACHESLUICE_IGNORE_REAL_PROCESSES = '1'
    $env:CACHESLUICE_FAKE_PROCESSES = ''

    $ruleFile = Join-Path $fixture 'app-rules.json'
    $rules = @{
        schemaVersion = 1; dbVersion = 'test-1'; publishedAt = '2026-12-15'; minEngineVersion = '1.1.0';
        apps = @(
            @{
                id = 'chrome-test'; name = 'Chrome Test'; processNames = @('chrome-test-process');
                match = @{ exeNames = @('chrome.exe'); signers = @('Google LLC'); registryNames = @('^Chrome Test$'); registryPublishers = @('^Google LLC$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @('ChromeTestWeak'); exeNames = @('chrome-weak.exe') };
                cacheRules = @(
                    @{ id = 'cache'; label = 'Cache'; root = '%LOCALAPPDATA%'; path = 'Google\Chrome\User Data\*\Cache'; markers = @('index'); never = @('Cookies', 'Login Data'); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' },
                    @{ id = 'nocache'; label = 'NoMarker'; root = '%LOCALAPPDATA%'; path = 'Google\Chrome\User Data\*\NoMarker'; markers = @('expected.bin'); never = @(); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' }
                )
            },
            @{
                id = 'weak-app'; name = 'Weak App'; processNames = @('weak-app-process');
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Not Installed$'); registryPublishers = @(); appxPrefixes = @() };
                weak = @{ nameKeywords = @('Weak App Name'); exeNames = @() };
                cacheRules = @(
                    @{ id = 'weak-cache'; label = 'Weak Cache'; root = '%LOCALAPPDATA%'; path = 'WeakApp\Cache'; markers = @('index'); never = @(); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' }
                )
            },
            @{
                id = 'expired-app'; name = 'Expired App'; processNames = @();
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Expired App$'); registryPublishers = @('^Expired Publisher$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @('Expired App'); exeNames = @() };
                cacheRules = @(
                    @{ id = 'expired-cache'; label = 'Expired Cache'; root = '%LOCALAPPDATA%'; path = 'ExpiredApp\Cache'; markers = @('index'); never = @(); ceiling = 'high'; reviewedAt = '2020-01-01'; expiresAt = '2020-01-02' }
                )
            },
            @{
                id = 'steam-test'; name = 'Steam Test'; processNames = @('steam');
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Steam Test$'); registryPublishers = @(); appxPrefixes = @() };
                weak = @{ nameKeywords = @(); exeNames = @() };
                cacheRules = @(
                    @{ id = 'shadercache'; label = 'Steam shadercache'; root = '%STEAMLIBRARIES%'; path = 'steamapps\shadercache'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-18'; expiresAt = '2027-06-30' }
                )
            }
        )
    }
    [System.IO.File]::WriteAllText($ruleFile, ($rules | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))

    $strongInv = @(
        (New-FakeApp -Name 'Chrome Test' -Publisher 'Google LLC' -ExeName 'chrome.exe' -Signer 'CN=Google LLC')
    )
    $weakInv = @(
        (New-FakeApp -Name 'Weak App Name' -Publisher 'Other' -Source 'shortcut')
    )
    $expiredInv = @(
        (New-FakeApp -Name 'Expired App' -Publisher 'Expired Publisher')
    )

    $cacheRoot = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Profile 1\Cache'
    $noMarkerRoot = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Profile 1\NoMarker'
    Write-File (Join-Path $cacheRoot 'index') 'cache-index'
    Write-File (Join-Path $cacheRoot 'data_1') ('x' * 4096)
    Write-File (Join-Path $cacheRoot 'Cookies') 'do-not-delete'
    Ensure-Dir $noMarkerRoot
    Write-File (Join-Path $noMarkerRoot 'other.dat') 'x'
    $weakRoot = Join-Path $env:LOCALAPPDATA 'WeakApp\Cache'
    Write-File (Join-Path $weakRoot 'index') 'weak-index'
    Write-File (Join-Path $weakRoot 'data_0') ('w' * 2048)
    $expiredRoot = Join-Path $env:LOCALAPPDATA 'ExpiredApp\Cache'
    Write-File (Join-Path $expiredRoot 'index') 'expired-index'
    Write-File (Join-Path $expiredRoot 'data_0') 'expired'

    $now = [datetime]'2026-12-15'

    # 1. strong + marker => high
    $scan = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $strongInv -Now $now
    $high = @($scan.Items | Where-Object { $_.Tier -eq 'high' })
    Check ($high.Count -eq 1) 'Strong app + exact rule + marker yields exactly one high item'
    Check ($high[0].Path.EndsWith('Google\Chrome\User Data\Profile 1\Cache', [System.StringComparison]::OrdinalIgnoreCase)) 'High item points at the matching cache directory'

    # 2. missing marker => medium
    $noMarker = @($scan.Items | Where-Object { $_.Path.EndsWith('\NoMarker', [System.StringComparison]::OrdinalIgnoreCase) })
    Check ($noMarker.Count -eq 1 -and $noMarker[0].Tier -eq 'medium' -and $noMarker[0].Deletable -eq $true) 'Missing structure marker downgrades to medium (optional)'

    # 3. weak identity => medium
    $scanWeak = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $weakInv -Now $now
    $weak = @($scanWeak.Items | Where-Object { $_.AppId -eq 'weak-app' })
    Check ($weak.Count -eq 1 -and $weak[0].Tier -eq 'medium' -and $weak[0].Deletable -eq $true) 'Weak identity yields medium'
    Check ($weak[0].Reason -like '*身份*') 'Weak identity has an explanatory reason'

    # 4. expired rule => medium
    $scanExp = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $expiredInv -Now $now
    $exp = @($scanExp.Items | Where-Object { $_.AppId -eq 'expired-app' })
    Check ($exp.Count -eq 1 -and $exp[0].Tier -eq 'medium' -and $exp[0].Expired -eq $true) 'Expired high rule is capped at medium'
    Check ($exp[0].Reason -like '*过期*') 'Expired rule has an explanatory reason'

    # 5. running app => not high, not deletable
    $env:CACHESLUICE_FAKE_PROCESSES = 'chrome-test-process'
    Reset-CacheSluiceRuntimeCaches
    $scanRun = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $strongInv -Now $now
    $run = @($scanRun.Items | Where-Object { $_.AppId -eq 'chrome-test' -and $_.RuleId -eq 'cache' })
    Check ($run.Count -eq 1 -and $run[0].Tier -eq 'high' -and $run[0].Deletable -eq $false) 'Running app keeps tier but is not deletable'
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    Reset-CacheSluiceRuntimeCaches

    # 6. low / unknown inventories are counted and never become candidates
    $unknownInv = @((New-FakeApp -Name 'My Own Tool' -Publisher 'Me' -ExeName 'mytool.exe'))
    $scanUnknown = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $unknownInv -Now $now
    Check (@($scanUnknown.Items | Where-Object { $_.Tier -eq 'high' }).Count -eq 0) 'Unknown app yields no high-confidence candidates'
    Check (@($scanUnknown.Items | Where-Object { $_.Tier -ne 'medium' }).Count -eq 0) 'Leftover rule paths without app identity are medium at most'
    Check ($scanUnknown.Stats.IgnoredLowApps -ge 1) 'Unknown app is counted as ignored low-confidence app'

    # 7. read-only scan does not delete anything
    Check (Test-Path -LiteralPath (Join-Path $cacheRoot 'index')) 'Read-only scan leaves cache files intact'
    Check (Test-Path -LiteralPath (Join-Path $cacheRoot 'Cookies')) 'Read-only scan leaves Cookies intact'

    # 8. explicit delete: only selected high, never rules respected
    $sel = Join-Path $fixture 'selection.json'
    @{ keys = @($high[0].Key) } | ConvertTo-Json | Set-Content -LiteralPath $sel -Encoding UTF8
    $res = Invoke-CacheSluiceCacheDelete -RuleFile $ruleFile -Inventory $strongInv -Now $now -SelectionFile $sel -Apply
    Check ($res.Ok -eq $true -and $res.Applied -eq $true -and $res.DeletedFiles -ge 1) 'Explicit selection deletes selected high cache files'
    Check (-not (Test-Path -LiteralPath (Join-Path $cacheRoot 'data_1'))) 'Selected cache data file is removed'
    Check (Test-Path -LiteralPath (Join-Path $cacheRoot 'Cookies')) 'Never-list file Cookies is preserved'
    Check (Test-Path -LiteralPath (Join-Path $weakRoot 'index')) 'Unselected weak cache is not touched'
    Check (Test-Path -LiteralPath (Join-Path $noMarkerRoot 'other.dat')) 'Unselected medium cache is not touched'

    # 9. deleting a non-deletable/running candidate is refused
    $env:CACHESLUICE_FAKE_PROCESSES = 'chrome-test-process'
    Reset-CacheSluiceRuntimeCaches
    $resRun = Invoke-CacheSluiceCacheDelete -RuleFile $ruleFile -Inventory $strongInv -Now $now -Keys @($high[0].Key) -Apply
    Check (@($resRun.Items | Where-Object { $_.Status -eq 'skipped-not-deletable' -or $_.Status -eq 'skipped-not-found' }).Count -eq 1) 'Running/unsafe selection is skipped on delete'
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    Reset-CacheSluiceRuntimeCaches

    # 10. rule path validation rejects traversal and drive-absolute paths
    $badRules = @{ schemaVersion = 1; apps = @(@{ id = 'bad'; name = 'Bad'; match = @{}; cacheRules = @(@{ id = 'bad-rule'; label = 'Bad'; root = '%LOCALAPPDATA%'; path = '..\User Data'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' }) }) }
    $badFile = Join-Path $fixture 'bad-rules.json'
    [System.IO.File]::WriteAllText($badFile, ($badRules | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))
    $threw = $false
    try { [void](Get-CacheSluiceAppRuleDb -RuleFile $badFile) } catch { $threw = $true }
    Check $threw 'Rule DB rejects .. traversal in cache path'
    # 10a-2. minEngineVersion newer than current engine is rejected (CORE-08)
    $futureRules = @{ schemaVersion = 2; dbVersion = 'future'; publishedAt = '2026-12-22'; minEngineVersion = '99.0.0'; apps = @(@{ id = 'future-app'; name = 'Future App'; processNames = @(); match = @{ exeNames = @(); signers = @(); registryNames = @('^Future App$'); registryPublishers = @(); appxPrefixes = @() }; weak = @{ nameKeywords = @(); exeNames = @() }; cacheRules = @(@{ id = 'cache'; label = 'Cache'; root = '%LOCALAPPDATA%'; path = 'FutureApp\Cache'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' }) }) }
    $futureFile = Join-Path $fixture 'future-rules.json'
    Write-File $futureFile ($futureRules | ConvertTo-Json -Depth 12)
    $futureThrew = $false
    try { [void](Get-CacheSluiceAppRuleDb -RuleFile $futureFile) } catch { $futureThrew = $true }
    Check $futureThrew 'Rule DB with minEngineVersion newer than the engine is rejected'

    # 10b. expanded seed rule database covers many families and passes schema validation
    $seedDb = Get-CacheSluiceAppRuleDb -RuleFile (Join-Path $scriptRoot 'config\app-rules.json')
    $seedRules = (@($seedDb.Apps) | ForEach-Object { @($_.cacheRules).Count } | Measure-Object -Sum).Sum
    Check ($seedDb.SchemaVersion -eq 2) 'Seed rule database uses schemaVersion 2'
    Check (@($seedDb.Apps).Count -eq 49) ('Seed rule database family count locked to 49 (' + @($seedDb.Apps).Count + ')')
    Check ($seedRules -eq 165) ('Seed rule database cache rule count locked to 165 (' + $seedRules + ')')

    # 10c. generic bounded fallback only creates medium candidates and respects never names
    $genericRoot = Join-Path $env:LOCALAPPDATA 'UnknownVendor\Cache'
    Write-File (Join-Path $genericRoot 'data.bin') ('g' * 1024)
    Write-File (Join-Path $genericRoot 'Cookies') 'keep'
    Write-File (Join-Path $genericRoot 'report.docx') 'keep-office-doc'
    Write-File (Join-Path $genericRoot 'notes.txt') 'keep-notes'
    Write-File (Join-Path $genericRoot 'document.pdf') 'keep-pdf'
    Write-File (Join-Path $genericRoot 'game.sav') 'keep-save'
    Write-File (Join-Path $genericRoot 'Local Storage\leveldb.bin') 'keep-localstorage'
    $genScan = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory @() -Now $now
    $gen = @($genScan.Items | Where-Object { $_.RuleId -eq 'generic' -and $_.Path.EndsWith('\UnknownVendor\Cache', [System.StringComparison]::OrdinalIgnoreCase) })
    Check ($gen.Count -eq 1 -and $gen[0].Tier -eq 'medium' -and $gen[0].Detected -eq 'generic') 'Generic fallback yields medium-only candidate'
    Check ($genScan.Stats.GenericCount -ge 1) 'Generic candidate count is reported'
    $genDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleFile -Inventory @() -Now $now -Keys @($gen[0].Key) -Apply
    Check ($genDel.DeletedFiles -ge 1 -and -not (Test-Path -LiteralPath (Join-Path $genericRoot 'data.bin'))) 'Generic medium candidate can be explicitly deleted (plain cache file removed)'
    Check (Test-Path -LiteralPath (Join-Path $genericRoot 'Cookies')) 'Generic never-list Cookies is preserved'
    Check ((Test-Path -LiteralPath (Join-Path $genericRoot 'report.docx')) -and (Test-Path -LiteralPath (Join-Path $genericRoot 'notes.txt')) -and (Test-Path -LiteralPath (Join-Path $genericRoot 'document.pdf')) -and (Test-Path -LiteralPath (Join-Path $genericRoot 'game.sav')) -and (Test-Path -LiteralPath (Join-Path $genericRoot 'Local Storage\leveldb.bin'))) 'Shared user-data policy preserves docx/txt/pdf/sav files and Local Storage during directory cleanup'
    # 10c-2. shared user-data filename policy also covers the candidate root segment itself
    $udRoot = Join-Path $env:LOCALAPPDATA 'RootNameProbe\Local Storage'
    Write-File (Join-Path $udRoot 'leveldb.bin') 'keep-root-segment'
    $udStats = New-CacheSluiceStats
    Invoke-CacheSluiceDirContents -Dir $udRoot -Root $udRoot -Apply $true -Cutoff (Get-Date).AddDays(1) -MinAge 0 -ExcludeNames @() -Stats $udStats -RuleId 'test-userdata-root'
    Check (Test-Path -LiteralPath (Join-Path $udRoot 'leveldb.bin')) 'Directory cleanup skips a candidate whose own root segment is a protected user-data name'
    # 10d. Chromium Local State profile names cannot traverse outside User Data
    $chromeBase = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data'
    Ensure-Dir $chromeBase
    Write-File (Join-Path $chromeBase 'Local State') '{"profile":{"info_cache":{"..\\..\\..\\Outside":{}}}}'
    $outsideCache = Join-Path $env:LOCALAPPDATA 'Outside\Cache'
    Write-File (Join-Path $outsideCache 'victim.bin') 'keep'
    $trStats = New-CacheSluiceStats
    $trTarget = [pscustomobject]@{ bases = @($chromeBase); profileCaches = @('Cache'); baseCaches = @() }
    Invoke-CacheSluiceChromiumTarget -Target $trTarget -Age 0 -Apply $true -Stats $trStats -RuleId 'test-traversal'
    Check (Test-Path -LiteralPath (Join-Path $outsideCache 'victim.bin')) 'Chromium Local State traversal profile is rejected'
    # 10e. never entries with relative path separators are enforced
    $neverRoot = Join-Path $env:LOCALAPPDATA 'NeverRelative\Cache'
    $neverUser = Join-Path $neverRoot 'User'
    Write-File (Join-Path $neverUser 'settings.json') 'keep'
    Write-File (Join-Path $neverUser 'drop.bin') 'drop'
    $neverMeta = Get-CacheSluiceTreeMeta -Path $neverRoot -ExcludeNames @('User\settings.json')
    Check ($neverMeta.Files -eq 1) 'Tree meta excludes relative-path never entries'
    $neverStats = New-CacheSluiceStats
    Invoke-CacheSluiceDirContents -Dir $neverRoot -Root $neverRoot -Apply $true -Cutoff (Get-Date).AddDays(1) -MinAge 0 -ExcludeNames @('User\settings.json') -Stats $neverStats -RuleId 'test-never'
    Check ((Test-Path -LiteralPath (Join-Path $neverUser 'settings.json')) -and (-not (Test-Path -LiteralPath (Join-Path $neverUser 'drop.bin')))) 'Relative-path never file is preserved during cleanup'
    # 10e-2. GUI/app-rule deletion also preserves relative never files inside cache candidates
    $neverAppRoot = Join-Path $env:LOCALAPPDATA 'NeverRelativeApp\Cache'
    $neverAppUser = Join-Path $neverAppRoot 'User'
    Write-File (Join-Path $neverAppUser 'settings.json') 'keep'
    Write-File (Join-Path $neverAppUser 'drop.bin') 'drop'
    $neverDb = @{
        schemaVersion = 2; dbVersion = 'test-never'; publishedAt = '2026-12-18'; minEngineVersion = '1.2.0';
        apps = @(@{
            id = 'never-app'; name = 'Never App'; processNames = @();
            match = @{ exeNames = @(); signers = @(); registryNames = @('^Never App$'); registryPublishers = @(); appxPrefixes = @() };
            weak = @{ nameKeywords = @(); exeNames = @() };
            cacheRules = @(@{ id = 'cache'; label = 'Cache'; root = '%LOCALAPPDATA%'; path = 'NeverRelativeApp\Cache'; markers = @(); never = @('User\settings.json'); ceiling = 'high'; reviewedAt = '2026-12-18'; expiresAt = '2027-06-30' })
        })
    }
    $neverRuleFile = Join-Path $fixture 'never-app-rules.json'
    Write-File $neverRuleFile ($neverDb | ConvertTo-Json -Depth 12)
    $neverInv = @((New-FakeApp -Name 'Never App' -Publisher ''))
    $neverScan = Get-CacheSluiceCacheScan -RuleFile $neverRuleFile -Inventory $neverInv -Now $now
    $neverCand = @($neverScan.Items | Where-Object { $_.AppId -eq 'never-app' })[0]
    $neverSel = Join-Path $fixture 'never-sel.json'
    Write-File $neverSel (@{ keys = @($neverCand.Key) } | ConvertTo-Json -Depth 5)
    $neverDel = Invoke-CacheSluiceCacheDelete -RuleFile $neverRuleFile -SelectionFile $neverSel -Apply -Inventory $neverInv -Now $now
    Check ($neverDel.DeletedFiles -ge 1 -and (Test-Path -LiteralPath (Join-Path $neverAppUser 'settings.json')) -and (-not (Test-Path -LiteralPath (Join-Path $neverAppUser 'drop.bin')))) 'App-rule cleanup preserves relative-path never file'
    # 10f. lightweight offline classifier is advisory and honors protection/never signals
    $modelFile = Join-Path $scriptRoot 'config\cache-classifier.json'
    $advCache = Get-CacheSluiceClassifierAdvice -Path (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Default\Cache') -Label '应用缓存 (Cache)' -AppName 'Google Chrome' -Tier 'high' -Never @('Cookies','Login Data') -ModelFile $modelFile
    Check ($null -ne $advCache -and $advCache.AiHint -eq '建议可清理' -and $advCache.AiScore -ge 0.7) 'Classifier recommends a reviewed cache directory'
    $advRisky = Get-CacheSluiceClassifierAdvice -Path (Join-Path $env:USERPROFILE 'Saved Games\Game\save.dat') -Label 'Saved Games' -AppName 'Game' -Tier 'medium' -ModelFile $modelFile
    Check ($null -ne $advRisky -and $advRisky.AiHint -eq '不建议清理') 'Classifier never recommends saved-game paths'
    $advNever = Get-CacheSluiceClassifierAdvice -Path (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data\Default\Cookies') -Label 'Cookies' -ModelFile $modelFile
    Check ($null -ne $advNever -and $advNever.AiHint -eq '不建议清理') 'Classifier never recommends protected user-data paths'
    # 10g. multi-drive Steam library discovery + game data protection
    $steamLib = Join-Path $fixture 'SteamLibrary'
    $steamShader = Join-Path $steamLib 'steamapps\shadercache\1'
    Write-File (Join-Path $steamShader 'shader.bin') 'shader'
    $steamCommon = Join-Path $steamLib 'steamapps\common\Game'
    Write-File (Join-Path $steamCommon 'game.exe') 'game'
    $env:CACHESLUICE_TEST_STEAM_LIBRARIES = $steamLib
    $steamInv = @((New-FakeApp -Name 'Steam Test' -Publisher ''))
    $steamScan = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $steamInv -Now $now
    $steamItems = @($steamScan.Items | Where-Object { $_.RuleId -eq 'shadercache' })
    Check ($steamItems.Count -eq 1 -and $steamItems[0].Path.EndsWith('steamapps\shadercache', [System.StringComparison]::OrdinalIgnoreCase)) 'Steam shadercache is discovered via library roots'
    Check (Test-CacheSluiceProtectedPath (Join-Path $steamCommon 'game.exe')) 'Steam common game files are protected on other libraries'
    # 10g-2. Steam library test override also requires the harness flag
    $env:CACHESLUICE_TEST_HARNESS = '0'
    Reset-CacheSluiceRuntimeCaches
    $gateSteam = @(Get-CacheSluiceSteamLibraryRoots)
    Check (-not ($gateSteam -contains $steamLib)) 'CACHESLUICE_TEST_STEAM_LIBRARIES is ignored unless harness=1'
    $env:CACHESLUICE_TEST_HARNESS = '1'
    $env:CACHESLUICE_TEST_STEAM_LIBRARIES = ''
    Reset-CacheSluiceRuntimeCaches
    # 11. no host identity in scan output (absolute cache paths legitimately contain LOCALAPPDATA under USERPROFILE)
    $json = $scan | ConvertTo-Json -Depth 12
    Check (($json.IndexOf($env:COMPUTERNAME, [System.StringComparison]::OrdinalIgnoreCase) -lt 0)) 'Scan JSON does not contain COMPUTERNAME'
} finally {
    try { if ([System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $fixture))) { [System.IO.Directory]::Delete((ConvertTo-CacheSluiceExtendedPath $fixture), $true) } } catch { }
    foreach ($n in $envNames) {
        if ($null -eq $saved[$n]) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($n, [string]$saved[$n], 'Process') }
    }
    Reset-CacheSluiceRuntimeCaches
}

Write-Output ''
Write-Output ("RESULT: PASS=$($script:Pass) FAIL=$($script:Fail)")
if ($script:Fail -gt 0) {
    Write-Output 'Failures:'
    foreach ($f in $script:Failures) { Write-Output (" - " + $f) }
    exit 1
}
exit 0
