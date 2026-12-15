param([string]$ScriptRoot, [string]$Action = 'scan', [string]$SelectionFile = '')

# ClearC - path, permission, process, reparse and update guards.
# Pure in-process PowerShell/.NET. No external executables are started from this file.

Set-StrictMode -Version 2.0

function Get-ClearCProp {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $Default
}

function ConvertTo-ClearCNormalPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function ConvertTo-ClearCExtendedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($Path.StartsWith('\\?\')) { return $Path }
    if ($Path.StartsWith('\\')) { return '\\?\UNC\' + $Path.Substring(2) }
    # Only use the extended prefix for long paths. Some hosted .NET Framework
    # processes have legacy path handling enabled, where "\\?\" on short paths
    # can fail; normal paths work everywhere for the common case.
    if ($Path.Length -lt 240) { return $Path }
    return '\\?\' + $Path
}

function ConvertFrom-ClearCExtendedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($Path.StartsWith('\\?\UNC\')) { return '\\' + $Path.Substring(8) }
    if ($Path.StartsWith('\\?\')) { return $Path.Substring(4) }
    return $Path
}

function Expand-ClearCRulePath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $expanded = $Path
    $sysDrive = [Environment]::GetEnvironmentVariable('SystemDrive')
    if ([string]::IsNullOrWhiteSpace($sysDrive)) { $sysDrive = 'C:' }
    # Explicit known-folder mapping first (case-insensitive; longest token first).
    $map = @{
        '%LOCALAPPDATA%'     = $env:LOCALAPPDATA
        '%APPDATA%'          = $env:APPDATA
        '%USERPROFILE%'      = $env:USERPROFILE
        '%PROGRAMDATA%'      = $env:PROGRAMDATA
        '%WINDIR%'           = $env:WINDIR
        '%PROGRAMFILES%'     = [Environment]::GetEnvironmentVariable('ProgramFiles')
        '%PROGRAMFILES(X86)%' = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
        '%SYSTEMDRIVE%'      = $sysDrive
    }
    $keys = @($map.Keys | Sort-Object { $_.Length } -Descending)
    foreach ($k in $keys) {
        if ($expanded.IndexOf($k, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            $v = $map[$k]
            if ([string]::IsNullOrWhiteSpace($v)) { throw "Environment path for $k is empty" }
            while ($true) {
                $idx = $expanded.IndexOf($k, [System.StringComparison]::OrdinalIgnoreCase)
                if ($idx -lt 0) { break }
                $expanded = $expanded.Substring(0, $idx) + $v + $expanded.Substring($idx + $k.Length)
            }
        }
    }
    $expanded = [Environment]::ExpandEnvironmentVariables($expanded)
    if ($expanded -match '%[A-Za-z0-9_()]+%') { throw "Unresolved environment token in path: $Path" }
    return (ConvertTo-ClearCNormalPath $expanded)
}

$script:ClearCProtectedCache = $null
$script:ClearCProtectedCacheKey = ''
function Get-ClearCProtectedPaths {
    $cacheKey = "$env:USERPROFILE|$env:LOCALAPPDATA|$env:APPDATA|$env:WINDIR|$env:PROGRAMDATA"
    if ($null -ne $script:ClearCProtectedCache -and $script:ClearCProtectedCacheKey -eq $cacheKey) {
        return $script:ClearCProtectedCache
    }
    $known = @()
    foreach ($name in @('Desktop', 'MyDocuments', 'MyPictures', 'MyVideos', 'MyMusic')) {
        try {
            $p = [Environment]::GetFolderPath($name)
            if (-not [string]::IsNullOrWhiteSpace($p)) { $known += (ConvertTo-ClearCNormalPath $p) }
        } catch { }
    }
    $user = $env:USERPROFILE
    if (-not [string]::IsNullOrWhiteSpace($user)) {
        foreach ($name in @('Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music')) {
            $known += (ConvertTo-ClearCNormalPath (Join-Path $user $name))
        }
    }
    $local = $env:LOCALAPPDATA
    $roam = $env:APPDATA
    $win = $env:WINDIR
    $pd = $env:PROGRAMDATA
    $tree = @(
        (Join-Path $win 'System32'),
        (Join-Path $win 'SysWOW64'),
        (Join-Path $win 'WinSxS'),
        (Join-Path $win 'Installer'),
        (Join-Path $win 'SystemTemp'),
        (Join-Path $win 'System32\DriverStore'),
        (Join-Path $win 'Logs'),
        (Join-Path $win 'Panther'),
        (Join-Path $pd 'Package Cache'),
        (Join-Path $pd 'Microsoft\Windows\Start Menu'),
        (Join-Path $user 'OneDrive')
    )
    $tree += @($known)
    $tree += @(
        'C:\Windows\System32',
        'C:\Windows\SysWOW64',
        'C:\Windows\WinSxS',
        'C:\Windows\Installer',
        'C:\Windows\SystemTemp',
        'C:\Windows\System32\DriverStore',
        'C:\Windows\Logs',
        'C:\Windows\Panther',
        'C:\ProgramData\Package Cache',
        'C:\ProgramData\Microsoft\Windows\Start Menu',
        'C:\Recovery',
        'C:\System Volume Information',
        'C:\$Recycle.Bin',
        'C:\Windows.old',
        'C:\$WINDOWS.~BT',
        'C:\$WINDOWS.~WS',
        'C:\ESD',
        'C:\$SysReset',
        'C:\$WinREAgent',
        (Join-Path $local 'JianyingPro\User Data\Projects'),
        (Join-Path $local 'JianyingPro\User Data\Config'),
        (Join-Path $local 'JianyingPro\User Data\MMKV'),
        (Join-Path $local 'JianyingPro\User Data\Presets'),
        (Join-Path $local 'Packages\MicrosoftWindows.Client.CBS_cw5n1h2txyewy'),
        (Join-Path $local 'Packages\MicrosoftWindows.Client.WebExperience_cw5n1h2txyewy'),
        (Join-Path $roam 'QQ'),
        (Join-Path $user 'Saved Games'),
        (Join-Path $local 'XboxGames'),
        (Join-Path $local 'Packages\Microsoft.GamingApp_8wekyb3d8bbwe'),
        (Join-Path $pd 'NVIDIA\NGX')
    )
    $pf = [Environment]::GetEnvironmentVariable('ProgramFiles')
    $pf86 = [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
    foreach ($base in @($pf, $pf86)) {
        if ([string]::IsNullOrWhiteSpace($base)) { continue }
        $tree += @(
            (Join-Path $base 'Steam\userdata'),
            (Join-Path $base 'Steam\steamapps\common'),
            (Join-Path $base 'Steam\steamapps\workshop')
        )
    }
    $exact = @(
        'C:\',
        'C:\Windows',
        'C:\Program Files',
        'C:\Program Files (x86)',
        'C:\ProgramData',
        'C:\Users',
        'C:\Users\Public',
        (Join-Path $win 'System32'),
        (Join-Path $win 'SysWOW64'),
        (Join-Path $win 'WinSxS'),
        (Join-Path $win 'Installer'),
        (Join-Path $win 'SystemTemp'),
        (Join-Path $pd 'Package Cache'),
        $user,
        $local,
        $roam,
        (Join-Path $user 'AppData'),
        (Join-Path $user 'AppData\Local'),
        (Join-Path $user 'AppData\Roaming'),
        (Join-Path $user 'AppData\LocalLow')
    )
    $exact += @($known)
    $cleanTree = @()
    foreach ($p in $tree) { if (-not [string]::IsNullOrWhiteSpace($p)) { $cleanTree += (ConvertTo-ClearCNormalPath $p) } }
    $cleanExact = @()
    foreach ($p in $exact) { if (-not [string]::IsNullOrWhiteSpace($p)) { $cleanExact += (ConvertTo-ClearCNormalPath $p) } }
    $script:ClearCProtectedCache = [pscustomobject]@{ Exact = @($cleanExact | Select-Object -Unique); Subtree = @($cleanTree | Select-Object -Unique) }
    $script:ClearCProtectedCacheKey = $cacheKey
    return $script:ClearCProtectedCache
}

function Test-ClearCProtectedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $p = ConvertTo-ClearCNormalPath $Path
    $prot = Get-ClearCProtectedPaths
    foreach ($e in $prot.Exact) {
        if ($p.Equals($e, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    foreach ($s in $prot.Subtree) {
        if ($p.Equals($s, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        if ($p.StartsWith($s + '\', [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-ClearCReparseInPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $p = ConvertTo-ClearCNormalPath $Path
    while ($true) {
        try {
            $ext = ConvertTo-ClearCExtendedPath $p
            if ([System.IO.Directory]::Exists($ext) -or [System.IO.File]::Exists($ext)) {
                $attr = [System.IO.File]::GetAttributes($ext)
                if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
            }
        } catch {
            # If we cannot inspect an existing ancestor, fail closed.
            try {
                if ([System.IO.Directory]::Exists($p) -or [System.IO.File]::Exists($p)) { return $true }
            } catch { }
        }
        $parent = [System.IO.Path]::GetDirectoryName($p)
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $p) { break }
        if ($parent.Length -le 3) { break }
        $p = $parent
    }
    return $false
}

function Test-ClearCWithinRoot {
    param([string]$Path, [string]$Root)
    $p = ConvertTo-ClearCNormalPath $Path
    $r = ConvertTo-ClearCNormalPath $Root
    if ($p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $p.StartsWith($r + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

# Returns @{ Ok = bool; Reason = string }
function Test-ClearCPathAllowed {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Root,
        [switch]$AllowRoot
    )
    try {
        $p = ConvertTo-ClearCNormalPath $Path
        $r = ConvertTo-ClearCNormalPath $Root
    } catch {
        return [pscustomobject]@{ Ok = $false; Reason = 'invalid-path' }
    }
    if (-not [System.IO.Path]::IsPathRooted($p)) { return [pscustomobject]@{ Ok = $false; Reason = 'not-absolute' } }
    if (-not $p.StartsWith('C:\', [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'not-c-drive' }
    }
    if (-not (Test-ClearCWithinRoot -Path $p -Root $r)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'outside-rule-root' }
    }
    if (-not $AllowRoot -and $p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'rule-root-not-deletable' }
    }
    if (Test-ClearCProtectedPath $p) { return [pscustomobject]@{ Ok = $false; Reason = 'protected-path' } }
    if (Test-ClearCReparseInPath $p) { return [pscustomobject]@{ Ok = $false; Reason = 'reparse-point' } }
    return [pscustomobject]@{ Ok = $true; Reason = '' }
}

function Test-ClearCIsAdmin {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = [System.Security.Principal.WindowsPrincipal]::new($id)
        return $pr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

$script:ClearCProcessCache = $null
function Reset-ClearCRuntimeCaches {
    $script:ClearCProcessCache = $null
    $script:ClearCProtectedCache = $null
    $script:ClearCProtectedCacheKey = ''
}

function Get-ClearCRunningProcessNames {
    if ($null -ne $script:ClearCProcessCache) { return $script:ClearCProcessCache }
    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ignoreReal = ($env:CLEARC_TEST_HARNESS -eq '1' -and $env:CLEARC_IGNORE_REAL_PROCESSES -eq '1')
    if (-not $ignoreReal) {
        try {
            foreach ($p in [System.Diagnostics.Process]::GetProcesses()) {
                try {
                    if (-not [string]::IsNullOrWhiteSpace($p.ProcessName)) {
                        [void]$names.Add($p.ProcessName.Trim())
                    }
                } catch { }
            }
        } catch { }
    }
    if ($env:CLEARC_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CLEARC_FAKE_PROCESSES)) {
        foreach ($n in ($env:CLEARC_FAKE_PROCESSES -split ',')) {
            $t = $n.Trim()
            if ($t) { [void]$names.Add($t) }
        }
    }
    $script:ClearCProcessCache = @($names)
    return $script:ClearCProcessCache
}

function Test-ClearCProcessesRunning {
    param([string[]]$Processes)
    if ($null -eq $Processes -or $Processes.Count -eq 0) { return [pscustomobject]@{ Running = $false; Matches = @() } }
    $running = Get-ClearCRunningProcessNames
    $matches = @()
    foreach ($wanted in $Processes) {
        if ([string]::IsNullOrWhiteSpace($wanted)) { continue }
        $w = $wanted.Trim()
        if ($w.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) { $w = $w.Substring(0, $w.Length - 4) }
        foreach ($r in $running) {
            if ($r -like $w) { $matches += $r }
        }
    }
    $matches = @($matches | Select-Object -Unique)
    return [pscustomobject]@{ Running = ($matches.Count -gt 0); Matches = $matches }
}

function Test-ClearCPendingReboot {
    if ($env:CLEARC_TEST_HARNESS -eq '1') {
        if ($env:CLEARC_FAKE_PENDING -eq '1') { return $true }
        if ($env:CLEARC_FAKE_PENDING -eq '0') { return $false }
    }
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootInProgress'
    )
    foreach ($k in $keys) {
        try { if (Test-Path -LiteralPath $k -ErrorAction Stop) { return $true } } catch { }
    }
    try {
        $sm = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction Stop
        if ($null -ne $sm.PendingFileRenameOperations -and @($sm.PendingFileRenameOperations).Count -gt 0) { return $true }
    } catch { }
    foreach ($p in @((Join-Path $env:WINDIR 'WinSxS\pending.xml'), 'C:\Windows.old', 'C:\$WINDOWS.~BT')) {
        try { if (Test-Path -LiteralPath $p -ErrorAction Stop) { return $true } } catch { }
    }
    return $false
}

function Test-ClearCServiceStopped {
    param([Parameter(Mandatory = $true)][string]$Name)
    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop
        return ($svc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Stopped)
    } catch {
        return $false
    }
}

function Get-ClearCFreeBytes {
    try {
        $d = [System.IO.DriveInfo]::new('C:\')
        return [int64]$d.AvailableFreeSpace
    } catch {
        return [int64]0
    }
}

function Write-ClearCUtf8File {
    param([string]$Path, [string]$Content)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrWhiteSpace($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
    $enc = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

# Recursively collect size/newest info for a directory without following reparse points.
# Used by Temp active-dir logic and Audit mode.
function Get-ClearCTreeMeta {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string[]]$ExcludeNames = @()
    )
    $meta = [ordered]@{ Bytes = [int64]0; Files = 0; Dirs = 0; Newest = [datetime]::MinValue; Reparse = $false; Errors = 0 }
    $root = ConvertTo-ClearCNormalPath $Path
    if (-not [System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $root))) { return [pscustomobject]$meta }
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $extDir = ConvertTo-ClearCExtendedPath $dir
        try { $di = [System.IO.DirectoryInfo]::new($extDir) } catch { $meta.Errors++; continue }
        try { $items = @($di.EnumerateFileSystemInfos()) } catch { $meta.Errors++; continue }
        if ($di.LastWriteTime -gt $meta.Newest) { $meta.Newest = $di.LastWriteTime }
        foreach ($it in $items) {
            $skip = $false
            foreach ($x in $ExcludeNames) { if ($it.Name -like $x) { $skip = $true; break } }
            if ($skip) { continue }
            $full = ConvertFrom-ClearCExtendedPath $it.FullName
            if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $meta.Reparse = $true
                continue
            }
            if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $meta.Dirs++
                if ($it.LastWriteTime -gt $meta.Newest) { $meta.Newest = $it.LastWriteTime }
                $stack.Push($full)
            } else {
                $meta.Files++
                try { $meta.Bytes += [int64]$it.Length } catch { }
                try { if ($it.LastWriteTime -gt $meta.Newest) { $meta.Newest = $it.LastWriteTime } } catch { }
            }
        }
    }
    return [pscustomobject]$meta
}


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
        Add-ClearCNote -Stats $Stats -Message '部分缓存文件被占用或无权限，已跳过；请关闭对应程序或检查安全软件后重试'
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


# ClearC - software/cache discovery.
# Pure in-process PowerShell/.NET; no external processes.
# HARD RULE: never scan a whole drive and never follow reparse points.
# Candidates are generated from explicit rules and bounded wildcard segments only.

Set-StrictMode -Version 2.0

$script:ClearCAppRuleCache = @{}
$script:ClearCSignerCache = @{}
$script:ClearCAppRuleAllowedRoots = @('%LOCALAPPDATA%', '%APPDATA%', '%PROGRAMDATA%')

function Test-ClearCAppRuleRegex {
    param([string]$Text, [string]$Pattern)
    if ([string]::IsNullOrWhiteSpace($Text) -or [string]::IsNullOrWhiteSpace($Pattern)) { return $false }
    try { return [regex]::IsMatch($Text, $Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) } catch { return $false }
}

function Test-ClearCAppRuleRegexList {
    param([string]$Text, $Patterns)
    foreach ($p in @($Patterns)) {
        if (Test-ClearCAppRuleRegex -Text $Text -Pattern ([string]$p)) { return $true }
    }
    return $false
}

function Test-ClearCAppRuleContainsList {
    param([string]$Text, $Values)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    foreach ($v in @($Values)) {
        $s = [string]$v
        if (-not [string]::IsNullOrWhiteSpace($s) -and $Text.IndexOf($s, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Get-ClearCAppRuleDb {
    param([string]$RuleFile = '')
    if ([string]::IsNullOrWhiteSpace($RuleFile)) {
        $RuleFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'config\app-rules.json'
    }
    $full = [System.IO.Path]::GetFullPath($RuleFile)
    if ($script:ClearCAppRuleCache.ContainsKey($full)) { return $script:ClearCAppRuleCache[$full] }
    if (-not [System.IO.File]::Exists($full)) { throw "App rule database not found: $full" }
    $raw = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8)
    $db = $raw | ConvertFrom-Json
    if ([int]$db.schemaVersion -ne 1) { throw 'Unsupported app rule database schemaVersion' }
    $apps = @($db.apps)
    if ($apps.Count -eq 0) { throw 'App rule database has no apps' }
    $seen = @{}
    foreach ($app in $apps) {
        $id = [string]$app.id
        if ([string]::IsNullOrWhiteSpace($id)) { throw 'App rule without id' }
        if ($seen.ContainsKey($id.ToLowerInvariant())) { throw "Duplicate app rule id: $id" }
        $seen[$id.ToLowerInvariant()] = $true
        if ([string]::IsNullOrWhiteSpace([string]$app.name)) { throw "App rule '$id' has no name" }
        if ($null -eq $app.match) { throw "App rule '$id' has no match section" }
        if ($null -eq $app.cacheRules -or @($app.cacheRules).Count -eq 0) { throw "App rule '$id' has no cacheRules" }
        foreach ($r in @($app.cacheRules)) {
            if ([string]::IsNullOrWhiteSpace([string]$r.id)) { throw "Cache rule in '$id' has no id" }
            if ([string]::IsNullOrWhiteSpace([string]$r.root)) { throw "Cache rule '$($r.id)' has no root" }
            if ([string]::IsNullOrWhiteSpace([string]$r.path)) { throw "Cache rule '$($r.id)' has no path" }
            $root = ([string]$r.root).ToUpperInvariant()
            if ($script:ClearCAppRuleAllowedRoots -notcontains $root) { throw "Cache rule '$($r.id)' root is not allowlisted: $($r.root)" }
            $rel = [string]$r.path
            if ([System.IO.Path]::IsPathRooted($rel)) { throw "Cache rule '$($r.id)' path must be relative" }
            if ($rel.Contains('..') -or $rel.Contains(':') -or $rel.Contains('\\') -or $rel.StartsWith('\')) { throw "Cache rule '$($r.id)' path has forbidden syntax" }
            if ($rel.StartsWith('*') -or $rel.EndsWith('*')) { throw "Cache rule '$($r.id)' wildcard must not cover a whole path" }
            $ceiling = ([string]$r.ceiling).ToLowerInvariant()
            if ($ceiling -notin @('high', 'medium')) { throw "Cache rule '$($r.id)' ceiling must be high or medium" }
            foreach ($exp in @('reviewedAt', 'expiresAt')) {
                if ([string]::IsNullOrWhiteSpace([string]$r.$exp)) { throw "Cache rule '$($r.id)' is missing $exp" }
                try { [void][datetime]::ParseExact([string]$r.$exp, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) } catch { throw "Cache rule '$($r.id)' has invalid $exp" }
            }
            foreach ($marker in @($r.markers)) {
                if ([string]::IsNullOrWhiteSpace([string]$marker) -or ([string]$marker).Contains('..') -or ([string]$marker).Contains('\\')) { throw "Cache rule '$($r.id)' has invalid marker" }
            }
        }
    }
    $result = [pscustomobject]@{
        SchemaVersion = 1
        DbVersion = [string]$db.dbVersion
        PublishedAt = [string]$db.publishedAt
        MinEngineVersion = [string]$db.minEngineVersion
        Apps = $apps
        RuleFile = $full
    }
    $script:ClearCAppRuleCache[$full] = $result
    return $result
}

function Get-ClearCAppRuleExeNames {
    param($Db)
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($app in @($Db.Apps)) {
        foreach ($n in @($app.match.exeNames)) { if (-not [string]::IsNullOrWhiteSpace([string]$n)) { [void]$names.Add([string]$n) } }
    }
    return @($names)
}

function Get-ClearCAppRuleAppxPrefixes {
    param($Db)
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($app in @($Db.Apps)) {
        foreach ($n in @($app.match.appxPrefixes)) { if (-not [string]::IsNullOrWhiteSpace([string]$n)) { [void]$names.Add([string]$n) } }
    }
    return @($names)
}

function Get-ClearCExeSigner {
    param([string]$ExePath)
    if ([string]::IsNullOrWhiteSpace($ExePath)) { return '' }
    $key = $ExePath.ToLowerInvariant()
    if ($script:ClearCSignerCache.ContainsKey($key)) { return [string]$script:ClearCSignerCache[$key] }
    $subject = ''
    try {
        if ([System.IO.File]::Exists($ExePath)) {
            $sig = Get-AuthenticodeSignature -LiteralPath $ExePath -ErrorAction Stop
            if ($null -ne $sig -and $sig.Status.ToString() -eq 'Valid' -and $null -ne $sig.SignerCertificate) {
                $subject = [string]$sig.SignerCertificate.Subject
            }
        }
    } catch { $subject = '' }
    $script:ClearCSignerCache[$key] = $subject
    return $subject
}

function ConvertTo-ClearCExePathFromDisplayIcon {
    param([string]$DisplayIcon)
    if ([string]::IsNullOrWhiteSpace($DisplayIcon)) { return '' }
    $s = $DisplayIcon.Trim()
    if ($s.StartsWith('"')) {
        $idx = $s.IndexOf('"', 1)
        if ($idx -gt 0) { $s = $s.Substring(1, $idx - 1) } else { $s = $s.Trim('"') }
    } else {
        $comma = $s.LastIndexOf(',')
        if ($comma -gt 0) { $s = $s.Substring(0, $comma) }
    }
    try { $s = [Environment]::ExpandEnvironmentVariables($s) } catch { }
    if (-not $s.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) { return '' }
    try { return (ConvertTo-ClearCNormalPath $s) } catch { return $s }
}

function Get-ClearCRegistryAppInventory {
    param([string[]]$KnownExeNames = @())
    $items = New-Object System.Collections.Generic.List[object]
    $bases = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($base in $bases) {
        if (-not (Test-Path -LiteralPath $base)) { continue }
        $keys = @()
        try { $keys = @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue) } catch { $keys = @() }
        foreach ($k in $keys) {
            $p = $null
            try { $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue } catch { $p = $null }
            if ($null -eq $p) { continue }
            $name = [string](Get-ClearCProp -Obj $p -Name 'DisplayName' -Default '')
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            $pub = [string](Get-ClearCProp -Obj $p -Name 'Publisher' -Default '')
            $ver = [string](Get-ClearCProp -Obj $p -Name 'DisplayVersion' -Default '')
            $icon = [string](Get-ClearCProp -Obj $p -Name 'DisplayIcon' -Default '')
            $install = [string](Get-ClearCProp -Obj $p -Name 'InstallLocation' -Default '')
            $exe = ConvertTo-ClearCExePathFromDisplayIcon -DisplayIcon $icon
            if ([string]::IsNullOrWhiteSpace($exe) -and -not [string]::IsNullOrWhiteSpace($install)) {
                # Do not search install directories. Only a rule-known executable name at the install root is checked.
                foreach ($known in $KnownExeNames) {
                    $cand = Join-Path $install ([string]$known)
                    try { if ([System.IO.File]::Exists($cand)) { $exe = ConvertTo-ClearCNormalPath $cand; break } } catch { }
                }
            }
            $exeName = ''
            if (-not [string]::IsNullOrWhiteSpace($exe)) { try { $exeName = [System.IO.Path]::GetFileName($exe) } catch { $exeName = '' } }
            $signer = ''
            if (-not [string]::IsNullOrWhiteSpace($exeName) -and ($KnownExeNames -contains $exeName)) { $signer = Get-ClearCExeSigner -ExePath $exe }
            $dedupe = $name.ToLowerInvariant() + '|' + $pub.ToLowerInvariant() + '|' + $exe.ToLowerInvariant()
            if (-not $seen.Add($dedupe)) { continue }
            [void]$items.Add([pscustomobject]@{
                Name = $name
                Publisher = $pub
                Version = $ver
                Source = 'registry'
                ExePath = $exe
                ExeName = $exeName
                Signer = $signer
                InstallLocation = $install
                PackageName = ''
                PackageFamilyName = ''
            })
        }
    }
    return $items.ToArray()
}

function Get-ClearCShortcutAppInventory {
    param([string[]]$KnownExeNames = @())
    $items = New-Object System.Collections.Generic.List[object]
    $roots = @()
    try { if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) { $roots += (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs') } } catch { }
    try { if (-not [string]::IsNullOrWhiteSpace($env:ProgramData)) { $roots += (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs') } } catch { }
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $ws = $null
    try { $ws = New-Object -ComObject WScript.Shell } catch { $ws = $null }
    if ($null -eq $ws) { return @() }
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $links = @()
        try { $links = @(Get-ChildItem -LiteralPath $root -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 400) } catch { $links = @() }
        foreach ($lnk in $links) {
            try {
                $sc = $ws.CreateShortcut($lnk.FullName)
                $target = [string]$sc.TargetPath
                if ([string]::IsNullOrWhiteSpace($target) -or -not $target.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                if (-not $seen.Add($target.ToLowerInvariant())) { continue }
                $exeName = ''
                try { $exeName = [System.IO.Path]::GetFileName($target) } catch { $exeName = '' }
                $signer = ''
                if ($KnownExeNames -contains $exeName) { $signer = Get-ClearCExeSigner -ExePath $target }
                [void]$items.Add([pscustomobject]@{
                    Name = [string]$lnk.BaseName
                    Publisher = ''
                    Version = ''
                    Source = 'shortcut'
                    ExePath = $target
                    ExeName = $exeName
                    Signer = $signer
                    InstallLocation = ''
                    PackageName = ''
                    PackageFamilyName = ''
                })
            } catch { }
        }
    }
    return $items.ToArray()
}

function Get-ClearCAppxInventory {
    $items = New-Object System.Collections.Generic.List[object]
    if ($null -eq (Get-Command Get-AppxPackage -ErrorAction SilentlyContinue)) { return @() }
    try {
        $pkgs = @(Get-AppxPackage -ErrorAction SilentlyContinue | Select-Object -First 400)
        foreach ($pk in $pkgs) {
            if ($null -eq $pk) { continue }
            [void]$items.Add([pscustomobject]@{
                Name = [string]$pk.Name
                Publisher = [string]$pk.Publisher
                Version = [string]$pk.Version
                Source = 'appx'
                ExePath = ''
                ExeName = ''
                Signer = ''
                InstallLocation = [string]$pk.InstallLocation
                PackageName = [string]$pk.Name
                PackageFamilyName = [string]$pk.PackageFamilyName
            })
        }
    } catch { }
    return $items.ToArray()
}

function Get-ClearCInstalledApps {
    param(
        [string]$RuleFile = '',
        [switch]$SkipRegistry,
        [switch]$SkipShortcuts,
        [switch]$SkipAppx
    )
    $db = Get-ClearCAppRuleDb -RuleFile $RuleFile
    $knownExe = Get-ClearCAppRuleExeNames -Db $db
    $all = New-Object System.Collections.Generic.List[object]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if (-not $SkipRegistry) {
        foreach ($a in @(Get-ClearCRegistryAppInventory -KnownExeNames $knownExe)) {
            $k = 'r|' + $a.Name.ToLowerInvariant() + '|' + $a.Publisher.ToLowerInvariant() + '|' + $a.ExePath.ToLowerInvariant()
            if ($seen.Add($k)) { [void]$all.Add($a) }
        }
    }
    if (-not $SkipShortcuts) {
        foreach ($a in @(Get-ClearCShortcutAppInventory -KnownExeNames $knownExe)) {
            $k = 's|' + $a.ExePath.ToLowerInvariant()
            if ($seen.Add($k)) { [void]$all.Add($a) }
        }
    }
    if (-not $SkipAppx) {
        foreach ($a in @(Get-ClearCAppxInventory)) {
            $k = 'x|' + $a.Name.ToLowerInvariant()
            if ($seen.Add($k)) { [void]$all.Add($a) }
        }
    }
    return $all.ToArray()
}

function Get-ClearCAppMatch {
    param($App, $Rule)
    $strong = New-Object System.Collections.Generic.List[string]
    $weak = New-Object System.Collections.Generic.List[string]
    $m = $Rule.match
    $exeName = ''
    if (-not [string]::IsNullOrWhiteSpace([string]$App.ExePath)) { try { $exeName = [System.IO.Path]::GetFileName([string]$App.ExePath) } catch { $exeName = '' } }
    $exeList = @($m.exeNames)
    if (-not [string]::IsNullOrWhiteSpace($exeName) -and ($exeList -contains $exeName)) {
        $signers = @($m.signers)
        if ($signers.Count -eq 0 -or (Test-ClearCAppRuleContainsList -Text ([string]$App.Signer) -Values $signers)) {
            [void]$strong.Add('exe')
        } else {
            [void]$weak.Add('exe-name')
        }
    }
    if ([string]$App.Source -eq 'registry') {
        $names = @($m.registryNames)
        $pubs = @($m.registryPublishers)
        $nameOk = ($names.Count -eq 0) -or (Test-ClearCAppRuleRegexList -Text ([string]$App.Name) -Patterns $names)
        $pubOk = ($pubs.Count -eq 0) -or (Test-ClearCAppRuleRegexList -Text ([string]$App.Publisher) -Patterns $pubs)
        if ($nameOk -and $pubOk -and ($names.Count -gt 0 -or $pubs.Count -gt 0)) {
            [void]$strong.Add('registry')
        } elseif (($names.Count -gt 0 -and $nameOk) -or ($pubs.Count -gt 0 -and $pubOk)) {
            [void]$weak.Add('registry-name')
        }
    }
    if ([string]$App.Source -eq 'appx') {
        $prefixes = @($m.appxPrefixes)
        if ($prefixes.Count -gt 0) {
            $idText = ([string]$App.PackageName) + '|' + ([string]$App.PackageFamilyName)
            if (Test-ClearCAppRuleContainsList -Text $idText -Values $prefixes) { [void]$strong.Add('appx') }
        }
    }
    $kind = 'none'
    if ($strong.Count -gt 0) { $kind = 'strong' } elseif ($weak.Count -gt 0) { $kind = 'weak' }
    # Weak matching may also come from the rule's weak section (name keyword or exe name only).
    if ($kind -eq 'none') {
        $w = $Rule.weak
        if ($null -ne $w) {
            if (Test-ClearCAppRuleContainsList -Text ([string]$App.Name) -Values @($w.nameKeywords)) { [void]$weak.Add('name') }
            if (-not [string]::IsNullOrWhiteSpace($exeName) -and (@($w.exeNames) -contains $exeName)) { [void]$weak.Add('exe-name') }
            if ($weak.Count -gt 0) { $kind = 'weak' }
        }
    }
    return [pscustomobject]@{
        Kind = $kind
        Strong = $strong.ToArray()
        Weak = $weak.ToArray()
        App = $App
    }
}

function Get-ClearCAppFamilyMatch {
    param($Db, $Inventory)
    $result = @{}
    foreach ($app in @($Db.Apps)) {
        $strongApps = New-Object System.Collections.Generic.List[object]
        $weakApps = New-Object System.Collections.Generic.List[object]
        foreach ($inv in @($Inventory)) {
            $m = Get-ClearCAppMatch -App $inv -Rule $app
            if ($m.Kind -eq 'strong') { [void]$strongApps.Add($inv) }
            elseif ($m.Kind -eq 'weak') { [void]$weakApps.Add($inv) }
        }
        $kind = 'none'
        if ($strongApps.Count -gt 0) { $kind = 'strong' } elseif ($weakApps.Count -gt 0) { $kind = 'weak' }
        $result[[string]$app.id] = [pscustomobject]@{
            Kind = $kind
            StrongApps = $strongApps.ToArray()
            WeakApps = $weakApps.ToArray()
        }
    }
    return $result
}

function Get-ClearCMatchingDirs {
    param(
        [string]$Root,
        [string]$Pattern,
        [int]$MaxDirs = 64
    )
    $rootFull = Expand-ClearCRulePath -Path $Root
    if (-not [System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $rootFull))) { return @() }
    $segments = @($Pattern -split '\\' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($segments.Count -eq 0) { return @() }
    $current = New-Object System.Collections.Generic.List[string]
    [void]$current.Add($rootFull)
    foreach ($seg in $segments) {
        $next = New-Object System.Collections.Generic.List[string]
        foreach ($baseDir in $current) {
            if ($seg.Contains('*')) {
                try {
                    $ext = ConvertTo-ClearCExtendedPath $baseDir
                    foreach ($d in [System.IO.Directory]::EnumerateDirectories($ext)) {
                        $name = [System.IO.Path]::GetFileName($d)
                        if ([string]::IsNullOrWhiteSpace($name)) { continue }
                        if ($name -notlike $seg) { continue }
                        try {
                            $attr = [System.IO.File]::GetAttributes($d)
                            if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                        } catch { continue }
                        $full = ConvertFrom-ClearCExtendedPath $d
                        [void]$next.Add((ConvertTo-ClearCNormalPath $full))
                        if ($next.Count -ge $MaxDirs) { break }
                    }
                } catch { }
            } else {
                $cand = Join-Path $baseDir $seg
                try {
                    if ([System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $cand))) {
                        $attr = [System.IO.File]::GetAttributes((ConvertTo-ClearCExtendedPath $cand))
                        if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                            [void]$next.Add((ConvertTo-ClearCNormalPath $cand))
                        }
                    }
                } catch { }
            }
            if ($next.Count -ge $MaxDirs) { break }
        }
        $current = $next
        if ($current.Count -eq 0) { break }
    }
    return @($current.ToArray() | Select-Object -First $MaxDirs)
}

function Test-ClearCMarkerPresent {
    param([string]$Dir, $Markers)
    $list = @($Markers | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($list.Count -eq 0) { return $true }
    foreach ($marker in $list) {
        $m = [string]$marker
        try {
            $cand = Join-Path $Dir $m
            if ([System.IO.File]::Exists((ConvertTo-ClearCExtendedPath $cand)) -or [System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $cand))) { return $true }
            if ($m.Contains('\') -or $m.Contains('/')) { continue }
            $subs = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $Dir)))
            $n1 = 0
            foreach ($sub in $subs) {
                if ($n1 -ge 24) { break }
                $n1++
                try {
                    $attr = [System.IO.File]::GetAttributes($sub)
                    if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $subNorm = ConvertTo-ClearCNormalPath (ConvertFrom-ClearCExtendedPath $sub)
                    $nested = Join-Path $subNorm $m
                    if ([System.IO.File]::Exists((ConvertTo-ClearCExtendedPath $nested)) -or [System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $nested))) { return $true }
                    $sub2s = @([System.IO.Directory]::EnumerateDirectories($sub))
                    $n2 = 0
                    foreach ($s2 in $sub2s) {
                        if ($n2 -ge 16) { break }
                        $n2++
                        try {
                            $a2 = [System.IO.File]::GetAttributes($s2)
                            if (($a2 -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                            $s2Norm = ConvertTo-ClearCNormalPath (ConvertFrom-ClearCExtendedPath $s2)
                            $nested2 = Join-Path $s2Norm $m
                            if ([System.IO.File]::Exists((ConvertTo-ClearCExtendedPath $nested2)) -or [System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $nested2))) { return $true }
                        } catch { }
                    }
                } catch { }
            }
        } catch { }
    }
    return $false
}

function Get-ClearCCandidateKey {
    param([string]$AppId, [string]$RuleId, [string]$Path)
    $text = $AppId + '|' + $RuleId + '|' + $Path.ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-ClearCGenericCacheCandidates {
    param(
        [hashtable]$ExistingPaths = @{},
        [int]$MaxCandidates = 60,
        [int]$MaxDepth = 3,
        [int]$TimeBudgetMs = 2000
    )
    $cacheNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($n in @('Cache', 'Code Cache', 'GPUCache', 'DawnCache', 'ShaderCache', 'GrShaderCache', 'CacheStorage', 'Crashpad', 'Media Cache', 'webcache', 'cache2')) { [void]$cacheNames.Add($n) }
    $never = @('Cookies', 'Login Data', 'History', 'Local Storage', 'IndexedDB', 'Session Storage', 'Web Data', 'Bookmarks', 'User', 'settings.json')
    $roots = @(
        @{ Root = '%LOCALAPPDATA%'; Skip = @('Packages', 'Programs', 'Temp', 'Microsoft') },
        @{ Root = '%APPDATA%'; Skip = @('Microsoft', 'Temp') },
        @{ Root = '%PROGRAMDATA%'; Skip = @('Microsoft', 'Package Cache', 'Temp') }
    )
    $queue = New-Object 'System.Collections.Generic.Queue[object]'
    foreach ($rd in $roots) {
        try {
            $r = Expand-ClearCRulePath -Path ([string]$rd.Root)
            if ([System.IO.Directory]::Exists((ConvertTo-ClearCExtendedPath $r))) { $queue.Enqueue([pscustomobject]@{ Path = $r; Depth = 0; Root = $r; Skip = @($rd.Skip) }) }
        } catch { }
    }
    $out = New-Object System.Collections.Generic.List[object]
    $seenNew = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $visited = 0
    while ($queue.Count -gt 0) {
        if ($out.Count -ge $MaxCandidates -or $sw.ElapsedMilliseconds -ge $TimeBudgetMs -or $visited -ge 6000) { break }
        $cur = $queue.Dequeue()
        if ($cur.Depth -ge $MaxDepth) { continue }
        $children = @()
        try { $children = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath ([string]$cur.Path)))) } catch { continue }
        foreach ($child in $children) {
            if ($out.Count -ge $MaxCandidates -or $sw.ElapsedMilliseconds -ge $TimeBudgetMs -or $visited -ge 6000) { break }
            $visited++
            $name = ''
            try { $name = [System.IO.Path]::GetFileName($child) } catch { continue }
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            if (@($cur.Skip) -contains $name) { continue }
            try {
                $attr = [System.IO.File]::GetAttributes($child)
                if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            } catch { continue }
            $full = ConvertTo-ClearCNormalPath (ConvertFrom-ClearCExtendedPath $child)
            $nextDepth = [int]$cur.Depth + 1
            if ($cacheNames.Contains($name)) {
                $lower = $full.ToLowerInvariant()
                if ($ExistingPaths.ContainsKey($lower) -or $seenNew.Contains($lower)) { continue }
                $allowed = Test-ClearCPathAllowed -Path $full -Root ([string]$cur.Root)
                if (-not $allowed.Ok) { continue }
                $meta = Get-ClearCTreeMeta -Path $full
                if ($meta.Files -le 0) { continue }
                $parentName = ''
                try { $parentName = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($full)) } catch { $parentName = '' }
                if ([string]::IsNullOrWhiteSpace($parentName)) { $parentName = $name }
                $appId = 'generic-' + $parentName.ToLowerInvariant()
                [void]$out.Add([pscustomobject]@{
                    Key = Get-ClearCCandidateKey -AppId $appId -RuleId 'generic' -Path $full
                    AppId = $appId
                    AppName = $parentName + '（通用匹配）'
                    RuleId = 'generic'
                    Label = '通用缓存目录 (' + $name + ')'
                    Path = $full
                    Root = [string]$cur.Root
                    SizeBytes = [int64]$meta.Bytes
                    Files = [int]$meta.Files
                    Tier = 'medium'
                    Deletable = $true
                    Reason = '通用缓存名匹配；未验证应用身份（中置信度）'
                    Running = $false
                    Expired = $false
                    Detected = 'generic'
                    Never = $never
                    ProcessNames = @()
                })
                [void]$seenNew.Add($lower)
            } elseif ($nextDepth -lt $MaxDepth) {
                $queue.Enqueue([pscustomobject]@{ Path = $full; Depth = $nextDepth; Root = [string]$cur.Root; Skip = @($cur.Skip) })
            }
        }
    }
    return $out.ToArray()
}
function Get-ClearCCacheScan {
    param(
        [string]$RuleFile = '',
        [object[]]$Inventory = $null,
        [datetime]$Now = (Get-Date),
        [switch]$SkipRegistry,
        [switch]$SkipShortcuts,
        [switch]$SkipAppx,
        [switch]$SkipGeneric,
        [int]$MaxCandidates = 400
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $db = Get-ClearCAppRuleDb -RuleFile $RuleFile
    $inv = @($Inventory)
    if ($null -eq $Inventory) {
        $inv = @(Get-ClearCInstalledApps -RuleFile $RuleFile -SkipRegistry:$SkipRegistry -SkipShortcuts:$SkipShortcuts -SkipAppx:$SkipAppx)
    }
    $family = Get-ClearCAppFamilyMatch -Db $db -Inventory $inv
    $candidates = New-Object System.Collections.Generic.List[object]
    $seenPaths = @{}
    $highCount = 0; $mediumCount = 0; $skippedRunning = 0; $truncated = $false; $genericCount = 0
    $highBytes = [int64]0; $mediumBytes = [int64]0
    $matchedAppIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $runningCache = @{}

    foreach ($app in @($db.Apps)) {
        $appId = [string]$app.id
        $fm = $family[$appId]
        if ($null -eq $fm) { $fm = [pscustomobject]@{ Kind = 'none'; StrongApps = @(); WeakApps = @() } }
        if ($fm.Kind -ne 'none') { [void]$matchedAppIds.Add($appId) }
        $procNames = @($app.processNames)
        if (-not $runningCache.ContainsKey($appId)) {
            $runningCache[$appId] = Test-ClearCProcessesRunning -Processes $procNames
        }
        $proc = $runningCache[$appId]
        foreach ($r in @($app.cacheRules)) {
            $rootFull = ''
            try { $rootFull = Expand-ClearCRulePath -Path ([string]$r.root) } catch { continue }
            $dirs = @(Get-ClearCMatchingDirs -Root ([string]$r.root) -Pattern ([string]$r.path))
            foreach ($dir in $dirs) {
                if ($candidates.Count -ge $MaxCandidates) { $truncated = $true; break }
                $allowed = Test-ClearCPathAllowed -Path $dir -Root $rootFull
                if (-not $allowed.Ok) { continue }
                $lower = $dir.ToLowerInvariant()
                if ($seenPaths.ContainsKey($lower)) { continue }
                $meta = Get-ClearCTreeMeta -Path $dir
                if ($meta.Files -le 0) { continue }
                $expired = $true
                try {
                    $expDate = [datetime]::ParseExact([string]$r.expiresAt, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
                    $expired = ($expDate.Date -lt $Now.Date)
                } catch { $expired = $true }
                $markerOk = Test-ClearCMarkerPresent -Dir $dir -Markers $r.markers
                $running = [bool]$proc.Running
                $reason = ''
                $tier = 'medium'
                $highEligible = ($fm.Kind -eq 'strong') -and (-not $expired) -and $markerOk
                if ($highEligible) {
                    $tier = 'high'
                    if ($running) { $reason = '应用运行中，关闭后重新扫描' }
                } else {
                    $tier = 'medium'
                    if ($running) { $reason = '应用运行中，关闭后重新扫描' }
                    elseif ($expired) { $reason = '规则已过期，降级为中置信度' }
                    elseif ($fm.Kind -eq 'none') { $reason = '未检测到匹配的已安装软件' }
                    elseif ($fm.Kind -eq 'weak') { $reason = '应用身份证据较弱' }
                    elseif (-not $markerOk) { $reason = '缓存结构标记未匹配' }
                    else { $reason = '未满足高置信度条件' }
                }
                $deletable = (-not $running) -and ($tier -eq 'high' -or $tier -eq 'medium')
                $appName = [string]$app.name
                $candidate = [pscustomobject]@{
                    Key = Get-ClearCCandidateKey -AppId $appId -RuleId ([string]$r.id) -Path $dir
                    AppId = $appId
                    AppName = $appName
                    RuleId = [string]$r.id
                    Label = [string]$r.label
                    Path = $dir
                    Root = $rootFull
                    SizeBytes = [int64]$meta.Bytes
                    Files = [int]$meta.Files
                    Tier = $tier
                    Deletable = [bool]$deletable
                    Reason = $reason
                    Running = [bool]$running
                    Expired = [bool]$expired
                    Detected = [string]$fm.Kind
                    Never = @($r.never)
                    ProcessNames = @($procNames)
                }
                [void]$candidates.Add($candidate)
                $seenPaths[$lower] = $true
                if ($tier -eq 'high') { $highCount++; $highBytes += [int64]$meta.Bytes } else { $mediumCount++; $mediumBytes += [int64]$meta.Bytes }
                if ($running) { $skippedRunning++ }
            }
            if ($truncated) { break }
        }
        if ($truncated) { break }
    }
    if (-not $SkipGeneric -and -not $truncated) {
        foreach ($gc in @(Get-ClearCGenericCacheCandidates -ExistingPaths $seenPaths -MaxCandidates 60)) {
            if ($candidates.Count -ge $MaxCandidates) { $truncated = $true; break }
            [void]$candidates.Add($gc)
            $seenPaths[$gc.Path.ToLowerInvariant()] = $true
            $mediumCount++
            $mediumBytes += [int64]$gc.SizeBytes
            $genericCount++
        }
    }
    $ignoredLow = 0
    $invMatched = 0
    foreach ($invApp in @($inv)) {
        $any = $false
        foreach ($app in @($db.Apps)) {
            $m = Get-ClearCAppMatch -App $invApp -Rule $app
            if ($m.Kind -ne 'none') { $any = $true; break }
        }
        if ($any) { $invMatched++ } else { $ignoredLow++ }
    }
    $sw.Stop()
    $dbInfo = [pscustomobject]@{
        Version = [string]$db.DbVersion
        PublishedAt = [string]$db.PublishedAt
        SchemaVersion = 1
        Apps = @($db.Apps).Count
        Rules = (@($db.Apps) | ForEach-Object { @($_.cacheRules).Count } | Measure-Object -Sum).Sum
        RuleFile = [string]$db.RuleFile
    }
    $stats = [pscustomobject]@{
        InventoryCount = @($inv).Count
        MatchedApps = $matchedAppIds.Count
        HighCount = $highCount
        HighBytes = [int64]$highBytes
        MediumCount = $mediumCount
        MediumBytes = [int64]$mediumBytes
        SkippedRunning = $skippedRunning
        IgnoredLowApps = $ignoredLow
        GenericCount = $genericCount
        DurationMs = [int64]$sw.ElapsedMilliseconds
        Truncated = [bool]$truncated
    }
    return [pscustomobject]@{
        Ok = $true
        ScannedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Db = $dbInfo
        Stats = $stats
        Items = @($candidates.ToArray())
    }
}

function Invoke-ClearCCacheDelete {
    param(
        [string]$RuleFile = '',
        [string[]]$Keys = @(),
        [string]$SelectionFile = '',
        [object[]]$Inventory = $null,
        [datetime]$Now = (Get-Date),
        [switch]$Apply
    )
    if (-not [string]::IsNullOrWhiteSpace($SelectionFile)) {
        $raw = [System.IO.File]::ReadAllText($SelectionFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -ne $raw.keys) { $Keys = @($raw.keys | ForEach-Object { [string]$_ }) }
        elseif ($raw -is [array]) { $Keys = @($raw | ForEach-Object { [string]$_ }) }
    }
    $keys = @($Keys | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
    if ($keys.Count -eq 0) { return [pscustomobject]@{ Ok = $true; Applied = [bool]$Apply; Selected = 0; Items = @(); DeletedFiles = 0; DeletedBytes = [int64]0; SkippedFiles = 0; Errors = 0; Notes = @() } }
    $scan = Get-ClearCCacheScan -RuleFile $RuleFile -Inventory $Inventory -Now $Now
    $byKey = @{}
    foreach ($it in @($scan.Items)) { $byKey[[string]$it.Key] = $it }
    $script:ClearCEvents = New-Object System.Collections.Generic.List[string]
    $script:ClearCManifestRows = New-Object System.Collections.Generic.List[object]
    $script:ClearCManifestEnabled = $false
    $outItems = New-Object System.Collections.Generic.List[object]
    $totalDeletedFiles = 0; $totalDeletedBytes = [int64]0; $totalSkipped = 0; $totalErrors = 0
    $notes = New-Object System.Collections.Generic.List[string]
    foreach ($key in $keys) {
        if (-not $byKey.ContainsKey($key)) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-not-found'; Message = '当前扫描中未找到该候选（可能已被删除或环境变化）'; DeletedFiles = 0; DeletedBytes = [int64]0 })
            continue
        }
        $cand = $byKey[$key]
        if (-not $cand.Deletable) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-not-deletable'; Message = [string]$cand.Reason; DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        $allowed = Test-ClearCPathAllowed -Path ([string]$cand.Path) -Root ([string]$cand.Root)
        if (-not $allowed.Ok) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-unsafe'; Message = [string]$allowed.Reason; DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        if (-not $Apply) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'planned'; Message = ''; DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        $stats = New-ClearCStats
        try {
            Invoke-ClearCDirContents -Dir ([string]$cand.Path) -Root ([string]$cand.Root) -Apply $true -Cutoff (Get-Date) -MinAge 0 -ExcludeNames ([string[]]@($cand.Never)) -Stats $stats -RuleId ([string]$cand.RuleId)
        } catch {
            $stats['Errors'] = [int64]$stats['Errors'] + 1
            Add-ClearCNote -Stats $stats -Message ('删除失败: ' + [string]$cand.Path + ' (' + $_.Exception.Message + ')')
        }
        $totalDeletedFiles += [int64]$stats['DeletedFiles']
        $totalDeletedBytes += [int64]$stats['DeletedBytes']
        $totalSkipped += [int64]$stats['SkippedFiles']
        $totalErrors += [int64]$stats['Errors']
        foreach ($n in $stats['Notes']) { if (-not $notes.Contains([string]$n)) { [void]$notes.Add([string]$n) } }
        $status = 'deleted'
        if ([int64]$stats['DeletedFiles'] -eq 0 -and [int64]$stats['Errors'] -gt 0) { $status = 'error' }
        elseif ([int64]$stats['DeletedFiles'] -eq 0) { $status = 'skipped' }
        [void]$outItems.Add([pscustomobject]@{
            Key = $key
            Status = $status
            Message = ''
            Path = [string]$cand.Path
            AppName = [string]$cand.AppName
            Tier = [string]$cand.Tier
            DeletedFiles = [int64]$stats['DeletedFiles']
            DeletedBytes = [int64]$stats['DeletedBytes']
            SkippedFiles = [int64]$stats['SkippedFiles']
            Errors = [int64]$stats['Errors']
        })
    }
    return [pscustomobject]@{
        Ok = $true
        Applied = [bool]$Apply
        Selected = $keys.Count
        DeletedFiles = [int64]$totalDeletedFiles
        DeletedBytes = [int64]$totalDeletedBytes
        SkippedFiles = [int64]$totalSkipped
        Errors = [int64]$totalErrors
        Notes = @($notes.ToArray())
        Items = @($outItems.ToArray())
    }
}


# ClearC GUI PowerShell dispatcher (combined into ClearCGui.ps1 by build-gui.ps1).
# The C# WinForms host passes -ScriptRoot (temp work dir with config/app-rules.json),
# -Action scan|delete, and -SelectionFile for delete. Output is one JSON line.

function Invoke-ClearCGuiAction {
    param([string]$ScriptRoot, [string]$Action = 'scan', [string]$SelectionFile = '')
    $ruleFile = Join-Path $ScriptRoot 'config\app-rules.json'
    if ($Action -eq 'scan') {
        $scan = Get-ClearCCacheScan -RuleFile $ruleFile
        return ($scan | ConvertTo-Json -Depth 10 -Compress)
    }
    if ($Action -eq 'delete') {
        $res = Invoke-ClearCCacheDelete -RuleFile $ruleFile -SelectionFile $SelectionFile -Apply
        return ($res | ConvertTo-Json -Depth 10 -Compress)
    }
    if ($Action -eq 'rules') {
        $db = Get-ClearCAppRuleDb -RuleFile $ruleFile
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
                schemaVersion = 1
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
    $out = Invoke-ClearCGuiAction -ScriptRoot $ScriptRoot -Action $Action -SelectionFile $SelectionFile
    Write-Output $out
} catch {
    Write-Output ([pscustomobject]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json -Compress)
}

