# CacheSluice - path, permission, process, reparse and update guards.
# Pure in-process PowerShell/.NET. No external executables are started from this file.

Set-StrictMode -Version 2.0

# Tool version constant (single source: version.json; build scripts verify equality).
$script:CacheSluiceToolVersion = '1.3.4'

# Shared global user-data protection policy for destructive cache operations.
# Used by BOTH deletion (Handlers/Discovery) and compression (Compression) so
# the two paths cannot drift. Matching is basename-style (case-insensitive -like).
$script:CacheSluiceUserDataNames = @(
    'Cookies', 'Login Data', 'Login Data For Account', 'History', 'Bookmarks', 'Web Data',
    'Local State', 'Preferences', 'Local Storage', 'IndexedDB', 'Session Storage',
    'Saved Games', '*.sav', '*.docx', '*.xlsx', '*.pptx', '*.pdf', '*.kdbx', '*.pst', '*.ost', '*.txt'
)
# Backwards-compatible alias for the compression module.
$script:CacheSluiceCompressionUserDataNames = $script:CacheSluiceUserDataNames

function Test-CacheSluiceUserDataName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    foreach ($tok in $script:CacheSluiceUserDataNames) {
        if ($Name -like $tok) { return $true }
    }
    return $false
}

function Get-CacheSluiceProp {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -ne $p) { return $p.Value }
    return $Default
}

function ConvertTo-CacheSluiceNormalPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function ConvertTo-CacheSluiceExtendedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($Path.StartsWith('\\?\')) { return $Path }
    if ($Path.StartsWith('\\')) { return '\\?\UNC\' + $Path.Substring(2) }
    # Only use the extended prefix for long paths. Some hosted .NET Framework
    # processes have legacy path handling enabled, where "\\?\" on short paths
    # can fail; normal paths work everywhere for the common case.
    if ($Path.Length -lt 240) { return $Path }
    return '\\?\' + $Path
}

function ConvertFrom-CacheSluiceExtendedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    if ($Path.StartsWith('\\?\UNC\')) { return '\\' + $Path.Substring(8) }
    if ($Path.StartsWith('\\?\')) { return $Path.Substring(4) }
    return $Path
}

function Get-CacheSluiceFixedDriveRoots {
    $override = $env:CACHESLUICE_TEST_FIXED_DRIVES
    # Test hooks are honored only when the harness flag is also set.
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($override)) {
        $roots = @()
        foreach ($raw in ($override -split '[,; ]+')) {
            $r = $raw.Trim()
            if ([string]::IsNullOrWhiteSpace($r)) { continue }
            if ($r.Length -eq 1) { $r = $r + ':' }
            if ($r -notmatch '^[A-Za-z]:$') { continue }
            $roots += ($r.ToUpperInvariant() + '\')
        }
        return @($roots | Select-Object -Unique)
    }
    $found = @()
    try {
        foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
            try {
                if ($d.DriveType -eq [System.IO.DriveType]::Fixed -and $d.IsReady) {
                    $root = $d.RootDirectory.FullName
                    if ($root -match '^[A-Za-z]:\\$') { $found += $root.ToUpperInvariant() }
                }
            } catch { }
        }
    } catch { }
    return @($found | Select-Object -Unique | Sort-Object)
}

function Test-CacheSluiceAllowedDrive {
    param([Parameter(Mandatory = $true)][string]$Path)
    try { $root = [System.IO.Path]::GetPathRoot($Path) } catch { return $false }
    if ([string]::IsNullOrWhiteSpace($root) -or $root -notmatch '^[A-Za-z]:\\$') { return $false }
    foreach ($fixed in @(Get-CacheSluiceFixedDriveRoots)) {
        if ($root.Equals($fixed, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Expand-CacheSluiceRulePath {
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
    return (ConvertTo-CacheSluiceNormalPath $expanded)
}

$script:CacheSluiceProtectedCache = $null
$script:CacheSluiceProtectedCacheKey = ''
function Get-CacheSluiceProtectedPaths {
    $cacheKey = "$env:USERPROFILE|$env:LOCALAPPDATA|$env:APPDATA|$env:WINDIR|$env:PROGRAMDATA|$env:CACHESLUICE_TEST_FIXED_DRIVES|" + (@(Get-CacheSluiceFixedDriveRoots) -join ',')
    if ($null -ne $script:CacheSluiceProtectedCache -and $script:CacheSluiceProtectedCacheKey -eq $cacheKey) {
        return $script:CacheSluiceProtectedCache
    }
    $known = @()
    foreach ($name in @('Desktop', 'MyDocuments', 'MyPictures', 'MyVideos', 'MyMusic')) {
        try {
            $p = [Environment]::GetFolderPath($name)
            if (-not [string]::IsNullOrWhiteSpace($p)) { $known += (ConvertTo-CacheSluiceNormalPath $p) }
        } catch { }
    }
    $user = $env:USERPROFILE
    if (-not [string]::IsNullOrWhiteSpace($user)) {
        foreach ($name in @('Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music')) {
            $known += (ConvertTo-CacheSluiceNormalPath (Join-Path $user $name))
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
    foreach ($dr in @(Get-CacheSluiceFixedDriveRoots)) {
        $d = $dr.TrimEnd('\')
        $tree += @(
            "$d\System Volume Information",
            "$d\`$Recycle.Bin",
            "$d\Windows",
            "$d\Windows.old",
            "$d\Windows\WinSxS",
            "$d\Windows\Installer",
            "$d\Users\Public",
            "$d\Recovery",
            "$d\`$WINDOWS.~BT",
            "$d\`$WINDOWS.~WS",
            "$d\ESD",
            "$d\`$SysReset",
            "$d\`$WinREAgent",
            "$d\Boot",
            "$d\EFI"
        )
        $exact += @(($d + '\'), "$d\Windows", "$d\Program Files", "$d\Program Files (x86)", "$d\ProgramData", "$d\Users", "$d\Users\Public")
    }
    $cleanTree = @()
    foreach ($p in $tree) { if (-not [string]::IsNullOrWhiteSpace($p)) { $cleanTree += (ConvertTo-CacheSluiceNormalPath $p) } }
    $cleanExact = @()
    foreach ($p in $exact) { if (-not [string]::IsNullOrWhiteSpace($p)) { $cleanExact += (ConvertTo-CacheSluiceNormalPath $p) } }
    $script:CacheSluiceProtectedCache = [pscustomobject]@{ Exact = @($cleanExact | Select-Object -Unique); Subtree = @($cleanTree | Select-Object -Unique) }
    $script:CacheSluiceProtectedCacheKey = $cacheKey
    return $script:CacheSluiceProtectedCache
}

function Test-CacheSluiceProtectedPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $p = ConvertTo-CacheSluiceNormalPath $Path
    # Game installation/workshop/user-save areas are never deletable on any drive.
    if ($p -match '(?i)\\(steamapps\\(common|workshop|userdata|downloading|temp))(\\|$)') { return $true }
    $prot = Get-CacheSluiceProtectedPaths
    foreach ($e in $prot.Exact) {
        if ($p.Equals($e, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    foreach ($s in $prot.Subtree) {
        if ($p.Equals($s, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        if ($p.StartsWith($s + '\', [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Test-CacheSluiceReparseInPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $p = ConvertTo-CacheSluiceNormalPath $Path
    while ($true) {
        try {
            $ext = ConvertTo-CacheSluiceExtendedPath $p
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

function Test-CacheSluiceWithinRoot {
    param([string]$Path, [string]$Root)
    $p = ConvertTo-CacheSluiceNormalPath $Path
    $r = ConvertTo-CacheSluiceNormalPath $Root
    if ($p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    $rPrefix = $r.TrimEnd('\') + '\'
    return $p.StartsWith($rPrefix, [System.StringComparison]::OrdinalIgnoreCase)
}

# Returns @{ Ok = bool; Reason = string }
function Test-CacheSluicePathAllowed {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Root,
        [switch]$AllowRoot
    )
    try {
        $p = ConvertTo-CacheSluiceNormalPath $Path
        $r = ConvertTo-CacheSluiceNormalPath $Root
    } catch {
        return [pscustomobject]@{ Ok = $false; Reason = 'invalid-path' }
    }
    if (-not [System.IO.Path]::IsPathRooted($p)) { return [pscustomobject]@{ Ok = $false; Reason = 'not-absolute' } }
    if (-not (Test-CacheSluiceAllowedDrive -Path $p)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'not-allowed-drive' }
    }
    if (-not (Test-CacheSluiceWithinRoot -Path $p -Root $r)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'outside-rule-root' }
    }
    if (-not $AllowRoot -and $p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'rule-root-not-deletable' }
    }
    if (Test-CacheSluiceProtectedPath $p) { return [pscustomobject]@{ Ok = $false; Reason = 'protected-path' } }
    if (Test-CacheSluiceReparseInPath $p) { return [pscustomobject]@{ Ok = $false; Reason = 'reparse-point' } }
    return [pscustomobject]@{ Ok = $true; Reason = '' }
}

function Test-CacheSluiceIsAdmin {
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = [System.Security.Principal.WindowsPrincipal]::new($id)
        return $pr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

$script:CacheSluiceProcessCache = $null
function Reset-CacheSluiceRuntimeCaches {
    $script:CacheSluiceProcessCache = $null
    $script:CacheSluiceProtectedCache = $null
    $script:CacheSluiceProtectedCacheKey = ''
}

function Get-CacheSluiceRunningProcessNames {
    if ($null -ne $script:CacheSluiceProcessCache) { return $script:CacheSluiceProcessCache }
    $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ignoreReal = ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and $env:CACHESLUICE_IGNORE_REAL_PROCESSES -eq '1')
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
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($env:CACHESLUICE_FAKE_PROCESSES)) {
        foreach ($n in ($env:CACHESLUICE_FAKE_PROCESSES -split ',')) {
            $t = $n.Trim()
            if ($t) { [void]$names.Add($t) }
        }
    }
    $script:CacheSluiceProcessCache = @($names)
    return $script:CacheSluiceProcessCache
}

function Reset-CacheSluiceProcessCache {
    $script:CacheSluiceProcessCache = $null
}

function Test-CacheSluiceNeverMatch {
    param([string]$FullPath, [string]$Root, [string]$Name, [string[]]$Patterns)
    if ($null -eq $Patterns -or $Patterns.Count -eq 0) { return $false }
    $rel = ''
    try {
        $nf = ConvertTo-CacheSluiceNormalPath $FullPath
        $nr = ConvertTo-CacheSluiceNormalPath $Root
        if ((Test-CacheSluiceWithinRoot -Path $nf -Root $nr) -and $nf.Length -gt $nr.Length) {
            $rel = $nf.Substring($nr.Length).TrimStart('\')
        }
    } catch { }
    foreach ($x in $Patterns) {
        if ([string]::IsNullOrWhiteSpace([string]$x)) { continue }
        $pat = [string]$x
        if ($pat -match '[\\/]') {
            $pat = $pat -replace '/', '\'
            if (-not [string]::IsNullOrWhiteSpace($rel) -and $rel -like $pat) { return $true }
        } elseif ($Name -like $pat) {
            return $true
        }
    }
    return $false
}

function Test-CacheSluiceProcessesRunning {
    param([string[]]$Processes, [switch]$Fresh)
    if ($Fresh) { Reset-CacheSluiceProcessCache }
    if ($null -eq $Processes -or $Processes.Count -eq 0) { return [pscustomobject]@{ Running = $false; Matches = @() } }
    $running = Get-CacheSluiceRunningProcessNames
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

function Test-CacheSluicePendingReboot {
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1') {
        if ($env:CACHESLUICE_FAKE_PENDING -eq '1') { return $true }
        if ($env:CACHESLUICE_FAKE_PENDING -eq '0') { return $false }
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
    $sysDrive = [Environment]::GetEnvironmentVariable('SystemDrive')
    if ([string]::IsNullOrWhiteSpace($sysDrive)) { $sysDrive = 'C:' }
    $sysRoot = $sysDrive.TrimEnd('\') + '\'
    foreach ($p in @((Join-Path $env:WINDIR 'WinSxS\pending.xml'), (Join-Path $sysRoot 'Windows.old'), (Join-Path $sysRoot '$WINDOWS.~BT'))) {
        try { if (Test-Path -LiteralPath $p -ErrorAction Stop) { return $true } } catch { }
    }
    return $false
}

function Test-CacheSluiceServiceStopped {
    param([Parameter(Mandatory = $true)][string]$Name)
    try {
        $svc = Get-Service -Name $Name -ErrorAction Stop
        return ($svc.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Stopped)
    } catch {
        return $false
    }
}

function Get-CacheSluiceFreeBytes {
    try {
        $d = [System.IO.DriveInfo]::new('C:\')
        return [int64]$d.AvailableFreeSpace
    } catch {
        return [int64]0
    }
}

function Write-CacheSluiceUtf8File {
    param([string]$Path, [string]$Content)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrWhiteSpace($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
    $enc = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $Content, $enc)
}

# Recursively collect size/newest info for a directory without following reparse points.
# Used by Temp active-dir logic and Audit mode.
function Get-CacheSluiceTreeMeta {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string[]]$ExcludeNames = @()
    )
    $meta = [ordered]@{ Bytes = [int64]0; Files = 0; Dirs = 0; Newest = [datetime]::MinValue; Reparse = $false; Errors = 0 }
    $root = ConvertTo-CacheSluiceNormalPath $Path
    if (-not [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $root))) { return [pscustomobject]$meta }
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $extDir = ConvertTo-CacheSluiceExtendedPath $dir
        try { $di = [System.IO.DirectoryInfo]::new($extDir) } catch { $meta.Errors++; continue }
        try { $items = @($di.EnumerateFileSystemInfos()) } catch { $meta.Errors++; continue }
        try { if ($di.LastWriteTime -gt $meta.Newest) { $meta.Newest = $di.LastWriteTime } } catch { $meta.Errors++ }
        foreach ($it in $items) {
            $full = ''
            try { $full = ConvertFrom-CacheSluiceExtendedPath $it.FullName } catch { $meta.Errors++; continue }
            if (Test-CacheSluiceNeverMatch -FullPath $full -Root $root -Name ([string]$it.Name) -Patterns $ExcludeNames) { continue }
            $attr = 0
            try { $attr = [int]$it.Attributes } catch { $meta.Errors++; continue }
            if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                $meta.Reparse = $true
                continue
            }
            if (($attr -band [System.IO.FileAttributes]::Directory) -ne 0) {
                $meta.Dirs++
                try { if ($it.LastWriteTime -gt $meta.Newest) { $meta.Newest = $it.LastWriteTime } } catch { $meta.Errors++ }
                $stack.Push($full)
            } else {
                $meta.Files++
                try { $meta.Bytes += [int64]$it.Length } catch { $meta.Errors++ }
                try { if ($it.LastWriteTime -gt $meta.Newest) { $meta.Newest = $it.LastWriteTime } } catch { $meta.Errors++ }
            }
        }
    }
    return [pscustomobject]$meta
}
