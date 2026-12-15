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
