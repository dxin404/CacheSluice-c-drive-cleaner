# CacheSluice - lightweight offline cache-safety classifier (advisory only).
# Pure in-process PowerShell/.NET. No network, no external processes.
# IMPORTANT: the classifier never authorizes deletion. Tier/rule/path guards remain authoritative.

Set-StrictMode -Version 2.0

$script:CacheSluiceClassifierCache = @{}
$script:CacheSluiceClassifierFeatures = @(
    'cache_path', 'cache_label', 'temp_log', 'browser', 'gpu_shader', 'dev_tool',
    'game_cache', 'never_token', 'save_document', 'game_protected', 'running',
    'expired', 'high_tier', 'weak_reason'
)
$script:CacheSluiceClassifierNeverTokens = @(
    'cookies', 'login data', 'history', 'bookmarks', 'local storage', 'indexeddb',
    'session storage', 'web data', 'settings', 'config', 'saved games',
    'documents', 'desktop', 'onedrive', 'projects', 'drafts', 'userdata', 'workshop',
    'steamapps\common', 'steamapps\workshop', 'steamapps\userdata',
    'steamapps\downloading', 'steamapps\temp', 'screenshots', 'mods', 'pictures',
    'videos', 'music'
)
$script:CacheSluiceClassifierSaveTokens = @('saved games', 'documents', 'desktop', 'onedrive', 'projects', 'drafts', 'pictures', 'videos', 'music')
$script:CacheSluiceClassifierGameProtected = @('steamapps\common', 'steamapps\workshop', 'steamapps\userdata', 'steamapps\downloading', 'steamapps\temp', 'saved games')

function Get-CacheSluiceClassifierModel {
    param([string]$ModelFile = '')
    if ([string]::IsNullOrWhiteSpace($ModelFile)) {
        $base = $PSScriptRoot
        if ([string]::IsNullOrWhiteSpace($base)) { $base = (Get-Location).Path }
        $ModelFile = Join-Path (Split-Path -Parent $base) 'config\cache-classifier.json'
    }
    try { $full = [System.IO.Path]::GetFullPath($ModelFile) } catch { return $null }
    if (-not [System.IO.File]::Exists($full)) { return $null }
    $stamp = ''
    try { $stamp = [System.IO.File]::GetLastWriteTimeUtc($full).Ticks } catch { }
    $key = $full + '|' + $stamp
    if ($script:CacheSluiceClassifierCache.ContainsKey($key)) { return $script:CacheSluiceClassifierCache[$key] }
    try {
        $m = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $features = @($m.features | ForEach-Object { [string]$_ })
        $weights = @($m.weights | ForEach-Object { [double]$_ })
        if ($features.Count -eq 0 -or $features.Count -ne $weights.Count) { return $null }
        if (($features -join ',') -ne ($script:CacheSluiceClassifierFeatures -join ',')) { return $null }
        $model = [pscustomobject]@{
            Version = [string]$m.modelVersion
            Type = [string]$m.modelType
            Bias = [double]$m.bias
            Weights = $weights
            Features = $features
            CleanThreshold = if ($null -ne $m.thresholds -and $null -ne $m.thresholds.clean) { [double]$m.thresholds.clean } else { 0.70 }
            ReviewThreshold = if ($null -ne $m.thresholds -and $null -ne $m.thresholds.review) { [double]$m.thresholds.review } else { 0.45 }
            File = $full
        }
        $script:CacheSluiceClassifierCache[$key] = $model
        return $model
    } catch { return $null }
}

function Test-CacheSluiceClassifierContainsAny {
    param([string]$Text, [string[]]$Tokens)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $low = $Text.ToLowerInvariant()
    foreach ($t in $Tokens) {
        if (-not [string]::IsNullOrWhiteSpace($t) -and $low.Contains($t.ToLowerInvariant())) { return $true }
    }
    return $false
}

function Get-CacheSluiceClassifierAdvice {
    param(
        [string]$Path,
        [string]$Label = '',
        [string]$AppName = '',
        [string]$Tier = 'medium',
        [bool]$Running = $false,
        [bool]$Expired = $false,
        [string]$Reason = '',
        [string[]]$Never = @(),
        [string]$ModelFile = ''
    )
    $model = Get-CacheSluiceClassifierModel -ModelFile $ModelFile
    if ($null -eq $model) {
        return [pscustomobject]@{ AiScore = $null; AiHint = ''; AiReason = '分类模型未加载（仅使用规则）' }
    }
    $joined = (@($Path, $Label, $AppName) -join ' ')
    $low = $joined.ToLowerInvariant()
    $pl = ([string]$Path).ToLowerInvariant()
    $labelLow = ([string]$Label).ToLowerInvariant()
    $reasonLow = ([string]$Reason).ToLowerInvariant()
    $cachePath = Test-CacheSluiceClassifierContainsAny -Text $pl -Tokens @(
        '\cache', '\caches', '\gpucache', '\code cache', '\shadercache', '\htmlcache', '\cachestorage',
        '\dawncache', '\dawngraphitecache', '\dawnwebgpucache', '\grshadercache', '\dxcache', '\glcache',
        '\d3dscache', '\computecache', '\opticache', '\nv_cache', '\pip\cache', '\npm-cache', '\go-build',
        '\temp\', '\tmp\', '\logs\', '\crash'
    )
    $cacheLabel = Test-CacheSluiceClassifierContainsAny -Text $labelLow -Tokens @('缓存', 'cache', '日志', 'log', 'dump', '崩溃', '着色器', 'shader')
    $tempLog = Test-CacheSluiceClassifierContainsAny -Text $pl -Tokens @('\temp', '\tmp', '\logs', '\log\', '\crash', '\dump')
    $browser = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens @('chrome', 'edge', 'brave', 'vivaldi', 'opera', 'firefox', 'thunderbird', 'chromium')
    $gpuShader = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens @('nvidia', 'amd', 'intel', 'd3d', 'shader', 'dawn', 'dxcache', 'glcache', 'gpu')
    $devTool = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens @('npm', 'pip', 'nuget', 'yarn', 'pnpm', 'go-build', 'jetbrains', 'composer', 'vscode', 'cursor', 'vscodium', 'postman')
    $gameCache = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens @('steam', 'epic', 'battle', 'riot', 'ea app', 'ea desktop', 'ubisoft', 'gog', 'xbox', 'shadercache')
    $neverToken = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens $script:CacheSluiceClassifierNeverTokens
    $saveDocument = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens $script:CacheSluiceClassifierSaveTokens
    $gameProtected = Test-CacheSluiceClassifierContainsAny -Text $low -Tokens $script:CacheSluiceClassifierGameProtected
    $weakReason = Test-CacheSluiceClassifierContainsAny -Text $reasonLow -Tokens @('generic', '通用', '未检测到', '身份证据较弱', '标记未匹配', '未满足', '跳过', '运行中')
    $feat = [double[]]@(
        $(if ($cachePath) { 1 } else { 0 }),
        $(if ($cacheLabel) { 1 } else { 0 }),
        $(if ($tempLog) { 1 } else { 0 }),
        $(if ($browser) { 1 } else { 0 }),
        $(if ($gpuShader) { 1 } else { 0 }),
        $(if ($devTool) { 1 } else { 0 }),
        $(if ($gameCache) { 1 } else { 0 }),
        $(if ($neverToken) { 1 } else { 0 }),
        $(if ($saveDocument) { 1 } else { 0 }),
        $(if ($gameProtected) { 1 } else { 0 }),
        $(if ($Running) { 1 } else { 0 }),
        $(if ($Expired) { 1 } else { 0 }),
        $(if (([string]$Tier).ToLowerInvariant() -eq 'high') { 1 } else { 0 }),
        $(if ($weakReason) { 1 } else { 0 })
    )
    $z = [double]$model.Bias
    for ($i = 0; $i -lt $feat.Length; $i++) { $z += $feat[$i] * [double]$model.Weights[$i] }
    if ($z -gt 30) { $z = 30 } elseif ($z -lt -30) { $z = -30 }
    $score = 1.0 / (1.0 + [math]::Exp(-$z))
    $protected = $false
    try { $protected = Test-CacheSluiceProtectedPath -Path $Path } catch { }
    $hint = ''
    $reasonText = ''
    if ($protected -or $neverToken -or $saveDocument -or $gameProtected) {
        $hint = '不建议清理'
        $reasonText = '命中受保护路径或用户数据关键词（仅提示，最终仍由规则/路径守卫决定）'
    } elseif ($Running) {
        $hint = '应用运行中'
        $reasonText = '运行中的应用不会被删除；关闭后可重新检测'
    } elseif ($score -ge $model.CleanThreshold) {
        $hint = '建议可清理'
        $reasonText = '缓存路径/规则特征与已审核缓存一致'
    } elseif ($score -ge $model.ReviewThreshold) {
        $hint = '建议确认'
        $reasonText = '特征证据不完整，建议人工确认后再选择'
    } else {
        $hint = '建议保留'
        $reasonText = '未识别为可信缓存'
    }
    return [pscustomobject]@{
        AiScore = [math]::Round($score, 4)
        AiHint = $hint
        AiReason = $reasonText
        AiModel = $model.Version
    }
}
