# CacheSluice GUI PowerShell dispatcher (combined into CacheSluiceGui.ps1 by build-gui.ps1).
# The C# WinForms host passes -ScriptRoot (temp work dir with config/app-rules.json),
# -Action scan|delete, and -SelectionFile for delete. Output is one JSON line.

function Invoke-CacheSluiceGuiAction {
    param([string]$ScriptRoot, [string]$Action = 'scan', [string]$SelectionFile = '')
    $ruleFile = Join-Path $ScriptRoot 'config\app-rules.json'
    if ($Action -eq 'scan') {
        $scan = Get-CacheSluiceCacheScan -RuleFile $ruleFile
        return ($scan | ConvertTo-Json -Depth 10 -Compress)
    }
    if ($Action -eq 'delete') {
        $res = Invoke-CacheSluiceCacheDelete -RuleFile $ruleFile -SelectionFile $SelectionFile -Apply
        return ($res | ConvertTo-Json -Depth 10 -Compress)
    }
    if ($Action -eq 'rules') {
        $db = Get-CacheSluiceAppRuleDb -RuleFile $ruleFile
        $rules = @()
        foreach ($app in @($db.Apps)) {
            foreach ($r in @($app.cacheRules)) {
                $rules += [pscustomobject]@{
                    app = [string]$app.name
                    appId = [string]$app.id
                    ruleId = [string]$r.id
                    label = [string]$r.label
                    root = [string]$r.root
                    path = [string]$r.path
                    ceiling = [string]$r.ceiling
                    reviewedAt = [string]$r.reviewedAt
                    expiresAt = [string]$r.expiresAt
                }
            }
        }
        return ([pscustomobject]@{
            ok = $true
            db = [pscustomobject]@{
                version = [string]$db.DbVersion
                publishedAt = [string]$db.PublishedAt
                schemaVersion = [int]$db.SchemaVersion
                apps = @($db.Apps).Count
                rules = $rules.Count
                ruleFile = [string]$db.RuleFile
            }
            rules = @($rules)
        } | ConvertTo-Json -Depth 8 -Compress)
    }
    return ([pscustomobject]@{ ok = $false; error = 'unknown action' } | ConvertTo-Json -Compress)
}

try {
    $out = Invoke-CacheSluiceGuiAction -ScriptRoot $ScriptRoot -Action $Action -SelectionFile $SelectionFile
    Write-Output $out
} catch {
    Write-Output ([pscustomobject]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json -Compress)
}
