# CacheSluice - KB content classifier wrapper (advisory only, standard).
# Pure in-process PowerShell/.NET. Samples at most 4 KB per file, up to a few
# files per candidate. No network, no external processes, no data upload.
# The content model only adds advisory evidence (content* fields). It never
# bypasses PathGuard/never lists/running checks and never blocks/downgrades a
# candidate (ContentVeto is always false).

Set-StrictMode -Version 2.0

$script:CacheSluiceContentMetaCache = @{}
$script:CacheSluiceContentFilesPerCandidate = 12
$script:CacheSluiceContentEnumerateLimit = 240

function New-CacheSluiceContentNeutral {
    param([string]$Reason = '', [string]$ModelVersion = '')
    return [pscustomobject]@{
        Available = $false
        ContentClass = ''
        ContentSafety = ''
        ContentHint = ''
        ContentScore = [double]0
        ContentReason = $Reason
        ContentModelVersion = $ModelVersion
        ContentFilesAnalyzed = 0
        MeanCleanScore = [double]0
        MaxBlockProbability = [double]0
        BlockFiles = 0
        SampledFiles = 0
    }
}

function Get-CacheSluiceContentModelMeta {
    param([Parameter(Mandatory = $true)][string]$ModelFile)
    try {
        $full = [System.IO.Path]::GetFullPath($ModelFile)
        if (-not [System.IO.File]::Exists($full)) { return $null }
        $stamp = [System.IO.File]::GetLastWriteTimeUtc($full).Ticks
    } catch { return $null }
    $key = $full + '|' + $stamp
    if ($script:CacheSluiceContentMetaCache.ContainsKey($key)) { return $script:CacheSluiceContentMetaCache[$key] }
    try {
        $m = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ([int]$m.schemaVersion -ne 3) { return $null }
        if ([string]$m.architecture -ne 'byte-seg-conv1d-v3') { return $null }
        if ([string]$m.modelType -ne 'kb-byte-seg-cnn1d') { return $null }
        if ([int]$m.inputBytes -ne 4096 -or [int]$m.segments -ne 4 -or [int]$m.segmentBytes -ne 1024) { return $null }
        if ($null -eq $m.thresholds -or $null -eq $m.temperature) { return $null }
        if ($null -eq $m.labels -or @($m.labels.fine).Count -ne 22 -or @($m.labels.fineToClass).Count -ne 22) { return $null }
        if ($null -ne $m.labels.PSObject.Properties['safety']) { return $null }
        if ($null -eq $m.features) { return $null }
        $fk = [string]$m.features.kind; $fd = [int]$m.features.dim
        $kwCount = if ($null -ne $m.features.PSObject.Properties['keywords']) { @($m.features.keywords).Count } else { -1 }
        $featureOk = (($fk -eq 'handcrafted-content-v3' -and $fd -eq 116 -and $kwCount -eq 63) -or ($fk -eq 'handcrafted-content-v3-structured' -and $fd -eq 53 -and $kwCount -eq 0))
        if (-not $featureOk) { return $null }
        if ([string]::IsNullOrWhiteSpace([string]$m.modelHash) -or ([string]$m.modelHash).Length -ne 64) { return $null }
        $cleanTh = [double]$m.thresholds.clean
        $blockTh = [double]$m.thresholds.block
        $confTh = [double]$m.thresholds.conf
        $entTh = [double]$m.thresholds.entropy
        $tFine = [double]$m.temperature.fine
        $tFeat = [double]$m.temperature.feat
        if (-not ($cleanTh -gt 0.0 -and $cleanTh -lt 1.0)) { return $null }
        if (-not ($blockTh -gt 0.0 -and $blockTh -lt 1.0)) { return $null }
        if (-not ($confTh -gt 0.0 -and $confTh -lt 1.0)) { return $null }
        if (-not ($entTh -gt 0.0 -and $entTh -le 1.0)) { return $null }
        if (-not ($tFine -gt 0.0 -and $tFine -lt 10.0) -or -not ($tFeat -gt 0.0 -and $tFeat -lt 10.0)) { return $null }
        $meta = [pscustomobject]@{
            Version = [string]$m.modelVersion
            CleanThreshold = $cleanTh
            BlockThreshold = $blockTh
            ConfThreshold = $confTh
            EntropyThreshold = $entTh
            FineTemperature = $tFine
            FeatTemperature = $tFeat
            FineCount = 22
            File = $full
        }
        $script:CacheSluiceContentMetaCache[$key] = $meta
        return $meta
    } catch { return $null }
}

function Get-CacheSluiceContentSampleFiles {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxFiles = 12,
        [int]$EnumerateLimit = 240
    )
    $root = ''
    try { $root = [System.IO.Path]::GetFullPath($Path).TrimEnd('\') } catch { return @() }
    if (-not [System.IO.Directory]::Exists($root)) { return @() }
    $all = New-Object System.Collections.Generic.List[string]
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    $visited = 0
    while ($stack.Count -gt 0 -and $all.Count -lt $EnumerateLimit) {
        $cur = $stack.Pop()
        $ext = $cur
        if ($ext.Length -ge 240 -and -not $ext.StartsWith('\\?\')) { $ext = '\\?\' + $ext }
        try { $items = [System.IO.DirectoryInfo]::new($ext).EnumerateFileSystemInfos() } catch { continue }
        foreach ($it in $items) {
            $visited++
            if ($visited -gt $EnumerateLimit * 4) { break }
            if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $full = $it.FullName
            if ($full.StartsWith('\\?\')) { $full = $full.Substring(4) }
            if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $stack.Push($full)
            } elseif ($all.Count -lt $EnumerateLimit) {
                [void]$all.Add($full)
            }
        }
    }
    if ($all.Count -eq 0) { return @() }
    $sorted = @($all.ToArray() | Sort-Object)
    $n = [Math]::Min([Math]::Max(1, $MaxFiles), $sorted.Count)
    $picked = New-Object System.Collections.Generic.List[string]
    for ($k = 0; $k -lt $n; $k++) {
        $idx = [int][Math]::Floor(($k * $sorted.Count) / $n)
        if ($idx -ge $sorted.Count) { $idx = $sorted.Count - 1 }
        $p = [string]$sorted[$idx]
        if (-not $picked.Contains($p)) { [void]$picked.Add($p) }
    }
    return @($picked.ToArray())
}

function Get-CacheSluiceContentClassFromSafety {
    param([string]$Safety)
    if ($Safety -eq 'clean') { return 'cache_artifact' }
    if ($Safety -eq 'block') { return 'user_data' }
    return 'unknown'
}

# Analyze the content of a cache candidate directory using the KB CNN.
# Returns an advisory result; never throws for missing/corrupt model or IO errors.
function Get-CacheSluiceContentAdvice {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$ModelFile = '',
        [int]$MaxFiles = 12
    )
    if ([string]::IsNullOrWhiteSpace($ModelFile)) {
        $base = Split-Path -Parent $PSScriptRoot
        $ModelFile = Join-Path (Join-Path $base 'config') 'cache-content-cnn.json'
    }
    if ($MaxFiles -le 0) { $MaxFiles = $script:CacheSluiceContentFilesPerCandidate }
    $meta = Get-CacheSluiceContentModelMeta -ModelFile $ModelFile
    if ($null -eq $meta) {
        return New-CacheSluiceContentNeutral -Reason '内容模型未加载或不兼容（中性降级）'
    }
    $engine = 'CacheSluice.ContentCnn' -as [type]
    if ($null -eq $engine) {
        return New-CacheSluiceContentNeutral -Reason '内容推理组件不可用（中性降级）' -ModelVersion $meta.Version
    }
    try {
        $files = @(Get-CacheSluiceContentSampleFiles -Path $Path -MaxFiles $MaxFiles -EnumerateLimit $script:CacheSluiceContentEnumerateLimit)
    } catch { $files = @() }
    if ($files.Count -eq 0) {
        return New-CacheSluiceContentNeutral -Reason '目录中未找到可抽样文件（中性降级）' -ModelVersion $meta.Version
    }
    $preds = New-Object System.Collections.Generic.List[object]
    $lastError = ''
    $failedCount = 0
    foreach ($f in $files) {
        try {
            $p = $engine::ClassifyFile([string]$f, [string]$meta.File)
            if ($null -ne $p -and [bool]$p.Ok) { [void]$preds.Add($p) }
            else {
                $failedCount++
                if ($null -ne $p -and $p.Error) { $lastError = [string]$p.Error }
            }
        } catch { $failedCount++; $lastError = $_.Exception.Message }
    }
    # fail-closed: a read/inference failure on any sampled file must never be
    # silently ignored (it could otherwise leave only clean votes => clean).
    if ($failedCount -gt 0 -or $preds.Count -eq 0) {
        $detail = if ($lastError) { $lastError } else { '无可用预测' }
        return New-CacheSluiceContentNeutral -Reason ('部分采样文件读取或推理失败（中性降级，不判 clean）：' + $detail) -ModelVersion $meta.Version
    }
    $blockVotes = @($preds | Where-Object { [string]$_.Safety -eq 'block' })
    $cleanVotes = @($preds | Where-Object { [string]$_.Safety -eq 'clean' })
    $sumClean = 0.0
    $maxBlock = 0.0
    $classCounts = @{}
    foreach ($p in $preds) {
        $sumClean += [double]$p.CleanScore
        if ([double]$p.BlockProbability -gt $maxBlock) { $maxBlock = [double]$p.BlockProbability }
        $cn = [string]$p.ContentClass
        if (-not [string]::IsNullOrWhiteSpace($cn)) {
            if ($classCounts.ContainsKey($cn)) { $classCounts[$cn] = [int]$classCounts[$cn] + 1 } else { $classCounts[$cn] = 1 }
        }
    }
    $meanClean = $sumClean / [double]$preds.Count
    $majorityClass = Get-CacheSluiceContentClassFromSafety -Safety 'review'
    $best = -1
    foreach ($k in @($classCounts.Keys)) {
        if ([int]$classCounts[$k] -gt $best) { $best = [int]$classCounts[$k]; $majorityClass = [string]$k }
    }
    $n = $preds.Count
    if ($blockVotes.Count -gt 0) {
        $worst = $blockVotes[0]
        foreach ($b in $blockVotes) { if ([double]$b.BlockProbability -gt [double]$worst.BlockProbability) { $worst = $b } }
        $classOut = [string]$worst.ContentClass
        if ([string]::IsNullOrWhiteSpace($classOut)) { $classOut = 'user_data' }
        $reason = ('抽样 {0} 个文件中有 {1} 个疑似用户数据（最高 block 置信度 {2:0.00}）；仅作内容提示，请人工确认；不阻止清理' -f $n, $blockVotes.Count, [double]$worst.BlockProbability)
        return [pscustomobject]@{
            Available = $true
            ContentClass = $classOut
            ContentSafety = 'block'
            ContentHint = '不建议清理'
            ContentScore = [math]::Round($meanClean, 4)
            ContentReason = $reason
            ContentModelVersion = $meta.Version
            ContentFilesAnalyzed = $n
            MeanCleanScore = [math]::Round($meanClean, 4)
            MaxBlockProbability = [math]::Round([double]$worst.BlockProbability, 4)
            BlockFiles = [int]$blockVotes.Count
            SampledFiles = [int]$n
        }
    }
    if ($cleanVotes.Count -eq $n -and $meanClean -ge [double]$meta.CleanThreshold) {
        $classOut = if ($majorityClass -eq 'cache_artifact') { 'cache_artifact' } else { $majorityClass }
        $reason = ('抽样 {0} 个文件均判为 clean，平均删除安全分为 {1:0.00}（内容提示，仅供建议）' -f $n, $meanClean)
        return [pscustomobject]@{
            Available = $true
            ContentClass = $classOut
            ContentSafety = 'clean'
            ContentHint = '建议可清理'
            ContentScore = [math]::Round($meanClean, 4)
            ContentReason = $reason
            ContentModelVersion = $meta.Version
            ContentFilesAnalyzed = $n
            MeanCleanScore = [math]::Round($meanClean, 4)
            MaxBlockProbability = [math]::Round($maxBlock, 4)
            BlockFiles = [int]$blockVotes.Count
            SampledFiles = [int]$n
        }
    }
    $reason = ('抽样 {0} 个文件的平均删除安全分为 {1:0.00}，内容证据不足，建议人工确认（内容提示）' -f $n, $meanClean)
    return [pscustomobject]@{
        Available = $true
        ContentClass = $majorityClass
        ContentSafety = 'review'
        ContentHint = '建议确认'
        ContentScore = [math]::Round($meanClean, 4)
        ContentReason = $reason
        ContentModelVersion = $meta.Version
        ContentFilesAnalyzed = $n
        MeanCleanScore = [math]::Round($meanClean, 4)
        MaxBlockProbability = [math]::Round($maxBlock, 4)
        BlockFiles = [int]$blockVotes.Count
        SampledFiles = [int]$n
    }
}
