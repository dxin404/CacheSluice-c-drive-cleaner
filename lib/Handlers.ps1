# CacheSluice - target handlers and file operations.
# Pure in-process PowerShell/.NET. This file never invokes external executables.

Set-StrictMode -Version 2.0
if (-not (Get-Command Expand-CacheSluiceRulePath -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'PathGuard.ps1')
}

$script:CacheSluiceManifestEnabled = $false
$script:CacheSluiceManifestRows = New-Object System.Collections.Generic.List[object]
$script:CacheSluiceEvents = New-Object System.Collections.Generic.List[string]

function New-CacheSluiceStats {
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

function Add-CacheSluiceNote {
    param($Stats, [string]$Message)
    if ($null -eq $Stats -or [string]::IsNullOrWhiteSpace($Message)) { return }
    if (-not $Stats['Notes'].Contains($Message)) { [void]$Stats['Notes'].Add($Message) }
}

function Add-CacheSluiceEvent {
    param([string]$Message)
    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $Message
    [void]$script:CacheSluiceEvents.Add($line)
}

function Add-CacheSluiceManifestRow {
    param([string]$RuleId, [string]$Path, [int64]$Size, [string]$Status)
    if (-not $script:CacheSluiceManifestEnabled) { return }
    [void]$script:CacheSluiceManifestRows.Add([pscustomobject]@{
        RuleId = $RuleId
        Path = $Path
        SizeBytes = $Size
        Status = $Status
        Timestamp = (Get-Date).ToString('o')
    })
}

function Merge-CacheSluiceStats {
    param($Into, $From)
    foreach ($k in @('PlannedFiles', 'PlannedBytes', 'DeletedFiles', 'DeletedBytes', 'SkippedFiles', 'SkippedBytes', 'Errors')) {
        $Into[$k] = [int64]$Into[$k] + [int64]$From[$k]
    }
    foreach ($n in $From['Notes']) { Add-CacheSluiceNote -Stats $Into -Message $n }
}

function Format-CacheSluiceBytes {
    param([int64]$Bytes)
    if ($Bytes -ge 1073741824) { return ('{0:N2} GB' -f ($Bytes / 1073741824.0)) }
    if ($Bytes -ge 1048576) { return ('{0:N1} MB' -f ($Bytes / 1048576.0)) }
    if ($Bytes -ge 1024) { return ('{0:N1} KB' -f ($Bytes / 1024.0)) }
    return ("$Bytes B")
}

function Get-CacheSluicePathSize {
    param([string]$Path)
    try {
        if ([System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $Path))) {
            $m = Get-CacheSluiceTreeMeta -Path $Path
            return [int64]$m.Bytes
        }
        if ([System.IO.File]::Exists((ConvertTo-CacheSluiceExtendedPath $Path))) {
            $fi = [System.IO.FileInfo]::new((ConvertTo-CacheSluiceExtendedPath $Path))
            return [int64]$fi.Length
        }
    } catch { }
    return [int64]0
}

# Validate and normalize a cache root. Returns object { Ok, Path, Reason }.
function Get-CacheSluiceValidRoot {
    param([string]$RawPath)
    try { $p = Expand-CacheSluiceRulePath $RawPath } catch { return [pscustomobject]@{ Ok = $false; Path = $RawPath; Reason = 'bad-token' } }
    $chk = Test-CacheSluicePathAllowed -Path $p -Root $p -AllowRoot
    return [pscustomobject]@{ Ok = $chk.Ok; Path = $p; Reason = $chk.Reason }
}

function Test-CacheSluiceDirExists {
    param([string]$Path)
    try { return [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $Path)) } catch { return $false }
}

function Test-CacheSluiceFileExists {
    param([string]$Path)
    try { return [System.IO.File]::Exists((ConvertTo-CacheSluiceExtendedPath $Path)) } catch { return $false }
}

# File is already counted as planned. Apply deletion and increment deleted/skipped/errors.
function Invoke-CacheSluiceFileAction {
    param(
        [string]$Path,
        [string]$Root,
        [hashtable]$Stats,
        [string]$RuleId,
        [int64]$Size,
        [bool]$Apply
    )
    if (-not (Test-CacheSluiceWithinRoot -Path $Path -Root $Root)) {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-outside-root'
        return
    }
    if (-not $Apply) {
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'planned'
        return
    }
    $ext = ConvertTo-CacheSluiceExtendedPath $Path
    try {
        $attr = [System.IO.File]::GetAttributes($ext)
        if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            $Stats['SkippedFiles']++
            $Stats['SkippedBytes'] += $Size
            Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-reparse'
            return
        }
        if (($attr -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
            $newAttr = [System.IO.FileAttributes]([int]$attr -band (-bnot [int][System.IO.FileAttributes]::ReadOnly))
            [System.IO.File]::SetAttributes($ext, $newAttr)
        }
        [System.IO.File]::Delete($ext)
        $Stats['DeletedFiles']++
        $Stats['DeletedBytes'] += $Size
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'deleted'
    } catch [System.IO.FileNotFoundException] {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-CacheSluiceNote -Stats $Stats -Message '部分文件在清理时已不存在/被移动，已跳过'
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-missing'
    } catch [System.IO.IOException] {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-CacheSluiceNote -Stats $Stats -Message '部分文件被占用/锁定，已跳过（关闭对应应用后重试）'
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-locked'
    } catch [System.UnauthorizedAccessException] {
        $Stats['SkippedFiles']++
        $Stats['SkippedBytes'] += $Size
        Add-CacheSluiceNote -Stats $Stats -Message '部分缓存文件被占用或无权限，已跳过；请关闭对应程序或检查安全软件后重试'
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'skipped-access'
    } catch {
        $Stats['Errors']++
        Add-CacheSluiceNote -Stats $Stats -Message ("删除失败: " + $Path + " (" + $_.Exception.Message + ")")
        Add-CacheSluiceManifestRow -RuleId $RuleId -Path $Path -Size $Size -Status 'error'
    }
}

function Invoke-CacheSluiceDirContents {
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
    if (-not (Test-CacheSluiceWithinRoot -Path $Dir -Root $Root)) {
        $Stats['Errors']++
        Add-CacheSluiceNote -Stats $Stats -Message ("内部错误：目录不在规则根内 " + $Dir)
        return
    }
    if (Test-CacheSluiceProtectedPath $Dir) { return }
    # Shared global user-data policy: the candidate directory's own name segment
    # must not be a user-data name/extension either.
    try { if (Test-CacheSluiceUserDataName -Name ([System.IO.Path]::GetFileName((ConvertTo-CacheSluiceNormalPath $Dir)))) { return } } catch { }
    $extDir = ConvertTo-CacheSluiceExtendedPath $Dir
    try {
        $di = [System.IO.DirectoryInfo]::new($extDir)
        $items = @($di.EnumerateFileSystemInfos())
    } catch {
        $Stats['Errors']++
        Add-CacheSluiceNote -Stats $Stats -Message ("无法读取目录: " + $Dir + " (" + $_.Exception.Message + ")")
        return
    }
    foreach ($it in $items) {
        $full = ConvertFrom-CacheSluiceExtendedPath $it.FullName
        if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        if (Test-CacheSluiceNeverMatch -FullPath $full -Root $Root -Name ([string]$it.Name) -Patterns $ExcludeNames) { continue }
        if (Test-CacheSluiceUserDataName -Name ([string]$it.Name)) { continue }
        if (Test-CacheSluiceProtectedPath $full) { continue }
        if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
            Invoke-CacheSluiceDirContents -Dir $full -Root $Root -Apply $Apply -Cutoff $Cutoff -MinAge $MinAge -ExcludeNames $ExcludeNames -Stats $Stats -RuleId $RuleId -RemoveRoot $true
        } else {
            if ($MinAge -gt 0 -and $it.LastWriteTime -ge $Cutoff) { continue }
            $len = [int64]$it.Length
            $Stats['PlannedFiles']++
            $Stats['PlannedBytes'] += $len
            Invoke-CacheSluiceFileAction -Path $full -Root $Root -Stats $Stats -RuleId $RuleId -Size $len -Apply $Apply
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

function Invoke-CacheSluiceAgedFiles {
    param(
        [string]$Dir,
        [string]$Root,
        [string[]]$Patterns,
        [datetime]$Cutoff,
        [bool]$Apply,
        [hashtable]$Stats,
        [string]$RuleId
    )
    if (-not (Test-CacheSluiceWithinRoot -Path $Dir -Root $Root)) { $Stats['Errors']++; return }
    if (Test-CacheSluiceProtectedPath $Dir) { return }
    $extDir = ConvertTo-CacheSluiceExtendedPath $Dir
    try {
        $di = [System.IO.DirectoryInfo]::new($extDir)
        $items = @($di.EnumerateFileSystemInfos())
    } catch {
        $Stats['Errors']++
        Add-CacheSluiceNote -Stats $Stats -Message ("无法读取目录: " + $Dir + " (" + $_.Exception.Message + ")")
        return
    }
    foreach ($it in $items) {
        $full = ConvertFrom-CacheSluiceExtendedPath $it.FullName
        if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        if (Test-CacheSluiceProtectedPath $full) { continue }
        if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
            Invoke-CacheSluiceAgedFiles -Dir $full -Root $Root -Patterns $Patterns -Cutoff $Cutoff -Apply $Apply -Stats $Stats -RuleId $RuleId
        } else {
            $match = $false
            foreach ($pat in $Patterns) { if ($it.Name -like $pat) { $match = $true; break } }
            if (-not $match) { continue }
            if ($it.LastWriteTime -ge $Cutoff) { continue }
            $len = [int64]$it.Length
            $Stats['PlannedFiles']++
            $Stats['PlannedBytes'] += $len
            Invoke-CacheSluiceFileAction -Path $full -Root $Root -Stats $Stats -RuleId $RuleId -Size $len -Apply $Apply
        }
    }
}

# ---- handlers ----

function Invoke-CacheSluiceContentsTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $excludes = @()
    if ($null -ne (Get-CacheSluiceProp $Target 'excludeNames' $null)) { $excludes = @($Target.excludeNames) }
    foreach ($raw in @($Target.paths)) {
        $rootObj = Get-CacheSluiceValidRoot $raw
        if (-not $rootObj.Ok) {
            Add-CacheSluiceNote -Stats $Stats -Message ("跳过根（" + $rootObj.Reason + "）: " + $rootObj.Path)
            continue
        }
        if (-not (Test-CacheSluiceDirExists $rootObj.Path)) {
            Add-CacheSluiceNote -Stats $Stats -Message ("未发现: " + $rootObj.Path)
            continue
        }
        $cutoff = [datetime]::MinValue
        if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
        Invoke-CacheSluiceDirContents -Dir $rootObj.Path -Root $rootObj.Path -Apply $Apply -Cutoff $cutoff -MinAge $Age -ExcludeNames $excludes -Stats $Stats -RuleId $RuleId -RemoveRoot $false
    }
}

function Invoke-CacheSluiceAgedTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $patterns = @()
    if ($null -ne (Get-CacheSluiceProp $Target 'patterns' $null)) { $patterns = @($Target.patterns) }
    if ($patterns.Count -eq 0) { $patterns = @('*') }
    $cutoff = [datetime]::MinValue
    if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
    foreach ($raw in @($Target.paths)) {
        $rootObj = Get-CacheSluiceValidRoot $raw
        if (-not $rootObj.Ok) {
            Add-CacheSluiceNote -Stats $Stats -Message ("跳过根（" + $rootObj.Reason + "）: " + $rootObj.Path)
            continue
        }
        if (-not (Test-CacheSluiceDirExists $rootObj.Path)) {
            Add-CacheSluiceNote -Stats $Stats -Message ("未发现: " + $rootObj.Path)
            continue
        }
        Invoke-CacheSluiceAgedFiles -Dir $rootObj.Path -Root $rootObj.Path -Patterns $patterns -Cutoff $cutoff -Apply $Apply -Stats $Stats -RuleId $RuleId
    }
}

function Invoke-CacheSluiceTempTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $cutoff = (Get-Date).AddDays(-$Age)
    $currentTemp = ''
    try { if (-not [string]::IsNullOrWhiteSpace($env:TEMP)) { $currentTemp = ConvertTo-CacheSluiceNormalPath $env:TEMP } } catch { }
    foreach ($raw in @($Target.paths)) {
        $rootObj = Get-CacheSluiceValidRoot $raw
        if (-not $rootObj.Ok) {
            Add-CacheSluiceNote -Stats $Stats -Message ("跳过根（" + $rootObj.Reason + "）: " + $rootObj.Path)
            continue
        }
        $root = $rootObj.Path
        if (-not (Test-CacheSluiceDirExists $root)) {
            Add-CacheSluiceNote -Stats $Stats -Message ("未发现: " + $root)
            continue
        }
        $extRoot = ConvertTo-CacheSluiceExtendedPath $root
        try {
            $di = [System.IO.DirectoryInfo]::new($extRoot)
            $entries = @($di.EnumerateFileSystemInfos())
        } catch {
            $Stats['Errors']++
            Add-CacheSluiceNote -Stats $Stats -Message ("无法读取 Temp: " + $root)
            continue
        }
        foreach ($e in $entries) {
            $full = ConvertFrom-CacheSluiceExtendedPath $e.FullName
            if (($e.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if (Test-CacheSluiceProtectedPath $full) { continue }
            if (-not (Test-CacheSluiceWithinRoot -Path $full -Root $root)) { continue }
            if ($currentTemp -and -not $currentTemp.Equals($root, [System.StringComparison]::OrdinalIgnoreCase) -and (Test-CacheSluiceWithinRoot -Path $currentTemp -Root $root)) {
                if ($full.Equals($currentTemp, [System.StringComparison]::OrdinalIgnoreCase) -or (Test-CacheSluiceWithinRoot -Path $full -Root $currentTemp)) {
                    continue
                }
            }
            if (($e.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $meta = $null
                try { $meta = Get-CacheSluiceTreeMeta -Path $full } catch { $Stats['Errors']++; Add-CacheSluiceNote -Stats $Stats -Message ("无法读取临时目录: " + $full); continue }
                if ($null -eq $meta) { continue }
                if ($meta.Reparse) {
                    Add-CacheSluiceNote -Stats $Stats -Message ("跳过含重解析点的目录: " + $full)
                    continue
                }
                if ($meta.Newest -ge $cutoff) {
                    $newestAge = ((Get-Date) - $meta.Newest).TotalDays
                    if ($newestAge -lt 1 -and $meta.Bytes -ge 5242880) {
                        Add-CacheSluiceNote -Stats $Stats -Message ("跳过活跃目录: " + [System.IO.Path]::GetFileName($full) + " (" + (Format-CacheSluiceBytes $meta.Bytes) + ")")
                    }
                    continue
                }
                Invoke-CacheSluiceDirContents -Dir $full -Root $root -Apply $Apply -Cutoff $cutoff -MinAge $Age -ExcludeNames @() -Stats $Stats -RuleId $RuleId -RemoveRoot $true
            } else {
                if ($e.LastWriteTime -ge $cutoff) { continue }
                $len = [int64]$e.Length
                $Stats['PlannedFiles']++
                $Stats['PlannedBytes'] += $len
                Invoke-CacheSluiceFileAction -Path $full -Root $root -Stats $Stats -RuleId $RuleId -Size $len -Apply $Apply
            }
        }
    }
}

function Get-CacheSluiceProfileDirs {
    param([string]$Base)
    $res = New-Object System.Collections.Generic.List[string]
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-CacheSluiceDirExists $Base)) { return @() }
    $ls = Join-Path $Base 'Local State'
    if (Test-CacheSluiceFileExists $ls) {
        try {
            $json = [System.IO.File]::ReadAllText((ConvertTo-CacheSluiceExtendedPath $ls)) | ConvertFrom-Json
            $ic = Get-CacheSluiceProp (Get-CacheSluiceProp $json 'profile' $null) 'info_cache' $null
            if ($null -ne $ic) {
                foreach ($p in $ic.PSObject.Properties) {
                    $profileName = [string]$p.Name
                    if ([string]::IsNullOrWhiteSpace($profileName) -or $profileName -eq '.' -or $profileName -eq '..') { continue }
                    if ($profileName.IndexOfAny([char[]]@('\', '/', ':', '*', '?', '"', '<', '>', '|')) -ge 0) { continue }
                    try {
                        $cand = ConvertTo-CacheSluiceNormalPath (Join-Path $Base $profileName)
                        if (-not (Test-CacheSluiceWithinRoot -Path $cand -Root $Base)) { continue }
                    } catch { continue }
                    if ((Test-CacheSluiceDirExists $cand) -and $seen.Add($cand)) { [void]$res.Add($cand) }
                }
            }
        } catch { }
    }
    try {
        foreach ($d in [System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $Base))) {
            $n = [System.IO.Path]::GetFileName($d)
            if ($n -eq 'Default' -or $n -eq 'Guest Profile' -or $n -match '^Profile \d+$') {
                $p = ConvertFrom-CacheSluiceExtendedPath $d
                if ($seen.Add($p)) { [void]$res.Add($p) }
            }
        }
    } catch { }
    return $res.ToArray()
}

function Invoke-CacheSluiceChromiumTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $profileCaches = @()
    if ($null -ne (Get-CacheSluiceProp $Target 'profileCaches' $null)) { $profileCaches = @($Target.profileCaches) }
    $baseCaches = @()
    if ($null -ne (Get-CacheSluiceProp $Target 'baseCaches' $null)) { $baseCaches = @($Target.baseCaches) }
    $seenRoots = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($rawBase in @($Target.bases)) {
        $baseObj = Get-CacheSluiceValidRoot $rawBase
        if (-not $baseObj.Ok) {
            Add-CacheSluiceNote -Stats $Stats -Message ("跳过浏览器根（" + $baseObj.Reason + "）: " + $baseObj.Path)
            continue
        }
        $base = $baseObj.Path
        if (-not (Test-CacheSluiceDirExists $base)) { continue }
        $profiles = Get-CacheSluiceProfileDirs -Base $base
        foreach ($prof in $profiles) {
            if (-not (Test-CacheSluiceWithinRoot -Path $prof -Root $base)) { continue }
            foreach ($c in $profileCaches) {
                $cand = ''
                try { $cand = ConvertTo-CacheSluiceNormalPath (Join-Path $prof $c) } catch { continue }
                if (-not (Test-CacheSluiceWithinRoot -Path $cand -Root $base)) { continue }
                if (-not (Test-CacheSluiceDirExists $cand)) { continue }
                if (-not $seenRoots.Add($cand)) { continue }
                $vr = Get-CacheSluiceValidRoot $cand
                if (-not $vr.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过缓存根（" + $vr.Reason + "）: " + $cand); continue }
                $pa = Test-CacheSluicePathAllowed -Path $vr.Path -Root $base
                if (-not $pa.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过缓存根（" + $pa.Reason + "）: " + $cand); continue }
                $cutoff = [datetime]::MinValue
                if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
                Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff $cutoff -MinAge $Age -Stats $Stats -RuleId $RuleId -RemoveRoot $false
            }
        }
        foreach ($c in $baseCaches) {
            $cand = ''
            try { $cand = ConvertTo-CacheSluiceNormalPath (Join-Path $base $c) } catch { continue }
            if (-not (Test-CacheSluiceWithinRoot -Path $cand -Root $base)) { continue }
            if (-not (Test-CacheSluiceDirExists $cand)) { continue }
            if (-not $seenRoots.Add($cand)) { continue }
            $vr = Get-CacheSluiceValidRoot $cand
            if (-not $vr.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过缓存根（" + $vr.Reason + "）: " + $cand); continue }
            $pa = Test-CacheSluicePathAllowed -Path $vr.Path -Root $base
            if (-not $pa.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过缓存根（" + $pa.Reason + "）: " + $cand); continue }
            $cutoff = [datetime]::MinValue
            if ($Age -gt 0) { $cutoff = (Get-Date).AddDays(-$Age) }
            Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff $cutoff -MinAge $Age -Stats $Stats -RuleId $RuleId -RemoveRoot $false
        }
    }
}

function Invoke-CacheSluiceFirefoxTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $caches = @()
    if ($null -ne (Get-CacheSluiceProp $Target 'profileCaches' $null)) { $caches = @($Target.profileCaches) }
    foreach ($rawBase in @($Target.bases)) {
        $baseObj = Get-CacheSluiceValidRoot $rawBase
        if (-not $baseObj.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 Firefox 根（" + $baseObj.Reason + "）: " + $baseObj.Path); continue }
        $base = $baseObj.Path
        if (-not (Test-CacheSluiceDirExists $base)) { continue }
        try { $profiles = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $base))) } catch { continue }
        foreach ($pd in $profiles) {
            $prof = ConvertFrom-CacheSluiceExtendedPath $pd
            foreach ($c in $caches) {
                $cand = Join-Path $prof $c
                if (-not (Test-CacheSluiceDirExists $cand)) { continue }
                $vr = Get-CacheSluiceValidRoot $cand
                if (-not $vr.Ok) { continue }
                Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
            }
        }
    }
}

function Invoke-CacheSluiceProfileCachesTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $baseRaw = Get-CacheSluiceProp $Target 'base' ''
    if ([string]::IsNullOrWhiteSpace($baseRaw)) { return }
    $baseObj = Get-CacheSluiceValidRoot $baseRaw
    if (-not $baseObj.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 root（" + $baseObj.Reason + "）: " + $baseObj.Path); return }
    $base = $baseObj.Path
    if (-not (Test-CacheSluiceDirExists $base)) { Add-CacheSluiceNote -Stats $Stats -Message ("未发现: " + $base); return }
    $glob = [string](Get-CacheSluiceProp $Target 'profileGlob' '*')
    $caches = @($Target.caches)
    try { $profiles = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $base))) } catch { return }
    foreach ($pd in $profiles) {
        $prof = ConvertFrom-CacheSluiceExtendedPath $pd
        if (-not ([System.IO.Path]::GetFileName($prof) -like $glob)) { continue }
        foreach ($c in $caches) {
            $cand = Join-Path $prof $c
            if (-not (Test-CacheSluiceDirExists $cand)) { continue }
            $vr = Get-CacheSluiceValidRoot $cand
            if (-not $vr.Ok) { continue }
            Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
        }
    }
}

function Invoke-CacheSluiceNamedDirsTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $baseRaw = Get-CacheSluiceProp $Target 'base' ''
    if ([string]::IsNullOrWhiteSpace($baseRaw)) { return }
    $baseObj = Get-CacheSluiceValidRoot $baseRaw
    if (-not $baseObj.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 root（" + $baseObj.Reason + "）: " + $baseObj.Path); return }
    $base = $baseObj.Path
    if (-not (Test-CacheSluiceDirExists $base)) { return }
    $names = @($Target.dirNames)
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($base)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try { $children = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $dir))) } catch { continue }
        foreach ($ch in $children) {
            $full = ConvertFrom-CacheSluiceExtendedPath $ch
            try { $attr = [System.IO.File]::GetAttributes($ch) } catch { continue }
            if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            if (Test-CacheSluiceProtectedPath $full) { continue }
            $n = [System.IO.Path]::GetFileName($full)
            $matched = $false
            foreach ($nm in $names) { if ($n -ieq $nm) { $matched = $true; break } }
            if ($matched) {
                $vr = Get-CacheSluiceValidRoot $full
                if ($vr.Ok) {
                    Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
                }
            } else {
                $stack.Push($full)
            }
        }
    }
}

function Invoke-CacheSluiceOldVersionsTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $appsRaw = Get-CacheSluiceProp $Target 'appsPath' ''
    if ([string]::IsNullOrWhiteSpace($appsRaw)) { return }
    $rootObj = Get-CacheSluiceValidRoot $appsRaw
    if (-not $rootObj.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 Apps 根（" + $rootObj.Reason + "）: " + $rootObj.Path); return }
    $root = $rootObj.Path
    if (-not (Test-CacheSluiceDirExists $root)) { Add-CacheSluiceNote -Stats $Stats -Message ("未发现: " + $root); return }
    $dirs = @()
    try { $dirs = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $root))) } catch { $Stats['Errors']++; return }
    $current = $null
    $currentVer = $null
    $parsed = @()
    foreach ($d in $dirs) {
        $full = ConvertFrom-CacheSluiceExtendedPath $d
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
        try { $attr = [System.IO.File]::GetAttributes((ConvertTo-CacheSluiceExtendedPath $p.Path)) } catch { continue }
        if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        $di = [System.IO.DirectoryInfo]::new((ConvertTo-CacheSluiceExtendedPath $p.Path))
        if ($di.LastWriteTime -ge $cutoff) { continue }
        $chk = Test-CacheSluicePathAllowed -Path $p.Path -Root $root
        if (-not $chk.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过旧版本（" + $chk.Reason + "）: " + $p.Path); continue }
        Invoke-CacheSluiceDirContents -Dir $p.Path -Root $root -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $true
    }
}

function Invoke-CacheSluiceSteamShaderTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $steamPath = $null
    foreach ($k in @('HKCU:\SOFTWARE\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $p = Get-ItemProperty -LiteralPath $k -ErrorAction Stop
            $cand = $null
            if ($null -ne (Get-CacheSluiceProp $p 'SteamPath' $null)) { $cand = $p.SteamPath }
            if ([string]::IsNullOrWhiteSpace($cand) -and $null -ne (Get-CacheSluiceProp $p 'InstallPath' $null)) { $cand = $p.InstallPath }
            if (-not [string]::IsNullOrWhiteSpace($cand)) { $steamPath = ConvertTo-CacheSluiceNormalPath $cand; break }
        } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($steamPath)) { Add-CacheSluiceNote -Stats $Stats -Message "未发现 Steam 安装路径"; return }
    $libraries = New-Object System.Collections.Generic.List[string]
    [void]$libraries.Add($steamPath)
    $vdfCandidates = @((Join-Path $steamPath 'steamapps\libraryfolders.vdf'), (Join-Path $steamPath 'config\libraryfolders.vdf'))
    foreach ($vdf in $vdfCandidates) {
        if (-not (Test-CacheSluiceFileExists $vdf)) { continue }
        try {
            $text = [System.IO.File]::ReadAllText((ConvertTo-CacheSluiceExtendedPath $vdf))
            foreach ($m in [regex]::Matches($text, '"path"\s+"([^"]+)"')) {
                $lib = $m.Groups[1].Value.Replace('\\', '\')
                try { $lib = ConvertTo-CacheSluiceNormalPath $lib } catch { continue }
                if (-not $libraries.Contains($lib)) { [void]$libraries.Add($lib) }
            }
        } catch { }
    }
    $foundAny = $false
    foreach ($lib in @($libraries | Select-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace($lib)) { continue }
        try { $lib = ConvertTo-CacheSluiceNormalPath $lib } catch { continue }
        if (-not (Test-CacheSluiceAllowedDrive -Path $lib)) {
            Add-CacheSluiceNote -Stats $Stats -Message ("跳过非本地固定盘的 Steam 库: " + $lib)
            continue
        }
        $foundAny = $true
        $sc = Join-Path $lib 'steamapps\shadercache'
        if (-not (Test-CacheSluiceDirExists $sc)) { continue }
        $vr = Get-CacheSluiceValidRoot $sc
        if (-not $vr.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 shadercache（" + $vr.Reason + "）: " + $sc); continue }
        $allowed = Test-CacheSluicePathAllowed -Path $vr.Path -Root (Join-Path $lib 'steamapps\shadercache') -AllowRoot
        if (-not $allowed.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 shadercache（" + $allowed.Reason + "）: " + $sc); continue }
        Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
    }
    if (-not $foundAny) { Add-CacheSluiceNote -Stats $Stats -Message "未发现可用的本地 Steam 库" }
}

function Invoke-CacheSluiceUwpTempStateTarget {
    param($Target, [double]$Age, [bool]$Apply, [hashtable]$Stats, [string]$RuleId)
    $baseRaw = Get-CacheSluiceProp $Target 'base' ''
    if ([string]::IsNullOrWhiteSpace($baseRaw)) { return }
    $baseObj = Get-CacheSluiceValidRoot $baseRaw
    if (-not $baseObj.Ok) { Add-CacheSluiceNote -Stats $Stats -Message ("跳过 Packages 根（" + $baseObj.Reason + "）: " + $baseObj.Path); return }
    $base = $baseObj.Path
    if (-not (Test-CacheSluiceDirExists $base)) { return }
    try { $pkgs = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $base))) } catch { return }
    $count = 0
    foreach ($p in $pkgs) {
        $pkg = ConvertFrom-CacheSluiceExtendedPath $p
        $name = [System.IO.Path]::GetFileName($pkg)
        if ($name -match '^Microsoft(Windows)?\.') { continue }
        $ts = Join-Path $pkg 'TempState'
        if (-not (Test-CacheSluiceDirExists $ts)) { continue }
        $vr = Get-CacheSluiceValidRoot $ts
        if (-not $vr.Ok) { continue }
        Invoke-CacheSluiceDirContents -Dir $vr.Path -Root $vr.Path -Apply $Apply -Cutoff ([datetime]::MinValue) -MinAge 0 -Stats $Stats -RuleId $RuleId -RemoveRoot $false
        $count++
    }
    if ($count -eq 0) { Add-CacheSluiceNote -Stats $Stats -Message "未发现非 Microsoft 包的 TempState" }
}

function Get-CacheSluiceRecycleBinStats {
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
