# CacheSluice - CLI engine, rules, reporting and audit.
# Pure in-process PowerShell/.NET. No external executables, no dynamic compilation, no self-elevation.

Set-StrictMode -Version 2.0
if (-not (Get-Command Expand-CacheSluiceRulePath -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'PathGuard.ps1')
}
if (-not (Get-Command Get-CacheSluiceClassifierAdvice -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'Classifier.ps1')
}
if (-not (Get-Command New-CacheSluiceStats -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'Handlers.ps1')
}

$script:CacheSluiceToolVersion = '1.3.1'

function ConvertTo-CacheSluiceAsciiJson {
    param([string]$Json)
    if ([string]::IsNullOrEmpty($Json)) { return $Json }
    $sb = New-Object System.Text.StringBuilder ($Json.Length + 16)
    foreach ($ch in $Json.ToCharArray()) {
        $code = [int]$ch
        if ($code -le 0x7F) { [void]$sb.Append($ch) }
        else { [void]$sb.Append('\u').Append($code.ToString('x4')) }
    }
    return $sb.ToString()
}
$script:CacheSluiceRunStamp = ''
$script:CacheSluiceRuleCache = $null
$script:CacheSluiceGuidanceCache = $null

function Get-CacheSluiceRules {
    param([string]$ScriptRoot)
    if ($null -ne $script:CacheSluiceRuleCache) { return $script:CacheSluiceRuleCache }
    $p = Join-Path $ScriptRoot 'config\rules.json'
    if (-not (Test-Path -LiteralPath $p)) { throw "Rules file not found: $p" }
    $j = [System.IO.File]::ReadAllText($p) | ConvertFrom-Json
    $script:CacheSluiceRuleCache = @($j.rules)
    return $script:CacheSluiceRuleCache
}

function Get-CacheSluiceGuidance {
    param([string]$ScriptRoot)
    if ($null -ne $script:CacheSluiceGuidanceCache) { return $script:CacheSluiceGuidanceCache }
    $p = Join-Path $ScriptRoot 'config\guidance.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $j = [System.IO.File]::ReadAllText($p) | ConvertFrom-Json
    $script:CacheSluiceGuidanceCache = @($j.items)
    return $script:CacheSluiceGuidanceCache
}

function Get-CacheSluiceNormalizedIds {
    param([string[]]$Items)
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($i in @($Items)) {
        if ($null -eq $i) { continue }
        foreach ($part in ([string]$i -split ',')) {
            $t = $part.Trim()
            if ($t) {
                $u = $t.ToUpperInvariant()
                if (-not $out.Contains($u)) { [void]$out.Add($u) }
            }
        }
    }
    return $out.ToArray()
}

function Test-CacheSluiceTargetSelected {
    param($Rule, $Target, [string]$Profile, $IncludeSet, $ExcludeSet)
    $rid = [string]$Rule.id
    if ($ExcludeSet.Contains($rid)) { return $false }
    if ($IncludeSet.Contains($rid)) { return $true }
    if ($Profile -eq 'deep') { return $true }
    $tier = [string](Get-CacheSluiceProp $Target 'tier' (Get-CacheSluiceProp $Rule 'tier' 'S'))
    return ($tier -eq 'S')
}

function Get-CacheSluiceEffectiveAge {
    param($Rule, $Target, [string]$Profile, $Overrides)
    $rid = [string]$Rule.id
    if ($null -ne $Overrides -and $Overrides.ContainsKey($rid)) { return [double]$Overrides[$rid] }
    $base = [double](Get-CacheSluiceProp $Target 'minAgeDays' 0)
    $deep = Get-CacheSluiceProp $Target 'deepMinAgeDays' $null
    if ($Profile -eq 'deep' -and $null -ne $deep) { return [double]$deep }
    return $base
}

function Get-CacheSluiceStatusText {
    param([string]$Status)
    switch ($Status) {
        'ready' { return '可清理' }
        'deleted' { return '已清理' }
        'partial' { return '部分清理' }
        'skipped' { return '跳过' }
        'error' { return '错误' }
        'empty' { return '无命中' }
        default { return $Status }
    }
}

function Get-CacheSluiceRuleStatus {
    param([hashtable]$Stats, [bool]$Apply)
    if ($Stats['Errors'] -gt 0) { return 'error' }
    if ($Apply) {
        if ($Stats['DeletedFiles'] -gt 0 -or $Stats['DeletedBytes'] -gt 0) {
            if ($Stats['SkippedFiles'] -gt 0) { return 'partial' }
            return 'deleted'
        }
        if ($Stats['PlannedFiles'] -gt 0) { return 'skipped' }
        if ($Stats['Notes'].Count -gt 0) { return 'skipped' }
        return 'empty'
    }
    if ($Stats['PlannedFiles'] -gt 0) { return 'ready' }
    if ($Stats['Notes'].Count -gt 0) { return 'skipped' }
    return 'empty'
}

function Get-CacheSluiceTotals {
    param([object[]]$Results)
    $t = [ordered]@{
        PlannedFiles = 0; PlannedBytes = [int64]0
        DeletedFiles = 0; DeletedBytes = [int64]0
        SkippedFiles = 0; SkippedBytes = [int64]0
        Errors = 0; RulesWithWork = 0
    }
    foreach ($r in @($Results)) {
        $t.PlannedFiles += [int64]$r.plannedFiles
        $t.PlannedBytes += [int64]$r.plannedBytes
        $t.DeletedFiles += [int64]$r.deletedFiles
        $t.DeletedBytes += [int64]$r.deletedBytes
        $t.SkippedFiles += [int64]$r.skippedFiles
        $t.SkippedBytes += [int64]$r.skippedBytes
        $t.Errors += [int64]$r.errors
        if ([int64]$r.plannedFiles -gt 0 -or [int64]$r.deletedFiles -gt 0) { $t.RulesWithWork++ }
    }
    return $t
}

function Invoke-CacheSluiceRuleSet {
    param(
        [object[]]$Rules,
        [string]$Profile,
        [bool]$Apply,
        $IncludeSet,
        $ExcludeSet,
        $Overrides,
        [bool]$Admin,
        [bool]$Pending,
        [string]$ScriptRoot,
        [bool]$Unattended = $false
    )
    if ($Apply) { Reset-CacheSluiceProcessCache }
    $results = New-Object System.Collections.Generic.List[object]
    $deepOnly = New-Object System.Collections.Generic.List[string]
    foreach ($rule in $Rules) {
        $rid = [string]$rule.id
        if ($ExcludeSet.Contains($rid)) { continue }
        $selectedTargets = @()
        foreach ($t in @($rule.targets)) {
            if (Test-CacheSluiceTargetSelected -Rule $rule -Target $t -Profile $Profile -IncludeSet $IncludeSet -ExcludeSet $ExcludeSet) {
                $selectedTargets += $t
            }
        }
        if ($selectedTargets.Count -eq 0) {
            if ($Profile -eq 'standard' -and -not $IncludeSet.Contains($rid)) { [void]$deepOnly.Add($rid) }
            continue
        }
        $ruleStats = New-CacheSluiceStats
        $targetResults = New-Object System.Collections.Generic.List[object]
        $ruleAdmin = [bool](Get-CacheSluiceProp $rule 'admin' $false)
        $sensitive = [bool](Get-CacheSluiceProp $rule 'sensitive' $false)
        $unattendedSensitiveSkip = ($sensitive -and $Unattended -and -not $IncludeSet.Contains($rid))
        foreach ($target in $selectedTargets) {
            $ts = New-CacheSluiceStats
            $tier = [string](Get-CacheSluiceProp $target 'tier' (Get-CacheSluiceProp $rule 'tier' 'S'))
            $targetAdmin = [bool](Get-CacheSluiceProp $target 'admin' $ruleAdmin)
            $kind = [string](Get-CacheSluiceProp $target 'kind' '')
            $skipReason = ''
            if ($unattendedSensitiveSkip) { $skipReason = '敏感项在 -Yes 无人值守下默认跳过；如需执行请显式 -Include ' + $rid }
            elseif ($targetAdmin -and -not $Admin) { $skipReason = '需要管理员权限（未提权，不自动提权）' }
            elseif ($targetAdmin -and $Pending) { $skipReason = '检测到更新/重启挂起，系统项暂停' }
            elseif ([bool](Get-CacheSluiceProp $target 'wuStopped' $false) -and -not (Test-CacheSluiceServiceStopped -Name 'wuauserv')) {
                $skipReason = 'wuauserv 未停止（程序不停止服务）'
            }
            if (-not $skipReason) {
                $procs = $null
                $pProp = $target.PSObject.Properties['processes']
                if ($null -ne $pProp) { $procs = @($pProp.Value) } else { $procs = @(Get-CacheSluiceProp $rule 'processes' @()) }
                # Fresh per-target snapshot: detect apps started after the previous item/apply began.
                $pr = Test-CacheSluiceProcessesRunning -Processes $procs -Fresh
                if ($pr.Running) { $skipReason = '应用运行中: ' + ($pr.Matches -join ', ') }
            }
            if ($skipReason) {
                Add-CacheSluiceNote -Stats $ts -Message $skipReason
                $targetResults.Add([pscustomobject]@{
                    Kind = $kind; Tier = $tier; Admin = $targetAdmin
                    PlannedFiles = 0; PlannedBytes = [int64]0
                    DeletedFiles = 0; DeletedBytes = [int64]0
                    SkippedFiles = 0; SkippedBytes = [int64]0
                    Errors = 0; Notes = @($skipReason)
                })
                Merge-CacheSluiceStats -Into $ruleStats -From $ts
                continue
            }
            $age = Get-CacheSluiceEffectiveAge -Rule $rule -Target $target -Profile $Profile -Overrides $Overrides
            Add-CacheSluiceEvent ("rule $rid target=$kind age=$age apply=$Apply")
            try {
                switch ($kind) {
                    'contents' { Invoke-CacheSluiceContentsTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'aged-files' { Invoke-CacheSluiceAgedTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'temp' { Invoke-CacheSluiceTempTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'chromium' { Invoke-CacheSluiceChromiumTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'firefox' { Invoke-CacheSluiceFirefoxTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'profile-caches' { Invoke-CacheSluiceProfileCachesTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'named-dirs' { Invoke-CacheSluiceNamedDirsTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'old-versions' { Invoke-CacheSluiceOldVersionsTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'steam-shadercache' { Invoke-CacheSluiceSteamShaderTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'uwp-tempstate' { Invoke-CacheSluiceUwpTempStateTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    default {
                        $ts['Errors']++
                        Add-CacheSluiceNote -Stats $ts -Message ("未知 handler: " + $kind)
                    }
                }
            } catch {
                $ts['Errors']++
                Add-CacheSluiceNote -Stats $ts -Message ("处理异常: " + $_.Exception.Message)
            }
            $targetResults.Add([pscustomobject]@{
                Kind = $kind; Tier = $tier; Admin = $targetAdmin
                PlannedFiles = $ts.PlannedFiles; PlannedBytes = $ts.PlannedBytes
                DeletedFiles = $ts.DeletedFiles; DeletedBytes = $ts.DeletedBytes
                SkippedFiles = $ts.SkippedFiles; SkippedBytes = $ts.SkippedBytes
                Errors = $ts.Errors; Notes = @($ts.Notes)
            })
            Merge-CacheSluiceStats -Into $ruleStats -From $ts
        }
        $status = Get-CacheSluiceRuleStatus -Stats $ruleStats -Apply $Apply
        $anyAdmin = $ruleAdmin
        foreach ($tr in $targetResults) { if ($tr.Admin) { $anyAdmin = $true } }
        $notes = @($ruleStats.Notes)
        $res = [pscustomobject]@{
            id = $rid
            name = [string]$rule.name
            tier = [string](Get-CacheSluiceProp $rule 'tier' 'S')
            admin = $anyAdmin
            sensitive = $sensitive
            status = $status
            statusText = (Get-CacheSluiceStatusText $status)
            plannedFiles = [int64]$ruleStats.PlannedFiles
            plannedBytes = [int64]$ruleStats.PlannedBytes
            deletedFiles = [int64]$ruleStats.DeletedFiles
            deletedBytes = [int64]$ruleStats.DeletedBytes
            skippedFiles = [int64]$ruleStats.SkippedFiles
            skippedBytes = [int64]$ruleStats.SkippedBytes
            errors = [int64]$ruleStats.Errors
            notes = $notes
            targetCount = $targetResults.Count
            targets = $targetResults.ToArray()
        }
        $results.Add($res)
        Add-CacheSluiceEvent ("rule $rid status=$status planned=$($res.plannedFiles) deleted=$($res.deletedFiles) errors=$($res.errors)")
    }
    $totals = Get-CacheSluiceTotals -Results $results.ToArray()
    return [pscustomobject]@{ Results = $results.ToArray(); Totals = $totals; DeepOnly = @($deepOnly) }
}

function Get-CacheSluiceGuidanceReport {
    param([object[]]$Guidance)
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($Guidance)) {
        $bytes = [int64]0
        $found = $false
        $pathsOut = New-Object System.Collections.Generic.List[string]
        $measure = [bool](Get-CacheSluiceProp $item 'measure' $true)
        foreach ($raw in @(Get-CacheSluiceProp $item 'paths' @())) {
            $p = $null
            try { $p = Expand-CacheSluiceRulePath $raw } catch { continue }
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            [void]$pathsOut.Add($p)
            if ($measure -and ((Test-CacheSluiceDirExists $p) -or (Test-CacheSluiceFileExists $p))) {
                $found = $true
                $bytes += (Get-CacheSluicePathSize $p)
            }
        }
        $out.Add([pscustomobject]@{
            id = [string]$item.id
            name = [string]$item.name
            tier = [string]$item.tier
            admin = [bool](Get-CacheSluiceProp $item 'admin' $false)
            bytes = if ($found) { [int64]$bytes } else { $null }
            paths = @($pathsOut)
            notes = [string](Get-CacheSluiceProp $item 'notes' '')
            action = [string](Get-CacheSluiceProp $item 'action' '')
        })
    }
    return $out.ToArray()
}

# ---- output / report helpers ----

function Get-CacheSluiceOutputContext {
    param([string]$ScriptRoot, [string]$ReportDir, [string]$LogDir, [string]$Stamp)
    $baseReport = if ([string]::IsNullOrWhiteSpace($ReportDir)) { Join-Path $ScriptRoot 'reports' } else { $ReportDir }
    $baseLog = if ([string]::IsNullOrWhiteSpace($LogDir)) { Join-Path $ScriptRoot 'logs' } else { $LogDir }
    if (-not [System.IO.Path]::IsPathRooted($baseReport)) { $baseReport = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $baseReport)) }
    if (-not [System.IO.Path]::IsPathRooted($baseLog)) { $baseLog = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $baseLog)) }
    try { [void][System.IO.Directory]::CreateDirectory($baseReport) } catch { $baseReport = Join-Path $env:LOCALAPPDATA 'CacheSluice\reports'; [void][System.IO.Directory]::CreateDirectory($baseReport) }
    try { [void][System.IO.Directory]::CreateDirectory($baseLog) } catch { $baseLog = Join-Path $env:LOCALAPPDATA 'CacheSluice\logs'; [void][System.IO.Directory]::CreateDirectory($baseLog) }
    return [pscustomobject]@{
        ReportDir = $baseReport
        LogDir = $baseLog
        ReportPath = Join-Path $baseReport ("cachesluice-$Stamp.json")
        LogPath = Join-Path $baseLog ("cachesluice-$Stamp.log")
        ManifestPath = Join-Path $baseReport ("cachesluice-$Stamp-manifest.csv")
    }
}

function Write-CacheSluiceReportFiles {
    param($Report, $OutCtx, [bool]$Manifest)
    if ($Manifest) {
        $rows = $script:CacheSluiceManifestRows.ToArray()
        $csv = @()
        if ($rows.Count -gt 0) {
            $csv = @($rows | ConvertTo-Csv -NoTypeInformation)
        } else {
            $csv = @('"RuleId","Path","SizeBytes","Status","Timestamp"')
        }
        Write-CacheSluiceUtf8File -Path $OutCtx.ManifestPath -Content ($csv -join "`r`n")
        $Report['manifestPath'] = $OutCtx.ManifestPath
    }
    $Report['reportPath'] = $OutCtx.ReportPath
    $Report['logPath'] = $OutCtx.LogPath
    $json = ($Report | ConvertTo-Json -Depth 12)
    Write-CacheSluiceUtf8File -Path $OutCtx.ReportPath -Content $json
    $logText = ($script:CacheSluiceEvents -join "`r`n")
    if (-not [string]::IsNullOrWhiteSpace($logText)) { Write-CacheSluiceUtf8File -Path $OutCtx.LogPath -Content $logText }
}

function Show-CacheSluiceHeader {
    param([string]$Mode, [string]$Profile, [bool]$Admin, [bool]$Pending, [int64]$FreeBefore)
    Write-Output ("CacheSluice v$($script:CacheSluiceToolVersion) | 模式: $Mode | 档位: $Profile | 管理员: " + $(if ($Admin) { '是' } else { '否' }) + " | 更新/重启挂起: " + $(if ($Pending) { '是' } else { '否' }))
    Write-Output ("C: 可用空间（开始前）: " + (Format-CacheSluiceBytes $FreeBefore))
    Write-Output ''
}

function Show-CacheSluiceRuleTable {
    param([object[]]$Results, [bool]$Apply)
    $rows = @()
    foreach ($r in @($Results)) {
        if ($r.plannedFiles -eq 0 -and $r.deletedFiles -eq 0 -and $r.errors -eq 0 -and $r.status -eq 'empty') { continue }
        $sizeBytes = if ($Apply -and $r.deletedBytes -gt 0) { [int64]$r.deletedBytes } else { [int64]$r.plannedBytes }
        $noteText = (@($r.notes) -join '; ')
        if ($noteText.Length -gt 110) { $noteText = $noteText.Substring(0, 107) + '...' }
        $rows += [pscustomobject]@{
            ID = if ($r.sensitive) { $r.id + '*' } else { $r.id }
            规则 = $r.name
            状态 = $r.statusText
            大小 = Format-CacheSluiceBytes $sizeBytes
            文件 = if ($Apply -and $r.deletedFiles -gt 0) { "$($r.deletedFiles)/$($r.plannedFiles)" } else { "$($r.plannedFiles)" }
            说明 = $noteText
        }
    }
    if ($rows.Count -gt 0) {
        Write-Output ($rows | Format-Table -AutoSize | Out-String)
        if (@($Results | Where-Object { $_.sensitive }).Count -gt 0) {
            Write-Output '注: 带 * 的为敏感项（工作区相邻/不透明缓存/安装包）：交互确认一次即可；-Yes 无人值守下默认跳过，需显式 -Include。'
            Write-Output ''
        }
    } else {
        Write-Output '（没有可清理或跳过的规则命中）'
        Write-Output ''
    }
}

function Show-CacheSluiceGuidance {
    param([object[]]$Guidance, [int]$Top = 10)
    $items = @($Guidance | Where-Object { $null -ne $_.bytes -and $_.bytes -gt 0 } | Sort-Object bytes -Descending | Select-Object -First $Top)
    if ($items.Count -eq 0) { return }
    Write-Output '--- R/X 提示（不会自动清理；仅供你决定是否手工处理）---'
    $rows = foreach ($g in $items) {
        $act = $g.action
        if ($act.Length -gt 90) { $act = $act.Substring(0, 87) + '...' }
        [pscustomobject]@{ ID = $g.id; 档位 = $g.tier; 项目 = $g.name; 实测 = (Format-CacheSluiceBytes $g.bytes); 建议 = $act }
    }
    Write-Output ($rows | Format-Table -AutoSize | Out-String)
}

function Show-CacheSluiceSummary {
    param($Totals, [int]$DeepOnlyCount, [bool]$Apply, [int64]$FreeBefore, [int64]$FreeAfter, $OutCtx, [bool]$Quiet)
    Write-Output '--- 汇总 ---'
    Write-Output ("规则命中: " + $Totals.RulesWithWork + " 条；预计/已处理文件: " + $Totals.PlannedFiles + "；实际删除: " + $Totals.DeletedFiles + "；跳过: " + $Totals.SkippedFiles + "；错误: " + $Totals.Errors)
    if ($Apply) {
        Write-Output ("本次释放: " + (Format-CacheSluiceBytes $Totals.DeletedBytes) + "（跳过 " + (Format-CacheSluiceBytes $Totals.SkippedBytes) + "）")
        Write-Output ("C: 可用空间（结束后）: " + (Format-CacheSluiceBytes $FreeAfter) + "；变化: " + (Format-CacheSluiceBytes ([int64]($FreeAfter - $FreeBefore))))
    } else {
        Write-Output ("Standard/S-D 命中合计: " + (Format-CacheSluiceBytes $Totals.PlannedBytes) + "（仅预览，未删除）")
        if ($DeepOnlyCount -gt 0) { Write-Output ("另有 $DeepOnlyCount 条 D 档规则未包含；用 -Profile deep 预览。") }
    }
    if ($OutCtx) {
        Write-Output ("报告: " + $OutCtx.ReportPath)
        Write-Output ("日志: " + $OutCtx.LogPath)
        if ($Totals.Errors -gt 0) { Write-Output ("提示: 有 " + $Totals.Errors + " 个错误，请查看报告中的 notes。") }
    }
    if (-not $Apply) { Write-Output '下一步: 确认后运行 .\CacheSluice.ps1 -Apply（可加 -Profile deep）；真正删除前会再次确认。' }
}

# ---- audit ----

function Get-CacheSluiceClassificationRoots {
    param([object[]]$Rules, [object[]]$Guidance)
    $ruleRoots = New-Object System.Collections.Generic.List[object]
    $guideRoots = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($Rules)) {
        foreach ($t in @($r.targets)) {
            $kind = [string](Get-CacheSluiceProp $t 'kind' '')
            $raws = @()
            if ($kind -eq 'contents' -or $kind -eq 'aged-files' -or $kind -eq 'temp') { $raws = @(Get-CacheSluiceProp $t 'paths' @()) }
            elseif ($kind -eq 'chromium' -or $kind -eq 'firefox') { $raws = @(Get-CacheSluiceProp $t 'bases' @()) }
            elseif ($kind -eq 'profile-caches' -or $kind -eq 'named-dirs' -or $kind -eq 'uwp-tempstate') { $raws = @(Get-CacheSluiceProp $t 'base' '') }
            elseif ($kind -eq 'old-versions') { $raws = @(Get-CacheSluiceProp $t 'appsPath' '') }
            foreach ($raw in $raws) {
                if ([string]::IsNullOrWhiteSpace($raw)) { continue }
                try { $p = Expand-CacheSluiceRulePath $raw } catch { continue }
                [void]$ruleRoots.Add([pscustomobject]@{ Id = [string]$r.id; Path = $p })
            }
        }
    }
    foreach ($g in @($Guidance)) {
        foreach ($raw in @(Get-CacheSluiceProp $g 'paths' @())) {
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            try { $p = Expand-CacheSluiceRulePath $raw } catch { continue }
            [void]$guideRoots.Add([pscustomobject]@{ Id = [string]$g.id; Tier = [string]$g.tier; Path = $p })
        }
    }
    return [pscustomobject]@{ RuleRoots = $ruleRoots.ToArray(); GuideRoots = $guideRoots.ToArray() }
}

function Get-CacheSluiceAuditClass {
    param([string]$Path, $ClassRoots)
    $p = ConvertTo-CacheSluiceNormalPath $Path
    $underRules = New-Object System.Collections.Generic.List[string]
    $containsRules = New-Object System.Collections.Generic.List[string]
    $underGuide = New-Object System.Collections.Generic.List[string]
    $containsGuide = New-Object System.Collections.Generic.List[string]
    foreach ($rr in $ClassRoots.RuleRoots) {
        if ($p.Equals($rr.Path, [System.StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($rr.Path + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            if (-not $underRules.Contains($rr.Id)) { [void]$underRules.Add($rr.Id) }
        } elseif ($rr.Path.StartsWith($p + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            if (-not $containsRules.Contains($rr.Id)) { [void]$containsRules.Add($rr.Id) }
        }
    }
    foreach ($gr in $ClassRoots.GuideRoots) {
        if ($p.Equals($gr.Path, [System.StringComparison]::OrdinalIgnoreCase) -or $p.StartsWith($gr.Path + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            $tag = "$($gr.Tier)($($gr.Id))"
            if (-not $underGuide.Contains($tag)) { [void]$underGuide.Add($tag) }
        } elseif ($gr.Path.StartsWith($p + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
            $tag = "$($gr.Tier)($($gr.Id))"
            if (-not $containsGuide.Contains($tag)) { [void]$containsGuide.Add($tag) }
        }
    }
    $protected = Test-CacheSluiceProtectedPath $p
    $unknown = $false
    if ($underGuide.Count -gt 0) { $cls = 'R/X 指引 ' + ($underGuide -join ',') }
    elseif ($underRules.Count -gt 0) { $cls = 'S/D 规则 ' + ($underRules -join ',') }
    elseif ($protected) { $cls = 'X/保护路径' }
    elseif ($containsRules.Count -gt 0 -or $containsGuide.Count -gt 0) {
        $parts = @()
        if ($containsRules.Count -gt 0) { $parts += ('含规则 ' + ($containsRules -join ',')) }
        if ($containsGuide.Count -gt 0) { $parts += ('含指引 ' + ($containsGuide -join ',')) }
        $cls = ($parts -join '；') + '（勿整删）'
    } else {
        $cls = '未分类（需人工确认）'
        $unknown = $true
    }
    return [pscustomobject]@{ Class = $cls; Unknown = $unknown; Protected = $protected; UnderRules = @($underRules); UnderGuide = @($underGuide) }
}

function Invoke-CacheSluiceAuditScan {
    param([object[]]$Rules, [object[]]$Guidance)
    $classRoots = Get-CacheSluiceClassificationRoots -Rules $Rules -Guidance $Guidance
    $cRoot = 'C:\'
    $fixtureRoot = $false
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CACHESLUICE_AUDIT_C_ROOT)) {
        $cRoot = $env:CACHESLUICE_AUDIT_C_ROOT
        $fixtureRoot = $true
    }
    $cRoot = ConvertTo-CacheSluiceNormalPath $cRoot
    $candidates = New-Object System.Collections.Generic.List[string]
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $add = {
        param([string]$p)
        if ([string]::IsNullOrWhiteSpace($p)) { return }
        try { $n = ConvertTo-CacheSluiceNormalPath $p } catch { return }
        if ($seen.Add($n)) { [void]$candidates.Add($n) }
    }
    if (Test-CacheSluiceDirExists $cRoot) {
        $skipNames = @('Windows', 'Program Files', 'Program Files (x86)', 'Users', 'ProgramData', '$Recycle.Bin', 'System Volume Information', 'Recovery', 'Documents and Settings')
        if ($fixtureRoot) { $skipNames = @() }
        try {
            foreach ($d in [System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $cRoot))) {
                $full = ConvertFrom-CacheSluiceExtendedPath $d
                $n = [System.IO.Path]::GetFileName($full)
                if ($skipNames -contains $n) { continue }
                & $add $full
            }
            foreach ($f in [System.IO.Directory]::EnumerateFiles((ConvertTo-CacheSluiceExtendedPath $cRoot))) {
                $full = ConvertFrom-CacheSluiceExtendedPath $f
                try { $len = [int64]([System.IO.FileInfo]::new($f)).Length } catch { continue }
                if ($len -ge 52428800) { & $add $full }
            }
        } catch { }
    }
    $extraRoots = @($env:LOCALAPPDATA, $env:APPDATA, $env:PROGRAMDATA, (Join-Path $env:USERPROFILE 'AppData\LocalLow'))
    foreach ($er in $extraRoots) {
        if ([string]::IsNullOrWhiteSpace($er)) { continue }
        try { $er = ConvertTo-CacheSluiceNormalPath $er } catch { continue }
        if (-not (Test-CacheSluiceDirExists $er)) { continue }
        try {
            foreach ($d in [System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $er))) {
                & $add (ConvertFrom-CacheSluiceExtendedPath $d)
            }
        } catch { }
    }
    $auditMinBytes = [int64]52428800
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CACHESLUICE_AUDIT_MIN_BYTES)) {
        $tmp = [int64]0
        if ([int64]::TryParse($env:CACHESLUICE_AUDIT_MIN_BYTES, [ref]$tmp) -and $tmp -ge 0) { $auditMinBytes = $tmp }
    }
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($c in $candidates) {
        try {
            if (Test-CacheSluiceReparseInPath $c) { continue }
            $bytes = Get-CacheSluicePathSize $c
            if ($bytes -lt $auditMinBytes) { continue }
            $cls = Get-CacheSluiceAuditClass -Path $c -ClassRoots $classRoots
            $items.Add([pscustomobject]@{
                path = $c
                bytes = [int64]$bytes
                sizeMB = [math]::Round($bytes / 1MB, 1)
                classification = $cls.Class
                unknown = [bool]$cls.Unknown
                protected = [bool]$cls.Protected
                underRules = @($cls.UnderRules)
                underGuidance = @($cls.UnderGuide)
            })
        } catch { }
    }
    $sorted = @($items | Sort-Object bytes -Descending)
    $unknown = @($sorted | Where-Object { $_.unknown })
    return [pscustomobject]@{
        Items = $sorted
        TopItems = @($sorted | Select-Object -First 40)
        UnknownCount = $unknown.Count
        UnknownItems = @($unknown | Select-Object -First 20)
        TotalBytes = [int64](($sorted | Measure-Object -Property bytes -Sum).Sum)
    }
}

# ---- main ----

function Write-CacheSluiceError {
    param([string]$Message)
    Write-Output ("ERROR: " + $Message)
}

function Invoke-CacheSluiceMain {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptRoot,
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
        [switch]$NoColor,
        [bool]$ProfileSpecified = $false,
        [bool]$ReportDirSpecified = $false,
        [bool]$LogDirSpecified = $false
    )
    $ErrorActionPreference = 'Stop'
    $script:CacheSluiceEvents = New-Object System.Collections.Generic.List[string]
    $script:CacheSluiceManifestRows = New-Object System.Collections.Generic.List[object]
    $script:CacheSluiceManifestEnabled = [bool]$Manifest
    $script:CacheSluiceRunStamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    Reset-CacheSluiceRuntimeCaches
    Add-CacheSluiceEvent ("start version=$($script:CacheSluiceToolVersion) profile=$Profile audit=$Audit apply=$Apply")
    if ($Audit -and $Apply) { Write-CacheSluiceError '-Audit 与 -Apply 不能同时使用'; return 2 }
    if ($Audit -and $EmptyRecycleBin) { Write-CacheSluiceError '-Audit 不能与 -EmptyRecycleBin 同时使用'; return 2 }
    if ($EmptyRecycleBin -and -not $Apply) { Write-CacheSluiceError '-EmptyRecycleBin 需要同时使用 -Apply（并会二次确认）'; return 2 }
    if (-not $ProfileSpecified -and $Config) {
        # config may set profile; loaded below
    }

    # ---- load optional user config ----
    $cfgProfile = $null
    $cfgExclude = @()
    $cfgOverrides = @{}
    $cfgReportDir = ''
    $cfgLogDir = ''
    if (-not [string]::IsNullOrWhiteSpace($Config)) {
        $cfgPath = $Config
        if (-not [System.IO.Path]::IsPathRooted($cfgPath)) { $cfgPath = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $cfgPath)) }
        if (-not (Test-Path -LiteralPath $cfgPath)) { Write-CacheSluiceError "配置文件不存在: $cfgPath"; return 2 }
        try {
            $cfg = [System.IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
            $cfgProfile = [string](Get-CacheSluiceProp $cfg 'profile' '')
            $cfgExclude = @(Get-CacheSluiceProp $cfg 'exclude' @())
            $cfgReportDir = [string](Get-CacheSluiceProp $cfg 'reportDir' '')
            $cfgLogDir = [string](Get-CacheSluiceProp $cfg 'logDir' '')
            $ov = Get-CacheSluiceProp $cfg 'overrides' $null
            if ($null -ne $ov) {
                foreach ($p in $ov.PSObject.Properties) { $cfgOverrides[$p.Name.ToUpperInvariant()] = $p.Value }
            }
        } catch { Write-CacheSluiceError ("配置文件解析失败: " + $_.Exception.Message); return 2 }
    }
    if (-not $ProfileSpecified -and -not [string]::IsNullOrWhiteSpace($cfgProfile)) { $Profile = $cfgProfile }
    if ($Profile -notin @('standard', 'deep')) { Write-CacheSluiceError "-Profile 只能是 standard 或 deep"; return 2 }
    if (-not $ReportDirSpecified -and -not [string]::IsNullOrWhiteSpace($cfgReportDir)) { $ReportDir = $cfgReportDir }
    if (-not $LogDirSpecified -and -not [string]::IsNullOrWhiteSpace($cfgLogDir)) { $LogDir = $cfgLogDir }

    # ---- load configs ----
    try {
        $rules = Get-CacheSluiceRules -ScriptRoot $ScriptRoot
        $guidanceDefs = Get-CacheSluiceGuidance -ScriptRoot $ScriptRoot
    } catch { Write-CacheSluiceError ("加载规则失败: " + $_.Exception.Message); return 2 }
    $ruleIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rules) { [void]$ruleIds.Add([string]$r.id) }
    $guidanceIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($g in $guidanceDefs) { [void]$guidanceIds.Add([string]$g.id) }
    $knownIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rules) { [void]$knownIds.Add([string]$r.id) }
    foreach ($g in $guidanceDefs) { [void]$knownIds.Add([string]$g.id) }

    $includeIds = @(Get-CacheSluiceNormalizedIds -Items $Include)
    $excludeIds = @(Get-CacheSluiceNormalizedIds -Items $Exclude) + @(Get-CacheSluiceNormalizedIds -Items $cfgExclude)
    $includeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $excludeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $includeIds) {
        if ($id -eq 'A7') { Write-CacheSluiceError 'A7（回收站）不能 -Include；请使用 -EmptyRecycleBin'; return 2 }
        if (-not $ruleIds.Contains($id)) {
            if ($guidanceIds.Contains($id)) { Write-CacheSluiceError "规则 $id 属于 R/X 指引，不能 -Include；程序不会自动清理它" }
            else { Write-CacheSluiceError "未知规则 ID: $id" }
            return 2
        }
        [void]$includeSet.Add($id)
    }
    foreach ($id in $excludeIds) {
        if (-not $knownIds.Contains($id)) { Write-CacheSluiceError "未知规则 ID（-Exclude/配置）: $id"; return 2 }
        [void]$excludeSet.Add($id)
    }
    $overrides = @{}
    foreach ($k in $cfgOverrides.Keys) {
        if (-not $ruleIds.Contains($k)) { Write-CacheSluiceError "配置 overrides 中存在未知规则 ID: $k"; return 2 }
        $val = 0.0
        if (-not [double]::TryParse([string]$cfgOverrides[$k], [ref]$val) -or $val -lt 0) { Write-CacheSluiceError "配置 overrides.$k 必须是非负数字"; return 2 }
        $overrides[$k] = $val
    }

    $admin = Test-CacheSluiceIsAdmin
    $pending = Test-CacheSluicePendingReboot
    $freeBefore = Get-CacheSluiceFreeBytes
    $outCtx = Get-CacheSluiceOutputContext -ScriptRoot $ScriptRoot -ReportDir $ReportDir -LogDir $LogDir -Stamp $script:CacheSluiceRunStamp

    # ---- audit ----
    if ($Audit) {
        Add-CacheSluiceEvent "audit scan start"
        $auditData = Invoke-CacheSluiceAuditScan -Rules $rules -Guidance $guidanceDefs
        $guidance = Get-CacheSluiceGuidanceReport -Guidance $guidanceDefs
        $recycle = Get-CacheSluiceRecycleBinStats
        $freeAfter = Get-CacheSluiceFreeBytes
        $report = [ordered]@{
            tool = 'CacheSluice'; version = $script:CacheSluiceToolVersion
            generatedAt = (Get-Date).ToString('o')
            isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'audit'; drive = 'C:'
            freeBeforeBytes = $freeBefore; freeAfterBytes = $freeAfter
            include = @($includeIds); exclude = @($excludeIds)
            rules = @(); totals = [ordered]@{ PlannedFiles = 0; PlannedBytes = 0; DeletedFiles = 0; DeletedBytes = 0; SkippedFiles = 0; SkippedBytes = 0; Errors = 0; RulesWithWork = 0 }
            guidance = @($guidance); recycleBin = [ordered]@{ items = $recycle.Items; bytes = $recycle.Bytes; error = $recycle.Error }
            audit = [ordered]@{ topItems = @($auditData.TopItems); unknownCount = $auditData.UnknownCount; unknownItems = @($auditData.UnknownItems); scannedBytes = $auditData.TotalBytes }
            errors = @()
        }
        Add-CacheSluiceEvent "audit scan done items=$($auditData.Items.Count) unknown=$($auditData.UnknownCount)"
        Write-CacheSluiceReportFiles -Report $report -OutCtx $outCtx -Manifest $false
        if ($Json) {
            Write-Output (ConvertTo-CacheSluiceAsciiJson -Json ($report | ConvertTo-Json -Depth 12))
            return 0
        }
        if (-not $Quiet) {
            Show-CacheSluiceHeader -Mode '审计（只读）' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            $rows = foreach ($it in @($auditData.TopItems)) {
                [pscustomobject]@{
                    大小 = (Format-CacheSluiceBytes $it.bytes)
                    目录 = $it.path
                    分类 = $it.classification
                    未知 = if ($it.unknown) { '是' } else { '' }
                }
            }
            if ($rows.Count -gt 0) { Write-Output ($rows | Format-Table -AutoSize | Out-String) }
            Write-Output ("审计命中大目录/文件（阈值见报告）: $($auditData.Items.Count) 项；未分类 " + $auditData.UnknownCount + " 项。未分类项不会被自动清理。")
            Write-Output ''
            Show-CacheSluiceGuidance -Guidance $guidance -Top 12
            Write-Output ("回收站: " + $recycle.Items + " 项 / " + (Format-CacheSluiceBytes $recycle.Bytes) + "（默认不清理；需 -Apply -EmptyRecycleBin 显式开关）")
            Write-Output ("报告: " + $outCtx.ReportPath + "；日志: " + $outCtx.LogPath)
        } else {
            Write-Output ("审计完成: " + $auditData.Items.Count + " 项；未分类 " + $auditData.UnknownCount + " 项；报告: " + $outCtx.ReportPath)
        }
        return 0
    }

    # ---- scan ----
    $scan = Invoke-CacheSluiceRuleSet -Rules $rules -Profile $Profile -Apply $false -IncludeSet $includeSet -ExcludeSet $excludeSet -Overrides $overrides -Admin $admin -Pending $pending -ScriptRoot $ScriptRoot -Unattended ([bool]$Yes)
    $guidance = Get-CacheSluiceGuidanceReport -Guidance $guidanceDefs
    $recycle = Get-CacheSluiceRecycleBinStats
    $freeAfter = $freeBefore
    $deepOnlyCount = @($scan.DeepOnly).Count

    if (-not $Apply) {
        $report = [ordered]@{
            tool = 'CacheSluice'; version = $script:CacheSluiceToolVersion
            generatedAt = (Get-Date).ToString('o')
            isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'dry-run'; drive = 'C:'
            freeBeforeBytes = $freeBefore; freeAfterBytes = $freeBefore
            include = @($includeIds); exclude = @($excludeIds)
            rules = @($scan.Results); totals = $scan.Totals
            guidance = @($guidance)
            recycleBin = [ordered]@{ items = $recycle.Items; bytes = $recycle.Bytes; error = $recycle.Error; emptied = $false }
            deepOnly = @($scan.DeepOnly)
            errors = @()
        }
        Add-CacheSluiceEvent "dry-run done planned=$($scan.Totals.PlannedBytes) errors=$($scan.Totals.Errors)"
        Write-CacheSluiceReportFiles -Report $report -OutCtx $outCtx -Manifest $Manifest
        if ($Json) { Write-Output (ConvertTo-CacheSluiceAsciiJson -Json ($report | ConvertTo-Json -Depth 12)); return $(if ($scan.Totals.Errors -gt 0) { 1 } else { 0 }) }
        if (-not $Quiet) {
            Show-CacheSluiceHeader -Mode '扫描/预览（只读）' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            Show-CacheSluiceRuleTable -Results @($scan.Results) -Apply $false
            Show-CacheSluiceGuidance -Guidance $guidance -Top 10
            Write-Output ("回收站: " + $recycle.Items + " 项 / " + (Format-CacheSluiceBytes $recycle.Bytes) + "（默认不清理；需 -Apply -EmptyRecycleBin 显式开关）")
            Write-Output '工作区保护: QQ/微信聊天记录、剪映草稿 Projects、游戏存档等均为 X，不在清理范围；程序不会自动清理。'
            Write-Output ''
        }
        Show-CacheSluiceSummary -Totals $scan.Totals -DeepOnlyCount $deepOnlyCount -Apply $false -FreeBefore $freeBefore -FreeAfter $freeBefore -OutCtx $outCtx -Quiet $Quiet
        return $(if ($scan.Totals.Errors -gt 0) { 1 } else { 0 })
    }

    # ---- apply: confirm ----
    $hasPlanned = ($scan.Totals.PlannedBytes -gt 0 -or $scan.Totals.PlannedFiles -gt 0)
    $needWork = $hasPlanned -or [bool]$EmptyRecycleBin
    if (-not $needWork) {
        $report = [ordered]@{
            tool = 'CacheSluice'; version = $script:CacheSluiceToolVersion
            generatedAt = (Get-Date).ToString('o')
            isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'apply'; drive = 'C:'
            freeBeforeBytes = $freeBefore; freeAfterBytes = $freeBefore
            include = @($includeIds); exclude = @($excludeIds)
            rules = @($scan.Results); totals = $scan.Totals
            guidance = @($guidance)
            recycleBin = [ordered]@{ items = $recycle.Items; bytes = $recycle.Bytes; error = $recycle.Error; emptied = $false }
            deepOnly = @($scan.DeepOnly); errors = @()
        }
        Add-CacheSluiceEvent "apply: no eligible work"
        Write-CacheSluiceReportFiles -Report $report -OutCtx $outCtx -Manifest $Manifest
        if ($Json) { Write-Output (ConvertTo-CacheSluiceAsciiJson -Json ($report | ConvertTo-Json -Depth 12)); return $(if ($scan.Totals.Errors -gt 0) { 1 } else { 0 }) }
        if (-not $Quiet) {
            Show-CacheSluiceHeader -Mode '清理（无命中）' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            Show-CacheSluiceRuleTable -Results @($scan.Results) -Apply $false
        }
        Show-CacheSluiceSummary -Totals $scan.Totals -DeepOnlyCount $deepOnlyCount -Apply $false -FreeBefore $freeBefore -FreeAfter $freeBefore -OutCtx $outCtx -Quiet $Quiet
        return 0
    }
    if (-not $Yes) {
        if (-not $Quiet) {
            Show-CacheSluiceHeader -Mode '清理前确认' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            Show-CacheSluiceRuleTable -Results @($scan.Results) -Apply $false
            Write-Output ("回收站: " + $recycle.Items + " 项 / " + (Format-CacheSluiceBytes $recycle.Bytes) + "；-EmptyRecycleBin: " + $(if ($EmptyRecycleBin) { '是' } else { '否' }))
            Write-Output '工作区保护: QQ/微信聊天记录、剪映草稿 Projects、游戏存档等均为 X；敏感项（带 *）只在这一次确认中一并确认，不会重复弹窗。'
            Write-Output ''
        }
        Write-Output ("即将删除约 " + (Format-CacheSluiceBytes $scan.Totals.PlannedBytes) + "（" + $scan.Totals.PlannedFiles + " 个文件）；跳过 " + $scan.Totals.SkippedFiles + "；此操作不可恢复（缓存会重建，用户数据不在范围）。")
        if ($EmptyRecycleBin) { Write-Output '警告: 同时将清空当前用户 C 盘回收站，回收站内容不可恢复。' }
        $ans = Read-Host '输入 yes 继续，其他任意输入取消'
        if ($ans -notmatch '^(y|yes)$') {
            Add-CacheSluiceEvent 'apply cancelled by user'
            Write-Output '已取消，未删除任何文件。'
            return 3
        }
    }

    # ---- apply: execute ----
    $script:CacheSluiceManifestRows = New-Object System.Collections.Generic.List[object]
    Add-CacheSluiceEvent 'apply start'
    Reset-CacheSluiceProcessCache
    $applyRun = Invoke-CacheSluiceRuleSet -Rules $rules -Profile $Profile -Apply $true -IncludeSet $includeSet -ExcludeSet $excludeSet -Overrides $overrides -Admin $admin -Pending $pending -ScriptRoot $ScriptRoot -Unattended ([bool]$Yes)
    $recycleResult = [ordered]@{ itemsBefore = $recycle.Items; bytesBefore = $recycle.Bytes; itemsAfter = $recycle.Items; bytesAfter = $recycle.Bytes; emptied = $false; error = $recycle.Error }
    if ($EmptyRecycleBin) {
        if ($recycle.Items -gt 0) {
            try {
                Clear-RecycleBin -DriveLetter C -Force -ErrorAction Stop
                $after = Get-CacheSluiceRecycleBinStats
                $recycleResult.itemsAfter = $after.Items
                $recycleResult.bytesAfter = $after.Bytes
                $recycleResult.emptied = $true
                Add-CacheSluiceEvent ("recyclebin emptied items=$($recycle.Items) bytes=$($recycle.Bytes)")
            } catch {
                $recycleResult.error = $_.Exception.Message
                Add-CacheSluiceEvent ("recyclebin error: " + $_.Exception.Message)
            }
        } else {
            $recycleResult.emptied = $false
            Add-CacheSluiceEvent 'recyclebin already empty'
        }
    }
    $freeAfter = Get-CacheSluiceFreeBytes
    $applyErrors = @()
    if ($recycleResult.error) { $applyErrors += ("回收站: " + $recycleResult.error) }
    $report = [ordered]@{
        tool = 'CacheSluice'; version = $script:CacheSluiceToolVersion
        generatedAt = (Get-Date).ToString('o')
        isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'apply'; drive = 'C:'
        freeBeforeBytes = $freeBefore; freeAfterBytes = $freeAfter
        include = @($includeIds); exclude = @($excludeIds)
        rules = @($applyRun.Results); totals = $applyRun.Totals
        guidance = @($guidance)
        recycleBin = $recycleResult
        deepOnly = @($applyRun.DeepOnly); errors = @($applyErrors)
    }
    Add-CacheSluiceEvent ("apply done deleted=$($applyRun.Totals.DeletedBytes) skipped=$($applyRun.Totals.SkippedBytes) errors=$($applyRun.Totals.Errors)")
    Write-CacheSluiceReportFiles -Report $report -OutCtx $outCtx -Manifest $Manifest
    $exitCode = if ($applyRun.Totals.Errors -gt 0 -or $applyErrors.Count -gt 0) { 1 } else { 0 }
    if ($Json) { Write-Output (ConvertTo-CacheSluiceAsciiJson -Json ($report | ConvertTo-Json -Depth 12)); return $exitCode }
    if (-not $Quiet) {
        Show-CacheSluiceHeader -Mode '清理结果' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
        Show-CacheSluiceRuleTable -Results @($applyRun.Results) -Apply $true
    }
    if ($EmptyRecycleBin) {
        Write-Output ("回收站: 清空前 " + $recycleResult.itemsBefore + " 项 / " + (Format-CacheSluiceBytes $recycleResult.bytesBefore) + "；清空后 " + $recycleResult.itemsAfter + " 项 / " + (Format-CacheSluiceBytes $recycleResult.bytesAfter))
    }
    Write-Output ''
    Show-CacheSluiceSummary -Totals $applyRun.Totals -DeepOnlyCount 0 -Apply $true -FreeBefore $freeBefore -FreeAfter $freeAfter -OutCtx $outCtx -Quiet $Quiet
    if ($applyErrors.Count -gt 0) { Write-Output ("其他错误: " + ($applyErrors -join '; ')) }
    return $exitCode
}
