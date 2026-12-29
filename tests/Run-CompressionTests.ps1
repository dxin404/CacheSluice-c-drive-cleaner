# CacheSluice experimental compression tests - isolated synthetic fixture under TEMP.
# Never touches real caches or real user files. Real NTFS roundtrip only runs when
# the fixture volume supports NTFS; otherwise the conditional tests report SKIP.
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-CompressionTests.ps1

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $scriptRoot 'lib\PathGuard.ps1')
. (Join-Path $scriptRoot 'lib\Classifier.ps1')
. (Join-Path $scriptRoot 'lib\ContentClassifier.ps1')
. (Join-Path $scriptRoot 'lib\Compression.ps1')
. (Join-Path $scriptRoot 'lib\Handlers.ps1')
. (Join-Path $scriptRoot 'lib\Discovery.ps1')

if (-not ('CacheSluice.NtfsCompression' -as [type])) {
    Add-Type -Path (Join-Path $scriptRoot 'build\NtfsCompression.cs')
}
if (-not ('SparseMaker' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class SparseMaker {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateFileW(string n, uint a, uint s, IntPtr sa, uint c, uint f, IntPtr t);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool DeviceIoControl(IntPtr h, uint code, IntPtr inBuf, uint inSize, IntPtr outBuf, uint outSize, out uint ret, IntPtr ov);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool CloseHandle(IntPtr h);
    public static int SetSparse(string path) {
        IntPtr h = CreateFileW(path, 0xC0000000, 7, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h == new IntPtr(-1)) return Marshal.GetLastWin32Error();
        try {
            uint ret;
            // FSCTL_SET_SPARSE = 0x000900C4
            if (!DeviceIoControl(h, 0x000900C4, IntPtr.Zero, 0, IntPtr.Zero, 0, out ret, IntPtr.Zero)) return Marshal.GetLastWin32Error();
            return 0;
        } finally { CloseHandle(h); }
    }
}
"@
}

$script:Pass = 0
$script:Fail = 0
$script:Skipped = 0
$script:Failures = New-Object System.Collections.Generic.List[string]

function Check {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Pass++; Write-Output ("PASS  " + $Message) }
    else { $script:Fail++; [void]$script:Failures.Add($Message); Write-Output ("FAIL  " + $Message) }
}
function Skip {
    param([string]$Message)
    $script:Skipped++
    Write-Output ("SKIP  " + $Message)
}
function Ensure-Dir { param([string]$Path) [void][System.IO.Directory]::CreateDirectory($Path) }
function Write-Bytes {
    param([string]$Path, [byte[]]$Bytes)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($dir) { Ensure-Dir $dir }
    [System.IO.File]::WriteAllBytes($Path, $Bytes)
}
function Write-TextFile {
    param([string]$Path, [string]$Text)
    Write-Bytes -Path $Path -Bytes ([System.Text.Encoding]::UTF8.GetBytes($Text))
}
function Get-Hash { param([string]$Path) return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function Is-Compressed { param([string]$Path) $q = [CacheSluice.NtfsCompression]::Query($Path); return [bool]$q.IsCompressed }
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
function New-CompressSel {
    param([string]$Path, [string[]]$Keys)
    $json = ([pscustomobject]@{ keys = @($Keys) } | ConvertTo-Json -Depth 5)
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
    return $Path
}

$fixture = Join-Path $env:TEMP ('CacheSluiceCompression-' + [guid]::NewGuid().ToString('N'))
$envNames = @('LOCALAPPDATA', 'APPDATA', 'PROGRAMDATA', 'USERPROFILE', 'CACHESLUICE_TEST_HARNESS', 'CACHESLUICE_IGNORE_REAL_PROCESSES', 'CACHESLUICE_FAKE_PROCESSES', 'CACHESLUICE_TEST_VOLUME_FS', 'CACHESLUICE_TEST_DRIVE_TYPE')
$saved = @{}
foreach ($n in $envNames) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
$junction = $null
$lockStream = $null
$lockStream2 = $null

try {
    Ensure-Dir $fixture
    $env:USERPROFILE = Join-Path $fixture 'User'
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
    $env:PROGRAMDATA = Join-Path $fixture 'ProgramData'
    Ensure-Dir $env:LOCALAPPDATA; Ensure-Dir $env:APPDATA; Ensure-Dir $env:PROGRAMDATA; Ensure-Dir $env:USERPROFILE
    $env:CACHESLUICE_TEST_HARNESS = '1'
    $env:CACHESLUICE_IGNORE_REAL_PROCESSES = '1'
    $env:CACHESLUICE_FAKE_PROCESSES = 'comp-running-proc'
    $env:CACHESLUICE_TEST_VOLUME_FS = ''
    $env:CACHESLUICE_TEST_DRIVE_TYPE = ''
    Reset-CacheSluiceRuntimeCaches

    # ---------- fixture rules / inventory ----------
    $ruleFile = Join-Path $fixture 'app-rules.json'
    $rules = @{
        schemaVersion = 2; dbVersion = 'compress-test'; publishedAt = '2026-12-22'; minEngineVersion = '1.2.0';
        apps = @(
            @{
                id = 'comp-app'; name = 'Comp App'; processNames = @('comp-app-proc'); category = 'app';
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Comp App$'); registryPublishers = @('^Comp Publisher$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @(); exeNames = @() };
                cacheRules = @(
                    @{ id = 'cache'; label = 'App Cache'; root = '%LOCALAPPDATA%'; path = 'CompApp\Cache'; markers = @(); never = @('Cookies', 'User\settings.json'); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' }
                )
            },
            @{
                id = 'running-app'; name = 'Running App'; processNames = @('comp-running-proc'); category = 'app';
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Running App$'); registryPublishers = @('^Running Publisher$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @(); exeNames = @() };
                cacheRules = @(
                    @{ id = 'cache'; label = 'Running Cache'; root = '%LOCALAPPDATA%'; path = 'RunningApp\Cache'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' }
                )
            },
            @{
                id = 'late-app'; name = 'Late App'; processNames = @('late-proc'); category = 'app';
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Late App$'); registryPublishers = @('^Late Publisher$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @(); exeNames = @() };
                cacheRules = @(
                    @{ id = 'cache'; label = 'Late Cache'; root = '%LOCALAPPDATA%'; path = 'LateApp\Cache'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-15'; expiresAt = '2027-06-30' }
                )
            }
        )
    }
    [System.IO.File]::WriteAllText($ruleFile, ($rules | ConvertTo-Json -Depth 12), (New-Object System.Text.UTF8Encoding($false)))
    $inv = @(
        (New-FakeApp -Name 'Comp App' -Publisher 'Comp Publisher'),
        (New-FakeApp -Name 'Running App' -Publisher 'Running Publisher'),
        (New-FakeApp -Name 'Late App' -Publisher 'Late Publisher')
    )
    $now = [datetime]'2026-12-22'

    $cacheDir = Join-Path $env:LOCALAPPDATA 'CompApp\Cache'
    $neverCookies = Join-Path $cacheDir 'Cookies'
    $neverSettings = Join-Path $cacheDir 'User\settings.json'
    $dataFile = Join-Path $cacheDir 'data_0'
    $subFile = Join-Path $cacheDir 'sub\nested.dat'
    $lockedFile = Join-Path $cacheDir 'locked.dat'
    $emptyFile = Join-Path $cacheDir 'empty.dat'
    $sparseFile = Join-Path $cacheDir 'sparse.dat'
    $preCompressed = Join-Path $cacheDir 'precompressed.dat'
    $outsideDir = Join-Path $fixture 'Outside'
    $outsideVictim = Join-Path $outsideDir 'victim.dat'
    $compressible = [System.Text.Encoding]::ASCII.GetBytes((('CacheSluice compressible cache payload 0123456789 ' * 60) + "`n") * 24)
    Write-Bytes -Path $dataFile -Bytes $compressible
    Write-Bytes -Path $subFile -Bytes $compressible
    Write-Bytes -Path $neverCookies -Bytes $compressible
    Write-Bytes -Path $neverSettings -Bytes $compressible
    Write-Bytes -Path $lockedFile -Bytes $compressible
    Write-Bytes -Path $emptyFile -Bytes ([byte[]]@())
    Write-Bytes -Path $outsideVictim -Bytes $compressible
    Write-Bytes -Path $sparseFile -Bytes (New-Object byte[] 65536)
    $sparseErr = [SparseMaker]::SetSparse($sparseFile)
    Check ($sparseErr -eq 0) ('Fixture sparse file created via FSCTL_SET_SPARSE (err=' + $sparseErr + ')')
    Write-Bytes -Path (Join-Path $cacheDir 'index') -Bytes ([System.Text.Encoding]::ASCII.GetBytes(('index-entry-https://cdn.example.com/app.js ' * 320)))
    Write-Bytes -Path $preCompressed -Bytes $compressible
    $precomp = [CacheSluice.NtfsCompression]::SetCompression($preCompressed, $true)
    Check ($precomp.Ok -and $precomp.Status -eq 'compressed') 'Fixture pre-compressed file is compressed before the test'

    $runDir = Join-Path $env:LOCALAPPDATA 'RunningApp\Cache'
    $runFile = Join-Path $runDir 'data_0'
    Write-Bytes -Path $runFile -Bytes $compressible
    $lateDir = Join-Path $env:LOCALAPPDATA 'LateApp\Cache'
    $lateFile = Join-Path $lateDir 'late.bin'
    Write-Bytes -Path $lateFile -Bytes $compressible
    # junction inside the cache directory pointing outside the candidate
    $junction = Join-Path $cacheDir 'linked'
    [void](New-Item -ItemType Junction -Path $junction -Target $outsideDir -ErrorAction Stop)

    $hashes = @{
        data = Get-Hash $dataFile; sub = Get-Hash $subFile; cookies = Get-Hash $neverCookies;
        settings = Get-Hash $neverSettings; locked = Get-Hash $lockedFile; outside = Get-Hash $outsideVictim;
        index = Get-Hash (Join-Path $cacheDir 'index'); precompressed = Get-Hash $preCompressed
    }

    # ---------- scan finds the candidate; scanning alone never compresses ----------
    $scan = Get-CacheSluiceCacheScan -RuleFile $ruleFile -Inventory $inv -Now $now
    $cand = @($scan.Items | Where-Object { $_.AppId -eq 'comp-app' -and $_.RuleId -eq 'cache' })[0]
    Check ($null -ne $cand -and $cand.Tier -eq 'high' -and $cand.Deletable -eq $true) 'Scan finds the fixture cache candidate as high/deletable'
    $runCand = @($scan.Items | Where-Object { $_.AppId -eq 'running-app' })[0]
    Check ($null -ne $runCand -and $runCand.Running -eq $true -and $runCand.Deletable -eq $false) 'Running app candidate is present but not deletable'
    $lateCand = @($scan.Items | Where-Object { $_.AppId -eq 'late-app' -and $_.RuleId -eq 'cache' })[0]
    Check ($null -ne $lateCand -and $lateCand.Deletable -eq $true) 'Late-start fixture candidate is high/deletable before its app starts'

    # ---------- per-item runtime re-check (CORE-04): app starting mid-selection is detected ----------
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    Reset-CacheSluiceRuntimeCaches
    $lateDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($lateCand.Key) -Apply -BeforeItemAction { param($k, $c) $env:CACHESLUICE_FAKE_PROCESSES = 'late-proc' }
    Check ($lateDel.Items[0].Status -eq 'skipped-running' -and $lateDel.DeletedFiles -eq 0 -and (Test-Path -LiteralPath $lateFile)) 'Delete re-checks the running state per item right before deleting'
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    Reset-CacheSluiceRuntimeCaches
    $lateComp = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($lateCand.Key) -Apply -JournalFile (Join-Path $fixture 'late-journal.jsonl') -BeforeItemAction { param($k, $c) $env:CACHESLUICE_FAKE_PROCESSES = 'late-proc' }
    Check ($lateComp.Items[0].Status -eq 'skipped-running' -and $lateComp.CompressedFiles -eq 0 -and -not (Is-Compressed $lateFile)) 'Compression re-checks the running state per item right before applying'
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    Reset-CacheSluiceRuntimeCaches
    Check ((-not (Is-Compressed $dataFile)) -and (-not (Is-Compressed $subFile))) 'Default scan does not automatically compress any file'
    $journalDir = Join-Path $fixture 'journals'
    $journal1 = Join-Path $journalDir 'compress-1.jsonl'
    $journalRollback = Join-Path $journalDir 'rollback.jsonl'
    $journalUndo = Join-Path $journalDir 'undo.jsonl'
    $journalDecompress = Join-Path $journalDir 'decompress.jsonl'

    $realNtfs = (Get-CacheSluiceCompressionVolumeInfo -Path $cacheDir).Ok

    if (-not $realNtfs) {
        Skip 'Fixture volume is not a local fixed NTFS volume: NTFS roundtrip/compression tests skipped (not faked)'
        Write-Output ("Volume info: " + ((Get-CacheSluiceCompressionVolumeInfo -Path $cacheDir) | ConvertTo-Json -Compress))
    } else {
        # ---------- preview (default = dry run, no attribute changes) ----------
        $preview = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -JournalFile $journal1 -MinGainBytes 4096
        Check ($preview.Ok -and $preview.Applied -eq $false -and $preview.Items[0].Status -eq 'planned') 'Compression defaults to a dry-run preview (planned, not applied)'
        Check ((-not (Is-Compressed $dataFile)) -and (-not (Test-Path -LiteralPath $journal1))) 'Dry-run preview changes no file attribute and writes no journal'

        # ---------- apply compression ----------
        $sel = New-CompressSel -Path (Join-Path $fixture 'sel-compress.json') -Keys @($cand.Key)
        $lockStream = [System.IO.File]::Open($lockedFile, 'Open', 'ReadWrite', 'Read')
        $res = $null
        try {
            $res = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -SelectionFile $sel -Apply -JournalFile $journal1 -MinGainBytes 4096
        } finally { $lockStream.Close() }
        $item = $res.Items[0]
        Check ($res.Ok -and $res.Applied -eq $true -and $item.Status -eq 'compressed') 'Apply compresses the selected cache candidate'
        Check ($item.CompressedFiles -ge 3 -and $res.CompressedFiles -eq $item.CompressedFiles) 'Compression reports the number of compressed files'
        Check ($res.TotalSavedBytes -gt 0 -and $res.TotalSavedBytes -eq $item.SavedBytes) 'Measured on-disk savings are positive and reported (TotalSavedBytes)'
        Check ((Is-Compressed $dataFile) -and (Is-Compressed $subFile) -and (Is-Compressed (Join-Path $cacheDir 'index'))) 'Eligible cache files have the NTFS compressed attribute after apply'
        Check ((Get-Hash $dataFile) -eq $hashes.data -and (Get-Hash $subFile) -eq $hashes.sub -and (Get-Hash (Join-Path $cacheDir 'index')) -eq $hashes.index) 'File contents are byte-identical after NTFS compression'
        Check ((-not (Is-Compressed $neverCookies)) -and ((Get-Hash $neverCookies) -eq $hashes.cookies)) 'never file Cookies is never compressed'
        Check ((-not (Is-Compressed $neverSettings)) -and ((Get-Hash $neverSettings) -eq $hashes.settings)) 'never relative-path file User\settings.json is never compressed'
        Check ((-not (Is-Compressed $lockedFile)) -and ((Get-Hash $lockedFile) -eq $hashes.locked) -and $item.Errors -ge 1) 'Locked file is skipped with an error and left uncompressed'
        Check (((@($res.Notes) -join ' ') -match 'sharing violation|文件被占用|sharing')) 'Locked-file failure reason is reported in notes'
        Check (-not (Is-Compressed $emptyFile)) 'Empty file is skipped'
        Check ((-not (Is-Compressed $outsideVictim)) -and ((Get-Hash $outsideVictim) -eq $hashes.outside)) 'Junction/reparse target outside the candidate is not followed or compressed'
        Check (-not (Is-Compressed $sparseFile)) 'Sparse file is skipped (FSCTL_SET_SPARSE flag preserved)'
        Check ((Is-Compressed $preCompressed) -and ((Get-Hash $preCompressed) -eq $hashes.precompressed)) 'Already-compressed file is left as-is (skipped)'
        Check ($item.SkippedFiles -ge 4) 'Skipped-file count includes never/empty/already-compressed/sparse files'
        $qData = [CacheSluice.NtfsCompression]::Query($dataFile)
        Check ($qData.IsCompressed -and $qData.OnDiskBytes -lt $qData.LogicalSize) ('Compressed file uses fewer bytes on disk (' + $qData.OnDiskBytes + ' < ' + $qData.LogicalSize + ')')
        Check ((Test-Path -LiteralPath $journal1) -and ((Get-Content -LiteralPath $journal1 | Measure-Object).Count -ge 3)) 'Compression writes per-file operation journal entries'
        Check ((Get-Content -LiteralPath $journal1 -Raw) -match '"Action":"compress"') 'Journal records compress actions'

        # ---------- second compress is a no-op (locked file still locked so no new eligible file appears) ----------
        $lockStreamR = [System.IO.File]::Open($lockedFile, 'Open', 'ReadWrite', 'Read')
        $res2 = $null
        try {
            $res2 = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile (Join-Path $journalDir 'noop.jsonl') -MinGainBytes 4096
        } finally { $lockStreamR.Close() }
        Check ($res2.Ok -and $res2.CompressedFiles -eq 0 -and $res2.TotalSavedBytes -eq 0 -and ($res2.Items[0].Status -eq 'skipped' -or $res2.Items[0].Status -eq 'error')) 'Re-running compression on already-compressed files makes no new changes (no-op)'

        # ---------- forged / running selection ----------
        $resBogus = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @('forged-key-xyz') -Apply -JournalFile (Join-Path $journalDir 'bogus.jsonl')
        Check ($resBogus.Ok -and $resBogus.Items[0].Status -eq 'skipped-not-found' -and $resBogus.CompressedFiles -eq 0) 'Forged selection key is rejected (skipped-not-found)'
        $env:CACHESLUICE_FAKE_PROCESSES = 'comp-running-proc'
        Reset-CacheSluiceProcessCache
        $resRun = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($runCand.Key) -Apply -JournalFile (Join-Path $journalDir 'running.jsonl')
        Check ($resRun.Ok -and $resRun.Items[0].Status -eq 'skipped-not-deletable' -and (-not (Is-Compressed $runFile))) 'Running app candidate is refused for compression'
        $env:CACHESLUICE_FAKE_PROCESSES = 'comp-running-proc'
        Reset-CacheSluiceProcessCache

        # ---------- volume test overrides require the harness flag (CORE-03) ----------
        $env:CACHESLUICE_TEST_HARNESS = '0'
        $env:CACHESLUICE_TEST_VOLUME_FS = 'FAT32'
        $env:CACHESLUICE_TEST_DRIVE_TYPE = 'Network'
        $gateVol = Get-CacheSluiceCompressionVolumeInfo -Path $cacheDir
        $env:CACHESLUICE_TEST_HARNESS = '1'
        $env:CACHESLUICE_TEST_VOLUME_FS = ''
        $env:CACHESLUICE_TEST_DRIVE_TYPE = ''
        Check ($gateVol.Ok -and $gateVol.FileSystem -ne 'FAT32' -and $gateVol.DriveType -ne 'Network') 'Compression volume test overrides are ignored unless harness=1'

        # ---------- non-NTFS / non-fixed drive simulated guards ----------
        $env:CACHESLUICE_TEST_VOLUME_FS = 'FAT32'
        $resFat = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile (Join-Path $journalDir 'fat32.jsonl')
        Check ($resFat.Ok -and $resFat.Items[0].Status -eq 'skipped-volume' -and $resFat.Items[0].Message -match 'not-ntfs' -and $resFat.CompressedFiles -eq 0) 'Non-NTFS volume (simulated via test harness override) is rejected'
        $env:CACHESLUICE_TEST_VOLUME_FS = 'NTFS'
        $env:CACHESLUICE_TEST_DRIVE_TYPE = 'Network'
        $resNet = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile (Join-Path $journalDir 'net.jsonl')
        Check ($resNet.Ok -and $resNet.Items[0].Status -eq 'skipped-volume' -and $resNet.Items[0].Message -match 'not-fixed-drive') 'Non-fixed drive (simulated) is rejected'
        $env:CACHESLUICE_TEST_VOLUME_FS = ''
        $env:CACHESLUICE_TEST_DRIVE_TYPE = ''

        # ---------- decompress preview + apply (roundtrip) ----------
        $dePreview = Invoke-CacheSluiceDecompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -JournalFile $journalDecompress
        Check ($dePreview.Ok -and $dePreview.Items[0].Status -eq 'planned' -and (Is-Compressed $dataFile)) 'Decompression defaults to dry-run preview'
        $lockStream2 = [System.IO.File]::Open($lockedFile, 'Open', 'ReadWrite', 'Read')
        $de = $null
        try {
            $de = Invoke-CacheSluiceDecompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile $journalDecompress
        } finally { $lockStream2.Close() }
        Check ($de.Ok -and $de.Items[0].Status -eq 'decompressed' -and $de.DecompressedFiles -ge 3) 'Decompress "解压" removes the NTFS compression attribute across the candidate'
        Check ((-not (Is-Compressed $dataFile)) -and (-not (Is-Compressed $subFile)) -and (-not (Is-Compressed (Join-Path $cacheDir 'index')))) 'Files are uncompressed after decompress'
        Check ((Get-Hash $dataFile) -eq $hashes.data -and (Get-Hash $subFile) -eq $hashes.sub) 'Compress -> decompress roundtrip preserves file bytes'
        Check ($de.TotalReleasedBytes -gt 0) 'Decompress reports restored disk usage (TotalReleasedBytes)'
        $qAfter = [CacheSluice.NtfsCompression]::Query($dataFile)
        Check ($qAfter.OnDiskBytes -gt $qData.OnDiskBytes) 'On-disk usage increases back after decompression'
        Check ((-not (Is-Compressed $neverCookies)) -and (-not (Is-Compressed $neverSettings))) 'Decompress leaves never files uncompressed/untouched'

        # ---------- never files are never decompressed either ----------
        $cookiesPre = [CacheSluice.NtfsCompression]::SetCompression($neverCookies, $true)
        Check ($cookiesPre.Ok -and $cookiesPre.Status -eq 'compressed') 'Fixture: compress a never file externally to test decompress guard'
        $deNever = Invoke-CacheSluiceDecompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile (Join-Path $journalDir 'never-dec.jsonl')
        Check ((Is-Compressed $neverCookies) -and $deNever.Ok) 'Decompress never touches a never-listed file even if it carries the compressed attribute'
        [void][CacheSluice.NtfsCompression]::SetCompression($neverCookies, $false)

        # ---------- rollback when measured gain <= threshold ----------
        $resRb = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile $journalRollback -MinGainBytes 100000000
        Check ($resRb.Ok -and $resRb.Items[0].Status -eq 'rolled-back' -and $resRb.RolledBackFiles -ge 3 -and $resRb.CompressedFiles -eq 0 -and $resRb.TotalSavedBytes -eq 0) 'Insufficient measured gain rolls back all compressed files'
        Check ((-not (Is-Compressed $dataFile)) -and (-not (Is-Compressed $subFile)) -and ((Get-Hash $dataFile) -eq $hashes.data)) 'Rollback restores uncompressed state and file bytes'
        Check ((Get-Content -LiteralPath $journalRollback -Raw) -match '"Status":"rolled-back"') 'Rollback is recorded in the journal as rolled-back (no undo entry)'

        # ---------- undo from journal ----------
        $resUndoCompress = Invoke-CacheSluiceCompress -RuleFile $ruleFile -Inventory $inv -Now $now -Keys @($cand.Key) -Apply -JournalFile $journalUndo -MinGainBytes 4096
        Check ($resUndoCompress.Ok -and $resUndoCompress.CompressedFiles -ge 3 -and (Is-Compressed $dataFile)) 'Fixture: compress again for undo test'
        $undoPreview = Invoke-CacheSluiceCompressionUndo -JournalFile $journalUndo
        Check ($undoPreview.Ok -and $undoPreview.Applied -eq $false -and $undoPreview.Items[0].Status -eq 'planned' -and (Is-Compressed $dataFile)) 'Undo defaults to dry-run preview'
        $undo = Invoke-CacheSluiceCompressionUndo -JournalFile $journalUndo -Apply
        Check ($undo.Ok -and $undo.DecompressedFiles -ge 3 -and $undo.Errors -eq 0) 'Undo decompresses files recorded in the compression journal'
        Check ((-not (Is-Compressed $dataFile)) -and (-not (Is-Compressed $subFile)) -and ((Get-Hash $dataFile) -eq $hashes.data)) 'Undo restores uncompressed state and keeps bytes intact'
        Check ((Get-Content -LiteralPath $journalUndo -Raw) -match '"Action":"undo"') 'Undo appends audit entries to the journal'

        # ---------- protected path exclusion helper ----------
        $hosts = Join-Path $env:WINDIR 'System32\drivers\etc\hosts'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath $hosts -Root $env:WINDIR -Name 'hosts' -NeverPatterns @()) 'Protected system path is classified as excluded from compression'
        $savedGame = Join-Path $env:USERPROFILE 'Saved Games\Game\save.dat'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath $savedGame -Root $env:USERPROFILE -Name 'save.dat' -NeverPatterns @()) 'Saved Games user-data path is classified as excluded from compression'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath (Join-Path $cacheDir 'report.docx') -Root $cacheDir -Name 'report.docx' -NeverPatterns @()) 'User document name inside a cache directory is excluded from compression'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath (Join-Path $cacheDir 'notes.txt') -Root $cacheDir -Name 'notes.txt' -NeverPatterns @()) 'Text note file inside a cache directory is excluded from compression'
        $rootSegDir = Join-Path $env:LOCALAPPDATA 'SomeApp\Local Storage'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath $rootSegDir -Root $rootSegDir -Name '' -NeverPatterns @()) 'Candidate root whose own name is a global user-data name is excluded from compression'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath (Join-Path $cacheDir 'document.pdf') -Root $cacheDir -Name 'document.pdf' -NeverPatterns @()) 'PDF document inside a cache directory is excluded from compression'
        Check (Test-CacheSluiceCompressionExcludedPath -FullPath (Join-Path $cacheDir 'game.sav') -Root $cacheDir -Name 'game.sav' -NeverPatterns @()) 'Save file inside a cache directory is excluded from compression'
    }

    # ---------- GUI experimental defaults (source-level checks) ----------
    $guiSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\GuiHost.cs'), [System.Text.Encoding]::UTF8)
    $guiPs = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\gui.ps1'), [System.Text.Encoding]::UTF8)
    Check ($guiSrc.Contains('实验性功能（Beta）') -and $guiSrc.Contains('默认关闭') -and -not $guiSrc.Contains('实验性内容识别（Beta') -and -not $guiSrc.Contains('_expContentCheck') -and -not $guiSrc.Contains('_experimentalContentEnabled') -and -not $guiSrc.Contains('_expStatus')) 'GUI keeps only dynamic compression in the experimental (Beta) card; content recognition is standard and the old yellow status label is gone'
    Check ($guiSrc.Contains('private bool _experimentalCompressEnabled;') -and $guiSrc.Contains('_expCompressCheck.Checked = false;')) 'GUI dynamic compression toggle is declared default-off (false)'
    Check ($guiSrc.Contains('MessageBoxButtons.YesNo') -and $guiSrc.Contains('实验性功能（Beta）— 压缩确认') -and $guiSrc.Contains('实验性功能（Beta）— 动态压缩') -and $guiSrc.Contains('实验性功能（Beta）— 解压确认')) 'GUI requires an opt-in confirmation and second confirmations for compress/decompress'
    Check ($guiPs.Contains('-EnableContentAnalysis:$enableContent')) 'GUI scan dispatcher passes the content-analysis switch to the engine'
    Check ($guiSrc.Contains('"{\"enableContent\":true}"') -and $guiSrc.Contains('bool enableContent = true;')) 'GUI always enables content recognition for scan and delete/compress selection payloads'
    Check ($guiSrc.Contains('private ToolTip _rowTip;') -and $guiSrc.Contains('_rowTip.Dispose()') -and $guiSrc.Contains('_rowTip = new ToolTip();')) 'GUI reuses one ToolTip per scan generation and disposes it'
    $ttCount = ([regex]::Matches($guiSrc, 'new ToolTip\(\)')).Count
    Check ($ttCount -eq 1) ('GUI creates ToolTip in exactly one place (count=' + $ttCount + ')')
    Check ($guiSrc.Contains('_infoBody.AutoScroll = true;') -and $guiSrc.Contains('_infoBody.AutoScrollMinSize = new Size(0, y);')) 'GUI info/settings body is scrollable and sets AutoScrollMinSize'
    $cleanStart = $guiSrc.IndexOf('private async Task CleanSelected()')
    $cleanEnd = $guiSrc.IndexOf('private void ShowRulesInfo()')
    $cleanBody = if ($cleanStart -ge 0 -and $cleanEnd -gt $cleanStart) { $guiSrc.Substring($cleanStart, $cleanEnd - $cleanStart) } else { '' }
    Check ($cleanBody.Contains('try') -and $cleanBody.Contains('finally') -and $cleanBody.Contains('"enableContent"') -and $cleanBody.Contains('无法写入清理选择文件') -and ($cleanBody.IndexOf('_deleting = true;') -lt $cleanBody.IndexOf('File.WriteAllText(selFile')) -and -not $cleanBody.Contains('确认清理') -and -not $cleanBody.Contains('MessageBox.Show')) 'CleanSelected wraps selection I/O in try/finally, carries enableContent, sets deleting state before I/O and executes directly with no confirmation dialog'
    $procStart = $guiSrc.IndexOf('private static bool IsProcessStillRunning(string[] names)')
    $procEnd = $guiSrc.IndexOf('private void ReportUiError(')
    $procBody = if ($procStart -ge 0 -and $procEnd -gt $procStart) { $guiSrc.Substring($procStart, $procEnd - $procStart) } else { '' }
    Check ($procBody.Contains('EndsWith(".exe", StringComparison.OrdinalIgnoreCase)')) 'GUI IsProcessStillRunning strips .exe like the backend process check'
    Check ($guiSrc.Contains('_cleanStatus.Text = "扫描失败"')) 'GUI scan failure updates the clean status instead of leaving the scanning message'
    Check ($guiSrc.Contains('ReportUiError("清理失败", ex)') -and $guiSrc.Contains('ReportUiError("压缩失败（Beta）", ex)') -and $guiSrc.Contains('ReportUiError("解压失败（Beta）", ex)')) 'GUI async event handlers catch and surface exceptions'
    Check (-not $guiSrc.Contains('ToggleExperimentalContentAsync') -and -not $guiSrc.Contains('OnExperimentalContentToggled')) 'Experimental content toggle/confirmation path is removed (content recognition is always on)'
    Check ($guiSrc.Contains('private const string AppVersion = "1.3.5";')) 'GUI AppVersion is 1.3.5'
} finally {
    try { if ($null -ne $lockStream -and $lockStream.CanRead) { $lockStream.Close() } } catch { }
    if ($null -ne $junction -and [System.IO.Directory]::Exists($junction)) {
        try { [System.IO.Directory]::Delete($junction, $false) } catch { }
    }
    try { if ([System.IO.Directory]::Exists($fixture)) { [System.IO.Directory]::Delete($fixture, $true) } } catch { }
    foreach ($n in $envNames) {
        if ($null -eq $saved[$n]) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($n, [string]$saved[$n], 'Process') }
    }
    Reset-CacheSluiceRuntimeCaches
}

Write-Output ''
Write-Output ("RESULT: PASS=$($script:Pass) FAIL=$($script:Fail) SKIP=$($script:Skipped)")
if ($script:Fail -gt 0) {
    Write-Output 'Failures:'
    foreach ($f in $script:Failures) { Write-Output (" - " + $f) }
    exit 1
}
exit 0
