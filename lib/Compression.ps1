# CacheSluice - experimental dynamic compression engine (NTFS transparent compression, Beta).
# Pure in-process PowerShell/.NET. No external processes are started.
# Only explicitly selected, currently scanned cache candidates are touched; the
# compression attribute is changed file-by-file (FSCTL_SET_COMPRESSION via the
# host helper CacheSluice.NtfsCompression) and never replaces cache files with
# custom archives. Apps keep reading/writing the same paths transparently.
# never files, protected paths, user-data names, reparse points, EFS/sparse/
# already-compressed/empty files are skipped; no gain => automatic rollback.

Set-StrictMode -Version 2.0

# Shared global user-data policy lives in PathGuard.ps1 (also enforced by deletion).
if (-not (Get-Command Test-CacheSluiceUserDataName -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'PathGuard.ps1')
}

function New-CacheSluiceCompressionItem {
    param(
        [string]$Key = '', [string]$Path = '', [string]$AppName = '', [string]$Tier = '',
        [string]$Status = '', [string]$Message = '',
        [int]$CompressedFiles = 0, [int]$DecompressedFiles = 0, [int]$RolledBackFiles = 0,
        [int]$SkippedFiles = 0, [int]$Errors = 0,
        [int64]$SavedBytes = 0, [int64]$ReleasedBytes = 0
    )
    return [pscustomobject]@{
        Key = $Key; Path = $Path; AppName = $AppName; Tier = $Tier; Status = $Status; Message = $Message
        CompressedFiles = $CompressedFiles; DecompressedFiles = $DecompressedFiles; RolledBackFiles = $RolledBackFiles
        SkippedFiles = $SkippedFiles; Errors = $Errors; SavedBytes = $SavedBytes; ReleasedBytes = $ReleasedBytes
    }
}

function New-CacheSluiceCompressionResult {
    param(
        [bool]$Ok = $true, [string]$Error = '', [string]$Operation = 'compress', [bool]$Applied = $false,
        [int]$Selected = 0, [object[]]$Items = @(), [object[]]$Notes = @(), [string]$JournalFile = '',
        $Volume = $null,
        [int64]$CompressedFiles = 0, [int64]$DecompressedFiles = 0, [int64]$RolledBackFiles = 0,
        [int64]$SkippedFiles = 0, [int64]$Errors = 0, [int64]$TotalSavedBytes = 0, [int64]$TotalReleasedBytes = 0
    )
    return [pscustomobject]@{
        Ok = $Ok; Error = $Error; Operation = $Operation; Applied = $Applied; Selected = $Selected
        Items = @($Items); Notes = @($Notes); JournalFile = $JournalFile; Volume = $Volume
        CompressedFiles = $CompressedFiles; DecompressedFiles = $DecompressedFiles
        RolledBackFiles = $RolledBackFiles; SkippedFiles = $SkippedFiles; Errors = $Errors
        TotalSavedBytes = $TotalSavedBytes; TotalReleasedBytes = $TotalReleasedBytes
    }
}

function Get-CacheSluiceCompressionJournalPath {
    param([string]$JournalFile = '')
    if (-not [string]::IsNullOrWhiteSpace($JournalFile)) { return $JournalFile }
    $base = $env:LOCALAPPDATA
    if ([string]::IsNullOrWhiteSpace($base)) { $base = [System.IO.Path]::GetTempPath() }
    return (Join-Path (Join-Path $base 'CacheSluice') 'compression-journal.jsonl')
}

# Returns @{ Ok; FileSystem; DriveType; Root; Reason }. Test overrides are only
# honored when the existing test harness flag is active.
function Get-CacheSluiceCompressionVolumeInfo {
    param([Parameter(Mandatory = $true)][string]$Path)
    try { $full = [System.IO.Path]::GetFullPath($Path) } catch { return [pscustomobject]@{ Ok = $false; Reason = 'invalid-path'; FileSystem = ''; DriveType = ''; Root = '' } }
    $root = ''
    try { $root = [System.IO.Path]::GetPathRoot($full) } catch { $root = '' }
    $fs = ''
    $driveType = ''
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CACHESLUICE_TEST_VOLUME_FS)) {
        $fs = ([string]$env:CACHESLUICE_TEST_VOLUME_FS).Trim().ToUpperInvariant()
        if (-not [string]::IsNullOrWhiteSpace($env:CACHESLUICE_TEST_DRIVE_TYPE)) { $driveType = ([string]$env:CACHESLUICE_TEST_DRIVE_TYPE).Trim() } else { $driveType = 'Fixed' }
    } else {
        try {
            $di = [System.IO.DriveInfo]::new($root)
            $fs = [string]$di.DriveFormat
            $driveType = [string]$di.DriveType
        } catch {
            return [pscustomobject]@{ Ok = $false; Reason = 'volume-unavailable'; FileSystem = ''; DriveType = ''; Root = $root }
        }
    }
    if (-not $fs.Equals('NTFS', [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'not-ntfs'; FileSystem = $fs; DriveType = $driveType; Root = $root }
    }
    if (-not $driveType.Equals('Fixed', [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'not-fixed-drive'; FileSystem = $fs; DriveType = $driveType; Root = $root }
    }
    return [pscustomobject]@{ Ok = $true; Reason = ''; FileSystem = $fs; DriveType = $driveType; Root = $root }
}

function Read-CacheSluiceCompressionSelection {
    param([string[]]$Keys = @(), [string]$SelectionFile = '')
    $enableContent = $false
    $readOk = $true
    if (-not [string]::IsNullOrWhiteSpace($SelectionFile)) {
        try {
            $raw = [System.IO.File]::ReadAllText($SelectionFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($raw -isnot [array] -and $null -ne $raw.PSObject.Properties['enableContent'] -and [bool]$raw.enableContent) { $enableContent = $true }
            if ($null -ne $raw.keys) { $Keys = @($raw.keys | ForEach-Object { [string]$_ }) }
            elseif ($raw -is [array]) { $Keys = @($raw | ForEach-Object { [string]$_ }) }
        } catch { $Keys = @(); $readOk = $false }
    }
    $list = @($Keys | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
    return [pscustomobject]@{ Keys = $list; EnableContent = $enableContent; ReadOk = $readOk }
}

function Read-CacheSluiceCompressionKeys {
    param([string[]]$Keys = @(), [string]$SelectionFile = '')
    return @((Read-CacheSluiceCompressionSelection -Keys $Keys -SelectionFile $SelectionFile).Keys)
}

# True when a path (file or directory) must never be compressed/decompressed:
# protected paths, rule never patterns (basename or relative path), any path
# segment matching a never name, or global high-risk user-data names.
function Test-CacheSluiceCompressionExcludedPath {
    param(
        [Parameter(Mandatory = $true)][string]$FullPath,
        [Parameter(Mandatory = $true)][string]$Root,
        [string]$Name = '',
        [string[]]$NeverPatterns = @()
    )
    if ([string]::IsNullOrWhiteSpace($Name)) { try { $Name = [System.IO.Path]::GetFileName($FullPath) } catch { $Name = '' } }
    try { if (Test-CacheSluiceProtectedPath $FullPath) { return $true } } catch { return $true }
    if (Test-CacheSluiceNeverMatch -FullPath $FullPath -Root $Root -Name $Name -Patterns ([string[]]$NeverPatterns)) { return $true }
    $rel = ''
    try {
        $nf = ConvertTo-CacheSluiceNormalPath $FullPath
        $nr = ConvertTo-CacheSluiceNormalPath $Root
        if ((Test-CacheSluiceWithinRoot -Path $nf -Root $nr) -and $nf.Length -gt $nr.Length) {
            $rel = $nf.Substring($nr.Length).TrimStart('\')
        }
    } catch { return $true }
    # Check every relevant path segment: the root's own leaf name (even when rel
    # is empty), the relative path segments, and the leaf name. This closes the
    # early-return gap where a candidate root itself was named like user data.
    $segments = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Name)) { [void]$segments.Add($Name) }
    try {
        $rootTrim = $nr.TrimEnd('\')
        if ($rootTrim.Length -gt 2) {
            $rootLeaf = [System.IO.Path]::GetFileName($rootTrim)
            if (-not [string]::IsNullOrWhiteSpace($rootLeaf)) { [void]$segments.Add($rootLeaf) }
        }
    } catch { }
    if (-not [string]::IsNullOrWhiteSpace($rel)) {
        foreach ($seg in ($rel -split '\\')) {
            if (-not [string]::IsNullOrWhiteSpace($seg)) { [void]$segments.Add($seg) }
        }
    }
    foreach ($seg in $segments) {
        foreach ($pat in @($NeverPatterns)) {
            if ([string]::IsNullOrWhiteSpace([string]$pat)) { continue }
            if ([string]$pat -notmatch '[\\/]' -and $seg -like [string]$pat) { return $true }
        }
        if (Test-CacheSluiceUserDataName -Name $seg) { return $true }
    }
    return $false
}

# Bounded, non-reparse-recursive file list for one candidate directory,
# excluding never/protected/user-data paths. Never follows junctions.
function Get-CacheSluiceCompressionFiles {
    param(
        [Parameter(Mandatory = $true)][string]$CandidateDir,
        [string[]]$NeverPatterns = @(),
        [int]$MaxFiles = 20000
    )
    $files = New-Object System.Collections.Generic.List[string]
    $excluded = 0; $errors = 0; $truncated = $false
    try { $root = ConvertTo-CacheSluiceNormalPath $CandidateDir } catch { return [pscustomobject]@{ Files = @(); Excluded = 0; Errors = 1; Truncated = $false } }
    if (-not [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $root))) {
        return [pscustomobject]@{ Files = @(); Excluded = 0; Errors = 1; Truncated = $false }
    }
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        $ext = ConvertTo-CacheSluiceExtendedPath $cur
        try { $items = @([System.IO.DirectoryInfo]::new($ext).EnumerateFileSystemInfos()) } catch { $errors++; continue }
        foreach ($it in $items) {
            $full = $cur
            try { $full = ConvertFrom-CacheSluiceExtendedPath $it.FullName } catch { $full = [string]$it.FullName }
            $name = [string]$it.Name
            $attrs = $it.Attributes
            if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { $excluded++; continue }
            if (Test-CacheSluiceCompressionExcludedPath -FullPath $full -Root $root -Name $name -NeverPatterns $NeverPatterns) { $excluded++; continue }
            if (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) { $stack.Push($full); continue }
            if ($files.Count -ge $MaxFiles) { $truncated = $true; break }
            [void]$files.Add($full)
        }
        if ($truncated) { break }
    }
    return [pscustomobject]@{ Files = @($files.ToArray()); Excluded = $excluded; Errors = $errors; Truncated = $truncated }
}

function Add-CacheSluiceCompressionJournal {
    param([string]$JournalFile = '', [object[]]$Entries = @())
    if ([string]::IsNullOrWhiteSpace($JournalFile) -or $null -eq $Entries -or $Entries.Count -eq 0) { return $false }
    try {
        $dir = [System.IO.Path]::GetDirectoryName($JournalFile)
        if (-not [string]::IsNullOrWhiteSpace($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
        $sb = New-Object System.Text.StringBuilder
        foreach ($e in $Entries) {
            if ($null -eq $e) { continue }
            [void]$sb.AppendLine(($e | ConvertTo-Json -Compress -Depth 6))
        }
        [System.IO.File]::AppendAllText($JournalFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))
        return $true
    } catch { return $false }
}

function Get-CacheSluiceCompressionScanMap {
    param([string]$RuleFile = '', [object[]]$Inventory = $null, [datetime]$Now = (Get-Date), [switch]$EnableContentAnalysis, [string]$ContentModelFile = '')
    Reset-CacheSluiceProcessCache
    $scan = Get-CacheSluiceCacheScan -RuleFile $RuleFile -Inventory $Inventory -Now $Now -EnableContentAnalysis:$EnableContentAnalysis -ContentModelFile $ContentModelFile
    $byKey = @{}
    foreach ($it in @($scan.Items)) { $byKey[[string]$it.Key] = $it }
    return $byKey
}

# Explicitly selected cache candidates only. Default is a dry run (no file
# attribute changes). With -Apply: compress eligible files, roll back files
# with no measured gain and roll back the whole item when total gain <= threshold.
function Invoke-CacheSluiceCompress {
    param(
        [string]$RuleFile = '',
        [string[]]$Keys = @(),
        [string]$SelectionFile = '',
        [object[]]$Inventory = $null,
        [datetime]$Now = (Get-Date),
        [switch]$Apply,
        [int]$MinGainBytes = 4096,
        [int]$MaxFilesPerItem = 20000,
        [string]$JournalFile = '',
        [switch]$EnableContentAnalysis,
        [string]$ContentModelFile = '',
        [scriptblock]$BeforeItemAction = $null
    )
    $journalPath = Get-CacheSluiceCompressionJournalPath -JournalFile $JournalFile
    $selection = Read-CacheSluiceCompressionSelection -Keys $Keys -SelectionFile $SelectionFile
    $keys = @($selection.Keys)
    $contentEnabled = ([bool]$EnableContentAnalysis) -or ([bool]$selection.EnableContent)
    $helper = 'CacheSluice.NtfsCompression' -as [type]
    if ($null -eq $helper) {
        return New-CacheSluiceCompressionResult -Ok $false -Error '压缩组件不可用（NtfsCompression）' -Operation 'compress' -Applied ([bool]$Apply) -JournalFile $journalPath
    }
    if ($keys.Count -eq 0) {
        return New-CacheSluiceCompressionResult -Ok $true -Operation 'compress' -Applied ([bool]$Apply) -Selected 0 -JournalFile $journalPath
    }
    $byKey = Get-CacheSluiceCompressionScanMap -RuleFile $RuleFile -Inventory $Inventory -Now $Now -EnableContentAnalysis:$contentEnabled -ContentModelFile $ContentModelFile
    $outItems = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[string]
    $totalSaved = [int64]0; $totalCompressed = 0; $totalRolledBack = 0; $totalSkipped = 0; $totalErrors = 0
    $volume = $null
    foreach ($key in $keys) {
        if (-not $byKey.ContainsKey($key)) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Status 'skipped-not-found' -Message '当前扫描中未找到该候选（可能已不存在或环境变化）'))
            continue
        }
        $cand = $byKey[$key]
        $candPath = [string]$cand.Path
        $candRoot = [string]$cand.Root
        if ($null -ne $BeforeItemAction) { try { & $BeforeItemAction $key $cand } catch { } }
        if ([bool](Get-CacheSluiceProp $cand 'ContentVeto' $false)) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-content-veto' -Message ('实验性内容识别（Beta）已否决该项：' + [string]$cand.Reason)))
            continue
        }
        if (-not ([bool]$cand.Deletable)) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-not-deletable' -Message ('当前状态不允许压缩：' + [string]$cand.Reason)))
            continue
        }
        if ($Apply) {
            $procs = @()
            if ($null -ne $cand.PSObject.Properties['ProcessNames']) { $procs = @($cand.ProcessNames) }
            $pr = Test-CacheSluiceProcessesRunning -Processes ([string[]]$procs) -Fresh
            if ($pr.Running) {
                [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-running' -Message ('应用运行中（' + (@($pr.Matches) -join ', ') + '），关闭后重试')))
                continue
            }
        }
        $allowed = Test-CacheSluicePathAllowed -Path $candPath -Root $candRoot
        if (-not $allowed.Ok) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-unsafe' -Message ('路径守卫拒绝：' + [string]$allowed.Reason)))
            continue
        }
        $vol = Get-CacheSluiceCompressionVolumeInfo -Path $candPath
        if ($null -eq $volume) { $volume = $vol }
        if (-not $vol.Ok) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-volume' -Message ('仅支持本地固定 NTFS 盘：' + [string]$vol.Reason)))
            continue
        }
        if (-not $Apply) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'planned' -Message '预览：未修改任何文件属性'))
            continue
        }
        $walk = Get-CacheSluiceCompressionFiles -CandidateDir $candPath -NeverPatterns ([string[]]@($cand.Never)) -MaxFiles $MaxFilesPerItem
        $itemCompressed = 0; $itemSkipped = [int][int64]$walk.Excluded; $itemErrors = [int][int64]$walk.Errors
        $itemSaved = [int64]0; $itemRolledBack = 0
        $compressedList = New-Object System.Collections.Generic.List[object]
        $pendingJournal = New-Object System.Collections.Generic.List[object]
        $touched = 0
        foreach ($file in @($walk.Files)) {
            $touched++
            $r = $null
            try { $r = $helper::SetCompression([string]$file, $true) } catch { $r = $null }
            if ($null -eq $r) { $itemErrors++; continue }
            $st = [string]$r.Status
            if ($st -eq 'compressed') {
                if ([int64]$r.SavedBytes -le 0) {
                    $rb = $null
                    try { $rb = $helper::SetCompression([string]$file, $false) } catch { $rb = $null }
                    if ($null -ne $rb -and $rb.Ok) { $itemSkipped++ }
                    else { $itemErrors++; [void]$notes.Add('单文件无收益且回滚失败: ' + [string]$file) }
                    continue
                }
                $itemCompressed++
                $itemSaved += [int64]$r.SavedBytes
                [void]$compressedList.Add([pscustomobject]@{ Path = [string]$file; SavedBytes = [int64]$r.SavedBytes })
                [void]$pendingJournal.Add([pscustomobject]@{
                    TimeUtc = [DateTime]::UtcNow.ToString('o'); Action = 'compress'; Status = 'compressed'
                    Path = [string]$file; CandidatePath = $candPath; Root = $candRoot; Key = $key
                    AppName = [string]$cand.AppName; BeforeBytes = [int64]$r.BeforeBytes; AfterBytes = [int64]$r.AfterBytes; SavedBytes = [int64]$r.SavedBytes
                })
            } elseif ($st -eq 'already-compressed' -or $st -eq 'skipped') {
                $itemSkipped++
            } else {
                $itemErrors++
                if ([string]$r.Error) { [void]$notes.Add('压缩失败: ' + [string]$file + ' (' + [string]$r.Error + ')') }
            }
        }
        if ([bool]$walk.Truncated) { [void]$notes.Add('单目录文件数超过上限，已截断: ' + $candPath) }
        $itemStatus = 'skipped'; $itemMessage = ''
        if ($itemCompressed -gt 0 -and $itemSaved -le [int64]$MinGainBytes) {
            $rbErrors = 0; $rbCount = 0
            foreach ($c in $compressedList) {
                $rb = $null
                try { $rb = $helper::SetCompression([string]$c.Path, $false) } catch { $rb = $null }
                if ($null -ne $rb -and $rb.Ok) { $rbCount++ } else { $rbErrors++ }
            }
            if ($rbErrors -eq 0) {
                $itemRolledBack = $rbCount; $itemStatus = 'rolled-back'
                $itemMessage = ('实测收益 {0} B ≤ 阈值 {1} B，已全部回滚（解压还原）' -f $itemSaved, $MinGainBytes)
                $itemSaved = [int64]0; $itemCompressed = 0
                foreach ($je in $pendingJournal) { $je.Status = 'rolled-back' }
                [void]$notes.Add('收益不足已回滚: ' + $candPath)
            } else {
                $itemErrors += $rbErrors; $itemStatus = 'rollback-failed'
                $itemMessage = ('实测收益不足且回滚有 {0} 个文件失败' -f $rbErrors)
                $itemSkipped += $rbCount; $itemCompressed = [Math]::Max(0, $itemCompressed - $rbCount)
                foreach ($je in $pendingJournal) {
                    $q = $null
                    try { $q = $helper::Query([string]$je.Path) } catch { $q = $null }
                    if ($null -ne $q -and $q.Exists -and $q.IsCompressed) { $je.Status = 'compressed' } else { $je.Status = 'rolled-back' }
                }
                [void]$notes.Add('收益不足且回滚失败: ' + $candPath)
            }
        } elseif ($itemCompressed -gt 0) {
            $itemStatus = 'compressed'
            $itemMessage = ('已压缩 {0} 个文件，实际节省 {1} B' -f $itemCompressed, $itemSaved)
        } elseif ($itemErrors -gt 0) {
            $itemStatus = 'error'; $itemMessage = ('未压缩文件，出现 {0} 个错误' -f $itemErrors)
        } else {
            $itemStatus = 'skipped'; $itemMessage = '没有可压缩的文件（已跳过 never/受保护/已压缩/不支持/被占用）'
        }
        if ($pendingJournal.Count -gt 0) {
            $okLog = Add-CacheSluiceCompressionJournal -JournalFile $journalPath -Entries @($pendingJournal.ToArray())
            if (-not $okLog) { [void]$notes.Add('操作日志写入失败: ' + $journalPath); $itemErrors++ }
        }
        $totalCompressed += $itemCompressed; $totalRolledBack += $itemRolledBack
        $totalSkipped += $itemSkipped; $totalErrors += $itemErrors; $totalSaved += $itemSaved
        [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status $itemStatus -Message $itemMessage -CompressedFiles $itemCompressed -RolledBackFiles $itemRolledBack -SkippedFiles $itemSkipped -Errors $itemErrors -SavedBytes $itemSaved))
    }
    return New-CacheSluiceCompressionResult -Ok $true -Operation 'compress' -Applied ([bool]$Apply) -Selected $keys.Count -Items @($outItems.ToArray()) -Notes @($notes.ToArray()) -JournalFile $journalPath -Volume $volume -CompressedFiles $totalCompressed -RolledBackFiles $totalRolledBack -SkippedFiles $totalSkipped -Errors $totalErrors -TotalSavedBytes $totalSaved
}

# Remove the compression attribute from previously compressed files of selected
# candidates ("解压" = uncompress; no custom archive is involved). Never touches
# never/protected/user-data files, running apps, reparse points or non-NTFS.
function Invoke-CacheSluiceDecompress {
    param(
        [string]$RuleFile = '',
        [string[]]$Keys = @(),
        [string]$SelectionFile = '',
        [object[]]$Inventory = $null,
        [datetime]$Now = (Get-Date),
        [switch]$Apply,
        [int]$MaxFilesPerItem = 20000,
        [string]$JournalFile = '',
        [switch]$EnableContentAnalysis,
        [string]$ContentModelFile = ''
    )
    $journalPath = Get-CacheSluiceCompressionJournalPath -JournalFile $JournalFile
    $selection = Read-CacheSluiceCompressionSelection -Keys $Keys -SelectionFile $SelectionFile
    $keys = @($selection.Keys)
    $contentEnabled = ([bool]$EnableContentAnalysis) -or ([bool]$selection.EnableContent)
    $helper = 'CacheSluice.NtfsCompression' -as [type]
    if ($null -eq $helper) {
        return New-CacheSluiceCompressionResult -Ok $false -Error '压缩组件不可用（NtfsCompression）' -Operation 'decompress' -Applied ([bool]$Apply) -JournalFile $journalPath
    }
    if ($keys.Count -eq 0) {
        return New-CacheSluiceCompressionResult -Ok $true -Operation 'decompress' -Applied ([bool]$Apply) -Selected 0 -JournalFile $journalPath
    }
    $byKey = Get-CacheSluiceCompressionScanMap -RuleFile $RuleFile -Inventory $Inventory -Now $Now -EnableContentAnalysis:$contentEnabled -ContentModelFile $ContentModelFile
    $outItems = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[string]
    $totalDecompressed = 0; $totalSkipped = 0; $totalErrors = 0; $totalReleased = [int64]0
    $volume = $null
    foreach ($key in $keys) {
        if (-not $byKey.ContainsKey($key)) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Status 'skipped-not-found' -Message '当前扫描中未找到该候选（可能已不存在或环境变化）'))
            continue
        }
        $cand = $byKey[$key]
        $candPath = [string]$cand.Path
        $candRoot = [string]$cand.Root
        if ([bool]$cand.Running) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-running' -Message '应用运行中，关闭后再解压'))
            continue
        }
        $allowed = Test-CacheSluicePathAllowed -Path $candPath -Root $candRoot
        if (-not $allowed.Ok) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-unsafe' -Message ('路径守卫拒绝：' + [string]$allowed.Reason)))
            continue
        }
        $vol = Get-CacheSluiceCompressionVolumeInfo -Path $candPath
        if ($null -eq $volume) { $volume = $vol }
        if (-not $vol.Ok) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'skipped-volume' -Message ('仅支持本地固定 NTFS 盘：' + [string]$vol.Reason)))
            continue
        }
        if (-not $Apply) {
            [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status 'planned' -Message '预览：未修改任何文件属性'))
            continue
        }
        $walk = Get-CacheSluiceCompressionFiles -CandidateDir $candPath -NeverPatterns ([string[]]@($cand.Never)) -MaxFiles $MaxFilesPerItem
        $itemDecompressed = 0; $itemSkipped = [int][int64]$walk.Excluded; $itemErrors = [int][int64]$walk.Errors
        $itemReleased = [int64]0
        $pendingJournal = New-Object System.Collections.Generic.List[object]
        foreach ($file in @($walk.Files)) {
            $q = $null
            try { $q = $helper::Query([string]$file) } catch { $q = $null }
            if ($null -eq $q -or -not $q.Exists) { $itemSkipped++; continue }
            if (-not $q.IsCompressed) { $itemSkipped++; continue }
            $r = $null
            try { $r = $helper::SetCompression([string]$file, $false) } catch { $r = $null }
            if ($null -eq $r) { $itemErrors++; continue }
            if ([string]$r.Status -eq 'decompressed') {
                $itemDecompressed++
                $released = [int64]0
                if ([int64]$r.SavedBytes -lt 0) { $released = -[int64]$r.SavedBytes }
                $itemReleased += $released
                [void]$pendingJournal.Add([pscustomobject]@{
                    TimeUtc = [DateTime]::UtcNow.ToString('o'); Action = 'decompress'; Status = 'decompressed'
                    Path = [string]$file; CandidatePath = $candPath; Root = $candRoot; Key = $key
                    AppName = [string]$cand.AppName; BeforeBytes = [int64]$r.BeforeBytes; AfterBytes = [int64]$r.AfterBytes; ReleasedBytes = $released
                })
            } elseif ([string]$r.Status -eq 'already-uncompressed' -or [string]$r.Status -eq 'skipped') {
                $itemSkipped++
            } else {
                $itemErrors++
                if ([string]$r.Error) { [void]$notes.Add('解压失败: ' + [string]$file + ' (' + [string]$r.Error + ')') }
            }
        }
        if ([bool]$walk.Truncated) { [void]$notes.Add('单目录文件数超过上限，已截断: ' + $candPath) }
        if ($pendingJournal.Count -gt 0) {
            $okLog = Add-CacheSluiceCompressionJournal -JournalFile $journalPath -Entries @($pendingJournal.ToArray())
            if (-not $okLog) { [void]$notes.Add('操作日志写入失败: ' + $journalPath); $itemErrors++ }
        }
        $itemStatus = 'skipped'; $itemMessage = ''
        if ($itemDecompressed -gt 0) { $itemStatus = 'decompressed'; $itemMessage = ('已解压 {0} 个文件，恢复占用 {1} B' -f $itemDecompressed, $itemReleased) }
        elseif ($itemErrors -gt 0) { $itemStatus = 'error'; $itemMessage = ('未解压文件，出现 {0} 个错误' -f $itemErrors) }
        else { $itemStatus = 'skipped'; $itemMessage = '没有已压缩的可处理文件（已跳过 never/受保护/被占用/未压缩文件）' }
        $totalDecompressed += $itemDecompressed; $totalSkipped += $itemSkipped; $totalErrors += $itemErrors; $totalReleased += $itemReleased
        [void]$outItems.Add((New-CacheSluiceCompressionItem -Key $key -Path $candPath -AppName ([string]$cand.AppName) -Tier ([string]$cand.Tier) -Status $itemStatus -Message $itemMessage -DecompressedFiles $itemDecompressed -SkippedFiles $itemSkipped -Errors $itemErrors -ReleasedBytes $itemReleased))
    }
    return New-CacheSluiceCompressionResult -Ok $true -Operation 'decompress' -Applied ([bool]$Apply) -Selected $keys.Count -Items @($outItems.ToArray()) -Notes @($notes.ToArray()) -JournalFile $journalPath -Volume $volume -DecompressedFiles $totalDecompressed -SkippedFiles $totalSkipped -Errors $totalErrors -TotalReleasedBytes $totalReleased
}

# Roll back files recorded as compressed in the operation journal (default: the
# most recent compression journal). Re-validates every recorded path before
# decompressing. Dry run unless -Apply is given.
function Invoke-CacheSluiceCompressionUndo {
    param([string]$JournalFile = '', [switch]$Apply)
    $journalPath = Get-CacheSluiceCompressionJournalPath -JournalFile $JournalFile
    $helper = 'CacheSluice.NtfsCompression' -as [type]
    if ($null -eq $helper) {
        return New-CacheSluiceCompressionResult -Ok $false -Error '压缩组件不可用（NtfsCompression）' -Operation 'undo' -Applied ([bool]$Apply) -JournalFile $journalPath
    }
    if (-not [System.IO.File]::Exists($journalPath)) {
        return New-CacheSluiceCompressionResult -Ok $false -Error 'journal-not-found' -Operation 'undo' -Applied ([bool]$Apply) -JournalFile $journalPath
    }
    $entries = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($line in [System.IO.File]::ReadAllLines($journalPath, [System.Text.Encoding]::UTF8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try {
                $e = $line | ConvertFrom-Json
                if ([string]$e.Action -eq 'compress' -and [string]$e.Status -eq 'compressed') { [void]$entries.Add($e) }
            } catch { }
        }
    } catch {
        return New-CacheSluiceCompressionResult -Ok $false -Error 'journal-read-failed' -Operation 'undo' -Applied ([bool]$Apply) -JournalFile $journalPath
    }
    $outItems = New-Object System.Collections.Generic.List[object]
    $notes = New-Object System.Collections.Generic.List[string]
    $decompressed = 0; $skipped = 0; $errors = 0; $released = [int64]0
    $newJournal = New-Object System.Collections.Generic.List[object]
    for ($idx = $entries.Count - 1; $idx -ge 0; $idx--) {
        $e = $entries[$idx]
        $p = [string]$e.Path
        $candPath = [string]$e.CandidatePath
        $status = 'skipped'; $msg = ''
        $rel = [int64]0
        if ([string]::IsNullOrWhiteSpace($p) -or [string]::IsNullOrWhiteSpace($candPath)) { $status = 'skipped-invalid'; $msg = '日志条目缺少路径' }
        elseif (-not [System.IO.File]::Exists($p)) { $status = 'skipped-missing'; $msg = '文件已不存在' }
        elseif (Test-CacheSluiceProtectedPath $p) { $status = 'skipped-protected'; $msg = '受保护路径' }
        elseif (Test-CacheSluiceReparseInPath $p) { $status = 'skipped-unsafe'; $msg = '路径包含重解析点' }
        elseif (-not (Test-CacheSluiceWithinRoot -Path $p -Root $candPath)) { $status = 'skipped-unsafe'; $msg = '路径不在记录的候选目录内' }
        else {
            $vol = Get-CacheSluiceCompressionVolumeInfo -Path $p
            if (-not $vol.Ok) { $status = 'skipped-volume'; $msg = ('仅支持本地固定 NTFS 盘：' + [string]$vol.Reason) }
            elseif (-not $Apply) { $status = 'planned'; $msg = '预览：未修改任何文件属性' }
            else {
                $r = $null
                try { $r = $helper::SetCompression($p, $false) } catch { $r = $null }
                if ($null -ne $r -and $r.Ok -and [string]$r.Status -eq 'decompressed') {
                    $status = 'decompressed'
                    if ([int64]$r.SavedBytes -lt 0) { $rel = -[int64]$r.SavedBytes }
                    $decompressed++
                    $released += $rel
                    [void]$newJournal.Add([pscustomobject]@{
                        TimeUtc = [DateTime]::UtcNow.ToString('o'); Action = 'undo'; Status = 'undone'
                        Path = $p; CandidatePath = $candPath; Root = [string]$e.Root; Key = [string]$e.Key
                        AppName = [string]$e.AppName; ReleasedBytes = $rel
                    })
                    $msg = '已解压还原'
                } elseif ($null -ne $r -and $r.Ok -and [string]$r.Status -eq 'already-uncompressed') {
                    $status = 'skipped-already'; $skipped++; $msg = '文件已处于未压缩状态'
                } else {
                    $status = 'failed'; $errors++
                    $msg = if ($null -ne $r) { [string]$r.Error } else { '解压失败' }
                }
            }
        }
        if ($status -eq 'skipped' -or $status -like 'skipped-*') { $skipped++ }
        [void]$outItems.Add((New-CacheSluiceCompressionItem -Key ([string]$e.Key) -Path $p -AppName ([string]$e.AppName) -Tier '' -Status $status -Message $msg -DecompressedFiles $(if ($status -eq 'decompressed') { 1 } else { 0 }) -ReleasedBytes $(if ($status -eq 'decompressed') { $rel } else { [int64]0 })))
    }
    if ($Apply -and $newJournal.Count -gt 0) {
        $okLog = Add-CacheSluiceCompressionJournal -JournalFile $journalPath -Entries @($newJournal.ToArray())
        if (-not $okLog) { [void]$notes.Add('操作日志写入失败: ' + $journalPath) }
    }
    return New-CacheSluiceCompressionResult -Ok $true -Operation 'undo' -Applied ([bool]$Apply) -Selected $entries.Count -Items @($outItems.ToArray()) -Notes @($notes.ToArray()) -JournalFile $journalPath -DecompressedFiles $decompressed -SkippedFiles $skipped -Errors $errors -TotalReleasedBytes $released
}
