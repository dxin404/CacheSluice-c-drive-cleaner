# Interactive menu appended to the combined CacheSluice script.
# Only keys 1/2/3/4 are accepted. No confirmation prompts, no Enter needed, no mouse.

$script:MenuReportDir = Join-Path $ScriptRoot 'reports'
$script:MenuLogDir = Join-Path $ScriptRoot 'logs'
$script:MenuDeepInclude = @('D4', 'E3', 'E4', 'E13', 'E21', 'E23')

function Read-CacheSluiceMenuChoice {
    while ($true) {
        $ch = -1
        if ([Console]::IsInputRedirected) {
            try { $ch = [Console]::In.Read() } catch { $ch = 52 }
        } else {
            try {
                $key = [Console]::ReadKey($true)
                $ch = [int]$key.KeyChar
            } catch {
                try { $ch = [Console]::In.Read() } catch { $ch = 52 }
            }
        }
        if ($ch -lt 0) { return [char]'4' }
        $c = [char]$ch
        if ($c -eq '1' -or $c -eq '2' -or $c -eq '3' -or $c -eq '4') { return $c }
        # Ignore any other key silently; do not require Enter or any other input.
    }
}

function Invoke-CacheSluiceMenuEngine {
    param([hashtable]$Parameters)
    $raw = @(Invoke-CacheSluiceMain @Parameters)
    $code = 0
    if ($raw.Count -gt 0) {
        $last = $raw[$raw.Count - 1]
        if ($last -is [int] -or $last -is [long]) {
            $code = [int]$last
            if ($raw.Count -gt 1) { $raw = @($raw[0..($raw.Count - 2)]) } else { $raw = @() }
        }
    }
    $text = ($raw -join "`n")
    $json = $null
    if ($text.TrimStart().StartsWith('{')) {
        try { $json = $text | ConvertFrom-Json } catch { }
    }
    return [pscustomobject]@{ Code = $code; Json = $json; Text = $text }
}

function Show-CacheSluiceMenu {
    $admin = Test-CacheSluiceIsAdmin
    $free = Get-CacheSluiceFreeBytes
    [Console]::WriteLine('')
    [Console]::WriteLine('================ CacheSluice · C盘缓存清理 ================')
    [Console]::WriteLine('C: 可用 ' + (Format-CacheSluiceBytes $free) + ' | 管理员: ' + $(if ($admin) { '是' } else { '否（系统项跳过）' }))
    [Console]::WriteLine('  1  查看可清理项（只读）')
    [Console]::WriteLine('  2  清理标准缓存（推荐）')
    [Console]::WriteLine('  3  深度清理（含敏感项：夸克PDF/剪映旧版/微信WebView/更新器）')
    [Console]::WriteLine('  4  退出')
    [Console]::WriteLine('只按 1/2/3/4 键，无需回车。QQ/微信聊天记录、剪映草稿、游戏存档不会清理。')
}

function Show-CacheSluiceMenuPreview {
    $base = @{ ScriptRoot = $ScriptRoot; Json = $true; ReportDir = $script:MenuReportDir; LogDir = $script:MenuLogDir }
    $pStd = $base + @{ Profile = 'standard'; Yes = $true }
    $pDeep = $base + @{ Profile = 'deep'; Yes = $true; Include = $script:MenuDeepInclude }
    $std = Invoke-CacheSluiceMenuEngine -Parameters $pStd
    $deep = Invoke-CacheSluiceMenuEngine -Parameters $pDeep
    [Console]::WriteLine('')
    [Console]::WriteLine('---- 可清理项（只读，未删除）----')
    if ($null -eq $std.Json -or $null -eq $deep.Json) {
        [Console]::WriteLine('扫描失败：' + (($std.Text + ' ' + $deep.Text).Trim()))
        return
    }
    $stdBytes = [int64]$std.Json.totals.PlannedBytes
    $stdFiles = [int64]$std.Json.totals.PlannedFiles
    $deepBytes = [int64]$deep.Json.totals.PlannedBytes
    $deepFiles = [int64]$deep.Json.totals.PlannedFiles
    $sensBytes = [int64]0
    foreach ($r in @($deep.Json.rules)) {
        if ($r.sensitive -eq $true) { $sensBytes += [int64]$r.plannedBytes }
    }
    [Console]::WriteLine('标准(2): ' + (Format-CacheSluiceBytes $stdBytes) + ' / ' + $stdFiles + ' 文件')
    [Console]::WriteLine('深度(3): ' + (Format-CacheSluiceBytes $deepBytes) + ' / ' + $deepFiles + ' 文件；其中敏感项 ' + (Format-CacheSluiceBytes $sensBytes))
    $top = @($deep.Json.rules | Where-Object { $_.plannedFiles -gt 0 } | Sort-Object plannedBytes -Descending | Select-Object -First 8)
    if ($top.Count -gt 0) {
        [Console]::WriteLine('主要项目:')
        foreach ($r in $top) {
            $mark = ''
            if ($r.sensitive -eq $true) { $mark = '*' }
            [Console]::WriteLine('  ' + $mark + $r.id + ' ' + $r.name + '  ' + (Format-CacheSluiceBytes ([int64]$r.plannedBytes)))
        }
    }
    if ($std.Json.isAdmin -eq $false) {
        [Console]::WriteLine('提示: 当前非管理员，系统项不会清理；右键“以管理员身份运行”可包含系统项。')
    }
    [Console]::WriteLine('另: 休眠/分页/QQ聊天记录/剪映草稿等不会自动清理；应用运行中会跳过对应项。')
}

function Show-CacheSluiceMenuResult {
    param($Run, [string]$Label, [bool]$Deep)
    if ($null -eq $Run.Json) {
        [Console]::WriteLine('')
        [Console]::WriteLine($Label + '失败：' + $Run.Text.Trim())
        return
    }
    $t = $Run.Json.totals
    [Console]::WriteLine('')
    [Console]::WriteLine('---- ' + $Label + '完成 ----')
    [Console]::WriteLine('删除 ' + (Format-CacheSluiceBytes ([int64]$t.DeletedBytes)) + ' / ' + $t.DeletedFiles + ' 文件；跳过 ' + $t.SkippedFiles + ' 个；错误 ' + $t.Errors)
    [Console]::WriteLine('C: 可用 ' + (Format-CacheSluiceBytes ([int64]$Run.Json.freeBeforeBytes)) + ' → ' + (Format-CacheSluiceBytes ([int64]$Run.Json.freeAfterBytes)))
    $top = @($Run.Json.rules | Where-Object { $_.deletedFiles -gt 0 } | Sort-Object deletedBytes -Descending | Select-Object -First 8)
    if ($top.Count -gt 0) {
        [Console]::WriteLine('已清理:')
        foreach ($r in $top) {
            [Console]::WriteLine('  ' + $r.id + ' ' + $r.name + '  ' + (Format-CacheSluiceBytes ([int64]$r.deletedBytes)))
        }
    } else {
        [Console]::WriteLine('没有实际删除（可能应用运行中、无缓存或权限不足）。')
    }
    if ($Deep) {
        [Console]::WriteLine('深度模式含敏感项；QQ/微信聊天记录、剪映草稿、游戏存档未清理。')
    }
    if ($t.SkippedFiles -gt 0) {
        [Console]::WriteLine('提示: 跳过的文件通常被应用占用；关闭对应程序后可再清理。')
    }
}

function Invoke-CacheSluiceMenuStandard {
    $p = @{ ScriptRoot = $ScriptRoot; Profile = 'standard'; Apply = $true; Yes = $true; Json = $true; ReportDir = $script:MenuReportDir; LogDir = $script:MenuLogDir }
    $run = Invoke-CacheSluiceMenuEngine -Parameters $p
    Show-CacheSluiceMenuResult -Run $run -Label '标准清理' -Deep $false
}

function Invoke-CacheSluiceMenuDeep {
    $p = @{ ScriptRoot = $ScriptRoot; Profile = 'deep'; Apply = $true; Yes = $true; Include = $script:MenuDeepInclude; Json = $true; ReportDir = $script:MenuReportDir; LogDir = $script:MenuLogDir }
    $run = Invoke-CacheSluiceMenuEngine -Parameters $p
    Show-CacheSluiceMenuResult -Run $run -Label '深度清理' -Deep $true
}

while ($true) {
    Show-CacheSluiceMenu
    $choice = Read-CacheSluiceMenuChoice
    if ($choice -eq '1') { Show-CacheSluiceMenuPreview }
    elseif ($choice -eq '2') { Invoke-CacheSluiceMenuStandard }
    elseif ($choice -eq '3') { Invoke-CacheSluiceMenuDeep }
    else { [Console]::WriteLine('已退出。'); break }
}
