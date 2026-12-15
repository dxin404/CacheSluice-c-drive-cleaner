param([string]$ScriptRoot)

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


# ClearC - CLI engine, rules, reporting and audit.
# Pure in-process PowerShell/.NET. No external executables, no dynamic compilation, no self-elevation.

Set-StrictMode -Version 2.0
if (-not (Get-Command Expand-ClearCRulePath -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'PathGuard.ps1')
}
if (-not (Get-Command New-ClearCStats -ErrorAction SilentlyContinue)) {
    . (Join-Path $PSScriptRoot 'Handlers.ps1')
}

$script:ClearCToolVersion = '0.2.0'
$script:ClearCRunStamp = ''
$script:ClearCRuleCache = $null
$script:ClearCGuidanceCache = $null

function Get-ClearCRules {
    param([string]$ScriptRoot)
    if ($null -ne $script:ClearCRuleCache) { return $script:ClearCRuleCache }
    $p = Join-Path $ScriptRoot 'config\rules.json'
    if (-not (Test-Path -LiteralPath $p)) { throw "Rules file not found: $p" }
    $j = [System.IO.File]::ReadAllText($p) | ConvertFrom-Json
    $script:ClearCRuleCache = @($j.rules)
    return $script:ClearCRuleCache
}

function Get-ClearCGuidance {
    param([string]$ScriptRoot)
    if ($null -ne $script:ClearCGuidanceCache) { return $script:ClearCGuidanceCache }
    $p = Join-Path $ScriptRoot 'config\guidance.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $j = [System.IO.File]::ReadAllText($p) | ConvertFrom-Json
    $script:ClearCGuidanceCache = @($j.items)
    return $script:ClearCGuidanceCache
}

function Get-ClearCNormalizedIds {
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

function Test-ClearCTargetSelected {
    param($Rule, $Target, [string]$Profile, $IncludeSet, $ExcludeSet)
    $rid = [string]$Rule.id
    if ($ExcludeSet.Contains($rid)) { return $false }
    if ($IncludeSet.Contains($rid)) { return $true }
    if ($Profile -eq 'deep') { return $true }
    $tier = [string](Get-ClearCProp $Target 'tier' (Get-ClearCProp $Rule 'tier' 'S'))
    return ($tier -eq 'S')
}

function Get-ClearCEffectiveAge {
    param($Rule, $Target, [string]$Profile, $Overrides)
    $rid = [string]$Rule.id
    if ($null -ne $Overrides -and $Overrides.ContainsKey($rid)) { return [double]$Overrides[$rid] }
    $base = [double](Get-ClearCProp $Target 'minAgeDays' 0)
    $deep = Get-ClearCProp $Target 'deepMinAgeDays' $null
    if ($Profile -eq 'deep' -and $null -ne $deep) { return [double]$deep }
    return $base
}

function Get-ClearCStatusText {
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

function Get-ClearCRuleStatus {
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

function Get-ClearCTotals {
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

function Invoke-ClearCRuleSet {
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
    $results = New-Object System.Collections.Generic.List[object]
    $deepOnly = New-Object System.Collections.Generic.List[string]
    foreach ($rule in $Rules) {
        $rid = [string]$rule.id
        if ($ExcludeSet.Contains($rid)) { continue }
        $selectedTargets = @()
        foreach ($t in @($rule.targets)) {
            if (Test-ClearCTargetSelected -Rule $rule -Target $t -Profile $Profile -IncludeSet $IncludeSet -ExcludeSet $ExcludeSet) {
                $selectedTargets += $t
            }
        }
        if ($selectedTargets.Count -eq 0) {
            if ($Profile -eq 'standard' -and -not $IncludeSet.Contains($rid)) { [void]$deepOnly.Add($rid) }
            continue
        }
        $ruleStats = New-ClearCStats
        $targetResults = New-Object System.Collections.Generic.List[object]
        $ruleAdmin = [bool](Get-ClearCProp $rule 'admin' $false)
        $sensitive = [bool](Get-ClearCProp $rule 'sensitive' $false)
        $unattendedSensitiveSkip = ($sensitive -and $Unattended -and -not $IncludeSet.Contains($rid))
        foreach ($target in $selectedTargets) {
            $ts = New-ClearCStats
            $tier = [string](Get-ClearCProp $target 'tier' (Get-ClearCProp $rule 'tier' 'S'))
            $targetAdmin = [bool](Get-ClearCProp $target 'admin' $ruleAdmin)
            $kind = [string](Get-ClearCProp $target 'kind' '')
            $skipReason = ''
            if ($unattendedSensitiveSkip) { $skipReason = '敏感项在 -Yes 无人值守下默认跳过；如需执行请显式 -Include ' + $rid }
            elseif ($targetAdmin -and -not $Admin) { $skipReason = '需要管理员权限（未提权，不自动提权）' }
            elseif ($targetAdmin -and $Pending) { $skipReason = '检测到更新/重启挂起，系统项暂停' }
            elseif ([bool](Get-ClearCProp $target 'wuStopped' $false) -and -not (Test-ClearCServiceStopped -Name 'wuauserv')) {
                $skipReason = 'wuauserv 未停止（程序不停止服务）'
            }
            if (-not $skipReason) {
                $procs = $null
                $pProp = $target.PSObject.Properties['processes']
                if ($null -ne $pProp) { $procs = @($pProp.Value) } else { $procs = @(Get-ClearCProp $rule 'processes' @()) }
                $pr = Test-ClearCProcessesRunning -Processes $procs
                if ($pr.Running) { $skipReason = '应用运行中: ' + ($pr.Matches -join ', ') }
            }
            if ($skipReason) {
                Add-ClearCNote -Stats $ts -Message $skipReason
                $targetResults.Add([pscustomobject]@{
                    Kind = $kind; Tier = $tier; Admin = $targetAdmin
                    PlannedFiles = 0; PlannedBytes = [int64]0
                    DeletedFiles = 0; DeletedBytes = [int64]0
                    SkippedFiles = 0; SkippedBytes = [int64]0
                    Errors = 0; Notes = @($skipReason)
                })
                Merge-ClearCStats -Into $ruleStats -From $ts
                continue
            }
            $age = Get-ClearCEffectiveAge -Rule $rule -Target $target -Profile $Profile -Overrides $Overrides
            Add-ClearCEvent ("rule $rid target=$kind age=$age apply=$Apply")
            try {
                switch ($kind) {
                    'contents' { Invoke-ClearCContentsTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'aged-files' { Invoke-ClearCAgedTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'temp' { Invoke-ClearCTempTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'chromium' { Invoke-ClearCChromiumTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'firefox' { Invoke-ClearCFirefoxTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'profile-caches' { Invoke-ClearCProfileCachesTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'named-dirs' { Invoke-ClearCNamedDirsTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'old-versions' { Invoke-ClearCOldVersionsTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'steam-shadercache' { Invoke-ClearCSteamShaderTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    'uwp-tempstate' { Invoke-ClearCUwpTempStateTarget -Target $target -Age $age -Apply $Apply -Stats $ts -RuleId $rid }
                    default {
                        $ts['Errors']++
                        Add-ClearCNote -Stats $ts -Message ("未知 handler: " + $kind)
                    }
                }
            } catch {
                $ts['Errors']++
                Add-ClearCNote -Stats $ts -Message ("处理异常: " + $_.Exception.Message)
            }
            $targetResults.Add([pscustomobject]@{
                Kind = $kind; Tier = $tier; Admin = $targetAdmin
                PlannedFiles = $ts.PlannedFiles; PlannedBytes = $ts.PlannedBytes
                DeletedFiles = $ts.DeletedFiles; DeletedBytes = $ts.DeletedBytes
                SkippedFiles = $ts.SkippedFiles; SkippedBytes = $ts.SkippedBytes
                Errors = $ts.Errors; Notes = @($ts.Notes)
            })
            Merge-ClearCStats -Into $ruleStats -From $ts
        }
        $status = Get-ClearCRuleStatus -Stats $ruleStats -Apply $Apply
        $anyAdmin = $ruleAdmin
        foreach ($tr in $targetResults) { if ($tr.Admin) { $anyAdmin = $true } }
        $notes = @($ruleStats.Notes)
        $res = [pscustomobject]@{
            id = $rid
            name = [string]$rule.name
            tier = [string](Get-ClearCProp $rule 'tier' 'S')
            admin = $anyAdmin
            sensitive = $sensitive
            status = $status
            statusText = (Get-ClearCStatusText $status)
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
        Add-ClearCEvent ("rule $rid status=$status planned=$($res.plannedFiles) deleted=$($res.deletedFiles) errors=$($res.errors)")
    }
    $totals = Get-ClearCTotals -Results $results.ToArray()
    return [pscustomobject]@{ Results = $results.ToArray(); Totals = $totals; DeepOnly = @($deepOnly) }
}

function Get-ClearCGuidanceReport {
    param([object[]]$Guidance)
    $out = New-Object System.Collections.Generic.List[object]
    foreach ($item in @($Guidance)) {
        $bytes = [int64]0
        $found = $false
        $pathsOut = New-Object System.Collections.Generic.List[string]
        $measure = [bool](Get-ClearCProp $item 'measure' $true)
        foreach ($raw in @(Get-ClearCProp $item 'paths' @())) {
            $p = $null
            try { $p = Expand-ClearCRulePath $raw } catch { continue }
            if ([string]::IsNullOrWhiteSpace($p)) { continue }
            [void]$pathsOut.Add($p)
            if ($measure -and ((Test-ClearCDirExists $p) -or (Test-ClearCFileExists $p))) {
                $found = $true
                $bytes += (Get-ClearCPathSize $p)
            }
        }
        $out.Add([pscustomobject]@{
            id = [string]$item.id
            name = [string]$item.name
            tier = [string]$item.tier
            admin = [bool](Get-ClearCProp $item 'admin' $false)
            bytes = if ($found) { [int64]$bytes } else { $null }
            paths = @($pathsOut)
            notes = [string](Get-ClearCProp $item 'notes' '')
            action = [string](Get-ClearCProp $item 'action' '')
        })
    }
    return $out.ToArray()
}

# ---- output / report helpers ----

function Get-ClearCOutputContext {
    param([string]$ScriptRoot, [string]$ReportDir, [string]$LogDir, [string]$Stamp)
    $baseReport = if ([string]::IsNullOrWhiteSpace($ReportDir)) { Join-Path $ScriptRoot 'reports' } else { $ReportDir }
    $baseLog = if ([string]::IsNullOrWhiteSpace($LogDir)) { Join-Path $ScriptRoot 'logs' } else { $LogDir }
    if (-not [System.IO.Path]::IsPathRooted($baseReport)) { $baseReport = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $baseReport)) }
    if (-not [System.IO.Path]::IsPathRooted($baseLog)) { $baseLog = [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $baseLog)) }
    try { [void][System.IO.Directory]::CreateDirectory($baseReport) } catch { $baseReport = Join-Path $env:LOCALAPPDATA 'ClearC\reports'; [void][System.IO.Directory]::CreateDirectory($baseReport) }
    try { [void][System.IO.Directory]::CreateDirectory($baseLog) } catch { $baseLog = Join-Path $env:LOCALAPPDATA 'ClearC\logs'; [void][System.IO.Directory]::CreateDirectory($baseLog) }
    return [pscustomobject]@{
        ReportDir = $baseReport
        LogDir = $baseLog
        ReportPath = Join-Path $baseReport ("clearc-$Stamp.json")
        LogPath = Join-Path $baseLog ("clearc-$Stamp.log")
        ManifestPath = Join-Path $baseReport ("clearc-$Stamp-manifest.csv")
    }
}

function Write-ClearCReportFiles {
    param($Report, $OutCtx, [bool]$Manifest)
    if ($Manifest) {
        $rows = $script:ClearCManifestRows.ToArray()
        $csv = @()
        if ($rows.Count -gt 0) {
            $csv = @($rows | ConvertTo-Csv -NoTypeInformation)
        } else {
            $csv = @('"RuleId","Path","SizeBytes","Status","Timestamp"')
        }
        Write-ClearCUtf8File -Path $OutCtx.ManifestPath -Content ($csv -join "`r`n")
        $Report['manifestPath'] = $OutCtx.ManifestPath
    }
    $Report['reportPath'] = $OutCtx.ReportPath
    $Report['logPath'] = $OutCtx.LogPath
    $json = ($Report | ConvertTo-Json -Depth 12)
    Write-ClearCUtf8File -Path $OutCtx.ReportPath -Content $json
    $logText = ($script:ClearCEvents -join "`r`n")
    if (-not [string]::IsNullOrWhiteSpace($logText)) { Write-ClearCUtf8File -Path $OutCtx.LogPath -Content $logText }
}

function Show-ClearCHeader {
    param([string]$Mode, [string]$Profile, [bool]$Admin, [bool]$Pending, [int64]$FreeBefore)
    Write-Output ("ClearC v$($script:ClearCToolVersion) | 模式: $Mode | 档位: $Profile | 管理员: " + $(if ($Admin) { '是' } else { '否' }) + " | 更新/重启挂起: " + $(if ($Pending) { '是' } else { '否' }))
    Write-Output ("C: 可用空间（开始前）: " + (Format-ClearCBytes $FreeBefore))
    Write-Output ''
}

function Show-ClearCRuleTable {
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
            大小 = Format-ClearCBytes $sizeBytes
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

function Show-ClearCGuidance {
    param([object[]]$Guidance, [int]$Top = 10)
    $items = @($Guidance | Where-Object { $null -ne $_.bytes -and $_.bytes -gt 0 } | Sort-Object bytes -Descending | Select-Object -First $Top)
    if ($items.Count -eq 0) { return }
    Write-Output '--- R/X 提示（不会自动清理；仅供你决定是否手工处理）---'
    $rows = foreach ($g in $items) {
        $act = $g.action
        if ($act.Length -gt 90) { $act = $act.Substring(0, 87) + '...' }
        [pscustomobject]@{ ID = $g.id; 档位 = $g.tier; 项目 = $g.name; 实测 = (Format-ClearCBytes $g.bytes); 建议 = $act }
    }
    Write-Output ($rows | Format-Table -AutoSize | Out-String)
}

function Show-ClearCSummary {
    param($Totals, [int]$DeepOnlyCount, [bool]$Apply, [int64]$FreeBefore, [int64]$FreeAfter, $OutCtx, [bool]$Quiet)
    Write-Output '--- 汇总 ---'
    Write-Output ("规则命中: " + $Totals.RulesWithWork + " 条；预计/已处理文件: " + $Totals.PlannedFiles + "；实际删除: " + $Totals.DeletedFiles + "；跳过: " + $Totals.SkippedFiles + "；错误: " + $Totals.Errors)
    if ($Apply) {
        Write-Output ("本次释放: " + (Format-ClearCBytes $Totals.DeletedBytes) + "（跳过 " + (Format-ClearCBytes $Totals.SkippedBytes) + "）")
        Write-Output ("C: 可用空间（结束后）: " + (Format-ClearCBytes $FreeAfter) + "；变化: " + (Format-ClearCBytes ([int64]($FreeAfter - $FreeBefore))))
    } else {
        Write-Output ("Standard/S-D 命中合计: " + (Format-ClearCBytes $Totals.PlannedBytes) + "（仅预览，未删除）")
        if ($DeepOnlyCount -gt 0) { Write-Output ("另有 $DeepOnlyCount 条 D 档规则未包含；用 -Profile deep 预览。") }
    }
    if ($OutCtx) {
        Write-Output ("报告: " + $OutCtx.ReportPath)
        Write-Output ("日志: " + $OutCtx.LogPath)
        if ($Totals.Errors -gt 0) { Write-Output ("提示: 有 " + $Totals.Errors + " 个错误，请查看报告中的 notes。") }
    }
    if (-not $Apply) { Write-Output '下一步: 确认后运行 .\ClearC.ps1 -Apply（可加 -Profile deep）；真正删除前会再次确认。' }
}

# ---- audit ----

function Get-ClearCClassificationRoots {
    param([object[]]$Rules, [object[]]$Guidance)
    $ruleRoots = New-Object System.Collections.Generic.List[object]
    $guideRoots = New-Object System.Collections.Generic.List[object]
    foreach ($r in @($Rules)) {
        foreach ($t in @($r.targets)) {
            $kind = [string](Get-ClearCProp $t 'kind' '')
            $raws = @()
            if ($kind -eq 'contents' -or $kind -eq 'aged-files' -or $kind -eq 'temp') { $raws = @(Get-ClearCProp $t 'paths' @()) }
            elseif ($kind -eq 'chromium' -or $kind -eq 'firefox') { $raws = @(Get-ClearCProp $t 'bases' @()) }
            elseif ($kind -eq 'profile-caches' -or $kind -eq 'named-dirs' -or $kind -eq 'uwp-tempstate') { $raws = @(Get-ClearCProp $t 'base' '') }
            elseif ($kind -eq 'old-versions') { $raws = @(Get-ClearCProp $t 'appsPath' '') }
            foreach ($raw in $raws) {
                if ([string]::IsNullOrWhiteSpace($raw)) { continue }
                try { $p = Expand-ClearCRulePath $raw } catch { continue }
                [void]$ruleRoots.Add([pscustomobject]@{ Id = [string]$r.id; Path = $p })
            }
        }
    }
    foreach ($g in @($Guidance)) {
        foreach ($raw in @(Get-ClearCProp $g 'paths' @())) {
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            try { $p = Expand-ClearCRulePath $raw } catch { continue }
            [void]$guideRoots.Add([pscustomobject]@{ Id = [string]$g.id; Tier = [string]$g.tier; Path = $p })
        }
    }
    return [pscustomobject]@{ RuleRoots = $ruleRoots.ToArray(); GuideRoots = $guideRoots.ToArray() }
}

function Get-ClearCAuditClass {
    param([string]$Path, $ClassRoots)
    $p = ConvertTo-ClearCNormalPath $Path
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
    $protected = Test-ClearCProtectedPath $p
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

function Invoke-ClearCAuditScan {
    param([object[]]$Rules, [object[]]$Guidance)
    $classRoots = Get-ClearCClassificationRoots -Rules $Rules -Guidance $Guidance
    $cRoot = 'C:\'
    $fixtureRoot = $false
    if ($env:CLEARC_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CLEARC_AUDIT_C_ROOT)) {
        $cRoot = $env:CLEARC_AUDIT_C_ROOT
        $fixtureRoot = $true
    }
    $cRoot = ConvertTo-ClearCNormalPath $cRoot
    $candidates = New-Object System.Collections.Generic.List[string]
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $add = {
        param([string]$p)
        if ([string]::IsNullOrWhiteSpace($p)) { return }
        try { $n = ConvertTo-ClearCNormalPath $p } catch { return }
        if ($seen.Add($n)) { [void]$candidates.Add($n) }
    }
    if (Test-ClearCDirExists $cRoot) {
        $skipNames = @('Windows', 'Program Files', 'Program Files (x86)', 'Users', 'ProgramData', '$Recycle.Bin', 'System Volume Information', 'Recovery', 'Documents and Settings')
        if ($fixtureRoot) { $skipNames = @() }
        try {
            foreach ($d in [System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $cRoot))) {
                $full = ConvertFrom-ClearCExtendedPath $d
                $n = [System.IO.Path]::GetFileName($full)
                if ($skipNames -contains $n) { continue }
                & $add $full
            }
            foreach ($f in [System.IO.Directory]::EnumerateFiles((ConvertTo-ClearCExtendedPath $cRoot))) {
                $full = ConvertFrom-ClearCExtendedPath $f
                try { $len = [int64]([System.IO.FileInfo]::new($f)).Length } catch { continue }
                if ($len -ge 52428800) { & $add $full }
            }
        } catch { }
    }
    $extraRoots = @($env:LOCALAPPDATA, $env:APPDATA, $env:PROGRAMDATA, (Join-Path $env:USERPROFILE 'AppData\LocalLow'))
    foreach ($er in $extraRoots) {
        if ([string]::IsNullOrWhiteSpace($er)) { continue }
        try { $er = ConvertTo-ClearCNormalPath $er } catch { continue }
        if (-not (Test-ClearCDirExists $er)) { continue }
        try {
            foreach ($d in [System.IO.Directory]::EnumerateDirectories((ConvertTo-ClearCExtendedPath $er))) {
                & $add (ConvertFrom-ClearCExtendedPath $d)
            }
        } catch { }
    }
    $auditMinBytes = [int64]52428800
    if ($env:CLEARC_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CLEARC_AUDIT_MIN_BYTES)) {
        $tmp = [int64]0
        if ([int64]::TryParse($env:CLEARC_AUDIT_MIN_BYTES, [ref]$tmp) -and $tmp -ge 0) { $auditMinBytes = $tmp }
    }
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($c in $candidates) {
        try {
            if (Test-ClearCReparseInPath $c) { continue }
            $bytes = Get-ClearCPathSize $c
            if ($bytes -lt $auditMinBytes) { continue }
            $cls = Get-ClearCAuditClass -Path $c -ClassRoots $classRoots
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

function Write-ClearCError {
    param([string]$Message)
    Write-Output ("ERROR: " + $Message)
}

function Invoke-ClearCMain {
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
    $script:ClearCEvents = New-Object System.Collections.Generic.List[string]
    $script:ClearCManifestRows = New-Object System.Collections.Generic.List[object]
    $script:ClearCManifestEnabled = [bool]$Manifest
    $script:ClearCRunStamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    Reset-ClearCRuntimeCaches
    Add-ClearCEvent ("start version=$($script:ClearCToolVersion) profile=$Profile audit=$Audit apply=$Apply")
    if ($Audit -and $Apply) { Write-ClearCError '-Audit 与 -Apply 不能同时使用'; return 2 }
    if ($Audit -and $EmptyRecycleBin) { Write-ClearCError '-Audit 不能与 -EmptyRecycleBin 同时使用'; return 2 }
    if ($EmptyRecycleBin -and -not $Apply) { Write-ClearCError '-EmptyRecycleBin 需要同时使用 -Apply（并会二次确认）'; return 2 }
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
        if (-not (Test-Path -LiteralPath $cfgPath)) { Write-ClearCError "配置文件不存在: $cfgPath"; return 2 }
        try {
            $cfg = [System.IO.File]::ReadAllText($cfgPath) | ConvertFrom-Json
            $cfgProfile = [string](Get-ClearCProp $cfg 'profile' '')
            $cfgExclude = @(Get-ClearCProp $cfg 'exclude' @())
            $cfgReportDir = [string](Get-ClearCProp $cfg 'reportDir' '')
            $cfgLogDir = [string](Get-ClearCProp $cfg 'logDir' '')
            $ov = Get-ClearCProp $cfg 'overrides' $null
            if ($null -ne $ov) {
                foreach ($p in $ov.PSObject.Properties) { $cfgOverrides[$p.Name.ToUpperInvariant()] = $p.Value }
            }
        } catch { Write-ClearCError ("配置文件解析失败: " + $_.Exception.Message); return 2 }
    }
    if (-not $ProfileSpecified -and -not [string]::IsNullOrWhiteSpace($cfgProfile)) { $Profile = $cfgProfile }
    if ($Profile -notin @('standard', 'deep')) { Write-ClearCError "-Profile 只能是 standard 或 deep"; return 2 }
    if (-not $ReportDirSpecified -and -not [string]::IsNullOrWhiteSpace($cfgReportDir)) { $ReportDir = $cfgReportDir }
    if (-not $LogDirSpecified -and -not [string]::IsNullOrWhiteSpace($cfgLogDir)) { $LogDir = $cfgLogDir }

    # ---- load configs ----
    try {
        $rules = Get-ClearCRules -ScriptRoot $ScriptRoot
        $guidanceDefs = Get-ClearCGuidance -ScriptRoot $ScriptRoot
    } catch { Write-ClearCError ("加载规则失败: " + $_.Exception.Message); return 2 }
    $ruleIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rules) { [void]$ruleIds.Add([string]$r.id) }
    $guidanceIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($g in $guidanceDefs) { [void]$guidanceIds.Add([string]$g.id) }
    $knownIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $rules) { [void]$knownIds.Add([string]$r.id) }
    foreach ($g in $guidanceDefs) { [void]$knownIds.Add([string]$g.id) }

    $includeIds = @(Get-ClearCNormalizedIds -Items $Include)
    $excludeIds = @(Get-ClearCNormalizedIds -Items $Exclude) + @(Get-ClearCNormalizedIds -Items $cfgExclude)
    $includeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $excludeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $includeIds) {
        if ($id -eq 'A7') { Write-ClearCError 'A7（回收站）不能 -Include；请使用 -EmptyRecycleBin'; return 2 }
        if (-not $ruleIds.Contains($id)) {
            if ($guidanceIds.Contains($id)) { Write-ClearCError "规则 $id 属于 R/X 指引，不能 -Include；程序不会自动清理它" }
            else { Write-ClearCError "未知规则 ID: $id" }
            return 2
        }
        [void]$includeSet.Add($id)
    }
    foreach ($id in $excludeIds) {
        if (-not $knownIds.Contains($id)) { Write-ClearCError "未知规则 ID（-Exclude/配置）: $id"; return 2 }
        [void]$excludeSet.Add($id)
    }
    $overrides = @{}
    foreach ($k in $cfgOverrides.Keys) {
        if (-not $ruleIds.Contains($k)) { Write-ClearCError "配置 overrides 中存在未知规则 ID: $k"; return 2 }
        $val = 0.0
        if (-not [double]::TryParse([string]$cfgOverrides[$k], [ref]$val) -or $val -lt 0) { Write-ClearCError "配置 overrides.$k 必须是非负数字"; return 2 }
        $overrides[$k] = $val
    }

    $admin = Test-ClearCIsAdmin
    $pending = Test-ClearCPendingReboot
    $freeBefore = Get-ClearCFreeBytes
    $outCtx = Get-ClearCOutputContext -ScriptRoot $ScriptRoot -ReportDir $ReportDir -LogDir $LogDir -Stamp $script:ClearCRunStamp

    # ---- audit ----
    if ($Audit) {
        Add-ClearCEvent "audit scan start"
        $auditData = Invoke-ClearCAuditScan -Rules $rules -Guidance $guidanceDefs
        $guidance = Get-ClearCGuidanceReport -Guidance $guidanceDefs
        $recycle = Get-ClearCRecycleBinStats
        $freeAfter = Get-ClearCFreeBytes
        $report = [ordered]@{
            tool = 'ClearC'; version = $script:ClearCToolVersion
            generatedAt = (Get-Date).ToString('o')
            isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'audit'; drive = 'C:'
            freeBeforeBytes = $freeBefore; freeAfterBytes = $freeAfter
            include = @($includeIds); exclude = @($excludeIds)
            rules = @(); totals = [ordered]@{ PlannedFiles = 0; PlannedBytes = 0; DeletedFiles = 0; DeletedBytes = 0; SkippedFiles = 0; SkippedBytes = 0; Errors = 0; RulesWithWork = 0 }
            guidance = @($guidance); recycleBin = [ordered]@{ items = $recycle.Items; bytes = $recycle.Bytes; error = $recycle.Error }
            audit = [ordered]@{ topItems = @($auditData.TopItems); unknownCount = $auditData.UnknownCount; unknownItems = @($auditData.UnknownItems); scannedBytes = $auditData.TotalBytes }
            errors = @()
        }
        Add-ClearCEvent "audit scan done items=$($auditData.Items.Count) unknown=$($auditData.UnknownCount)"
        Write-ClearCReportFiles -Report $report -OutCtx $outCtx -Manifest $false
        if ($Json) {
            Write-Output ($report | ConvertTo-Json -Depth 12)
            return 0
        }
        if (-not $Quiet) {
            Show-ClearCHeader -Mode '审计（只读）' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            $rows = foreach ($it in @($auditData.TopItems)) {
                [pscustomobject]@{
                    大小 = (Format-ClearCBytes $it.bytes)
                    目录 = $it.path
                    分类 = $it.classification
                    未知 = if ($it.unknown) { '是' } else { '' }
                }
            }
            if ($rows.Count -gt 0) { Write-Output ($rows | Format-Table -AutoSize | Out-String) }
            Write-Output ("审计命中大目录/文件（阈值见报告）: $($auditData.Items.Count) 项；未分类 " + $auditData.UnknownCount + " 项。未分类项不会被自动清理。")
            Write-Output ''
            Show-ClearCGuidance -Guidance $guidance -Top 12
            Write-Output ("回收站: " + $recycle.Items + " 项 / " + (Format-ClearCBytes $recycle.Bytes) + "（默认不清理；需 -Apply -EmptyRecycleBin 显式开关）")
            Write-Output ("报告: " + $outCtx.ReportPath + "；日志: " + $outCtx.LogPath)
        } else {
            Write-Output ("审计完成: " + $auditData.Items.Count + " 项；未分类 " + $auditData.UnknownCount + " 项；报告: " + $outCtx.ReportPath)
        }
        return 0
    }

    # ---- scan ----
    $scan = Invoke-ClearCRuleSet -Rules $rules -Profile $Profile -Apply $false -IncludeSet $includeSet -ExcludeSet $excludeSet -Overrides $overrides -Admin $admin -Pending $pending -ScriptRoot $ScriptRoot -Unattended $false
    $guidance = Get-ClearCGuidanceReport -Guidance $guidanceDefs
    $recycle = Get-ClearCRecycleBinStats
    $freeAfter = $freeBefore
    $deepOnlyCount = @($scan.DeepOnly).Count

    if (-not $Apply) {
        $report = [ordered]@{
            tool = 'ClearC'; version = $script:ClearCToolVersion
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
        Add-ClearCEvent "dry-run done planned=$($scan.Totals.PlannedBytes) errors=$($scan.Totals.Errors)"
        Write-ClearCReportFiles -Report $report -OutCtx $outCtx -Manifest $Manifest
        if ($Json) { Write-Output ($report | ConvertTo-Json -Depth 12); return $(if ($scan.Totals.Errors -gt 0) { 1 } else { 0 }) }
        if (-not $Quiet) {
            Show-ClearCHeader -Mode '扫描/预览（只读）' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            Show-ClearCRuleTable -Results @($scan.Results) -Apply $false
            Show-ClearCGuidance -Guidance $guidance -Top 10
            Write-Output ("回收站: " + $recycle.Items + " 项 / " + (Format-ClearCBytes $recycle.Bytes) + "（默认不清理；需 -Apply -EmptyRecycleBin 显式开关）")
            Write-Output '工作区保护: QQ/微信聊天记录、剪映草稿 Projects、游戏存档等均为 X，不在清理范围；程序不会自动清理。'
            Write-Output ''
        }
        Show-ClearCSummary -Totals $scan.Totals -DeepOnlyCount $deepOnlyCount -Apply $false -FreeBefore $freeBefore -FreeAfter $freeBefore -OutCtx $outCtx -Quiet $Quiet
        return $(if ($scan.Totals.Errors -gt 0) { 1 } else { 0 })
    }

    # ---- apply: confirm ----
    $hasPlanned = ($scan.Totals.PlannedBytes -gt 0 -or $scan.Totals.PlannedFiles -gt 0)
    $needWork = $hasPlanned -or [bool]$EmptyRecycleBin
    if (-not $needWork) {
        $report = [ordered]@{
            tool = 'ClearC'; version = $script:ClearCToolVersion
            generatedAt = (Get-Date).ToString('o')
            isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'apply'; drive = 'C:'
            freeBeforeBytes = $freeBefore; freeAfterBytes = $freeBefore
            include = @($includeIds); exclude = @($excludeIds)
            rules = @($scan.Results); totals = $scan.Totals
            guidance = @($guidance)
            recycleBin = [ordered]@{ items = $recycle.Items; bytes = $recycle.Bytes; error = $recycle.Error; emptied = $false }
            deepOnly = @($scan.DeepOnly); errors = @()
        }
        Add-ClearCEvent "apply: no eligible work"
        Write-ClearCReportFiles -Report $report -OutCtx $outCtx -Manifest $Manifest
        if ($Json) { Write-Output ($report | ConvertTo-Json -Depth 12); return $(if ($scan.Totals.Errors -gt 0) { 1 } else { 0 }) }
        if (-not $Quiet) {
            Show-ClearCHeader -Mode '清理（无命中）' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            Show-ClearCRuleTable -Results @($scan.Results) -Apply $false
        }
        Show-ClearCSummary -Totals $scan.Totals -DeepOnlyCount $deepOnlyCount -Apply $false -FreeBefore $freeBefore -FreeAfter $freeBefore -OutCtx $outCtx -Quiet $Quiet
        return 0
    }
    if (-not $Yes) {
        if (-not $Quiet) {
            Show-ClearCHeader -Mode '清理前确认' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
            Show-ClearCRuleTable -Results @($scan.Results) -Apply $false
            Write-Output ("回收站: " + $recycle.Items + " 项 / " + (Format-ClearCBytes $recycle.Bytes) + "；-EmptyRecycleBin: " + $(if ($EmptyRecycleBin) { '是' } else { '否' }))
            Write-Output '工作区保护: QQ/微信聊天记录、剪映草稿 Projects、游戏存档等均为 X；敏感项（带 *）只在这一次确认中一并确认，不会重复弹窗。'
            Write-Output ''
        }
        Write-Output ("即将删除约 " + (Format-ClearCBytes $scan.Totals.PlannedBytes) + "（" + $scan.Totals.PlannedFiles + " 个文件）；跳过 " + $scan.Totals.SkippedFiles + "；此操作不可恢复（缓存会重建，用户数据不在范围）。")
        if ($EmptyRecycleBin) { Write-Output '警告: 同时将清空当前用户 C 盘回收站，回收站内容不可恢复。' }
        $ans = Read-Host '输入 yes 继续，其他任意输入取消'
        if ($ans -notmatch '^(y|yes)$') {
            Add-ClearCEvent 'apply cancelled by user'
            Write-Output '已取消，未删除任何文件。'
            return 3
        }
    }

    # ---- apply: execute ----
    $script:ClearCManifestRows = New-Object System.Collections.Generic.List[object]
    Add-ClearCEvent 'apply start'
    $applyRun = Invoke-ClearCRuleSet -Rules $rules -Profile $Profile -Apply $true -IncludeSet $includeSet -ExcludeSet $excludeSet -Overrides $overrides -Admin $admin -Pending $pending -ScriptRoot $ScriptRoot -Unattended ([bool]$Yes)
    $recycleResult = [ordered]@{ itemsBefore = $recycle.Items; bytesBefore = $recycle.Bytes; itemsAfter = $recycle.Items; bytesAfter = $recycle.Bytes; emptied = $false; error = $recycle.Error }
    if ($EmptyRecycleBin) {
        if ($recycle.Items -gt 0) {
            try {
                Clear-RecycleBin -DriveLetter C -Force -ErrorAction Stop
                $after = Get-ClearCRecycleBinStats
                $recycleResult.itemsAfter = $after.Items
                $recycleResult.bytesAfter = $after.Bytes
                $recycleResult.emptied = $true
                Add-ClearCEvent ("recyclebin emptied items=$($recycle.Items) bytes=$($recycle.Bytes)")
            } catch {
                $recycleResult.error = $_.Exception.Message
                Add-ClearCEvent ("recyclebin error: " + $_.Exception.Message)
            }
        } else {
            $recycleResult.emptied = $false
            Add-ClearCEvent 'recyclebin already empty'
        }
    }
    $freeAfter = Get-ClearCFreeBytes
    $applyErrors = @()
    if ($recycleResult.error) { $applyErrors += ("回收站: " + $recycleResult.error) }
    $report = [ordered]@{
        tool = 'ClearC'; version = $script:ClearCToolVersion
        generatedAt = (Get-Date).ToString('o')
        isAdmin = $admin; pendingReboot = $pending; profile = $Profile; mode = 'apply'; drive = 'C:'
        freeBeforeBytes = $freeBefore; freeAfterBytes = $freeAfter
        include = @($includeIds); exclude = @($excludeIds)
        rules = @($applyRun.Results); totals = $applyRun.Totals
        guidance = @($guidance)
        recycleBin = $recycleResult
        deepOnly = @($applyRun.DeepOnly); errors = @($applyErrors)
    }
    Add-ClearCEvent ("apply done deleted=$($applyRun.Totals.DeletedBytes) skipped=$($applyRun.Totals.SkippedBytes) errors=$($applyRun.Totals.Errors)")
    Write-ClearCReportFiles -Report $report -OutCtx $outCtx -Manifest $Manifest
    $exitCode = if ($applyRun.Totals.Errors -gt 0 -or $applyErrors.Count -gt 0) { 1 } else { 0 }
    if ($Json) { Write-Output ($report | ConvertTo-Json -Depth 12); return $exitCode }
    if (-not $Quiet) {
        Show-ClearCHeader -Mode '清理结果' -Profile $Profile -Admin $admin -Pending $pending -FreeBefore $freeBefore
        Show-ClearCRuleTable -Results @($applyRun.Results) -Apply $true
    }
    if ($EmptyRecycleBin) {
        Write-Output ("回收站: 清空前 " + $recycleResult.itemsBefore + " 项 / " + (Format-ClearCBytes $recycleResult.bytesBefore) + "；清空后 " + $recycleResult.itemsAfter + " 项 / " + (Format-ClearCBytes $recycleResult.bytesAfter))
    }
    Write-Output ''
    Show-ClearCSummary -Totals $applyRun.Totals -DeepOnlyCount 0 -Apply $true -FreeBefore $freeBefore -FreeAfter $freeAfter -OutCtx $outCtx -Quiet $Quiet
    if ($applyErrors.Count -gt 0) { Write-Output ("其他错误: " + ($applyErrors -join '; ')) }
    return $exitCode
}


# Interactive menu appended to the combined ClearC script.
# Only keys 1/2/3/4 are accepted. No confirmation prompts, no Enter needed, no mouse.

$script:MenuReportDir = Join-Path $ScriptRoot 'reports'
$script:MenuLogDir = Join-Path $ScriptRoot 'logs'

function Read-ClearCMenuChoice {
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

function Invoke-ClearCMenuEngine {
    param([hashtable]$Parameters)
    $raw = @(Invoke-ClearCMain @Parameters)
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

function Show-ClearCMenu {
    $admin = Test-ClearCIsAdmin
    $free = Get-ClearCFreeBytes
    [Console]::WriteLine('')
    [Console]::WriteLine('================ ClearC · C盘缓存清理 ================')
    [Console]::WriteLine('C: 可用 ' + (Format-ClearCBytes $free) + ' | 管理员: ' + $(if ($admin) { '是' } else { '否（系统项跳过）' }))
    [Console]::WriteLine('  1  查看可清理项（只读）')
    [Console]::WriteLine('  2  清理标准缓存（推荐）')
    [Console]::WriteLine('  3  深度清理（含敏感项：夸克PDF/剪映旧版/微信WebView/更新器）')
    [Console]::WriteLine('  4  退出')
    [Console]::WriteLine('只按 1/2/3/4 键，无需回车。QQ/微信聊天记录、剪映草稿、游戏存档不会清理。')
}

function Show-ClearCMenuPreview {
    $base = @{ ScriptRoot = $ScriptRoot; Json = $true; ReportDir = $script:MenuReportDir; LogDir = $script:MenuLogDir }
    $pStd = $base + @{ Profile = 'standard' }
    $pDeep = $base + @{ Profile = 'deep' }
    $std = Invoke-ClearCMenuEngine -Parameters $pStd
    $deep = Invoke-ClearCMenuEngine -Parameters $pDeep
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
    [Console]::WriteLine('标准(2): ' + (Format-ClearCBytes $stdBytes) + ' / ' + $stdFiles + ' 文件')
    [Console]::WriteLine('深度(3): ' + (Format-ClearCBytes $deepBytes) + ' / ' + $deepFiles + ' 文件；其中敏感项 ' + (Format-ClearCBytes $sensBytes))
    $top = @($deep.Json.rules | Where-Object { $_.plannedFiles -gt 0 } | Sort-Object plannedBytes -Descending | Select-Object -First 8)
    if ($top.Count -gt 0) {
        [Console]::WriteLine('主要项目:')
        foreach ($r in $top) {
            $mark = ''
            if ($r.sensitive -eq $true) { $mark = '*' }
            [Console]::WriteLine('  ' + $mark + $r.id + ' ' + $r.name + '  ' + (Format-ClearCBytes ([int64]$r.plannedBytes)))
        }
    }
    if ($std.Json.isAdmin -eq $false) {
        [Console]::WriteLine('提示: 当前非管理员，系统项不会清理；右键“以管理员身份运行”可包含系统项。')
    }
    [Console]::WriteLine('另: 休眠/分页/QQ聊天记录/剪映草稿等不会自动清理；应用运行中会跳过对应项。')
}

function Show-ClearCMenuResult {
    param($Run, [string]$Label, [bool]$Deep)
    if ($null -eq $Run.Json) {
        [Console]::WriteLine('')
        [Console]::WriteLine($Label + '失败：' + $Run.Text.Trim())
        return
    }
    $t = $Run.Json.totals
    [Console]::WriteLine('')
    [Console]::WriteLine('---- ' + $Label + '完成 ----')
    [Console]::WriteLine('删除 ' + (Format-ClearCBytes ([int64]$t.DeletedBytes)) + ' / ' + $t.DeletedFiles + ' 文件；跳过 ' + $t.SkippedFiles + ' 个；错误 ' + $t.Errors)
    [Console]::WriteLine('C: 可用 ' + (Format-ClearCBytes ([int64]$Run.Json.freeBeforeBytes)) + ' → ' + (Format-ClearCBytes ([int64]$Run.Json.freeAfterBytes)))
    $top = @($Run.Json.rules | Where-Object { $_.deletedFiles -gt 0 } | Sort-Object deletedBytes -Descending | Select-Object -First 8)
    if ($top.Count -gt 0) {
        [Console]::WriteLine('已清理:')
        foreach ($r in $top) {
            [Console]::WriteLine('  ' + $r.id + ' ' + $r.name + '  ' + (Format-ClearCBytes ([int64]$r.deletedBytes)))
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

function Invoke-ClearCMenuStandard {
    $p = @{ ScriptRoot = $ScriptRoot; Profile = 'standard'; Apply = $true; Yes = $true; Json = $true; ReportDir = $script:MenuReportDir; LogDir = $script:MenuLogDir }
    $run = Invoke-ClearCMenuEngine -Parameters $p
    Show-ClearCMenuResult -Run $run -Label '标准清理' -Deep $false
}

function Invoke-ClearCMenuDeep {
    $p = @{ ScriptRoot = $ScriptRoot; Profile = 'deep'; Apply = $true; Yes = $true; Include = @('D4', 'E3', 'E4', 'E13', 'E21', 'E23'); Json = $true; ReportDir = $script:MenuReportDir; LogDir = $script:MenuLogDir }
    $run = Invoke-ClearCMenuEngine -Parameters $p
    Show-ClearCMenuResult -Run $run -Label '深度清理' -Deep $true
}

while ($true) {
    Show-ClearCMenu
    $choice = Read-ClearCMenuChoice
    if ($choice -eq '1') { Show-ClearCMenuPreview }
    elseif ($choice -eq '2') { Invoke-ClearCMenuStandard }
    elseif ($choice -eq '3') { Invoke-ClearCMenuDeep }
    else { [Console]::WriteLine('已退出。'); break }
}

