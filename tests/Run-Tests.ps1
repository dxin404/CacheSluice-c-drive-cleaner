# CacheSluice tests - pure in-process; synthetic fixture under TEMP; never touches real caches.
# Usage (from the project folder):
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $PSScriptRoot
$clearC = Join-Path $scriptRoot 'CacheSluice.ps1'
. (Join-Path $scriptRoot 'lib\PathGuard.ps1')
. (Join-Path $scriptRoot 'lib\Classifier.ps1')
. (Join-Path $scriptRoot 'lib\Handlers.ps1')
. (Join-Path $scriptRoot 'lib\Engine.ps1')

$script:Pass = 0
$script:Fail = 0
$script:Failures = New-Object System.Collections.Generic.List[string]
$script:Junctions = New-Object System.Collections.Generic.List[string]
$script:LongDirs = New-Object System.Collections.Generic.List[string]
$script:LockStreams = New-Object System.Collections.Generic.List[object]

function Check {
    param([bool]$Condition, [string]$Message)
    if ($Condition) {
        $script:Pass++
        Write-Output ("PASS  " + $Message)
    } else {
        $script:Fail++
        [void]$script:Failures.Add($Message)
        Write-Output ("FAIL  " + $Message)
    }
}

function Ensure-Dir {
    param([string]$Path)
    [void][System.IO.Directory]::CreateDirectory((ConvertTo-CacheSluiceExtendedPath $Path))
}

function Set-DirAge {
    param([string]$Path, [double]$Days)
    [System.IO.Directory]::SetLastWriteTime((ConvertTo-CacheSluiceExtendedPath $Path), (Get-Date).AddDays(-$Days))
}

function Write-TestFile {
    param([string]$Path, [string]$Text = 'x', [double]$AgeDays = 0)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($dir) { Ensure-Dir $dir }
    $ext = ConvertTo-CacheSluiceExtendedPath $Path
    [System.IO.File]::WriteAllText($ext, $Text)
    if ($AgeDays -gt 0) { [System.IO.File]::SetLastWriteTime($ext, (Get-Date).AddDays(-$AgeDays)) }
}

function Write-TestBlob {
    param([string]$Path, [int]$Bytes = 2097152, [double]$AgeDays = 0)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($dir) { Ensure-Dir $dir }
    $ext = ConvertTo-CacheSluiceExtendedPath $Path
    $buf = New-Object byte[] $Bytes
    [System.IO.File]::WriteAllBytes($ext, $buf)
    if ($AgeDays -gt 0) { [System.IO.File]::SetLastWriteTime($ext, (Get-Date).AddDays(-$AgeDays)) }
}

function Add-TestJunction {
    param([string]$Link, [string]$Target)
    $parent = [System.IO.Path]::GetDirectoryName($Link)
    if ($parent) { Ensure-Dir $parent }
    [void](New-Item -ItemType Junction -Path $Link -Target $Target -ErrorAction Stop)
    [void]$script:Junctions.Add($Link)
}

function Test-PathExists {
    param([string]$Path)
    return ([System.IO.File]::Exists((ConvertTo-CacheSluiceExtendedPath $Path)) -or [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $Path)))
}

function Clear-TestReadOnly {
    param([string]$Root)
    if (-not [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $Root))) { return }
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        $ext = ConvertTo-CacheSluiceExtendedPath $cur
        try {
            foreach ($it in [System.IO.DirectoryInfo]::new($ext).EnumerateFileSystemInfos()) {
                if (($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                $full = ConvertFrom-CacheSluiceExtendedPath $it.FullName
                if (($it.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
                    $stack.Push($full)
                } elseif (($it.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    try { [System.IO.File]::SetAttributes($it.FullName, [System.IO.FileAttributes]::Normal) } catch { }
                }
            }
        } catch { }
    }
}

function Invoke-Run {
    param([hashtable]$Params)
    $global:LASTEXITCODE = 0
    $out = @(& $clearC @Params)
    $code = $global:LASTEXITCODE
    $text = ($out -join "`n")
    $json = $null
    if ($text.TrimStart().StartsWith('{')) {
        try { $json = $text | ConvertFrom-Json } catch { }
    }
    return [pscustomobject]@{ Code = [int]$code; Text = $text; Json = $json }
}

function Get-RuleResult {
    param($Run, [string]$Id)
    if ($null -eq $Run.Json) { return $null }
    return @($Run.Json.rules | Where-Object { $_.id -eq $Id })[0]
}

# ---- environment / fixture ----
$savedEnv = @{}
$envNames = @('LOCALAPPDATA', 'APPDATA', 'USERPROFILE', 'PROGRAMDATA', 'WINDIR', 'ProgramFiles', 'ProgramFiles(x86)', 'SystemDrive', 'CACHESLUICE_TEST_HARNESS', 'CACHESLUICE_FAKE_PROCESSES', 'CACHESLUICE_IGNORE_REAL_PROCESSES', 'CACHESLUICE_FAKE_PENDING', 'CACHESLUICE_AUDIT_C_ROOT', 'CACHESLUICE_AUDIT_MIN_BYTES', 'CACHESLUICE_TEST_FIXED_DRIVES')
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }

$fixture = Join-Path $env:TEMP ('cachesluice-tests-' + [guid]::NewGuid().ToString('N'))
$LA = Join-Path $fixture 'LocalAppData'
$ROAM = Join-Path $fixture 'Roaming'
$U = Join-Path $fixture 'User'
$PROG = Join-Path $fixture 'ProgramData'
$WIN = Join-Path $fixture 'Windows'
$CROOT = Join-Path $fixture 'Croot'
$REPORTS = Join-Path $fixture 'reports'
$LOGS = Join-Path $fixture 'logs'
$PF = Join-Path $fixture 'ProgramFiles'
$PF86 = Join-Path $fixture 'ProgramFilesX86'
$SYS = Join-Path $fixture 'SysDrive'
$env:LOCALAPPDATA = $LA
$env:APPDATA = $ROAM
$env:USERPROFILE = $U
$env:PROGRAMDATA = $PROG
$env:WINDIR = $WIN
[Environment]::SetEnvironmentVariable('ProgramFiles', $PF, 'Process')
[Environment]::SetEnvironmentVariable('ProgramFiles(x86)', $PF86, 'Process')
[Environment]::SetEnvironmentVariable('SystemDrive', $SYS, 'Process')
$env:CACHESLUICE_TEST_HARNESS = '1'
$env:CACHESLUICE_IGNORE_REAL_PROCESSES = '1'
$env:CACHESLUICE_FAKE_PENDING = '0'
$env:CACHESLUICE_FAKE_PROCESSES = ''
$env:CACHESLUICE_AUDIT_C_ROOT = $CROOT
$env:CACHESLUICE_AUDIT_MIN_BYTES = '1048576'
Reset-CacheSluiceRuntimeCaches

try {
    foreach ($d in @($LA, $ROAM, $U, $PROG, $WIN, $CROOT, $REPORTS, $LOGS, $PF, $PF86, $SYS, "$U\Documents", "$U\Saved Games", "$U\AppData\LocalLow", "$LA\Temp", "$LA\JianyingPro\User Data\Cache", "$LA\JianyingPro\Apps", "$LA\Quark\User Data\Default", "$LA\Microsoft\Edge\User Data", "$LA\NVIDIA", "$LA\D3DSCache", "$LA\CrashDumps", "$LA\pip\Cache", "$LA\Packages", "$ROAM\NVIDIA", "$ROAM\bilibili", "$ROAM\KOOK", "$ROAM\Tencent\Logs", "$ROAM\Tencent\xwechat\radium\web\profiles", "$ROAM\Electronic Arts\EA Desktop", "$LA\Electronic Arts\EA Desktop", "$LA\Microsoft\OneDrive\logs", "$LA\Microsoft\OneDrive\settings")) {
        Ensure-Dir $d
    }

    # ===== fixture: protected user data =====
    Write-TestFile (Join-Path $U 'Documents\Tencent Files\chat.db') 'qq-chat-record' 60
    Write-TestFile (Join-Path $U 'Documents\sentinel.txt') 'user-document' 60
    Write-TestFile (Join-Path $U 'Documents\sentinel-dir\keep.txt') 'sentinel-dir' 60
    Write-TestFile (Join-Path $U 'Documents\My Games\SomeGame\save.dat') 'mygames-save' 60
    Write-TestFile (Join-Path $U 'Saved Games\SomeGame\save.dat') 'savedgames-save' 60
    Write-TestFile (Join-Path $U 'AppData\LocalLow\SomeGame\save.dat') 'locallow-save' 60
    Write-TestFile (Join-Path $LA 'XboxGames\SomeGame\game.bin') 'xbox-game' 60
    Write-TestFile (Join-Path $LA 'Packages\Microsoft.GamingApp_8wekyb3d8bbwe\LocalCache\keep.dat') 'xbox-app' 60
    Write-TestFile (Join-Path $PROG 'NVIDIA\NGX\model.bin') 'ngx' 60

    # temp
    $T = Join-Path $LA 'Temp'
    Write-TestFile (Join-Path $T 'old.tmp') 'old' 10
    Write-TestFile (Join-Path $T 'new.tmp') 'new' 0
    Write-TestFile (Join-Path $T 'olddir\a.tmp') 'olddir' 10; Set-DirAge (Join-Path $T 'olddir') 10
    Write-TestFile (Join-Path $T 'activedir\old.tmp') 'active-old' 10
    Write-TestFile (Join-Path $T 'activedir\new.tmp') 'active-new' 0
    Write-TestFile (Join-Path $T 'five-day\five.bin') 'five' 5; Set-DirAge (Join-Path $T 'five-day') 5
    Add-TestJunction (Join-Path $T 'linkdir') (Join-Path $U 'Documents\sentinel-dir')

    # Jianying (generic retained rule)
    $JY = Join-Path $LA 'JianyingPro\User Data'
    Write-TestFile (Join-Path $JY 'Cache\old.bin') 'old-cache' 10
    Write-TestFile (Join-Path $JY 'Cache\readonly.bin') 'readonly' 10
    [System.IO.File]::SetAttributes((ConvertTo-CacheSluiceExtendedPath (Join-Path $JY 'Cache\readonly.bin')), [System.IO.FileAttributes]::ReadOnly)
    Write-TestFile (Join-Path $JY 'Cache\locked.bin') 'locked' 10
    Write-TestFile (Join-Path $JY 'Cache\MotionBlurCache\blur.bin') 'blur' 10
    Write-TestFile (Join-Path $JY 'CEF\Cache\Cache\drop.bin') 'cef-cache' 10
    Write-TestFile (Join-Path $JY 'CEF\Cache\Code Cache\drop.bin') 'cef-code' 10
    Write-TestFile (Join-Path $JY 'CEF\Cache\Service Worker\CacheStorage\sw.bin') 'cef-sw' 10
    Write-TestFile (Join-Path $JY 'CEF\Cache\Service Worker\Database\db.bin') 'cef-db' 10
    Write-TestFile (Join-Path $JY 'CEF\GrShaderCache\gpu.bin') 'cef-gpu' 10
    Write-TestFile (Join-Path $JY 'CEF\ShaderCache\shader.bin') 'cef-shader' 10
    Write-TestFile (Join-Path $JY 'Projects\draft.json') '{"draft":true}' 60
    Write-TestFile (Join-Path $JY 'Config\settings.json') '{}' 60
    Write-TestFile (Join-Path $JY 'MMKV\mmkv.bin') 'mmkv' 60
    Write-TestFile (Join-Path $JY 'ComponentStore\comp.bin') 'comp' 60
    Write-TestFile (Join-Path $JY 'Log\old.log') 'old-log' 10
    Write-TestFile (Join-Path $JY 'Log\new.log') 'new-log' 0
    Write-TestFile (Join-Path $LA 'JianyingPro\Apps\1.0.0\old.dll') 'old-version' 10
    Set-DirAge (Join-Path $LA 'JianyingPro\Apps\1.0.0') 10
    Write-TestFile (Join-Path $LA 'JianyingPro\Apps\2.0.0\current.dll') 'current-version' 0
    Set-DirAge (Join-Path $LA 'JianyingPro\Apps\2.0.0') 0
    Add-TestJunction (Join-Path $JY 'Cache\junc') (Join-Path $U 'Documents\sentinel-dir')

    # long path under Cache
    $segments = @(); for ($i = 0; $i -lt 12; $i++) { $segments += ('longsegment_1234567890') }
    $longDir = (Join-Path (Join-Path $JY 'Cache') ($segments -join '\'))
    $extLongDir = ConvertTo-CacheSluiceExtendedPath $longDir
    [void][System.IO.Directory]::CreateDirectory($extLongDir)
    $longFile = Join-Path $longDir 'deep.bin'
    [System.IO.File]::WriteAllText((ConvertTo-CacheSluiceExtendedPath $longFile), 'long-path')
    [System.IO.File]::SetLastWriteTime((ConvertTo-CacheSluiceExtendedPath $longFile), (Get-Date).AddDays(-10))
    [void]$script:LongDirs.Add($longDir)

    # Quark (retained)
    $Q = Join-Path $LA 'Quark\User Data\Default'
    Write-TestFile (Join-Path $Q 'Cache\q.bin') 'q' 10
    Write-TestFile (Join-Path $Q 'Code Cache\q.bin') 'q' 10
    Write-TestFile (Join-Path $Q 'GPUCache\q.bin') 'q' 10
    Write-TestFile (Join-Path $Q 'remote_resource_cache\r.bin') 'remote' 10
    Write-TestFile (Join-Path $LA 'Quark\User Data\pdf-viewer\pdf-cache\big.bin') 'pdf' 10
    Write-TestFile (Join-Path $LA 'Quark\User Data\component_crx_cache\comp.bin') 'comp' 10
    Write-TestFile (Join-Path $LA 'Quark\User Data\GrShaderCache\g.bin') 'g' 10
    Write-TestFile (Join-Path $Q 'IndexedDB\keep') 'keep' 60

    # Edge
    $E = Join-Path $LA 'Microsoft\Edge\User Data'
    Write-TestFile (Join-Path $E 'Local State') '{"profile":{"info_cache":{"Default":{},"Guest Profile":{}}}}' 0
    Write-TestFile (Join-Path $E 'Default\Cache\e.bin') 'e' 10
    Write-TestFile (Join-Path $E 'Default\Code Cache\e.bin') 'e' 10
    Write-TestFile (Join-Path $E 'Default\GPUCache\e.bin') 'e' 10
    Write-TestFile (Join-Path $E 'Default\Service Worker\CacheStorage\sw.bin') 'sw' 10
    Write-TestFile (Join-Path $E 'Default\Service Worker\ScriptCache\sc.bin') 'sc' 10
    Write-TestFile (Join-Path $E 'Default\Service Worker\Database\db.bin') 'db' 10
    Write-TestFile (Join-Path $E 'Default\Cookies') 'cookie' 60
    Write-TestFile (Join-Path $E 'Default\Login Data') 'login' 60
    Write-TestFile (Join-Path $E 'Default\History') 'history' 60
    Write-TestFile (Join-Path $E 'Default\Bookmarks') 'bookmarks' 60
    Write-TestFile (Join-Path $E 'Default\Local Storage\keep') 'ls' 60
    Write-TestFile (Join-Path $E 'Default\IndexedDB\keep') 'idb' 60
    Write-TestFile (Join-Path $E 'Default\Extensions\ext\keep') 'ext' 60
    Write-TestFile (Join-Path $E 'component_crx_cache\comp.bin') 'comp' 10
    Write-TestFile (Join-Path $E 'GrShaderCache\g.bin') 'g' 10
    Write-TestFile (Join-Path $E 'DawnCache\d.bin') 'dawn' 10

    # Chrome / Brave / Opera
    $CH = Join-Path $LA 'Google\Chrome\User Data'
    Write-TestFile (Join-Path $CH 'Local State') '{"profile":{"info_cache":{"Default":{}}}}' 0
    Write-TestFile (Join-Path $CH 'Default\Cache\c.bin') 'c' 10
    Write-TestFile (Join-Path $CH 'Default\Code Cache\c.bin') 'c' 10
    Write-TestFile (Join-Path $CH 'Default\GPUCache\c.bin') 'c' 10
    Write-TestFile (Join-Path $CH 'Default\Service Worker\CacheStorage\sw.bin') 'sw' 10
    Write-TestFile (Join-Path $CH 'Default\Service Worker\ScriptCache\sc.bin') 'sc' 10
    Write-TestFile (Join-Path $CH 'Default\Service Worker\Database\db.bin') 'db' 10
    Write-TestFile (Join-Path $CH 'Default\Cookies') 'cookie' 60
    Write-TestFile (Join-Path $CH 'Default\History') 'history' 60
    Write-TestFile (Join-Path $CH 'Default\Bookmarks') 'bookmarks' 60
    Write-TestFile (Join-Path $CH 'Default\Local Storage\keep') 'ls' 60
    Write-TestFile (Join-Path $CH 'Default\IndexedDB\keep') 'idb' 60
    Write-TestFile (Join-Path $CH 'Default\Extensions\ext\keep') 'ext' 60
    Write-TestFile (Join-Path $CH 'component_crx_cache\comp.bin') 'comp' 10
    Write-TestFile (Join-Path $CH 'extensions_crx_cache\ext.bin') 'ext' 10
    Write-TestFile (Join-Path $CH 'GrShaderCache\g.bin') 'g' 10
    Write-TestFile (Join-Path $CH 'Crashpad\reports\old.dmp') 'old-crash' 10
    Write-TestFile (Join-Path $CH 'Crashpad\reports\new.dmp') 'new-crash' 0
    Write-TestFile (Join-Path $CH 'Crashpad\settings.dat') 'settings' 60
    $BR = Join-Path $LA 'BraveSoftware\Brave-Browser\User Data'
    Write-TestFile (Join-Path $BR 'Local State') '{"profile":{"info_cache":{"Default":{}}}}' 0
    Write-TestFile (Join-Path $BR 'Default\Cache\b.bin') 'b' 10
    Write-TestFile (Join-Path $BR 'Default\Cookies') 'cookie' 60
    $OPR = Join-Path $LA 'Opera Software\Opera Stable'
    Write-TestFile (Join-Path $OPR 'Cache\o.bin') 'o' 10
    Write-TestFile (Join-Path $OPR 'Code Cache\o.bin') 'o' 10
    Write-TestFile (Join-Path $OPR 'Cookies') 'cookie' 60

    # Firefox
    $FFP = Join-Path $LA 'Mozilla\Firefox\Profiles\abc.default'
    Write-TestFile (Join-Path $FFP 'cache2\old.bin') 'ff-cache' 10
    Write-TestFile (Join-Path $FFP 'startupCache\old.bin') 'ff-startup' 10
    Write-TestFile (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\storage\keep') 'ff-storage' 60
    Write-TestFile (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\cookies.sqlite') 'cookies' 60
    Write-TestFile (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\places.sqlite') 'places' 60
    Write-TestFile (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\logins.json') 'logins' 60
    Write-TestFile (Join-Path $ROAM 'Mozilla\Firefox\Crash Reports\pending\old.dmp') 'ff-crash-old' 10
    Write-TestFile (Join-Path $ROAM 'Mozilla\Firefox\Crash Reports\pending\new.dmp') 'ff-crash-new' 0

    # Browser updater downloads
    Write-TestFile (Join-Path $LA 'Google\Update\Download\old.exe') 'old-updater' 40
    Write-TestFile (Join-Path $LA 'Google\Update\Download\new.exe') 'new-updater' 0
    Write-TestFile (Join-Path $LA 'Google\Update\Install\pending.exe') 'pending-updater' 40
    Write-TestFile (Join-Path $LA 'Microsoft\EdgeUpdate\Download\old.msi') 'old-msi' 40

    # Bilibili / KOOK / Bililive / WeChat / Tencent logs / OneDrive
    $B = Join-Path $ROAM 'bilibili'
    Write-TestFile (Join-Path $B 'Cache\b.bin') 'b' 10
    Write-TestFile (Join-Path $B 'Service Worker\CacheStorage\sw.bin') 'sw' 10
    Write-TestFile (Join-Path $B 'Service Worker\Database\db.bin') 'db' 10
    Write-TestFile (Join-Path $B 'logs\old.log') 'old-log' 10
    Write-TestFile (Join-Path $B 'logs\new.log') 'new-log' 0
    Write-TestFile (Join-Path $B 'IndexedDB\keep') 'keep' 60
    Write-TestFile (Join-Path $ROAM 'KOOK\Cache\k.bin') 'k' 10
    Write-TestFile (Join-Path $ROAM 'KOOK\logs\old.log') 'old-log' 10
    Write-TestFile (Join-Path $ROAM 'KOOK\logs\new.log') 'new-log' 0
    Write-TestFile (Join-Path $LA 'bililive\User Data\Cache\bl.bin') 'bl' 10
    Write-TestFile (Join-Path $LA 'bililive\User Data\Browser Cache 3770\Cache\bl.bin') 'bl' 10
    $WX = Join-Path $ROAM 'Tencent\xwechat\radium\web\profiles\p1'
    Write-TestFile (Join-Path $WX 'Cache\c.bin') 'c' 10
    Write-TestFile (Join-Path $WX 'Code Cache\c.bin') 'c' 10
    Write-TestFile (Join-Path $WX 'IndexedDB\keep') 'keep' 60
    Write-TestFile (Join-Path $ROAM 'Tencent\Logs\old.tlg.1') 'old-log' 10
    Write-TestFile (Join-Path $ROAM 'Tencent\Logs\current.tlg') 'current-log' 0
    Write-TestFile (Join-Path $LA 'Microsoft\OneDrive\logs\old.log') 'old-log' 10
    Write-TestFile (Join-Path $LA 'Microsoft\OneDrive\settings\keep') 'keep' 60

    # CrashDumps / pip / Common updaters / UWP / NVIDIA / EA / INetCache
    Write-TestFile (Join-Path $LA 'CrashDumps\old.dmp') 'old-dump' 40
    Write-TestFile (Join-Path $LA 'CrashDumps\new.dmp') 'new-dump' 0
    Write-TestFile (Join-Path $LA 'pip\Cache\w.whl') 'wheel' 10
    Write-TestFile (Join-Path $LA 'Discord\Update\old.exe') 'old-installer' 40
    Write-TestFile (Join-Path $LA 'Discord\Update\new.exe') 'recent-installer' 0
    Write-TestFile (Join-Path $LA 'Discord\Update\update-info.json') '{}' 40
    Write-TestFile (Join-Path $LA 'slack\Update\old.exe') 'old-installer' 40
    Write-TestFile (Join-Path $LA 'Microsoft\Teams\Update\old.exe') 'old-installer' 40
    Write-TestFile (Join-Path $LA 'Packages\SomeApp\TempState\t.bin') 'temp-state' 10
    Write-TestFile (Join-Path $LA 'Packages\Microsoft.WindowsFoo\TempState\keep.bin') 'keep' 10
    Write-TestFile (Join-Path $LA 'NVIDIA\DXCache\n.bin') 'n' 10
    Write-TestFile (Join-Path $U 'AppData\LocalLow\NVIDIA\DXCache\nl.bin') 'nl' 10
    Write-TestFile (Join-Path $ROAM 'NVIDIA\ComputeCache\c.bin') 'c' 10
    Write-TestFile (Join-Path $LA 'D3DSCache\d.bin') 'd' 10
    Write-TestFile (Join-Path $LA 'Electronic Arts\EA Desktop\CEF\e.bin') 'e' 10
    Write-TestFile (Join-Path $LA 'Electronic Arts\EA Desktop\Logs\old.log') 'old-log' 10
    Write-TestFile (Join-Path $LA 'Microsoft\Windows\INetCache\old.tmp') 'old' 10
    Write-TestFile (Join-Path $ROAM 'Discord\Cache\d.bin') 'discord-cache' 10
    Write-TestFile (Join-Path $ROAM 'Discord\IndexedDB\keep') 'discord-idb' 60
    Write-TestFile (Join-Path $ROAM 'slack\Cache\s.bin') 'slack-cache' 10

    # Dev caches
    Write-TestFile (Join-Path $U 'go\pkg\mod\old.zip') 'go-mod' 10
    Write-TestFile (Join-Path $U 'go\bin\keep.exe') 'go-bin' 60
    Write-TestFile (Join-Path $LA 'NuGet\v3-cache\old.dat') 'nuget-old' 10
    Write-TestFile (Join-Path $LA 'NuGet\v3-cache\new.dat') 'nuget-new' 0
    Write-TestFile (Join-Path $LA 'NuGet\plugins-cache\old.dat') 'nuget-plugin' 10
    Write-TestFile (Join-Path $U '.nuget\packages\keep.nupkg') 'nuget-global' 60
    Write-TestFile (Join-Path $U '.gradle\caches\old.bin') 'gradle-cache' 10
    Write-TestFile (Join-Path $U '.gradle\gradle.properties') 'keep' 60
    Write-TestFile (Join-Path $LA 'Composer\files\old.zip') 'composer-old' 10
    Write-TestFile (Join-Path $ROAM 'Composer\config.json') 'keep' 60
    Write-TestFile (Join-Path $U '.bundle\cache\old.gem') 'bundler-old' 10
    Write-TestFile (Join-Path $U '.bundle\config') 'keep' 60
    Write-TestFile (Join-Path $U '.rustup\downloads\old.exe') 'rustup-old' 10
    Write-TestFile (Join-Path $U '.rustup\tmp\old.tmp') 'rustup-tmp' 10
    Write-TestFile (Join-Path $U '.rustup\toolchains\stable\keep') 'rustup-toolchain' 60
    $JB = Join-Path $LA 'JetBrains\IntelliJIdea2024.1'
    Write-TestFile (Join-Path $JB 'caches\old.bin') 'jb-cache' 10
    Write-TestFile (Join-Path $JB 'index\old.bin') 'jb-index' 10
    Write-TestFile (Join-Path $JB 'LocalHistory\keep') 'jb-hist' 60
    Write-TestFile (Join-Path $ROAM 'JetBrains\IntelliJIdea2024.1\options\keep') 'jb-opt' 60
    $VS = Join-Path $ROAM 'Code'
    Write-TestFile (Join-Path $VS 'Cache\old.bin') 'vsc-cache' 10
    Write-TestFile (Join-Path $VS 'Code Cache\old.bin') 'vsc-code' 10
    Write-TestFile (Join-Path $VS 'GPUCache\old.bin') 'vsc-gpu' 10
    Write-TestFile (Join-Path $VS 'User\globalStorage\keep') 'vsc-global' 60
    Write-TestFile (Join-Path $VS 'User\workspaceStorage\keep') 'vsc-ws' 60
    Write-TestFile (Join-Path $VS 'extensions\keep') 'vsc-ext' 60
    $VST = Join-Path $LA 'Microsoft\VisualStudio\17.0_abc'
    Write-TestFile (Join-Path $VST 'ComponentModelCache\old.bin') 'vs-cache' 10
    Write-TestFile (Join-Path $VST 'DesignerCache\old.bin') 'vs-designer' 10
    Write-TestFile (Join-Path $VST 'Extensions\keep') 'vs-ext' 60
    Write-TestFile (Join-Path $LA 'Unity\cache\old.bin') 'unity-cache' 10
    Write-TestFile (Join-Path $LA 'UnrealEngine\Common\DerivedDataCache\old.bin') 'ue-ddc' 10
    Write-TestFile (Join-Path $LA 'Docker\log\host\old.log') 'docker-old' 10
    Write-TestFile (Join-Path $LA 'Docker\log\host\new.log') 'docker-new' 0
    Write-TestFile (Join-Path $LA 'Docker\wsl\data\ext4.vhdx') 'vhdx' 60
    Write-TestFile (Join-Path $LA 'Docker\settings-store.json') '{}' 60
    Write-TestFile (Join-Path $U 'scoop\cache\old.exe') 'scoop-old' 10
    Write-TestFile (Join-Path $U 'scoop\cache\new.exe') 'scoop-new' 0
    Write-TestFile (Join-Path $U 'scoop\apps\keep') 'scoop-app' 60
    Write-TestFile (Join-Path $PROG 'chocolatey\logs\old.log') 'choco-old' 10
    Write-TestFile (Join-Path $PROG 'chocolatey\logs\new.log') 'choco-new' 0

    # Game platforms / Steam default library
    $ST = Join-Path $PF86 'Steam'
    Write-TestFile (Join-Path $ST 'appcache\httpcache\old.bin') 'steam-http' 10
    Write-TestFile (Join-Path $ST 'logs\old.log') 'steam-log-old' 10
    Write-TestFile (Join-Path $ST 'logs\new.log') 'steam-log-new' 0
    Write-TestFile (Join-Path $ST 'dumps\old.dmp') 'steam-dump' 10
    Write-TestFile (Join-Path $ST 'steamapps\common\SomeGame\game.exe') 'steam-game' 60
    Write-TestFile (Join-Path $ST 'userdata\123\save.dat') 'steam-userdata' 60
    Write-TestFile (Join-Path $ST 'steamapps\workshop\keep') 'steam-workshop' 60
    Write-TestFile (Join-Path $ST 'steamapps\appmanifest_1.acf') 'manifest' 60
    Write-TestFile (Join-Path $ST 'steamapps\downloading\pending.bin') 'downloading' 60
    $EP = Join-Path $LA 'EpicGamesLauncher\Saved'
    Write-TestFile (Join-Path $EP 'webcache\old.bin') 'epic-cache' 10
    Write-TestFile (Join-Path $EP 'Logs\old.log') 'epic-log' 10
    Write-TestFile (Join-Path $EP 'Config\keep') 'epic-config' 60
    Write-TestFile (Join-Path $LA 'Blizzard Entertainment\Battle.net\Cache\old.bin') 'bn-cache' 10
    Write-TestFile (Join-Path $LA 'Blizzard Entertainment\Battle.net\Logs\old.log') 'bn-log' 10
    Write-TestFile (Join-Path $LA 'Riot Games\Riot Client\Cache\old.bin') 'riot-cache' 10
    Write-TestFile (Join-Path $LA 'Riot Games\Riot Client\Logs\old.log') 'riot-log' 10
    Write-TestFile (Join-Path $LA 'Riot Games\Riot Client\Data\keep') 'riot-data' 60
    Write-TestFile (Join-Path $LA 'Ubisoft Game Launcher\cache\old.bin') 'ubi-cache' 10
    Write-TestFile (Join-Path $LA 'Ubisoft Game Launcher\logs\old.log') 'ubi-log' 10
    Write-TestFile (Join-Path $LA 'GOG.com\Galaxy\webcache\old.bin') 'gog-cache' 10
    Write-TestFile (Join-Path $LA 'GOG.com\Galaxy\logs\old.log') 'gog-log' 10
    Write-TestFile (Join-Path $LA 'GOG.com\Galaxy\storage\keep') 'gog-data' 60
    Write-TestFile (Join-Path $LA 'Tencent\WeGame\Cache\old.bin') 'wg-cache' 10
    Write-TestFile (Join-Path $LA 'Tencent\WeGame\WebViewCache\old.bin') 'wg-web' 10
    Write-TestFile (Join-Path $LA 'Tencent\WeGame\logs\old.log') 'wg-log' 10

    # Communication / media
    $TM = Join-Path $ROAM 'Microsoft\Teams'
    Write-TestFile (Join-Path $TM 'Cache\old.bin') 'teams-cache' 10
    Write-TestFile (Join-Path $TM 'Service Worker\CacheStorage\sw.bin') 'teams-sw' 10
    Write-TestFile (Join-Path $TM 'Service Worker\Database\db.bin') 'teams-db' 60
    Write-TestFile (Join-Path $TM 'IndexedDB\keep') 'teams-idb' 60
    Write-TestFile (Join-Path $TM 'Local Storage\keep') 'teams-ls' 60
    Write-TestFile (Join-Path $TM 'Cookies') 'teams-cookie' 60
    $TMS = Join-Path $LA 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Local\Microsoft\TeamsMSTeams\EBWebView\Default'
    Write-TestFile (Join-Path $TMS 'Cache\old.bin') 'teams-msix-cache' 10
    Write-TestFile (Join-Path $TMS 'Local Storage\keep') 'teams-msix-ls' 60
    Write-TestFile (Join-Path $LA 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\other\keep') 'teams-other' 60
    Write-TestFile (Join-Path $ROAM 'Zoom\logs\old.log') 'zoom-old' 10
    Write-TestFile (Join-Path $ROAM 'Zoom\logs\new.log') 'zoom-new' 0
    Write-TestFile (Join-Path $ROAM 'Zoom\data\keep') 'zoom-data' 60
    $TG = Join-Path $ROAM 'Telegram Desktop\tdata'
    Write-TestFile (Join-Path $TG 'user_data\cache\old.bin') 'tg-cache' 10
    Write-TestFile (Join-Path $TG 'user_data\media_cache\old.bin') 'tg-media' 10
    Write-TestFile (Join-Path $TG 'key_datas') 'tg-key' 60
    Write-TestFile (Join-Path $TG 'user_data\settings') 'tg-settings' 60
    Write-TestFile (Join-Path $LA 'DingTalk\Cache\old.bin') 'dt-cache' 10
    Write-TestFile (Join-Path $LA 'DingTalk\Code Cache\old.bin') 'dt-code' 10
    Write-TestFile (Join-Path $LA 'DingTalk\logs\old.log') 'dt-log' 10
    Write-TestFile (Join-Path $LA 'DingTalk\other\keep') 'dt-other' 60
    $CC = Join-Path $LA 'CapCut\User Data'
    Write-TestFile (Join-Path $CC 'Cache\old.bin') 'cc-cache' 10
    Write-TestFile (Join-Path $CC 'CEF\Cache\old.bin') 'cc-cef' 10
    Write-TestFile (Join-Path $CC 'Projects\draft.json') '{"draft":true}' 60
    Write-TestFile (Join-Path $CC 'Config\settings.json') '{}' 60
    Write-TestFile (Join-Path $CC 'Log\old.log') 'cc-log-old' 10
    Write-TestFile (Join-Path $CC 'Log\new.log') 'cc-log-new' 0
    Write-TestFile (Join-Path $LA 'CapCut\Apps\1.0.0\old.dll') 'cc-old-version' 10
    Set-DirAge (Join-Path $LA 'CapCut\Apps\1.0.0') 10
    Write-TestFile (Join-Path $LA 'CapCut\Apps\2.0.0\current.dll') 'cc-current-version' 0
    Set-DirAge (Join-Path $LA 'CapCut\Apps\2.0.0') 0
    Write-TestFile (Join-Path $LA 'Blackmagic Design\DaVinci Resolve\Support\logs\old.log') 'resolve-old' 10
    Write-TestFile (Join-Path $LA 'Blackmagic Design\DaVinci Resolve\Support\logs\new.log') 'resolve-new' 0
    Write-TestFile (Join-Path $ROAM 'obs-studio\logs\old.txt') 'obs-old' 10
    Write-TestFile (Join-Path $ROAM 'obs-studio\logs\new.txt') 'obs-new' 0
    Write-TestFile (Join-Path $ROAM 'obs-studio\crashes\old.dmp') 'obs-dmp' 10
    Write-TestFile (Join-Path $ROAM 'obs-studio\basic\keep') 'obs-config' 60

    # audit fixture / C6 fixture
    Write-TestBlob (Join-Path $CROOT 'UnknownBig\data.bin') 2097152 10
    Write-TestBlob (Join-Path $CROOT 'VendorRecovery\boot.wim') 2097152 10
    Write-TestBlob (Join-Path $LA 'SomeBigApp\app.bin') 2097152 10
    Write-TestFile (Join-Path $SYS 'NVIDIA\old.exe') 'old-nv-ins' 40
    Write-TestFile (Join-Path $SYS 'NVIDIA\new.exe') 'new-nv-ins' 0

    # ===== static config assertions =====
    $rulesDoc = Get-Content (Join-Path $scriptRoot 'config\rules.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $guideDoc = Get-Content (Join-Path $scriptRoot 'config\guidance.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Check ($rulesDoc.rules.Count -eq 81) ('Rule count locked to 81: ' + $rulesDoc.rules.Count)
    Check ($guideDoc.items.Count -eq 41) ('Guidance count locked to 41: ' + $guideDoc.items.Count)
    $allIds = @($rulesDoc.rules | ForEach-Object id) + @($guideDoc.items | ForEach-Object id)
    $dupIds = @($allIds | Group-Object | Where-Object { $_.Count -gt 1 })
    Check ($dupIds.Count -eq 0) 'No duplicate IDs across rules and guidance'
    $badSens = @($rulesDoc.rules | Where-Object { $null -ne $_.PSObject.Properties['sensitive'] -and $_.sensitive -eq $true -and $_.tier -ne 'D' })
    Check ($badSens.Count -eq 0) 'All sensitive rules are Deep-only'
    $guideIds = @($guideDoc.items | ForEach-Object id)
    foreach ($gid in @('C14','C24','D9','D14','E36','E37','E38','E39','W3','F22','F24','B13')) {
        Check ($guideIds -contains $gid) ('Guidance includes ' + $gid)
    }
    Check (-not ($guideIds -contains 'E24' -or $guideIds -contains 'E25' -or $guideIds -contains 'E26')) 'Machine-specific guidance E24/E25/E26 removed'
    $ruleIdList = @($rulesDoc.rules | ForEach-Object id)
    Check (-not ($ruleIdList -contains 'E12' -or $ruleIdList -contains 'E16')) 'Machine-specific rules E12/E16 removed'

    # ===== 1. guard unit tests =====
    Reset-CacheSluiceRuntimeCaches
    Check (Test-CacheSluiceProtectedPath (Join-Path $U 'Documents\Tencent Files')) 'QQ workspace is protected (Documents)'
    Check (Test-CacheSluiceProtectedPath (Join-Path $JY 'Projects')) 'Jianying drafts Projects are protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $U 'Saved Games')) 'Saved Games is protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $U 'Documents\My Games')) 'Documents My Games is protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $LA 'XboxGames')) 'XboxGames is protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $LA 'Packages\Microsoft.GamingApp_8wekyb3d8bbwe')) 'Xbox app package is protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $PROG 'NVIDIA\NGX')) 'NGX is protected via ProgramData token'
    Check (Test-CacheSluiceProtectedPath (Join-Path $PF86 'Steam\userdata')) 'Steam userdata is protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $PF86 'Steam\steamapps\common')) 'Steam common is protected'
    Check (Test-CacheSluiceProtectedPath (Join-Path $PF86 'Steam\steamapps\workshop')) 'Steam workshop is protected'
    Check (Test-CacheSluiceProtectedPath 'C:\Windows\System32') 'System32 is protected'
    Check (-not (Test-CacheSluiceProtectedPath (Join-Path $LA 'JianyingPro\User Data\Cache'))) 'Jianying Cache is NOT protected (cleanable)'
    $g1 = Test-CacheSluicePathAllowed -Path (Join-Path $JY 'Cache') -Root (Join-Path $JY 'Cache') -AllowRoot
    Check $g1.Ok 'Jianying Cache root passes path guard'
    $g2 = Test-CacheSluicePathAllowed -Path 'C:\Windows\System32\drivers\etc\hosts' -Root 'C:\Windows\System32'
    Check (-not $g2.Ok) 'Windows\System32 target is rejected'
    $g3 = Test-CacheSluicePathAllowed -Path (Join-Path $T 'old.tmp') -Root (Join-Path $JY 'Cache')
    Check (-not $g3.Ok) 'Target outside rule root is rejected'
    $env:CACHESLUICE_TEST_FIXED_DRIVES = 'C,E'
    try {
        $g4 = Test-CacheSluicePathAllowed -Path 'E:\SteamLibrary\steamapps\shadercache' -Root 'E:\' -AllowRoot
        Check ($g4.Ok) 'Local fixed drive E target is allowed'
        $g4b = Test-CacheSluicePathAllowed -Path 'F:\SteamLibrary\steamapps\shadercache' -Root 'F:\SteamLibrary' -AllowRoot
        Check (-not $g4b.Ok) 'Drive not in fixed-drive allowlist is rejected'
        $g4c = Test-CacheSluicePathAllowed -Path 'E:\Windows\System32' -Root 'E:\' -AllowRoot
        Check (-not $g4c.Ok) 'System directory on another fixed drive is protected'
        $g4d = Test-CacheSluiceProtectedPath 'E:\SteamLibrary\steamapps\common\Game\game.exe'
        Check $g4d 'Steam game files on another drive are protected'
        Check (Test-CacheSluiceProtectedPath 'E:\') 'Fixed drive root is protected'
    } finally { $env:CACHESLUICE_TEST_FIXED_DRIVES = '' }
    Reset-CacheSluiceRuntimeCaches
    $g5 = Test-CacheSluicePathAllowed -Path (Join-Path $U 'Documents\sentinel.txt') -Root (Join-Path $U 'Documents')
    Check (-not $g5.Ok) 'Documents target is rejected'
    $g6 = Test-CacheSluicePathAllowed -Path (Join-Path $JY 'Cache\junc') -Root (Join-Path $JY 'Cache')
    Check (-not $g6.Ok) 'Junction entry is rejected as reparse point'
    $g7 = Test-CacheSluicePathAllowed -Path (Join-Path $PF86 'Steam\steamapps\common\SomeGame\game.exe') -Root (Join-Path $PF86 'Steam\steamapps\common')
    Check (-not $g7.Ok) 'Steam common target is rejected as protected'
    Check ((Expand-CacheSluiceRulePath '%PROGRAMFILES%\Test') -eq (ConvertTo-CacheSluiceNormalPath (Join-Path $PF 'Test'))) '%PROGRAMFILES% expands to fixture ProgramFiles'
    Check ((Expand-CacheSluiceRulePath '%PROGRAMFILES(X86)%\Steam') -eq (ConvertTo-CacheSluiceNormalPath (Join-Path $PF86 'Steam'))) '%PROGRAMFILES(X86)% expands to fixture ProgramFiles(x86)'
    Check ((Expand-CacheSluiceRulePath '%systemdrive%\NVIDIA') -eq (ConvertTo-CacheSluiceNormalPath (Join-Path $SYS 'NVIDIA'))) '%SYSTEMDRIVE% expands case-insensitively'
    Check ((Expand-CacheSluiceRulePath '%programdata%\NVIDIA\NGX') -eq (ConvertTo-CacheSluiceNormalPath (Join-Path $PROG 'NVIDIA\NGX'))) '%PROGRAMDATA% expands case-insensitively'
    $tokThrew = $false
    try { [void](Expand-CacheSluiceRulePath '%NOT_A_REAL_TOKEN%\x') } catch { $tokThrew = $true }
    Check $tokThrew 'Unresolved token still throws'

    # ===== 2. validation =====
    $r = Invoke-Run @{ Include = 'A7' }
    Check ($r.Code -eq 2 -and $r.Text -match 'A7') 'Include A7 is rejected with guidance to use -EmptyRecycleBin'
    $r = Invoke-Run @{ Include = 'B3' }
    Check ($r.Code -eq 2 -and $r.Text -match 'R/X') 'Include R/X rule B3 is rejected'
    $r = Invoke-Run @{ Include = 'Z9' }
    Check ($r.Code -eq 2 -and $r.Text -match 'Z9') 'Unknown Include ID is rejected'
    $r = Invoke-Run @{ Exclude = 'Z9' }
    Check ($r.Code -eq 2) 'Unknown Exclude ID is rejected'
    $r = Invoke-Run @{ EmptyRecycleBin = $true }
    Check ($r.Code -eq 2) 'EmptyRecycleBin without Apply is rejected'
    $r = Invoke-Run @{ Audit = $true; Apply = $true }
    Check ($r.Code -eq 2) 'Audit + Apply is rejected'

    # ===== 3. process guard dry-run =====
    $env:CACHESLUICE_FAKE_PROCESSES = 'msedge,chrome'
    $r = Invoke-Run @{ Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    $d1 = Get-RuleResult $r 'D1'
    $d5 = Get-RuleResult $r 'D5'
    Check ($r.Code -eq 0) 'Standard dry-run with fake msedge/chrome exits 0'
    Check ($null -ne $d1 -and $d1.status -eq 'skipped' -and ($d1.notes -join ' ') -match 'msedge') 'Fake msedge causes D1 skip'
    Check ($null -ne $d5 -and $d5.status -eq 'ready' -and (($d5.notes -join ' ') -match 'chrome')) 'Fake chrome skips only Chrome target of D5; Brave remains planned'
    Check (Test-PathExists (Join-Path $E 'Default\Cache\e.bin')) 'Process-guard dry-run did not delete Edge cache'
    $env:CACHESLUICE_FAKE_PROCESSES = ''

    # ===== 3b. apply stage refreshes running-process snapshot after confirmation =====
    $guardDir = Join-Path $LA 'GuardTest\Cache'
    Write-TestFile (Join-Path $guardDir 'old.bin') 'guard' 10
    $guardRule = [pscustomobject]@{
        id = 'T1'; name = 'Guard test'; tier = 'S'; admin = $false; sensitive = $false
        targets = @([pscustomobject]@{ kind = 'contents'; paths = @('%LOCALAPPDATA%\GuardTest\Cache'); minAgeDays = 0; processes = @('guard-test') })
    }
    $gInc = New-Object 'System.Collections.Generic.HashSet[string]'
    $gExc = New-Object 'System.Collections.Generic.HashSet[string]'
    $gOvr = @{}
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    $gDry = Invoke-CacheSluiceRuleSet -Rules @($guardRule) -Profile 'standard' -Apply $false -IncludeSet $gInc -ExcludeSet $gExc -Overrides $gOvr -Admin $false -Pending $false -ScriptRoot $scriptRoot -Unattended $false
    $env:CACHESLUICE_FAKE_PROCESSES = 'guard-test'
    $gApply = Invoke-CacheSluiceRuleSet -Rules @($guardRule) -Profile 'standard' -Apply $true -IncludeSet $gInc -ExcludeSet $gExc -Overrides $gOvr -Admin $false -Pending $false -ScriptRoot $scriptRoot -Unattended $false
    Check ($gDry.Totals.PlannedFiles -ge 1) 'Process-guard fixture is planned before app starts'
    Check (($gApply.Totals.DeletedFiles -eq 0) -and (Test-PathExists (Join-Path $guardDir 'old.bin'))) 'Apply refreshes process snapshot after confirmation'
    $env:CACHESLUICE_FAKE_PROCESSES = ''

    # ===== 4. standard dry-run =====
    $r = Invoke-Run @{ Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    Check ($r.Code -eq 0 -and $null -ne $r.Json) 'Standard dry-run returns JSON, exit 0'
    $sDry = $r.Json
    Check ($sDry.mode -eq 'dry-run' -and $sDry.profile -eq 'standard') 'Standard dry-run mode/profile correct'
    Check (-not ($r.Text -match '[^\x00-\x7F]')) 'CLI JSON output is ASCII-safe for legacy console code pages'
    Check ($sDry.PSObject.Properties['host'] -eq $null -and $sDry.PSObject.Properties['user'] -eq $null) 'Report JSON has no host/user fields'
    Check ($sDry.totals.PlannedBytes -gt 0) 'Standard dry-run plans bytes'
    $e1 = Get-RuleResult $r 'E1'
    Check ($null -ne $e1 -and $e1.status -eq 'ready' -and $e1.sensitive -eq $false) 'E1 ready and not sensitive in Standard'
    Check ($null -eq (Get-RuleResult $r 'E3')) 'D-only rule E3 is not part of Standard results'
    Check ($null -eq (Get-RuleResult $r 'F15')) 'Sensitive D-only rule F15 is not part of Standard results'
    Check ($null -eq (Get-RuleResult $r 'E23')) 'Sensitive D-only rule E23 is not part of Standard results'
    Check (Test-PathExists (Join-Path $T 'old.tmp')) 'Standard dry-run leaves old temp file'
    Check (Test-PathExists (Join-Path $JY 'Cache\old.bin')) 'Standard dry-run leaves Jianying cache'
    Check (Test-PathExists (Join-Path $LA 'CrashDumps\old.dmp')) 'Standard dry-run leaves CrashDumps'
    Check (Test-PathExists (Join-Path $LA 'Quark\User Data\pdf-viewer\pdf-cache\big.bin')) 'Standard dry-run leaves Quark PDF cache'
    Check (Test-PathExists (Join-Path $U 'Documents\Tencent Files\chat.db')) 'Standard dry-run leaves QQ chat record'
    Check (Test-PathExists (Join-Path $U 'Saved Games\SomeGame\save.dat')) 'Standard dry-run leaves Saved Games save'
    Check (Test-PathExists (Join-Path $CH 'Crashpad\reports\old.dmp')) 'Standard dry-run leaves Chrome Crashpad'
    Check (Test-PathExists (Join-Path $CH 'Default\Service Worker\CacheStorage\sw.bin')) 'Standard dry-run leaves Chrome SW CacheStorage'
    Check (@($sDry.guidance | Where-Object { $_.id -eq 'W1' }).Count -eq 1) 'Guidance includes QQ workspace W1'
    Check (@($sDry.guidance | Where-Object { $_.id -eq 'E6' }).Count -eq 1) 'Guidance includes Jianying projects E6'
    Check (@($sDry.guidance | Where-Object { $_.id -eq 'C14' }).Count -eq 1) 'Guidance includes Steam C14'
    Check (@($sDry.guidance | Where-Object { $_.id -eq 'C24' }).Count -eq 1) 'Guidance includes Xbox C24'

    # ===== 5. standard apply =====
    $lockPath = Join-Path $JY 'Cache\locked.bin'
    $lock = [System.IO.File]::Open($lockPath, 'Open', 'Read', 'None')
    [void]$script:LockStreams.Add($lock)
    try {
        $r = Invoke-Run @{ Apply = $true; Yes = $true; Manifest = $true; Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    } finally {
        try { $lock.Close() } catch { }
    }
    Check ($r.Code -eq 0 -and $null -ne $r.Json) 'Standard apply returns JSON, exit 0'
    $sApply = $r.Json
    Check ($sApply.PSObject.Properties['host'] -eq $null -and $sApply.PSObject.Properties['user'] -eq $null) 'Apply report JSON has no host/user fields'
    Check ($sApply.mode -eq 'apply' -and $sApply.totals.DeletedBytes -gt 0) 'Standard apply deleted bytes'
    Check ($sApply.totals.Errors -eq 0) 'Standard apply has zero errors'
    Check ($sApply.totals.SkippedFiles -ge 1) 'Standard apply skipped at least the locked file'
    Check ($null -ne $sApply.manifestPath -and (Test-PathExists $sApply.manifestPath)) 'Standard apply wrote Manifest CSV'
    if ($null -ne $sApply.manifestPath -and (Test-PathExists $sApply.manifestPath)) {
        $mlines = @(Get-Content -LiteralPath $sApply.manifestPath -Encoding UTF8)
        Check ($mlines.Count -ge 20 -and ($mlines[0] -match 'RuleId')) 'Manifest CSV has header and rows'
    }

    Check (-not (Test-PathExists (Join-Path $T 'old.tmp'))) 'Temp old file deleted'
    Check (Test-PathExists (Join-Path $T 'new.tmp')) 'Temp new file kept'
    Check (-not (Test-PathExists (Join-Path $T 'olddir'))) 'Temp old dir deleted'
    Check (Test-PathExists (Join-Path $T 'activedir\new.tmp')) 'Temp active dir kept (new file)'
    Check (Test-PathExists (Join-Path $T 'activedir\old.tmp')) 'Temp active dir old file untouched'
    Check (Test-PathExists (Join-Path $T 'five-day\five.bin')) 'Standard keeps 5-day temp dir (below 7-day threshold)'
    Check (Test-PathExists (Join-Path $T 'linkdir')) 'Temp junction itself is skipped/kept'
    Check (Test-PathExists (Join-Path $U 'Documents\sentinel-dir\keep.txt')) 'Junction target sentinel intact (Temp)'

    Check (-not (Test-PathExists (Join-Path $JY 'Cache\old.bin'))) 'Jianying Cache old file deleted'
    Check (-not (Test-PathExists (Join-Path $JY 'Cache\readonly.bin'))) 'Jianying Cache read-only file deleted'
    Check (Test-PathExists $lockPath) 'Jianying Cache locked file kept'
    Check (-not (Test-PathExists (Join-Path $JY 'Cache\MotionBlurCache'))) 'Jianying MotionBlurCache deleted'
    Check (-not (Test-PathExists (Join-Path $JY 'CEF\Cache\Cache\drop.bin'))) 'Jianying CEF Cache deleted'
    Check (Test-PathExists (Join-Path $JY 'CEF\Cache\Service Worker\Database\db.bin')) 'Jianying CEF Service Worker Database kept (E2 excludes Service Worker)'
    Check (Test-PathExists (Join-Path $JY 'CEF\Cache\Service Worker\CacheStorage\sw.bin')) 'Jianying CEF SW CacheStorage kept until deep E4'
    Check (Test-PathExists (Join-Path $JY 'Cache\junc')) 'Jianying Cache junction skipped/kept'
    Check (Test-PathExists (Join-Path $U 'Documents\sentinel-dir\keep.txt')) 'Junction target sentinel intact (Jianying)'
    Check (-not (Test-PathExists $longFile)) 'Long path file deleted'
    Check (Test-PathExists (Join-Path $JY 'Projects\draft.json')) 'Jianying draft kept'
    Check (Test-PathExists (Join-Path $JY 'Config\settings.json')) 'Jianying Config kept'
    Check (Test-PathExists (Join-Path $JY 'ComponentStore\comp.bin')) 'Jianying ComponentStore kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'JianyingPro\Apps\1.0.0\old.dll')) 'Jianying old version kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'JianyingPro\Apps\2.0.0\current.dll')) 'Jianying current version kept'
    Check (Test-PathExists (Join-Path $U 'Documents\Tencent Files\chat.db')) 'QQ chat record untouched'
    Check (Test-PathExists (Join-Path $U 'Documents\sentinel.txt')) 'User document untouched'
    Check (Test-PathExists (Join-Path $U 'Saved Games\SomeGame\save.dat')) 'Saved Games save untouched'
    Check (Test-PathExists (Join-Path $U 'Documents\My Games\SomeGame\save.dat')) 'Documents My Games save untouched'
    Check (Test-PathExists (Join-Path $U 'AppData\LocalLow\SomeGame\save.dat')) 'LocalLow game save untouched'
    Check (Test-PathExists (Join-Path $LA 'XboxGames\SomeGame\game.bin')) 'XboxGames untouched'
    Check (Test-PathExists (Join-Path $LA 'Packages\Microsoft.GamingApp_8wekyb3d8bbwe\LocalCache\keep.dat')) 'Xbox app package untouched'
    Check (Test-PathExists (Join-Path $PROG 'NVIDIA\NGX\model.bin')) 'NGX untouched'

    Check (-not (Test-PathExists (Join-Path $Q 'Cache\q.bin'))) 'Quark base cache deleted'
    Check (Test-PathExists (Join-Path $Q 'remote_resource_cache\r.bin')) 'Quark remote_resource_cache kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'Quark\User Data\pdf-viewer\pdf-cache\big.bin')) 'Quark PDF cache kept in Standard'
    Check (Test-PathExists (Join-Path $Q 'IndexedDB\keep')) 'Quark IndexedDB kept'
    Check (-not (Test-PathExists (Join-Path $E 'Default\Cache\e.bin'))) 'Edge base cache deleted'
    Check (-not (Test-PathExists (Join-Path $E 'Default\Code Cache\e.bin'))) 'Edge Code Cache deleted'
    Check (-not (Test-PathExists (Join-Path $E 'DawnCache\d.bin'))) 'Edge top-level DawnCache deleted'
    Check (Test-PathExists (Join-Path $E 'Default\Service Worker\CacheStorage\sw.bin')) 'Edge SW CacheStorage kept in Standard'
    Check (Test-PathExists (Join-Path $E 'Default\Service Worker\Database\db.bin')) 'Edge SW Database kept'
    Check (Test-PathExists (Join-Path $E 'component_crx_cache\comp.bin')) 'Edge component cache kept in Standard'
    Check (Test-PathExists (Join-Path $E 'Default\Cookies')) 'Edge Cookies kept'
    Check (Test-PathExists (Join-Path $E 'Default\Login Data')) 'Edge Login Data kept'
    Check (Test-PathExists (Join-Path $E 'Default\History')) 'Edge History kept'
    Check (Test-PathExists (Join-Path $E 'Default\Bookmarks')) 'Edge Bookmarks kept'
    Check (Test-PathExists (Join-Path $E 'Default\Local Storage\keep')) 'Edge Local Storage kept'
    Check (Test-PathExists (Join-Path $E 'Default\IndexedDB\keep')) 'Edge IndexedDB kept'
    Check (Test-PathExists (Join-Path $E 'Default\Extensions\ext\keep')) 'Edge Extensions kept'

    Check (-not (Test-PathExists (Join-Path $CH 'Default\Cache\c.bin'))) 'Chrome base cache deleted'
    Check (-not (Test-PathExists (Join-Path $CH 'Default\Code Cache\c.bin'))) 'Chrome Code Cache deleted'
    Check (Test-PathExists (Join-Path $CH 'Default\Cookies')) 'Chrome Cookies kept'
    Check (Test-PathExists (Join-Path $CH 'Default\History')) 'Chrome History kept'
    Check (Test-PathExists (Join-Path $CH 'Default\Bookmarks')) 'Chrome Bookmarks kept'
    Check (Test-PathExists (Join-Path $CH 'Default\Local Storage\keep')) 'Chrome Local Storage kept'
    Check (Test-PathExists (Join-Path $CH 'Default\IndexedDB\keep')) 'Chrome IndexedDB kept'
    Check (Test-PathExists (Join-Path $CH 'Default\Extensions\ext\keep')) 'Chrome Extensions kept'
    Check (Test-PathExists (Join-Path $CH 'Default\Service Worker\CacheStorage\sw.bin')) 'Chrome SW CacheStorage kept in Standard'
    Check (Test-PathExists (Join-Path $CH 'Default\Service Worker\Database\db.bin')) 'Chrome SW Database kept'
    Check (Test-PathExists (Join-Path $CH 'Crashpad\reports\old.dmp')) 'Chrome Crashpad kept in Standard'
    Check (Test-PathExists (Join-Path $CH 'component_crx_cache\comp.bin')) 'Chrome component cache kept in Standard'
    Check (Test-PathExists (Join-Path $BR 'Default\Cookies')) 'Brave Cookies kept'
    Check (-not (Test-PathExists (Join-Path $BR 'Default\Cache\b.bin'))) 'Brave base cache deleted (independent target)'
    Check (-not (Test-PathExists (Join-Path $OPR 'Cache\o.bin'))) 'Opera Cache deleted by D7'
    Check (Test-PathExists (Join-Path $OPR 'Cookies')) 'Opera Cookies kept'
    Check (-not (Test-PathExists (Join-Path $FFP 'cache2\old.bin'))) 'Firefox cache2 deleted'
    Check (-not (Test-PathExists (Join-Path $FFP 'startupCache\old.bin'))) 'Firefox startupCache deleted'
    Check (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\storage\keep')) 'Firefox storage kept'
    Check (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\cookies.sqlite')) 'Firefox cookies.sqlite kept'
    Check (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\places.sqlite')) 'Firefox places.sqlite kept'
    Check (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Profiles\abc.default\logins.json')) 'Firefox logins.json kept'
    Check (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Crash Reports\pending\old.dmp')) 'Firefox crash report kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'Google\Update\Download\old.exe')) 'Browser updater download kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'Google\Update\Install\pending.exe')) 'Browser updater Install kept'

    Check (-not (Test-PathExists (Join-Path $B 'Cache\b.bin'))) 'Bilibili Cache deleted'
    Check (Test-PathExists (Join-Path $B 'IndexedDB\keep')) 'Bilibili IndexedDB kept'
    Check (Test-PathExists (Join-Path $B 'Service Worker\CacheStorage\sw.bin')) 'Bilibili SW CacheStorage kept in Standard'
    Check (-not (Test-PathExists (Join-Path $ROAM 'KOOK\Cache\k.bin'))) 'KOOK Cache deleted'
    Check (Test-PathExists (Join-Path $ROAM 'KOOK\logs\old.log')) 'KOOK old log kept in Standard'
    Check (-not (Test-PathExists (Join-Path $LA 'bililive\User Data\Cache\bl.bin'))) 'Bililive Cache deleted'
    Check (-not (Test-PathExists (Join-Path $LA 'Electronic Arts\EA Desktop\CEF\e.bin'))) 'EA CEF deleted'
    Check (Test-PathExists (Join-Path $LA 'Electronic Arts\EA Desktop\Logs\old.log')) 'EA logs kept in Standard'
    Check (-not (Test-PathExists (Join-Path $LA 'NVIDIA\DXCache\n.bin'))) 'NVIDIA DXCache deleted'
    Check (Test-PathExists (Join-Path $ROAM 'NVIDIA\ComputeCache\c.bin')) 'NVIDIA ComputeCache kept in Standard'
    Check (-not (Test-PathExists (Join-Path $LA 'D3DSCache\d.bin'))) 'D3DSCache deleted'
    Check (Test-PathExists (Join-Path $LA 'CrashDumps\old.dmp')) 'CrashDumps kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'pip\Cache\w.whl')) 'pip cache kept in Standard'
    Check (Test-PathExists (Join-Path $ROAM 'Tencent\Logs\old.tlg.1')) 'Tencent old log kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'Microsoft\OneDrive\logs\old.log')) 'OneDrive old log kept in Standard'
    Check (Test-PathExists (Join-Path $WX 'Cache\c.bin')) 'WeChat WebView cache kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'Discord\Update\old.exe')) 'Common updater installer kept in Standard'
    Check (Test-PathExists (Join-Path $ROAM 'Discord\IndexedDB\keep')) 'Discord IndexedDB kept'
    # Standard new S-tier rules
    Check (-not (Test-PathExists (Join-Path $EP 'webcache\old.bin'))) 'Epic webcache deleted in Standard'
    Check (Test-PathExists (Join-Path $EP 'Logs\old.log')) 'Epic old log kept in Standard (D target)'
    Check (Test-PathExists (Join-Path $EP 'Config\keep')) 'Epic config kept'
    Check (-not (Test-PathExists (Join-Path $LA 'Blizzard Entertainment\Battle.net\Cache\old.bin'))) 'Battle.net Cache deleted in Standard'
    Check (Test-PathExists (Join-Path $LA 'Blizzard Entertainment\Battle.net\Logs\old.log')) 'Battle.net logs kept in Standard'
    Check (-not (Test-PathExists (Join-Path $LA 'Riot Games\Riot Client\Cache\old.bin'))) 'Riot Cache deleted in Standard'
    Check (Test-PathExists (Join-Path $LA 'Riot Games\Riot Client\Logs\old.log')) 'Riot logs kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'Riot Games\Riot Client\Data\keep')) 'Riot Data kept'
    Check (-not (Test-PathExists (Join-Path $LA 'Ubisoft Game Launcher\cache\old.bin'))) 'Ubisoft cache deleted in Standard'
    Check (Test-PathExists (Join-Path $LA 'Ubisoft Game Launcher\logs\old.log')) 'Ubisoft logs kept in Standard'
    Check (-not (Test-PathExists (Join-Path $LA 'GOG.com\Galaxy\webcache\old.bin'))) 'GOG webcache deleted in Standard'
    Check (Test-PathExists (Join-Path $LA 'GOG.com\Galaxy\logs\old.log')) 'GOG logs kept in Standard'
    Check (Test-PathExists (Join-Path $LA 'GOG.com\Galaxy\storage\keep')) 'GOG storage kept'
    Check (-not (Test-PathExists (Join-Path $LA 'Tencent\WeGame\Cache\old.bin'))) 'WeGame Cache deleted in Standard'
    Check (-not (Test-PathExists (Join-Path $LA 'Tencent\WeGame\WebViewCache\old.bin'))) 'WeGame WebViewCache deleted in Standard'
    Check (Test-PathExists (Join-Path $LA 'Tencent\WeGame\logs\old.log')) 'WeGame logs kept in Standard'
    Check (-not (Test-PathExists (Join-Path $CC 'Cache\old.bin'))) 'CapCut Cache deleted in Standard'
    Check (-not (Test-PathExists (Join-Path $CC 'CEF\Cache\old.bin'))) 'CapCut CEF Cache deleted in Standard'
    Check (Test-PathExists (Join-Path $CC 'Projects\draft.json')) 'CapCut Projects kept'
    Check (Test-PathExists (Join-Path $CC 'Config\settings.json')) 'CapCut Config kept'
    Check (Test-PathExists (Join-Path $LA 'CapCut\Apps\1.0.0\old.dll')) 'CapCut old version kept in Standard'
    Check (Test-PathExists (Join-Path $CC 'Log\old.log')) 'CapCut old log kept in Standard'

    # ===== 6. deep dry-run =====
    $r = Invoke-Run @{ Profile = 'deep'; Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    Check ($r.Code -eq 0 -and $null -ne $r.Json) 'Deep dry-run returns JSON, exit 0'
    $dDry = $r.Json
    Check ($dDry.mode -eq 'dry-run' -and $dDry.profile -eq 'deep') 'Deep dry-run mode/profile correct'
    Check ($dDry.PSObject.Properties['host'] -eq $null -and $dDry.PSObject.Properties['user'] -eq $null) 'Deep dry-run JSON has no host/user fields'
    $e3d = Get-RuleResult $r 'E3'
    $d4d = Get-RuleResult $r 'D4'
    $e13d = Get-RuleResult $r 'E13'
    $e23d = Get-RuleResult $r 'E23'
    $f15d = Get-RuleResult $r 'F15'
    $e27d = Get-RuleResult $r 'E27'
    $e29d = Get-RuleResult $r 'E29'
    $e30d = Get-RuleResult $r 'E30'
    $e32d = Get-RuleResult $r 'E32'
    $d10d = Get-RuleResult $r 'D10'
    $d11d = Get-RuleResult $r 'D11'
    $d12d = Get-RuleResult $r 'D12'
    $d13d = Get-RuleResult $r 'D13'
    $d15d = Get-RuleResult $r 'D15'
    Check ($null -ne $e3d -and $e3d.sensitive -eq $true -and $e3d.plannedFiles -gt 0) 'Deep dry-run plans sensitive E3'
    Check ($null -ne $d4d -and $d4d.sensitive -eq $true -and $d4d.plannedBytes -gt 0) 'Deep dry-run plans sensitive D4 (Quark PDF)'
    Check ($null -ne $e13d -and $e13d.sensitive -eq $true -and $e13d.plannedFiles -gt 0) 'Deep dry-run plans sensitive E13'
    Check ($null -ne $e23d -and $e23d.sensitive -eq $true -and $e23d.plannedFiles -ge 3) 'Deep dry-run plans sensitive E23 old updater exes'
    Check ($null -ne $f15d -and $f15d.sensitive -eq $true -and $f15d.plannedFiles -gt 0) 'Deep dry-run plans sensitive F15 VS Code cache'
    Check ($null -ne $e27d -and $e27d.sensitive -eq $true -and $e27d.plannedFiles -gt 0) 'Deep dry-run plans sensitive E27 Teams cache'
    Check ($null -ne $e29d -and $e29d.sensitive -eq $true -and $e29d.plannedFiles -ge 2) 'Deep dry-run plans sensitive E29 Telegram cache'
    Check ($null -ne $e30d -and $e30d.sensitive -eq $true -and $e30d.plannedFiles -gt 0) 'Deep dry-run plans sensitive E30 DingTalk cache'
    Check ($null -ne $e32d -and $e32d.sensitive -eq $true -and $e32d.plannedFiles -gt 0) 'Deep dry-run plans sensitive E32 CapCut old version'
    Check ($null -ne $d10d -and $d10d.plannedFiles -gt 0) 'Deep dry-run plans D10 Chrome Crashpad old dump'
    Check ($null -ne $d11d -and $d11d.plannedFiles -gt 0) 'Deep dry-run plans D11 Chrome CRX component cache'
    Check ($null -ne $d12d -and $d12d.plannedFiles -gt 0) 'Deep dry-run plans D12 Chrome SW CacheStorage/ScriptCache'
    Check ($null -ne $d13d -and $d13d.plannedFiles -ge 2) 'Deep dry-run plans D13 updater download cache'
    Check ($null -ne $d15d -and $d15d.plannedFiles -gt 0) 'Deep dry-run plans D15 Firefox crash report'
    Check ($null -ne (Get-RuleResult $r 'C13') -and (Get-RuleResult $r 'C13').plannedFiles -gt 0) 'Deep dry-run plans C13 Steam default library cache/logs'
    Check ($null -ne (Get-RuleResult $r 'F8') -and (Get-RuleResult $r 'F8').plannedFiles -gt 0) 'Deep dry-run plans F8 Go mod cache'
    Check (Test-PathExists (Join-Path $LA 'CrashDumps\old.dmp')) 'Deep dry-run leaves CrashDumps'
    Check (Test-PathExists (Join-Path $CH 'Crashpad\reports\old.dmp')) 'Deep dry-run leaves Chrome Crashpad'
    Check (Test-PathExists (Join-Path $LA 'Discord\Update\old.exe')) 'Deep dry-run leaves updater installer'
    Check (Test-PathExists (Join-Path $CC 'Log\old.log')) 'Deep dry-run leaves CapCut old log'
    Check (Test-PathExists (Join-Path $LA 'CapCut\Apps\1.0.0\old.dll')) 'Deep dry-run leaves CapCut old version'

    # ===== 7. deep apply unattended (-Yes): sensitive skipped =====
    $r = Invoke-Run @{ Profile = 'deep'; Apply = $true; Yes = $true; Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    Check ($r.Code -eq 0 -and $null -ne $r.Json) 'Deep unattended apply returns JSON, exit 0'
    $dApply = $r.Json
    Check ($dApply.totals.Errors -eq 0) 'Deep unattended apply has zero errors'
    $e3a = Get-RuleResult $r 'E3'
    $e23a = Get-RuleResult $r 'E23'
    $f15a = Get-RuleResult $r 'F15'
    $e27a = Get-RuleResult $r 'E27'
    $e29a = Get-RuleResult $r 'E29'
    $e30a = Get-RuleResult $r 'E30'
    $e32a = Get-RuleResult $r 'E32'
    Check ($null -ne $e3a -and $e3a.status -eq 'skipped' -and $e3a.plannedFiles -eq 0) 'Unattended deep skips sensitive E3'
    Check ($null -ne $e23a -and $e23a.status -eq 'skipped' -and $e23a.plannedFiles -eq 0) 'Unattended deep skips sensitive E23'
    Check ($null -ne $f15a -and $f15a.status -eq 'skipped' -and $f15a.plannedFiles -eq 0) 'Unattended deep skips sensitive F15'
    Check ($null -ne $e27a -and $e27a.status -eq 'skipped' -and $e27a.plannedFiles -eq 0) 'Unattended deep skips sensitive E27'
    Check ($null -ne $e29a -and $e29a.status -eq 'skipped' -and $e29a.plannedFiles -eq 0) 'Unattended deep skips sensitive E29'
    Check ($null -ne $e30a -and $e30a.status -eq 'skipped' -and $e30a.plannedFiles -eq 0) 'Unattended deep skips sensitive E30'
    Check ($null -ne $e32a -and $e32a.status -eq 'skipped' -and $e32a.plannedFiles -eq 0) 'Unattended deep skips sensitive E32'
    Check (Test-PathExists (Join-Path $LA 'JianyingPro\Apps\1.0.0\old.dll')) 'Unattended deep kept old Jianying version'
    Check (Test-PathExists (Join-Path $LA 'Quark\User Data\pdf-viewer\pdf-cache\big.bin')) 'Unattended deep kept Quark PDF cache'
    Check (Test-PathExists (Join-Path $JY 'CEF\Cache\Service Worker\CacheStorage\sw.bin')) 'Unattended deep kept sensitive E4 SW cache'
    Check (Test-PathExists (Join-Path $WX 'Cache\c.bin')) 'Unattended deep kept WeChat WebView cache'
    Check (Test-PathExists (Join-Path $LA 'Discord\Update\old.exe')) 'Unattended deep kept updater installer'
    Check (Test-PathExists (Join-Path $VS 'Cache\old.bin')) 'Unattended deep kept VS Code cache (F15)'
    Check (Test-PathExists (Join-Path $TM 'Cache\old.bin')) 'Unattended deep kept Teams cache (E27)'
    Check (Test-PathExists (Join-Path $TG 'user_data\cache\old.bin')) 'Unattended deep kept Telegram cache (E29)'
    Check (Test-PathExists (Join-Path $LA 'DingTalk\Cache\old.bin')) 'Unattended deep kept DingTalk cache (E30)'
    Check (Test-PathExists (Join-Path $LA 'CapCut\Apps\1.0.0\old.dll')) 'Unattended deep kept CapCut old version (E32)'
    Check (Test-PathExists (Join-Path $CC 'Log\old.log')) 'Unattended deep kept CapCut old log (E32)'

    Check (-not (Test-PathExists (Join-Path $LA 'CrashDumps\old.dmp'))) 'Deep deleted old CrashDump'
    Check (Test-PathExists (Join-Path $LA 'CrashDumps\new.dmp')) 'Deep kept recent CrashDump'
    Check (-not (Test-PathExists (Join-Path $LA 'pip\Cache\w.whl'))) 'Deep deleted pip cache'
    Check (-not (Test-PathExists (Join-Path $T 'five-day\five.bin'))) 'Deep deleted 5-day temp dir'
    Check (Test-PathExists (Join-Path $T 'activedir\new.tmp')) 'Deep kept active temp dir'
    Check (-not (Test-PathExists (Join-Path $ROAM 'Tencent\Logs\old.tlg.1'))) 'Deep deleted rotated Tencent log'
    Check (Test-PathExists (Join-Path $ROAM 'Tencent\Logs\current.tlg')) 'Deep kept current Tencent log'
    Check (-not (Test-PathExists (Join-Path $ROAM 'KOOK\logs\old.log'))) 'Deep deleted KOOK old log'
    Check (Test-PathExists (Join-Path $ROAM 'KOOK\logs\new.log')) 'Deep kept KOOK new log'
    Check (-not (Test-PathExists (Join-Path $LA 'Microsoft\OneDrive\logs\old.log'))) 'Deep deleted OneDrive old log'
    Check (Test-PathExists (Join-Path $LA 'Microsoft\OneDrive\settings\keep')) 'Deep kept OneDrive settings'
    Check (-not (Test-PathExists (Join-Path $LA 'Packages\SomeApp\TempState\t.bin'))) 'Deep deleted non-Microsoft UWP TempState'
    Check (Test-PathExists (Join-Path $LA 'Packages\Microsoft.WindowsFoo\TempState\keep.bin')) 'Deep kept Microsoft UWP TempState'
    Check (-not (Test-PathExists (Join-Path $B 'Service Worker\CacheStorage\sw.bin'))) 'Deep deleted Bilibili SW CacheStorage'
    Check (Test-PathExists (Join-Path $B 'Service Worker\Database\db.bin')) 'Deep kept Bilibili SW Database'
    Check (-not (Test-PathExists (Join-Path $E 'component_crx_cache\comp.bin'))) 'Deep deleted Edge component cache'
    Check (-not (Test-PathExists (Join-Path $E 'Default\Service Worker\CacheStorage\sw.bin'))) 'Deep deleted Edge SW CacheStorage'
    Check (Test-PathExists (Join-Path $E 'Default\Service Worker\Database\db.bin')) 'Deep kept Edge SW Database'
    Check (-not (Test-PathExists (Join-Path $ROAM 'NVIDIA\ComputeCache\c.bin'))) 'Deep deleted NVIDIA ComputeCache'
    Check (-not (Test-PathExists (Join-Path $LA 'Electronic Arts\EA Desktop\Logs\old.log'))) 'Deep deleted EA old log'
    Check (Test-PathExists (Join-Path $LA 'Electronic Arts\EA Desktop\Logs')) 'EA logs dir remains'

    # Deep new browser rules
    Check (-not (Test-PathExists (Join-Path $CH 'Crashpad\reports\old.dmp'))) 'Deep deleted Chrome old Crashpad dump'
    Check (Test-PathExists (Join-Path $CH 'Crashpad\reports\new.dmp')) 'Deep kept Chrome new Crashpad dump'
    Check (Test-PathExists (Join-Path $CH 'Crashpad\settings.dat')) 'Deep kept Chrome Crashpad settings'
    Check (-not (Test-PathExists (Join-Path $CH 'component_crx_cache\comp.bin'))) 'Deep deleted Chrome component CRX cache'
    Check (-not (Test-PathExists (Join-Path $CH 'extensions_crx_cache\ext.bin'))) 'Deep deleted Chrome extensions CRX cache'
    Check (-not (Test-PathExists (Join-Path $CH 'Default\Service Worker\CacheStorage\sw.bin'))) 'Deep deleted Chrome SW CacheStorage'
    Check (-not (Test-PathExists (Join-Path $CH 'Default\Service Worker\ScriptCache\sc.bin'))) 'Deep deleted Chrome SW ScriptCache'
    Check (Test-PathExists (Join-Path $CH 'Default\Service Worker\Database\db.bin')) 'Deep kept Chrome SW Database (critical)'
    Check (Test-PathExists (Join-Path $CH 'Default\Cookies')) 'Deep kept Chrome Cookies'
    Check (Test-PathExists (Join-Path $CH 'Default\History')) 'Deep kept Chrome History'
    Check (Test-PathExists (Join-Path $CH 'Default\Bookmarks')) 'Deep kept Chrome Bookmarks'
    Check (Test-PathExists (Join-Path $CH 'Default\Local Storage\keep')) 'Deep kept Chrome Local Storage'
    Check (Test-PathExists (Join-Path $CH 'Default\IndexedDB\keep')) 'Deep kept Chrome IndexedDB'
    Check (Test-PathExists (Join-Path $CH 'Default\Extensions\ext\keep')) 'Deep kept Chrome Extensions'
    Check (-not (Test-PathExists (Join-Path $LA 'Google\Update\Download\old.exe'))) 'Deep deleted old browser updater exe'
    Check (-not (Test-PathExists (Join-Path $LA 'Microsoft\EdgeUpdate\Download\old.msi'))) 'Deep deleted old EdgeUpdate msi'
    Check (Test-PathExists (Join-Path $LA 'Google\Update\Download\new.exe')) 'Deep kept recent browser updater exe'
    Check (Test-PathExists (Join-Path $LA 'Google\Update\Install\pending.exe')) 'Deep kept browser pending install'
    Check (-not (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Crash Reports\pending\old.dmp'))) 'Deep deleted old Firefox crash report'
    Check (Test-PathExists (Join-Path $ROAM 'Mozilla\Firefox\Crash Reports\pending\new.dmp')) 'Deep kept new Firefox crash report'

    # Deep dev rules
    Check (-not (Test-PathExists (Join-Path $U 'go\pkg\mod\old.zip'))) 'Deep deleted Go mod cache'
    Check (Test-PathExists (Join-Path $U 'go\bin\keep.exe')) 'Deep kept go bin'
    Check (-not (Test-PathExists (Join-Path $LA 'NuGet\v3-cache\old.dat'))) 'Deep deleted old NuGet HTTP cache'
    Check (-not (Test-PathExists (Join-Path $LA 'NuGet\plugins-cache\old.dat'))) 'Deep deleted old NuGet plugins cache'
    Check (Test-PathExists (Join-Path $LA 'NuGet\v3-cache\new.dat')) 'Deep kept new NuGet cache file (age)'
    Check (Test-PathExists (Join-Path $U '.nuget\packages\keep.nupkg')) 'Deep kept NuGet global packages'
    Check (-not (Test-PathExists (Join-Path $U '.gradle\caches\old.bin'))) 'Deep deleted Gradle caches'
    Check (Test-PathExists (Join-Path $U '.gradle\gradle.properties')) 'Deep kept Gradle properties'
    Check (-not (Test-PathExists (Join-Path $LA 'Composer\files\old.zip'))) 'Deep deleted Composer files cache'
    Check (Test-PathExists (Join-Path $ROAM 'Composer\config.json')) 'Deep kept Composer config'
    Check (-not (Test-PathExists (Join-Path $U '.bundle\cache\old.gem'))) 'Deep deleted Bundler cache'
    Check (Test-PathExists (Join-Path $U '.bundle\config')) 'Deep kept Bundler config'
    Check (-not (Test-PathExists (Join-Path $U '.rustup\downloads\old.exe'))) 'Deep deleted Rustup downloads'
    Check (-not (Test-PathExists (Join-Path $U '.rustup\tmp\old.tmp'))) 'Deep deleted Rustup tmp'
    Check (Test-PathExists (Join-Path $U '.rustup\toolchains\stable\keep')) 'Deep kept Rustup toolchains'
    Check (-not (Test-PathExists (Join-Path $JB 'caches\old.bin'))) 'Deep deleted JetBrains caches'
    Check (-not (Test-PathExists (Join-Path $JB 'index\old.bin'))) 'Deep deleted JetBrains index'
    Check (Test-PathExists (Join-Path $JB 'LocalHistory\keep')) 'Deep kept JetBrains LocalHistory'
    Check (Test-PathExists (Join-Path $ROAM 'JetBrains\IntelliJIdea2024.1\options\keep')) 'Deep kept JetBrains options'
    Check (-not (Test-PathExists (Join-Path $VST 'ComponentModelCache\old.bin'))) 'Deep deleted Visual Studio ComponentModelCache'
    Check (-not (Test-PathExists (Join-Path $VST 'DesignerCache\old.bin'))) 'Deep deleted Visual Studio DesignerCache'
    Check (Test-PathExists (Join-Path $VST 'Extensions\keep')) 'Deep kept Visual Studio Extensions'
    Check (-not (Test-PathExists (Join-Path $LA 'Unity\cache\old.bin'))) 'Deep deleted Unity global cache'
    Check (-not (Test-PathExists (Join-Path $LA 'UnrealEngine\Common\DerivedDataCache\old.bin'))) 'Deep deleted UE DDC'
    Check (-not (Test-PathExists (Join-Path $LA 'Docker\log\host\old.log'))) 'Deep deleted old Docker log'
    Check (Test-PathExists (Join-Path $LA 'Docker\log\host\new.log')) 'Deep kept new Docker log'
    Check (Test-PathExists (Join-Path $LA 'Docker\wsl\data\ext4.vhdx')) 'Deep kept Docker WSL vhdx'
    Check (Test-PathExists (Join-Path $LA 'Docker\settings-store.json')) 'Deep kept Docker settings'
    Check (-not (Test-PathExists (Join-Path $U 'scoop\cache\old.exe'))) 'Deep deleted old Scoop cache'
    Check (Test-PathExists (Join-Path $U 'scoop\cache\new.exe')) 'Deep kept new Scoop cache file'
    Check (Test-PathExists (Join-Path $U 'scoop\apps\keep')) 'Deep kept Scoop apps'
    if (Test-CacheSluiceIsAdmin) {
        Check (-not (Test-PathExists (Join-Path $PROG 'chocolatey\logs\old.log'))) 'Deep admin deleted old Chocolatey log'
    } else {
        $f21 = Get-RuleResult $r 'F21'
        Check ($null -ne $f21 -and $f21.status -eq 'skipped') 'Deep non-admin skipped F21 Chocolatey log'
    }

    # Deep game / comm / media rules
    Check (-not (Test-PathExists (Join-Path $ST 'appcache\httpcache\old.bin'))) 'Deep deleted Steam httpcache'
    Check (-not (Test-PathExists (Join-Path $ST 'logs\old.log'))) 'Deep deleted old Steam log'
    Check (Test-PathExists (Join-Path $ST 'logs\new.log')) 'Deep kept new Steam log'
    Check (-not (Test-PathExists (Join-Path $ST 'dumps\old.dmp'))) 'Deep deleted Steam dump'
    Check (Test-PathExists (Join-Path $ST 'steamapps\common\SomeGame\game.exe')) 'Deep kept Steam game install'
    Check (Test-PathExists (Join-Path $ST 'userdata\123\save.dat')) 'Deep kept Steam userdata'
    Check (Test-PathExists (Join-Path $ST 'steamapps\workshop\keep')) 'Deep kept Steam workshop'
    Check (Test-PathExists (Join-Path $ST 'steamapps\appmanifest_1.acf')) 'Deep kept Steam appmanifest'
    Check (Test-PathExists (Join-Path $ST 'steamapps\downloading\pending.bin')) 'Deep kept Steam downloading'
    Check (-not (Test-PathExists (Join-Path $EP 'Logs\old.log'))) 'Deep deleted Epic old log'
    Check (-not (Test-PathExists (Join-Path $LA 'Blizzard Entertainment\Battle.net\Logs\old.log'))) 'Deep deleted Battle.net old log'
    Check (-not (Test-PathExists (Join-Path $LA 'Riot Games\Riot Client\Logs\old.log'))) 'Deep deleted Riot old log'
    Check (-not (Test-PathExists (Join-Path $LA 'Ubisoft Game Launcher\logs\old.log'))) 'Deep deleted Ubisoft old log'
    Check (-not (Test-PathExists (Join-Path $LA 'GOG.com\Galaxy\logs\old.log'))) 'Deep deleted GOG old log'
    Check (-not (Test-PathExists (Join-Path $LA 'Tencent\WeGame\logs\old.log'))) 'Deep deleted WeGame old log'
    Check (-not (Test-PathExists (Join-Path $ROAM 'Zoom\logs\old.log'))) 'Deep deleted old Zoom log'
    Check (Test-PathExists (Join-Path $ROAM 'Zoom\logs\new.log')) 'Deep kept new Zoom log'
    Check (Test-PathExists (Join-Path $ROAM 'Zoom\data\keep')) 'Deep kept Zoom data'
    Check (-not (Test-PathExists (Join-Path $LA 'Blackmagic Design\DaVinci Resolve\Support\logs\old.log'))) 'Deep deleted old DaVinci log'
    Check (Test-PathExists (Join-Path $LA 'Blackmagic Design\DaVinci Resolve\Support\logs\new.log')) 'Deep kept new DaVinci log'
    Check (-not (Test-PathExists (Join-Path $ROAM 'obs-studio\logs\old.txt'))) 'Deep deleted old OBS log'
    Check (Test-PathExists (Join-Path $ROAM 'obs-studio\logs\new.txt')) 'Deep kept new OBS log'
    Check (-not (Test-PathExists (Join-Path $ROAM 'obs-studio\crashes\old.dmp'))) 'Deep deleted OBS crash dump'
    Check (Test-PathExists (Join-Path $ROAM 'obs-studio\basic\keep')) 'Deep kept OBS config'

    # ===== 8. deep apply with explicit sensitive include =====
    $r = Invoke-Run @{ Profile = 'deep'; Include = 'D4,E3,E4,E13,E21,E23,F15,E27,E29,E30,E32'; Apply = $true; Yes = $true; Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    Check ($r.Code -eq 0 -and $null -ne $r.Json) 'Deep apply with explicit sensitive include exits 0'
    Check ($r.Json.totals.Errors -eq 0) 'Explicit sensitive deep apply has zero errors'
    Check (-not (Test-PathExists (Join-Path $LA 'JianyingPro\Apps\1.0.0\old.dll'))) 'Explicit E3 deleted old Jianying version'
    Check (Test-PathExists (Join-Path $LA 'JianyingPro\Apps\2.0.0\current.dll')) 'Explicit E3 kept current Jianying version'
    Check (-not (Test-PathExists (Join-Path $LA 'Quark\User Data\pdf-viewer\pdf-cache\big.bin'))) 'Explicit D4 deleted Quark PDF cache'
    Check (-not (Test-PathExists (Join-Path $Q 'remote_resource_cache\r.bin'))) 'Explicit D4 deleted Quark remote cache'
    Check (-not (Test-PathExists (Join-Path $JY 'CEF\Cache\Service Worker\CacheStorage\sw.bin'))) 'Explicit E4 deleted SW CacheStorage'
    Check (Test-PathExists (Join-Path $JY 'CEF\Cache\Service Worker\Database\db.bin')) 'Explicit E4 kept SW Database'
    Check (-not (Test-PathExists (Join-Path $JY 'Log\old.log'))) 'Explicit E4 deleted old Jianying log'
    Check (Test-PathExists (Join-Path $JY 'Log\new.log')) 'Explicit E4 kept new Jianying log'
    Check (-not (Test-PathExists (Join-Path $WX 'Cache\c.bin'))) 'Explicit E13 deleted WeChat WebView Cache'
    Check (-not (Test-PathExists (Join-Path $WX 'Code Cache\c.bin'))) 'Explicit E13 deleted WeChat Code Cache'
    Check (Test-PathExists (Join-Path $WX 'IndexedDB\keep')) 'Explicit E13 kept WeChat IndexedDB'
    Check (-not (Test-PathExists (Join-Path $LA 'Discord\Update\old.exe'))) 'Explicit E23 deleted old Discord updater exe'
    Check (-not (Test-PathExists (Join-Path $LA 'slack\Update\old.exe'))) 'Explicit E23 deleted old Slack updater exe'
    Check (-not (Test-PathExists (Join-Path $LA 'Microsoft\Teams\Update\old.exe'))) 'Explicit E23 deleted old Teams updater exe'
    Check (Test-PathExists (Join-Path $LA 'Discord\Update\new.exe')) 'Explicit E23 kept recent updater exe'
    Check (Test-PathExists (Join-Path $LA 'Discord\Update\update-info.json')) 'Explicit E23 kept update-info.json'
    Check (-not (Test-PathExists (Join-Path $ROAM 'Discord\Cache\d.bin'))) 'Explicit E21 deleted Discord cache'
    Check (Test-PathExists (Join-Path $ROAM 'Discord\IndexedDB\keep')) 'Explicit E21 kept Discord IndexedDB'
    Check (-not (Test-PathExists (Join-Path $ROAM 'slack\Cache\s.bin'))) 'Explicit E21 deleted Slack cache'
    Check (-not (Test-PathExists (Join-Path $VS 'Cache\old.bin'))) 'Explicit F15 deleted VS Code Cache'
    Check (-not (Test-PathExists (Join-Path $VS 'Code Cache\old.bin'))) 'Explicit F15 deleted VS Code Code Cache'
    Check (-not (Test-PathExists (Join-Path $VS 'GPUCache\old.bin'))) 'Explicit F15 deleted VS Code GPUCache'
    Check (Test-PathExists (Join-Path $VS 'User\globalStorage\keep')) 'Explicit F15 kept VS Code globalStorage'
    Check (Test-PathExists (Join-Path $VS 'User\workspaceStorage\keep')) 'Explicit F15 kept VS Code workspaceStorage'
    Check (Test-PathExists (Join-Path $VS 'extensions\keep')) 'Explicit F15 kept VS Code extensions'
    Check (-not (Test-PathExists (Join-Path $TM 'Cache\old.bin'))) 'Explicit E27 deleted Teams classic Cache'
    Check (-not (Test-PathExists (Join-Path $TM 'Service Worker\CacheStorage\sw.bin'))) 'Explicit E27 deleted Teams SW CacheStorage'
    Check (Test-PathExists (Join-Path $TM 'Service Worker\Database\db.bin')) 'Explicit E27 kept Teams SW Database'
    Check (Test-PathExists (Join-Path $TM 'IndexedDB\keep')) 'Explicit E27 kept Teams IndexedDB'
    Check (Test-PathExists (Join-Path $TM 'Local Storage\keep')) 'Explicit E27 kept Teams Local Storage'
    Check (Test-PathExists (Join-Path $TM 'Cookies')) 'Explicit E27 kept Teams Cookies'
    Check (-not (Test-PathExists (Join-Path $TMS 'Cache\old.bin'))) 'Explicit E27 deleted Teams MSIX WebView Cache'
    Check (Test-PathExists (Join-Path $TMS 'Local Storage\keep')) 'Explicit E27 kept Teams MSIX Local Storage'
    Check (Test-PathExists (Join-Path $LA 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\other\keep')) 'Explicit E27 kept other MSIX LocalCache data'
    Check (-not (Test-PathExists (Join-Path $TG 'user_data\cache\old.bin'))) 'Explicit E29 deleted Telegram cache'
    Check (-not (Test-PathExists (Join-Path $TG 'user_data\media_cache\old.bin'))) 'Explicit E29 deleted Telegram media_cache'
    Check (Test-PathExists (Join-Path $TG 'key_datas')) 'Explicit E29 kept Telegram key_datas'
    Check (Test-PathExists (Join-Path $TG 'user_data\settings')) 'Explicit E29 kept Telegram settings'
    Check (-not (Test-PathExists (Join-Path $LA 'DingTalk\Cache\old.bin'))) 'Explicit E30 deleted DingTalk Cache'
    Check (-not (Test-PathExists (Join-Path $LA 'DingTalk\Code Cache\old.bin'))) 'Explicit E30 deleted DingTalk Code Cache'
    Check (-not (Test-PathExists (Join-Path $LA 'DingTalk\logs\old.log'))) 'Explicit E30 deleted old DingTalk log'
    Check (Test-PathExists (Join-Path $LA 'DingTalk\other\keep')) 'Explicit E30 kept other DingTalk data'
    Check (-not (Test-PathExists (Join-Path $LA 'CapCut\Apps\1.0.0\old.dll'))) 'Explicit E32 deleted old CapCut version'
    Check (Test-PathExists (Join-Path $LA 'CapCut\Apps\2.0.0\current.dll')) 'Explicit E32 kept current CapCut version'
    Check (-not (Test-PathExists (Join-Path $CC 'Log\old.log'))) 'Explicit E32 deleted old CapCut log'
    Check (Test-PathExists (Join-Path $CC 'Log\new.log')) 'Explicit E32 kept new CapCut log'
    Check (Test-PathExists (Join-Path $CC 'Projects\draft.json')) 'Explicit E32 kept CapCut Projects'
    Check (Test-PathExists (Join-Path $U 'Documents\Tencent Files\chat.db')) 'QQ chat record still untouched'
    Check (Test-PathExists (Join-Path $JY 'Projects\draft.json')) 'Jianying draft still untouched'
    Check (Test-PathExists (Join-Path $U 'Saved Games\SomeGame\save.dat')) 'Saved Games still untouched'

    # ===== 9. idempotent re-run =====
    $r = Invoke-Run @{ Profile = 'deep'; Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    Check ($r.Code -eq 0 -and $null -ne $r.Json) 'Idempotent deep dry-run exits 0'
    $idemPlanned = $r.Json.totals.PlannedBytes
    Check ($idemPlanned -lt 2MB) ('Idempotent deep dry-run has little left to clean (' + [math]::Round($idemPlanned/1MB,1) + ' MB)')

    # ===== 10. audit =====
    $r = Invoke-Run @{ Audit = $true; Json = $true; ReportDir = $REPORTS; LogDir = $LOGS }
    Check ($r.Code -eq 0 -and $null -ne $r.Json -and $r.Json.mode -eq 'audit') 'Audit returns audit JSON, exit 0'
    $audit = $r.Json
    Check ($audit.PSObject.Properties['host'] -eq $null -and $audit.PSObject.Properties['user'] -eq $null) 'Audit JSON has no host/user fields'
    Check ($audit.audit.topItems.Count -ge 2) 'Audit reports large directories'
    Check (@($audit.audit.topItems | Where-Object { $_.unknown -eq $true }).Count -ge 1) 'Audit flags at least one unknown directory'
    Check (Test-PathExists (Join-Path $CROOT 'UnknownBig\data.bin')) 'Audit did not delete unknown directory'
    Check (Test-PathExists (Join-Path $CROOT 'VendorRecovery\boot.wim')) 'Audit did not delete R guidance path'

    # ===== 11. static zero-subprocess / no-network scan =====
    $scanFiles = @((Join-Path $scriptRoot 'CacheSluice.ps1')) + @(Get-ChildItem (Join-Path $scriptRoot 'lib') -Filter *.ps1 | ForEach-Object { $_.FullName })
    $all = ($scanFiles | ForEach-Object { [System.IO.File]::ReadAllText($_) }) -join "`n"
    $forbidden = @('Start-Process', 'Add-Type', 'ProcessStartInfo', '[System.Diagnostics.Process]::Start', 'DISM.exe', 'cleanmgr.exe', 'powercfg.exe', 'vssadmin.exe', 'pnputil.exe', 'wevtutil.exe', 'nvidia-smi.exe', 'schtasks.exe', 'cmd.exe', 'powershell.exe')
    $hits = @()
    foreach ($f in $forbidden) { if ($all.IndexOf($f, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits += $f } }
    Check ($hits.Count -eq 0) ('No forbidden external-process primitives in scripts (hits: ' + ($hits -join ',') + ')')
    $csScanFiles = @('GuiHost.cs', 'Host.cs', 'ContentCnn.cs', 'NtfsCompression.cs') | ForEach-Object { Join-Path $scriptRoot ('build\' + $_) }
    $csAll = ($csScanFiles | ForEach-Object { [System.IO.File]::ReadAllText($_) }) -join "`n"
    $csForbidden = @('ProcessStartInfo', 'Process.Start(', 'Process]::Start', 'HttpClient', 'WebClient', 'WebRequest', 'System.Net.')
    $csHits = @()
    foreach ($f in $csForbidden) { if ($csAll.IndexOf($f, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $csHits += $f } }
    Check ($csHits.Count -eq 0) ('No forbidden external-process/network primitives in C# host files (hits: ' + ($csHits -join ',') + ')')

    # ===== 12. privacy scan: no local username / DSH runtime paths in repository text files =====
    $privExtSkip = @('.exe', '.png', '.ico', '.jpg', '.jpeg', '.gif', '.msix', '.zip', '.dll', '.pfx', '.wim', '.npz', '.npy', '.pyc', '.pyo')
    $privFiles = New-Object System.Collections.Generic.List[string]
    $repoRootFull = [System.IO.Path]::GetFullPath($scriptRoot)
    foreach ($f in @(Get-ChildItem -LiteralPath $repoRootFull -Recurse -File -Force)) {
        $rel = $f.FullName.Substring($repoRootFull.Length).TrimStart('\')
        $first = ($rel -split '\\')[0]
        if (@('.git', 'dist', 'reports', 'logs', 'tmp', 'TestResults') -contains $first) { continue }
        if ($rel -match '(^|\\)__pycache__(\\|$)') { continue }
        if ($rel -like 'build\CacheSluice*.ps1' -or $rel -eq 'build\AssemblyInfo.generated.cs') { continue }
        if ($privExtSkip -contains $f.Extension.ToLowerInvariant()) { continue }
        if ($f.Length -gt 2MB) { continue }
        [void]$privFiles.Add($f.FullName)
    }
    $privNeedles = @(
        ('C:\Users\' + ('cu' + 'iha')),
        ('.' + 'dsh' + '\'),
        ('dsh-' + 'runtimes'),
        ('cu' + 'iha')
    )
    $privHits = New-Object System.Collections.Generic.List[string]
    foreach ($pf in $privFiles) {
        $text = ''
        try { $text = [System.IO.File]::ReadAllText($pf) } catch { continue }
        foreach ($needle in $privNeedles) {
            if ($text.IndexOf($needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                [void]$privHits.Add(($pf.Substring($repoRootFull.Length).TrimStart('\') + ' :: ' + $needle))
                break
            }
        }
    }
    Check ($privFiles.Count -ge 25) ('Privacy scan covered repository text files (' + $privFiles.Count + ' files)')
    Check ($privHits.Count -eq 0) ('No personal username / DSH runtime paths in repository text files (hits: ' + ($privHits -join '; ') + ')')

    # ===== 13. version single source (version.json == runtime constants == manifest == README) =====
    $versionPath = Join-Path $scriptRoot 'version.json'
    Check (Test-Path -LiteralPath $versionPath) 'version.json exists at repository root'
    if (Test-Path -LiteralPath $versionPath) {
        $versionDoc = [System.IO.File]::ReadAllText($versionPath) | ConvertFrom-Json
        $ver = [string]$versionDoc.version
        $engineSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'lib\Engine.ps1'))
        $pathGuardSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'lib\PathGuard.ps1'))
        $guiHostSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\GuiHost.cs'))
        $manifestSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'msix\Package.appxmanifest'))
        $readmeSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'README.md'))
        Check ($ver -match '^\d+\.\d+\.\d+$') ('version.json is semver (' + $ver + ')')
        Check ($engineSrc.Contains("`$script:CacheSluiceToolVersion = '$ver'")) 'lib/Engine.ps1 version constant matches version.json'
        Check ($pathGuardSrc.Contains("`$script:CacheSluiceToolVersion = '$ver'")) 'lib/PathGuard.ps1 version constant matches version.json'
        Check ($guiHostSrc.Contains('private const string AppVersion = "' + $ver + '";')) 'build/GuiHost.cs AppVersion matches version.json'
        Check ($manifestSrc.Contains('Version="' + $ver + '.0"')) 'MSIX manifest Identity Version matches version.json'
        Check ($readmeSrc.Contains($ver)) ('README mentions current version ' + $ver)
        $guiExePath = Join-Path $scriptRoot 'CacheSluice.Gui.exe'
        if (Test-Path -LiteralPath $guiExePath) {
            $guiHash = (Get-FileHash -LiteralPath $guiExePath -Algorithm SHA256).Hash.ToLowerInvariant()
            Check ($readmeSrc.ToLowerInvariant().Contains($guiHash)) 'README GUI SHA-256 matches repository-root CacheSluice.Gui.exe'
            $guiVer = (Get-Item -LiteralPath $guiExePath).VersionInfo.ProductVersion
            Check ($guiVer -eq $ver) ('Root CacheSluice.Gui.exe ProductVersion matches version.json (' + $guiVer + ')')
        }
    }

    # ===== 14. test hooks require CACHESLUICE_TEST_HARNESS=1 =====
    $savedGate = @{}
    foreach ($n in @('CACHESLUICE_TEST_HARNESS', 'CACHESLUICE_IGNORE_REAL_PROCESSES', 'CACHESLUICE_FAKE_PROCESSES', 'CACHESLUICE_TEST_FIXED_DRIVES')) { $savedGate[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
    try {
        $env:CACHESLUICE_TEST_HARNESS = '0'
        $env:CACHESLUICE_IGNORE_REAL_PROCESSES = '1'
        $env:CACHESLUICE_FAKE_PROCESSES = 'harness-probe-proc'
        $env:CACHESLUICE_TEST_FIXED_DRIVES = 'Q,Z'
        Reset-CacheSluiceRuntimeCaches
        $prFake = Test-CacheSluiceProcessesRunning -Processes @('harness-probe-proc')
        Check (-not $prFake.Running) 'CACHESLUICE_FAKE_PROCESSES is ignored unless harness=1'
        $curProc = [System.Diagnostics.Process]::GetCurrentProcess().ProcessName
        $prReal = Test-CacheSluiceProcessesRunning -Processes @($curProc)
        Check ($prReal.Running) 'CACHESLUICE_IGNORE_REAL_PROCESSES is ignored unless harness=1'
        $gateRoots = @(Get-CacheSluiceFixedDriveRoots)
        Check (-not ($gateRoots -contains 'Q:\') -and -not ($gateRoots -contains 'Z:\')) 'CACHESLUICE_TEST_FIXED_DRIVES is ignored unless harness=1'
        Check ($gateRoots.Count -ge 1) 'Real fixed drives are still enumerated without harness'
    } finally {
        foreach ($n in $savedGate.Keys) { [Environment]::SetEnvironmentVariable($n, $savedGate[$n], 'Process') }
        Reset-CacheSluiceRuntimeCaches
    }

    # ===== 15. fresh per-item process snapshots =====
    $savedFakeFresh = $env:CACHESLUICE_FAKE_PROCESSES
    try {
        $env:CACHESLUICE_FAKE_PROCESSES = ''
        Reset-CacheSluiceProcessCache
        $prA = Test-CacheSluiceProcessesRunning -Processes @('fresh-probe-proc')
        $env:CACHESLUICE_FAKE_PROCESSES = 'fresh-probe-proc'
        $prCached = Test-CacheSluiceProcessesRunning -Processes @('fresh-probe-proc')
        $prFresh = Test-CacheSluiceProcessesRunning -Processes @('fresh-probe-proc') -Fresh
        Check ((-not $prA.Running) -and (-not $prCached.Running) -and $prFresh.Running) 'Per-item -Fresh process check sees apps started after the cached snapshot'
    } finally {
        $env:CACHESLUICE_FAKE_PROCESSES = $savedFakeFresh
        Reset-CacheSluiceRuntimeCaches
    }

} finally {
    foreach ($s in $script:LockStreams) { try { $s.Close() } catch { } }
    foreach ($j in $script:Junctions) {
        try { if ([System.IO.Directory]::Exists($j)) { [System.IO.Directory]::Delete($j, $false) } } catch { }
    }
    foreach ($ld in $script:LongDirs) {
        try { if ([System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $ld))) { [System.IO.Directory]::Delete((ConvertTo-CacheSluiceExtendedPath $ld), $true) } } catch { }
    }
    try {
        if ([System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $fixture))) {
            Clear-TestReadOnly -Root $fixture
            [System.IO.Directory]::Delete((ConvertTo-CacheSluiceExtendedPath $fixture), $true)
        }
    } catch { }
    foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($n, [string]$savedEnv[$n], 'Process') }
    }
    Reset-CacheSluiceRuntimeCaches
}

Write-Output ''
Write-Output ("RESULT: PASS=$($script:Pass) FAIL=$($script:Fail)")
if ($script:Fail -gt 0) {
    Write-Output 'Failures:'
    foreach ($f in $script:Failures) { Write-Output (" - " + $f) }
    exit 1
}
exit 0
