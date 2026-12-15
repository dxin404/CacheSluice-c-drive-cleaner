# ClearC - target handlers and file operations.
# Pure in-process PowerShell/.NET. This file never invokes external executables.

Set-StrictMode -Version 2.0
if (-not (Get-Command Expand-ClearCRulePath -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'PathGuard.ps1')
}

$script:ClearCManifestEnabled = $false
$script:ClearCManifestRows = New-Object System.Collections.Generic.List[object]
$script:ClearCEvents = New-Object System.Collections.Generic.List[string]

function New-ClearCStats {
    $s = @{
        PlannedFiles = 0
        PlannedBytes = [int64]0
        DeletedFiles = 0
        DeletedBytes = [int64]0
        SkippedFiles = 0
        SkippedBytes = [int64]0
        Errors = 0
        Notes = (New-Object System.Collections.Generic.List[string])
    }
    return $s
}

function Add-ClearCNote {
    param($Stats, [string]$Message)
    if ($null -eq $Stats -or [string]::IsNullOrWhiteSpace($Message)) { return }
    if (-not $Stats['Notes'].Contains($Message)) { [void]$Stats['Notes'].Add($Message) }
}

function Add-ClearCEvent {
    param([string]$Message)
    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $Message
    [void]$script:ClearCEvents.Add($line)
}

function Add-ClearCManifestRow {
    param([string]$RuleId, [string]$Path, [int64]$Size, [string]$Status)
    if (-not $script:ClearCManifestEnabled) { return }
    [void]$script:ClearCManifestRows.Add([pscustomobject]@{
        RuleId = $RuleId
        Path = $Path
        SizeBytes = $Size
        Status = $Status
        Timestamp = (Get-Date).ToString('o')
    })
}

function Merge-ClearCStats {
    param($Into, $From)
    foreach ($k in @('PlannedFiles', 'PlannedBytes', 'DeletedFiles', 'DeletedBytes', 'SkippedFiles', 'SkippedBytes', 'Errors')) {
        $Into[$k] = [int64]$Into[$k] + [int64]$From[$k]
    }
    foreach ($n in $From['Notes']) { Add-ClearCNote -Stats $Into -Message $n }
}

function Format-ClearCBytes {
    param([int64]$Bytes)
    if ($Bytes -ge 1073741824) { return ('{0:N2} GB' -f ($Bytes / 1073741824.0)) }
    if ($Bytes -ge 1048576) { return ('{0:N1} MB' -f ($Bytes / 1048576.0)) }
    if ($Bytes -ge 1024) { return ('{0:N1} KB' -f ($Bytes / 1024.0)) }
    return ("$Bytes B")
}

function Get-ClearCPathSize {
    param([string]$Path)
    try {
        if ([System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $Path))) {
            $m = Get-ClearCTreeMeta -Path $Path
            return [int64]$m.Bytes
        }
        if ([System.IO.File]::Exists((ConvertTo-ClearCExtendedPath $Path))) {
            $fi = [System.IO.FileInfo]::new((ConvertTo-ClearCExtendedPath $Path))
            return [int64]$fi.Length
        }
    } catch { }
    return [int64]0
}

# Validate and normalize a cache root. Returns object { Ok, Path, Reason }.
function Get-ClearCValidRoot {
    param([string]$RawPath)
    try { $p = Expand-ClearCRulePath $RawPath } catch { return [pscustomobject]@{ Ok = $false; Path = $RawPath; Reason = 'bad-token' } }
    $chk = Test-ClearCPathAllowed -Path $p -Root $p -AllowRoot
    return [pscustomobject]@{ Ok = $chk.Ok; Path = $p; Reason = $chk.Reason }
}

function Test-ClearCDirExists {
    param([string]$Path)
    try { return [System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $Path)) } catch { return $false }
}

function Test-ClearCFileExists {
    param([string]$Path)
    try { return [System.IO.File]::Exists((ConvertTo-ClearCExtendedPath $Path)) } catch { return $false }
}

# File is already counted as planned. Apply deletion and increment deleted/skipped/errors.
function Invoke-ClearCFileAction {
    param(
        [string]$Path,
        [string]$Root,
        [hashtable]$Stats,
        [string]$RuleId,
        [int64]$Size,
        [bool]$Apply
    )
    if (-not (Test-ClearCWithinRoot -Path $Path -Root $Root)) {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-outside-root'
        return
    }
    if (-not $Apply) {
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'planned'
        return
    }
    $ext = ConvertTo-ClearCExtendedPath $Path
    try {
        $attr = [System.IO.File]::GetAttributes($ext)
        if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $Stats['SkippedFiles']++
            $Stats['SkippedBytes'] += $Size
            Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-reparse'
            return
        }
        if (($attr -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
            $newAttr = [System.IO.FileAttributes]([int]$attr -band (-bnot [int][System.IO.FileAttributes]::ReadOnly))
            [System.IO.File]::SetAttributes($ext, $newAttr)
        }
        [System.IO.File]::Delete($ext)
        $Stats['DeletedFiles']++
        $Stats['DeletedBytes'] += $Size
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'deleted'
    } catch [System.IO.FileNotFoundException] {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-ClearCNote -Stats $Stats -Message '部分文件在清理时已不存在/被移动，已跳过'
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-missing'
    } catch [System.IO.IOException] {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-ClearCNote -Stats $Stats -Message '部分文件被占用/锁定，已跳过（关闭对应应用后重试）'
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-locked'
    } catch [System.UnauthorizedAccessException] {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-ClearCNote -Stats $Stats -Message '部分文件无权限（或受沙箱/安全软件限制），已跳过；请核对是否以正确权限/账户运行'
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-access'
    } catch {
        $Stats['Errors']++
        Add-ClearCNote -Stats $Stats -Message ("删除失败: " + $Path + " (" + $_.Exception.Message + ")")
        Add-ClearCManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'error'
    }
}

function Invoke-ClearCDirContents {
    param(
        [string]$Dir,
        [string]$Root,
        [bool]$Apply,
        [datetime]$Cutoff,
        [double]$MinAge,
        [string[]]$ExcludeNames = @(),
        [hashtable]$Stats,
        [string]$RuleId,
        [bool]$RemoveRoot = $false
    )
    if (-not (Test-ClearCWithinRoot -Path $Dir -Root $Root)) {
        $Stats['Errors']++
        Add-ClearCNote -Stats $Stats -Message ("内部错误：目录不在规则根内 " + $Dir)
        return
    }
    if (Test-ClearCProtectedPath $Dir) { return }
    $extDir = ConvertTo-ClearCExtendedPath $Dir
    try {
        $di = [System.IO.DirectoryInfo]::new($extDir)
        $items = @($di.EnumerateFileSystemInfos())
    } catch {
        $Stats['Errors']++
        Add-ClearCNote -Stats $Stats -Message ("无法读取目录: " + $Dir + " (" + $_.Exception.Message + ")")
        return
    }
    foreach ($it in $items) {
        $full = ConvertFrom-ClearCExtendedPath $it.FullName
        if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        $excluded = $false
        foreach ($x in $ExcludeNames) {
            if ($it.Name -like $x) { $excluded = $true; break }
        }
        if ($excluded) { continue }
        if (Test-ClearCProtectedPath $full) { continue }
        if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
            Invoke-ClearCDirContents -Dir $full -Root $Root -Apply $Apply -Cutoff $Cutoff -MinAge $MinAge -ExcludeNames $ExcludeNames -Stats $Stats -RuleId $RuleId -RemoveRoot $true
        } else {
            if ($MinAge -gt 0 -and $it.LastWriteTime -ge $Cutoff) { continue }
            $len = [int64]$it.Length
            $Stats['PlannedFiles']++
            $Stats['PlannedBytes'] += $len
            Invoke-ClearCFileAction -Path $full -Root $Root -Stats $Stats -RuleId $RuleId -Size $len -Apply $Apply
        }
    }
    if ($Apply) {
        $remove = $false
        if ($RemoveRoot) { $remove = $true }
        elseif (-not $Dir.Equals($Root, [System.StringComparison]::OrdinalIgnoreCase)) { $remove = $true }
        if ($remove) {
            try {
                if (@($di.EnumerateFileSystemInfos()).Count -eq 0) {
                    [System.IO.Directory]::Delete($extDir, $false)
                }
            } catch { }
        }
    }
}

function Invoke-ClearCAgedFiles {
    param(
        [string]$Dir,
        [string]$Root,
        [string[]]$Patterns,
        [datetime]$Cutoff,
        [bool]$Apply,
        [hashtable]$Stats,
        [string]$RuleId
    )
    if (-not (Test-ClearCWithinRoot -Path $Dir -Root $Root)) { $Stats['Errors']++; return }
    if (Test-ClearCProtectedPath $Dir) { return }
    $extDir = ConvertTo-ClearCExtendedPath $Dir
    try {
        $di = [System.IO.DirectoryInfo]::new($extDir)
        $items = @($di.EnumerateFileSystemInfos())
    } catch {
        $Stats['Errors']++
        Add-ClearCNote -Stats $Stats -Message ("无法读取目录: " + $Dir + " (" + $_.Exception.Message + ")")
        return
    }
    foreach ($it in $items) {
        $full = ConvertFrom-ClearCExtendedPath $it.FullName
        if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        if (Test-ClearCProtectedPath $full) { continue }
        if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
            Invoke-ClearCAgedFiles -Dir $full -Root $Root -Patterns $Patterns -Cutoff $Cutoff -Apply $Apply -Stats $Stats -RuleId $RuleId
        } else {
            $match = $false
            foreach ($pat in $Patterns) { if ($it.Name -like $pat) { $match = $true; break } }
            if (-not $match) { continue }
            if ($it.LastWriteTime -ge $Cutoff) { continue }
            $len = [int64]$it.Length
            $Stats['PlannedFiles']++
            $Stats['PlannedBytes'] += $len
            Invoke-ClearCFileAction -Path $full -Root $Root -Stats $Stats -RuleId $RuleId -Size $len -Apply $Apply
        }
    }
}

# ---- handlers ----

function Invoke-ClearCContentsTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $excludes = @()
    if ($null -ne (Get-ClearCProp $Target 'excludeNames' $null)) { $excludes = @($Target.excludeNames) }
    foreach ($raw in @($Target.paths)) {
        $rootObj = Get-ClearCValidRoot $raw
        if (-not $rootObj.Ok) {
            Add-ClearCNote -Stats $Stats -Message ("跳过根（" + $rootObj.Reason + "）: " + $rootObj.Path)
            continue
        }
        if (-not (Test-ClearCDirExists $rootObj.Path)) {
            Add-ClearCNote -Stats $Stats -Message ("未发现: " + $rootObj.Path)
            continue
        }
        $cutoff = [datetime]::MinValue
        if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
        Invoke-ClearCDirContents -Dir $rootObj.Path -Root $rootObj.Path -Apply $Apply -Cutoff $cutoff -MinAge $Age -ExcludeNames $excludes -Stats $Stats -RuleId $RuleId -RemoveRoot $false
    }
}

function Invoke-ClearCAgedTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $patterns = @()
    if ($null -ne (Get-ClearCProp $Target 'patterns' $null)) { $patterns = @($Target.patterns) }
    if ($patterns.Count -eq 0) { $patterns = @('*') }
    $cutoff = [datetime]::MinValue
    if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
    foreach ($raw in @($Target.paths)) {
        $rootObj = Get-ClearCValidRoot $raw
        if (-not $rootObj.Ok) {
            Add-ClearCNote -Stats $Stats -Message ("跳过根（" + $rootObj.Reason + "）: " + $rootObj.Path)
            continue
        }
        if (-not (Test-ClearCDirExists $rootObj.Path)) {
            Add-ClearCNote -Stats $Stats -Message ("未发现: " + $rootObj.Path)
            continue
        }
        Invoke-ClearCAgedFiles -Dir $rootObj.Path -Root $rootObj.Path -Patterns $patterns -Cutoff $cutoff -Apply $Apply -Stats $Stats -RuleId $RuleId
    }
}

function Invoke-ClearCTempTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $cutoff = (Get-Date).AddDays(-$Age)
    $currentTemp = ''
    try { if (-not [string]::IsNullOrWhiteSpace($env:TEMP)) { $currentTemp = ConvertTo-ClearCNormalPath $env:TEMP } } catch { }
    foreach ($raw in @($Target.paths)) {
        $rootObj = Get-ClearCValidRoot $raw
        if (-not $rootObj.Ok) {
            Add-ClearCNote -Stats $Stats -Message ("跳过根（" + $rootObj.Reason + "）: " + $rootObj.Path)
            continue
        }
        $root = $rootObj.Path
        if (-not (Test-ClearCDirExists $root)) {
            Add-ClearCNote -Stats $Stats -Message ("未发现: " + $root)
            continue
        }
        $extRoot = ConvertTo-ClearCExtendedPath $root
        try {
            $di = [System.IO.DirectoryInfo]::new($extRoot)
            $entries = @($di.EnumerateFileSystemInfos())
        } catch {
            $Stats['Errors']++
            Add-ClearCNote -Stats $Stats -Message ("无法读取 Temp: " + $root)
            continue
        }
        foreach ($e in $entries) {
            $full = ConvertFrom-ClearCExtendedPath $e.FullName
            if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if (Test-ClearCProtectedPath $full) { continue }
            if (-not (Test-ClearCWithinRoot -Path $full -Root $root)) { continue }
            if ($currentTemp -and -not $currentTemp.Equals($root, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-ClearCWithinRoot -Path $currentTemp -Root $root)) {
                if ($full.Equals($currentTemp, [System.StringComparison]::OrdinalIgnoreCase) -or (Test-ClearCWithinRoot -Path $full -Root $currentTemp)) {
                    continue
                }
            }
            if (($e.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $meta = Get-ClearCTreeMeta -Path $full
                if ($meta.Reparse) {
                    Add-ClearCNote -Stats $Stats -Message ("跳过含重解析点的目录: " + $full)
                    continue
                }
                if ($meta.Newest -ge $cutoff) {
                    $newestAge = ((Get-Date) - $meta.Newest).TotalDays
                    if ($newestAge -lt 1 -and $meta.Bytes -ge 5242880) {
                        Add-ClearCNote -Stats $Stats -Message ("跳过活跃目录: " + [System.IO.Path]::GetFileName($full) + " (" + (Format-ClearCBytes $meta.Bytes) + ")")
                    }
                    continue
                }
                Invoke-ClearCDirContents -Dir $full -Root $root -Apply $Apply -Cutoff $cutoff -MinAge $Age -ExcludeNames @() -Stats $Stats -RuleId $RuleId -RemoveRoot $true
            } else {
                if ($e.LastWriteTime -ge $cutoff) { continue }
                $len = [int64]$e.Length
                $Stats['PlannedFiles']++
                $Stats['PlannedBytes'] += $len
                Invoke-ClearCFileAction -Path $full -Root $root -Stats $Stats -RuleId $RuleId -Size $len -Apply $Apply
            }
        }
    }
}

function Get-ClearCProfileDirs {
    param([string]$Base)
    $res = New-Object System.Collections.Generic.List[string]
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-ClearCDirExists $Base)) { return @() }
    $ls = Join-Path $Base 'Local State'
    if (Test-ClearCFileExists $ls) {
        try {
            $json = [System.IO.File]::ReadAllText((ConvertTo-ClearCExtendedPath $ls)) | ConvertFrom-Json
            $ic = Get-ClearCProp (Get-ClearCProp $json 'profile' $null) 'info_cache' $null
            if ($null -ne $ic) {
                foreach ($p in $ic.PSObject.Properties) {
                    $cand = Join-Path $Base $p.Name
                    if ((Test-ClearCDirExists $cand) -and $seen.Add($cand)) { [void]$res.Add($cand) }
                }
            }
        } catch { }
    }
    try {
        foreach ($d in [System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $Base))) {
            $n = [System.IO.Path]::GetFileName($d)
            if ($n -eq 'Default' -or $n -eq 'Guest Profile' -or $n -match '^Profile \d+$') {
                $p = ConvertFrom-ClearCExtendedPath $d
                if ($seen.Add($p)) { [void]$res.Add($p) }
            }
        }
    } catch { }
    return $res.ToArray()
}

function Invoke-ClearCChromiumTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $profileCaches = @()
    if ($null -ne (Get-ClearCProp $Target 'profileCaches' $null)) { $profileCaches = @($Target.profileCaches) }
    $baseCaches = @()
    if ($null -ne (Get-ClearCProp $Target 'baseCaches' $null)) { $baseCaches = @($Target.baseCaches) }
    $seenRoots = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($rawBase in @($Target.bases)) {
        $baseObj = Get-ClearCValidRoot $rawBase
        if (-not $baseObj.Ok) {
            Add-ClearCNote -Stats $Stats -Message ("跳过浏览器根（" + $baseObj.Reason + "）: " + $baseObj.Path)
            continue
        }
        $base = $baseObj.Path
        if (-not (Test-ClearCDirExists $base)) { continue }
        $profiles = Get-ClearCProfileDirs -Base $base
        foreach ($prof in $profiles) {
            foreach ($c in $profileCaches) {
                $cand = Join-Path $prof $c
                if (-not (Test-ClearCDirExists $cand)) { continue }
                if (-not $seenRoots.Add($cand)) { continue }
                $vr = Get-ClearCValidRoot $cand
                if (-not $vr.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过缓存根（" + $vr.Reason + "）: " + $cand); continue }
                $cutoff = [datetime]::MinValue
                if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
                Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff $cutoff -MinAge $Age -Stats $Stats -RuleId $RuleId -RemoveRoot $false
            }
        }
        foreach ($c in $baseCaches) {
            $cand = Join-Path $base $c
            if (-not (Test-ClearCDirExists $cand)) { continue }
            if (-not $seenRoots.Add($cand)) { continue }
            $vr = Get-ClearCValidRoot $cand
            if (-not $vr.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过缓存根（" + $vr.Reason + "）: " + $cand); continue }
            $cutoff = [datetime]::MinValue
            if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
            Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff $cutoff -MinAge $Age -Stats $Stats -RuleId $RuleId -RemoveRoot $false
        }
    }
}

function Invoke-ClearCFirefoxTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $caches = @()
    if ($null -ne (Get-ClearCProp $Target 'profileCaches' $null)) { $caches = @($Target.profileCaches) }
    foreach ($rawBase in @($Target.bases)) {
        $baseObj = Get-ClearCValidRoot $rawBase
        if (-not $baseObj.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过 Firefox 根（" + $baseObj.Reason + "）: " + $baseObj.Path); continue }
        $base = $baseObj.Path
        if (-not (Test-ClearCDirExists $base)) { continue }
        try { $profiles = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $base))) } catch { continue }
        foreach ($pd in $profiles) {
            $prof = ConvertFrom-ClearCExtendedPath $pd
            foreach ($c in $caches) {
                $cand = Join-Path $prof $c
                if (-not (Test-ClearCDirExists $cand)) { continue }
                $vr = Get-ClearCValidRoot $cand
                if (-not $vr.Ok) { continue }
                Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
            }
        }
    }
}

function Invoke-ClearCProfileCachesTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $baseRaw = Get-ClearCProp $Target 'base' ''
    if ([string]::IsNullOrWhiteSpace($baseRaw)) { return }
    $baseObj = Get-ClearCValidRoot $baseRaw
    if (-not $baseObj.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过 root（" + $baseObj.Reason + "）: " + $baseObj.Path); return }
    $base = $baseObj.Path
    if (-not (Test-ClearCDirExists $base)) { Add-ClearCNote -Stats $Stats -Message ("未发现: " + $base); return }
    $glob = [string](Get-ClearCProp $Target 'profileGlob' '*')
    $caches = @($Target.caches)
    try { $profiles = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $base))) } catch { return }
    foreach ($pd in $profiles) {
        $prof = ConvertFrom-ClearCExtendedPath $pd
        if (-not ([System.IO.Path]::GetFileName($prof) -like $glob)) { continue }
        foreach ($c in $caches) {
            $cand = Join-Path $prof $c
            if (-not (Test-ClearCDirExists $cand)) { continue }
            $vr = Get-ClearCValidRoot $cand
            if (-not $vr.Ok) { continue }
            Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
        }
    }
}

function Invoke-ClearCNamedDirsTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $baseRaw = Get-ClearCProp $Target 'base' ''
    if ([string]::IsNullOrWhiteSpace($baseRaw)) { return }
    $baseObj = Get-ClearCValidRoot $baseRaw
    if (-not $baseObj.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过 root（" + $baseObj.Reason + "）: " + $baseObj.Path); return }
    $base = $baseObj.Path
    if (-not (Test-ClearCDirExists $base)) { return }
    $names = @($Target.dirNames)
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($base)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try { $children = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $dir))) } catch { continue }
        foreach ($ch in $children) {
            $full = ConvertFrom-ClearCExtendedPath $ch
            try { $attr = [System.IO.File]::GetAttributes($ch) } catch { continue }
            if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if (Test-ClearCProtectedPath $full) { continue }
            $n = [System.IO.Path]::GetFileName($full)
            $matched = $false
            foreach ($nm in $names) { if ($n -ieq $nm) { $matched = $true; break } }
            if ($matched) {
                $vr = Get-ClearCValidRoot $full
                if ($vr.Ok) {
                    Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
                }
            } else {
                $stack.Push($full)
            }
        }
    }
}

function Invoke-ClearCOldVersionsTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $appsRaw = Get-ClearCProp $Target 'appsPath' ''
    if ([string]::IsNullOrWhiteSpace($appsRaw)) { return }
    $rootObj = Get-ClearCValidRoot $appsRaw
    if (-not $rootObj.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过 Apps 根（" + $rootObj.Reason + "）: " + $rootObj.Path); return }
    $root = $rootObj.Path
    if (-not (Test-ClearCDirExists $root)) { Add-ClearCNote -Stats $Stats -Message ("未发现: " + $root); return }
    $dirs = @()
    try { $dirs = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $root))) } catch { $Stats['Errors']++; return }
    $current = $null
    $currentVer = $null
    $parsed = @()
    foreach ($d in $dirs) {
        $full = ConvertFrom-ClearCExtendedPath $d
        $name = [System.IO.Path]::GetFileName($full)
        try { $v = [version]$name } catch { continue }
        $parsed += [pscustomobject]@{ Path = $full; Version = $v; Name = $name }
        if ($null -eq $currentVer -or $v -gt $currentVer) { $currentVer = $v; $current = $full }
    }
    if ($null -eq $current) { return }
    $cutoff = [datetime]::MinValue
    if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
    foreach ($p in $parsed) {
        if ($p.Path.Equals($current, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($p.Version -ge $currentVer) { continue }
        try { $attr = [System.IO.File]::GetAttributes((ConvertTo-ClearCExtendedPath $p.Path)) } catch { continue }
        if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        $di = [System.IO.DirectoryInfo]::new((ConvertTo-ClearCExtendedPath $p.Path))
        if ($di.LastWriteTime -ge $cutoff) { continue }
        $chk = Test-ClearCPathAllowed -Path $p.Path -Root $root
        if (-not $chk.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过旧版本（" + $chk.Reason + "）: " + $p.Path); continue }
        Invoke-ClearCDirContents -Dir $p.Path -Root $root -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $true
    }
}

function Invoke-ClearCSteamShaderTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $steamPath = $null
    foreach ($k in @('HKCU:\SOFTWARE\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $p = Get-ItemProperty -LiteralPath $k -ErrorAction Stop
            $cand = $null
            if ($null -ne (Get-ClearCProp $p 'SteamPath' $null)) { $cand = $p.SteamPath }
            if ([string]::IsNullOrWhiteSpace($cand) -and $null -ne (Get-ClearCProp $p 'InstallPath' $null)) { $cand = $p.InstallPath }
            if (-not [string]::IsNullOrWhiteSpace($cand)) { $steamPath = ConvertTo-ClearCNormalPath $cand; break }
        } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($steamPath)) { Add-ClearCNote -Stats $Stats -Message "未发现 Steam 安装路径"; return }
    $libraries = New-Object System.Collections.Generic.List[string]
    [void]$libraries.Add($steamPath)
    $vdfCandidates = @((Join-Path $steamPath 'steamapps\libraryfolders.vdf'), (Join-Path $steamPath 'config\libraryfolders.vdf'))
    foreach ($vdf in $vdfCandidates) {
        if (-not (Test-ClearCFileExists $vdf)) { continue }
        try {
            $text = [System.IO.File]::ReadAllText((ConvertTo-ClearCExtendedPath $vdf))
            foreach ($m in [regex]::Matches($text, '"path"\s+"([^"]+)"')) {
                $lib = $m.Groups[1].Value.Replace('\\', '\')
                try { $lib = ConvertTo-ClearCNormalPath $lib } catch { continue }
                if (-not $libraries.Contains($lib)) { [void]$libraries.Add($lib) }
            }
        } catch { }
    }
    $foundC = $false
    foreach ($lib in $libraries) {
        $rootDrive = ''
        try { $rootDrive = [System.IO.Path]::GetPathRoot($lib) } catch { }
        if (-not $rootDrive.Equals('C:\', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $foundC = $true
        $sc = Join-Path $lib 'steamapps\shadercache'
        if (-not (Test-ClearCDirExists $sc)) { continue }
        $vr = Get-ClearCValidRoot $sc
        if (-not $vr.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过 shadercache（" + $vr.Reason + "）: " + $sc); continue }
        Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
    }
    if (-not $foundC) { Add-ClearCNote -Stats $Stats -Message "仅处理 C 盘默认 Steam 库；其他盘库请自行确认后处理" }
}

function Invoke-ClearCUwpTempStateTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $baseRaw = Get-ClearCProp $Target 'base' ''
    if ([string]::IsNullOrWhiteSpace($baseRaw)) { return }
    $baseObj = Get-ClearCValidRoot $baseRaw
    if (-not $baseObj.Ok) { Add-ClearCNote -Stats $Stats -Message ("跳过 Packages 根（" + $baseObj.Reason + "）: " + $baseObj.Path); return }
    $base = $baseObj.Path
    if (-not (Test-ClearCDirExists $base)) { return }
    try { $pkgs = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $base))) } catch { return }
    $count = 0
    foreach ($p in $pkgs) {
        $pkg = ConvertFrom-ClearCExtendedPath $p
        $name = [System.IO.Path]::GetFileName($pkg)
        if ($name -match '^Microsoft(Windows)?\.') { continue }
        $ts = Join-Path $pkg 'TempState'
        if (-not (Test-ClearCDirExists $ts)) { continue }
        $vr = Get-ClearCValidRoot $ts
        if (-not $vr.Ok) { continue }
        Invoke-ClearCDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
        $count++
    }
    if ($count -eq 0) { Add-ClearCNote -Stats $Stats -Message "未发现非 Microsoft 包的 TempState" }
}

function Get-ClearCRecycleBinStats {
    $result = [ordered]@{ Items = 0; Bytes = [int64]0; Error = $null }
    try {
        $shell = New-Object -ComObject Shell.Application
        $rb = $shell.Namespace(10)
        if ($null -ne $rb) {
            foreach ($it in @($rb.Items())) {
                $result.Items++
                try { $result.Bytes += [int64]$it.Size } catch { }
            }
        }
    } catch {
        $result.Error = $_.Exception.Message
    }
    return [pscustomobject]$result
}
