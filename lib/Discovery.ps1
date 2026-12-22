# CacheSluice - software/cache discovery.
# Pure in-process PowerShell/.NET; no external processes.
# HARD RULE: never scan a whole drive and never follow reparse points.
# Candidates are generated from explicit rules and bounded wildcard segments only.

Set-StrictMode -Version 2.0

$script:CacheSluiceAppRuleCache = @{}
$script:CacheSluiceSignerCache = @{}
$script:CacheSluiceAppRuleAllowedRoots = @('%LOCALAPPDATA%', '%APPDATA%', '%PROGRAMDATA%', '%FIXEDDRIVES%', '%STEAMLIBRARIES%')

function Test-CacheSluiceAppRuleRegex {
    param([string]$Text, [string]$Pattern)
    if ([string]::IsNullOrWhiteSpace($Text) -or [string]::IsNullOrWhiteSpace($Pattern)) { return $false }
    try { return [regex]::IsMatch($Text, $Pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase) } catch { return $false }
}

function Test-CacheSluiceAppRuleRegexList {
    param([string]$Text, $Patterns)
    foreach ($p in @($Patterns)) {
        if (Test-CacheSluiceAppRuleRegex -Text $Text -Pattern ([string]$p)) { return $true }
    }
    return $false
}

function Test-CacheSluiceAppRuleContainsList {
    param([string]$Text, $Values)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    foreach ($v in @($Values)) {
        $s = [string]$v
        if (-not [string]::IsNullOrWhiteSpace($s) -and $Text.IndexOf($s, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Get-CacheSluiceAppRuleDb {
    param([string]$RuleFile = '')
    if ([string]::IsNullOrWhiteSpace($RuleFile)) {
        $RuleFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'config\app-rules.json'
    }
    $full = [System.IO.Path]::GetFullPath($RuleFile)
    if ($script:CacheSluiceAppRuleCache.ContainsKey($full)) { return $script:CacheSluiceAppRuleCache[$full] }
    if (-not [System.IO.File]::Exists($full)) { throw "App rule database not found: $full" }
    $raw = [System.IO.File]::ReadAllText($full, [System.Text.Encoding]::UTF8)
    $db = $raw | ConvertFrom-Json
    $schemaVersion = [int]$db.schemaVersion
    if ($schemaVersion -notin @(1, 2)) { throw 'Unsupported app rule database schemaVersion' }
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
            if ($script:CacheSluiceAppRuleAllowedRoots -notcontains $root) { throw "Cache rule '$($r.id)' root is not allowlisted: $($r.root)" }
            $rel = [string]$r.path
            if ([System.IO.Path]::IsPathRooted($rel)) { throw "Cache rule '$($r.id)' path must be relative" }
            if ($rel.Contains('..') -or $rel.Contains(':') -or $rel.Contains('\\') -or $rel.StartsWith('\')) { throw "Cache rule '$($r.id)' path has forbidden syntax" }
            if ($rel.StartsWith('*') -or $rel.EndsWith('*')) { throw "Cache rule '$($r.id)' wildcard must not cover a whole path" }
            $ceiling = ([string]$r.ceiling).ToLowerInvariant()
            if ($ceiling -notin @('high', 'medium')) { throw "Cache rule '$($r.id)' ceiling must be high or medium" }
            $reviewed = [datetime]::MinValue; $expires = [datetime]::MinValue
            foreach ($exp in @('reviewedAt', 'expiresAt')) {
                if ([string]::IsNullOrWhiteSpace([string]$r.$exp)) { throw "Cache rule '$($r.id)' is missing $exp" }
                try { $dt = [datetime]::ParseExact([string]$r.$exp, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture) } catch { throw "Cache rule '$($r.id)' has invalid $exp" }
                if ($exp -eq 'reviewedAt') { $reviewed = $dt } else { $expires = $dt }
            }
            if ($expires -lt $reviewed) { throw "Cache rule '$($r.id)' expiresAt is before reviewedAt" }
            foreach ($marker in @($r.markers)) {
                if ([string]::IsNullOrWhiteSpace([string]$marker) -or ([string]$marker).Contains('..') -or ([string]$marker).Contains('\\')) { throw "Cache rule '$($r.id)' has invalid marker" }
            }
            foreach ($nv in @($r.never)) {
                $ns = [string]$nv
                if ([string]::IsNullOrWhiteSpace($ns)) { continue }
                if ($ns.Contains('..') -or $ns.Contains(':') -or $ns.StartsWith('\') -or $ns.StartsWith('/')) { throw "Cache rule '$($r.id)' has invalid never entry: $ns" }
            }
        }
    }
    $minEngine = [string]$db.minEngineVersion
    $curEngine = [string]$script:CacheSluiceToolVersion
    if (-not [string]::IsNullOrWhiteSpace($minEngine)) {
        $mv = $null; $cv = $null
        if ([version]::TryParse(($minEngine -replace '^v', ''), [ref]$mv) -and [version]::TryParse(($curEngine -replace '^v', ''), [ref]$cv)) {
            if ($mv -gt $cv) { throw "App rule database requires engine $minEngine or newer (current $curEngine)" }
        }
    }
    $result = [pscustomobject]@{
        SchemaVersion = $schemaVersion
        DbVersion = [string]$db.dbVersion
        PublishedAt = [string]$db.publishedAt
        MinEngineVersion = $minEngine
        Apps = $apps
        RuleFile = $full
    }
    $script:CacheSluiceAppRuleCache[$full] = $result
    return $result
}

function Get-CacheSluiceAppRuleExeNames {
    param($Db)
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($app in @($Db.Apps)) {
        foreach ($n in @($app.match.exeNames)) { if (-not [string]::IsNullOrWhiteSpace([string]$n)) { [void]$names.Add([string]$n) } }
    }
    return @($names)
}

function Get-CacheSluiceAppRuleAppxPrefixes {
    param($Db)
    $names = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($app in @($Db.Apps)) {
        foreach ($n in @($app.match.appxPrefixes)) { if (-not [string]::IsNullOrWhiteSpace([string]$n)) { [void]$names.Add([string]$n) } }
    }
    return @($names)
}

function Get-CacheSluiceExeSigner {
    param([string]$ExePath)
    if ([string]::IsNullOrWhiteSpace($ExePath)) { return '' }
    $key = $ExePath.ToLowerInvariant()
    if ($script:CacheSluiceSignerCache.ContainsKey($key)) { return [string]$script:CacheSluiceSignerCache[$key] }
    $subject = ''
    try {
        if ([System.IO.File]::Exists($ExePath)) {
            $sig = Get-AuthenticodeSignature -LiteralPath $ExePath -ErrorAction Stop
            if ($null -ne $sig -and $sig.Status.ToString() -eq 'Valid' -and $null -ne $sig.SignerCertificate) {
                $subject = [string]$sig.SignerCertificate.Subject
            }
        }
    } catch { $subject = '' }
    $script:CacheSluiceSignerCache[$key] = $subject
    return $subject
}

function ConvertTo-CacheSluiceExePathFromDisplayIcon {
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
    try { return (ConvertTo-CacheSluiceNormalPath $s) } catch { return $s }
}

function Get-CacheSluiceRegistryAppInventory {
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
            $name = [string](Get-CacheSluiceProp -Obj $p -Name 'DisplayName' -Default '')
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            $pub = [string](Get-CacheSluiceProp -Obj $p -Name 'Publisher' -Default '')
            $ver = [string](Get-CacheSluiceProp -Obj $p -Name 'DisplayVersion' -Default '')
            $icon = [string](Get-CacheSluiceProp -Obj $p -Name 'DisplayIcon' -Default '')
            $install = [string](Get-CacheSluiceProp -Obj $p -Name 'InstallLocation' -Default '')
            $exe = ConvertTo-CacheSluiceExePathFromDisplayIcon -DisplayIcon $icon
            if ([string]::IsNullOrWhiteSpace($exe) -and -not [string]::IsNullOrWhiteSpace($install)) {
                # Do not search install directories. Only a rule-known executable name at the install root is checked.
                foreach ($known in $KnownExeNames) {
                    $cand = Join-Path $install ([string]$known)
                    try { if ([System.IO.File]::Exists($cand)) { $exe = ConvertTo-CacheSluiceNormalPath $cand; break } } catch { }
                }
            }
            $exeName = ''
            if (-not [string]::IsNullOrWhiteSpace($exe)) { try { $exeName = [System.IO.Path]::GetFileName($exe) } catch { $exeName = '' } }
            $signer = ''
            if (-not [string]::IsNullOrWhiteSpace($exeName) -and ($KnownExeNames -contains $exeName)) { $signer = Get-CacheSluiceExeSigner -ExePath $exe }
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

function Get-CacheSluiceShortcutAppInventory {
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
                if ($KnownExeNames -contains $exeName) { $signer = Get-CacheSluiceExeSigner -ExePath $target }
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

function Get-CacheSluiceAppxInventory {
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

function Get-CacheSluiceInstalledApps {
    param(
        [string]$RuleFile = '',
        [switch]$SkipRegistry,
        [switch]$SkipShortcuts,
        [switch]$SkipAppx
    )
    $db = Get-CacheSluiceAppRuleDb -RuleFile $RuleFile
    $knownExe = Get-CacheSluiceAppRuleExeNames -Db $db
    $all = New-Object System.Collections.Generic.List[object]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if (-not $SkipRegistry) {
        foreach ($a in @(Get-CacheSluiceRegistryAppInventory -KnownExeNames $knownExe)) {
            $k = 'r|' + $a.Name.ToLowerInvariant() + '|' + $a.Publisher.ToLowerInvariant() + '|' + $a.ExePath.ToLowerInvariant()
            if ($seen.Add($k)) { [void]$all.Add($a) }
        }
    }
    if (-not $SkipShortcuts) {
        foreach ($a in @(Get-CacheSluiceShortcutAppInventory -KnownExeNames $knownExe)) {
            $k = 's|' + $a.ExePath.ToLowerInvariant()
            if ($seen.Add($k)) { [void]$all.Add($a) }
        }
    }
    if (-not $SkipAppx) {
        foreach ($a in @(Get-CacheSluiceAppxInventory)) {
            $k = 'x|' + $a.Name.ToLowerInvariant()
            if ($seen.Add($k)) { [void]$all.Add($a) }
        }
    }
    return $all.ToArray()
}

function Get-CacheSluiceAppMatch {
    param($App, $Rule)
    $strong = New-Object System.Collections.Generic.List[string]
    $weak = New-Object System.Collections.Generic.List[string]
    $m = $Rule.match
    $exeName = ''
    if (-not [string]::IsNullOrWhiteSpace([string]$App.ExePath)) { try { $exeName = [System.IO.Path]::GetFileName([string]$App.ExePath) } catch { $exeName = '' } }
    $exeList = @($m.exeNames)
    if (-not [string]::IsNullOrWhiteSpace($exeName) -and ($exeList -contains $exeName)) {
        $signers = @($m.signers)
        if ($signers.Count -eq 0 -or (Test-CacheSluiceAppRuleContainsList -Text ([string]$App.Signer) -Values $signers)) {
            [void]$strong.Add('exe')
        } else {
            [void]$weak.Add('exe-name')
        }
    }
    if ([string]$App.Source -eq 'registry') {
        $names = @($m.registryNames)
        $pubs = @($m.registryPublishers)
        $nameOk = ($names.Count -eq 0) -or (Test-CacheSluiceAppRuleRegexList -Text ([string]$App.Name) -Patterns $names)
        $pubOk = ($pubs.Count -eq 0) -or (Test-CacheSluiceAppRuleRegexList -Text ([string]$App.Publisher) -Patterns $pubs)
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
            if (Test-CacheSluiceAppRuleContainsList -Text $idText -Values $prefixes) { [void]$strong.Add('appx') }
        }
    }
    $kind = 'none'
    if ($strong.Count -gt 0) { $kind = 'strong' } elseif ($weak.Count -gt 0) { $kind = 'weak' }
    # Weak matching may also come from the rule's weak section (name keyword or exe name only).
    if ($kind -eq 'none') {
        $w = $Rule.weak
        if ($null -ne $w) {
            if (Test-CacheSluiceAppRuleContainsList -Text ([string]$App.Name) -Values @($w.nameKeywords)) { [void]$weak.Add('name') }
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

function Get-CacheSluiceAppFamilyMatch {
    param($Db, $Inventory)
    $result = @{}
    foreach ($app in @($Db.Apps)) {
        $strongApps = New-Object System.Collections.Generic.List[object]
        $weakApps = New-Object System.Collections.Generic.List[object]
        foreach ($inv in @($Inventory)) {
            $m = Get-CacheSluiceAppMatch -App $inv -Rule $app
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

function Get-CacheSluiceMatchingDirs {
    param(
        [string]$Root,
        [string]$Pattern,
        [int]$MaxDirs = 64
    )
    $rootFull = Expand-CacheSluiceRulePath -Path $Root
    if (-not [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $rootFull))) { return @() }
    $segments = @($Pattern -split '\\' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($segments.Count -eq 0) { return @() }
    $current = New-Object System.Collections.Generic.List[string]
    [void]$current.Add($rootFull)
    foreach ($seg in $segments) {
        $next = New-Object System.Collections.Generic.List[string]
        foreach ($baseDir in $current) {
            if ($seg.Contains('*')) {
                try {
                    $ext = ConvertTo-CacheSluiceExtendedPath $baseDir
                    foreach ($d in [System.IO.Directory]::EnumerateDirectories($ext)) {
                        $name = [System.IO.Path]::GetFileName($d)
                        if ([string]::IsNullOrWhiteSpace($name)) { continue }
                        if ($name -notlike $seg) { continue }
                        try {
                            $attr = [System.IO.File]::GetAttributes($d)
                            if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                        } catch { continue }
                        $full = ConvertFrom-CacheSluiceExtendedPath $d
                        [void]$next.Add((ConvertTo-CacheSluiceNormalPath $full))
                        if ($next.Count -ge $MaxDirs) { break }
                    }
                } catch { }
            } else {
                $cand = Join-Path $baseDir $seg
                try {
                    if ([System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $cand))) {
                        $attr = [System.IO.File]::GetAttributes((ConvertTo-CacheSluiceExtendedPath $cand))
                        if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
                            [void]$next.Add((ConvertTo-CacheSluiceNormalPath $cand))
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

function Test-CacheSluiceMarkerPresent {
    param([string]$Dir, $Markers)
    $list = @($Markers | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($list.Count -eq 0) { return $true }
    foreach ($marker in $list) {
        $m = [string]$marker
        try {
            $cand = Join-Path $Dir $m
            if ([System.IO.File]::Exists((ConvertTo-CacheSluiceExtendedPath $cand)) -or [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $cand))) { return $true }
            if ($m.Contains('\') -or $m.Contains('/')) { continue }
            $subs = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath $Dir)))
            $n1 = 0
            foreach ($sub in $subs) {
                if ($n1 -ge 24) { break }
                $n1++
                try {
                    $attr = [System.IO.File]::GetAttributes($sub)
                    if (($attr -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $subNorm = ConvertTo-CacheSluiceNormalPath (ConvertFrom-CacheSluiceExtendedPath $sub)
                    $nested = Join-Path $subNorm $m
                    if ([System.IO.File]::Exists((ConvertTo-CacheSluiceExtendedPath $nested)) -or [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $nested))) { return $true }
                    $sub2s = @([System.IO.Directory]::EnumerateDirectories($sub))
                    $n2 = 0
                    foreach ($s2 in $sub2s) {
                        if ($n2 -ge 16) { break }
                        $n2++
                        try {
                            $a2 = [System.IO.File]::GetAttributes($s2)
                            if (($a2 -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                            $s2Norm = ConvertTo-CacheSluiceNormalPath (ConvertFrom-CacheSluiceExtendedPath $s2)
                            $nested2 = Join-Path $s2Norm $m
                            if ([System.IO.File]::Exists((ConvertTo-CacheSluiceExtendedPath $nested2)) -or [System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $nested2))) { return $true }
                        } catch { }
                    }
                } catch { }
            }
        } catch { }
    }
    return $false
}

function Get-CacheSluiceCandidateKey {
    param([string]$AppId, [string]$RuleId, [string]$Path, [bool]$ContentAware = $false)
    $text = $AppId + '|' + $RuleId + '|' + $Path.ToLowerInvariant()
    # A key from a content-analysis-enabled scan is intentionally distinct from
    # a plain scan key: a stale key cannot be used without proving (via the
    # selection's enableContent flag or -EnableContentAnalysis) that content
    # analysis was enabled, so a content-vetoed candidate cannot be deleted or
    # compressed through a stale-key bypass.
    if ($ContentAware) { $text += '|content-analysis' }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-CacheSluiceGenericCacheCandidates {
    param(
        [hashtable]$ExistingPaths = @{},
        [int]$MaxCandidates = 60,
        [int]$MaxDepth = 3,
        [int]$TimeBudgetMs = 2000,
        [bool]$ContentAware = $false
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
            $r = Expand-CacheSluiceRulePath -Path ([string]$rd.Root)
            if ([System.IO.Directory]::Exists((ConvertTo-CacheSluiceExtendedPath $r))) { $queue.Enqueue([pscustomobject]@{ Path = $r; Depth = 0; Root = $r; Skip = @($rd.Skip) }) }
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
        try { $children = @([System.IO.Directory]::EnumerateDirectories((ConvertTo-CacheSluiceExtendedPath ([string]$cur.Path)))) } catch { continue }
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
            $full = ConvertTo-CacheSluiceNormalPath (ConvertFrom-CacheSluiceExtendedPath $child)
            $nextDepth = [int]$cur.Depth + 1
            if ($cacheNames.Contains($name)) {
                $lower = $full.ToLowerInvariant()
                if ($ExistingPaths.ContainsKey($lower) -or $seenNew.Contains($lower)) { continue }
                $allowed = Test-CacheSluicePathAllowed -Path $full -Root ([string]$cur.Root)
                if (-not $allowed.Ok) { continue }
                $meta = $null
                try { $meta = Get-CacheSluiceTreeMeta -Path $full } catch { continue }
                if ($null -eq $meta -or $meta.Files -le 0) { continue }
                $parentName = ''
                try { $parentName = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($full)) } catch { $parentName = '' }
                if ([string]::IsNullOrWhiteSpace($parentName)) { $parentName = $name }
                $appId = 'generic-' + $parentName.ToLowerInvariant()
                [void]$out.Add([pscustomobject]@{
                    Key = Get-CacheSluiceCandidateKey -AppId $appId -RuleId 'generic' -Path $full -ContentAware $ContentAware
                    AppId = $appId
                    AppName = $parentName + '（通用匹配）'
                    Category = 'generic'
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
function Get-CacheSluiceSteamLibraryRoots {
    $override = $env:CACHESLUICE_TEST_STEAM_LIBRARIES
    if ($env:CACHESLUICE_TEST_HARNESS -eq '1' -and -not [string]::IsNullOrWhiteSpace($override)) {
        $roots = @()
        foreach ($raw in ($override -split ';')) {
            if ([string]::IsNullOrWhiteSpace($raw)) { continue }
            try { $p = ConvertTo-CacheSluiceNormalPath $raw } catch { continue }
            if ((Test-CacheSluiceAllowedDrive -Path $p) -and -not ($roots -contains $p)) { $roots += $p }
        }
        return @($roots)
    }
    $steamPath = $null
    foreach ($k in @('HKCU:\SOFTWARE\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $p = Get-ItemProperty -LiteralPath $k -ErrorAction Stop
            $cand = $null
            if ($null -ne (Get-CacheSluiceProp $p 'SteamPath' $null)) { $cand = $p.SteamPath }
            if ([string]::IsNullOrWhiteSpace($cand) -and $null -ne (Get-CacheSluiceProp $p 'InstallPath' $null)) { $cand = $p.InstallPath }
            if (-not [string]::IsNullOrWhiteSpace($cand)) { $steamPath = ConvertTo-CacheSluiceNormalPath ([string]$cand); break }
        } catch { }
    }
    if ([string]::IsNullOrWhiteSpace($steamPath)) { return @() }
    $libs = @($steamPath)
    foreach ($vdf in @((Join-Path $steamPath 'steamapps\libraryfolders.vdf'), (Join-Path $steamPath 'config\libraryfolders.vdf'))) {
        if (-not (Test-CacheSluiceFileExists $vdf)) { continue }
        try {
            $text = [System.IO.File]::ReadAllText((ConvertTo-CacheSluiceExtendedPath $vdf))
            foreach ($m in [regex]::Matches($text, '"path"\s+"([^"]+)"')) {
                $lib = $m.Groups[1].Value.Replace('\\', '\')
                try { $lib = ConvertTo-CacheSluiceNormalPath $lib } catch { continue }
                if ((Test-CacheSluiceAllowedDrive -Path $lib) -and -not ($libs -contains $lib)) { $libs += $lib }
            }
        } catch { }
    }
    $outRoots = @()
    foreach ($l in $libs) {
        if ([string]::IsNullOrWhiteSpace($l)) { continue }
        if (Test-CacheSluiceAllowedDrive -Path $l) { $outRoots += $l }
    }
    return @($outRoots | Select-Object -Unique)
}

function Get-CacheSluiceCacheScan {
    param(
        [string]$RuleFile = '',
        [object[]]$Inventory = $null,
        [datetime]$Now = (Get-Date),
        [switch]$SkipRegistry,
        [switch]$SkipShortcuts,
        [switch]$SkipAppx,
        [switch]$SkipGeneric,
        [int]$MaxCandidates = 400,
        [switch]$EnableContentAnalysis,
        [string]$ContentModelFile = ''
    )
    Reset-CacheSluiceProcessCache
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $db = Get-CacheSluiceAppRuleDb -RuleFile $RuleFile
    $inv = @($Inventory)
    if ($null -eq $Inventory) {
        $inv = @(Get-CacheSluiceInstalledApps -RuleFile $RuleFile -SkipRegistry:$SkipRegistry -SkipShortcuts:$SkipShortcuts -SkipAppx:$SkipAppx)
    }
    $family = Get-CacheSluiceAppFamilyMatch -Db $db -Inventory $inv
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
            $runningCache[$appId] = Test-CacheSluiceProcessesRunning -Processes $procNames
        }
        $proc = $runningCache[$appId]
        foreach ($r in @($app.cacheRules)) {
            $rootSpecs = @()
            if ([string]$r.root -ieq '%FIXEDDRIVES%') { $rootSpecs = @(Get-CacheSluiceFixedDriveRoots) }
            elseif ([string]$r.root -ieq '%STEAMLIBRARIES%') { $rootSpecs = @(Get-CacheSluiceSteamLibraryRoots) }
            else { $rootSpecs = @([string]$r.root) }
            foreach ($rootSpec in $rootSpecs) {
            $rootFull = ''
            $rootIsDrive = ($rootSpec -match '^[A-Za-z]:\\$')
            $rootIsAbs = ($rootSpec -match '^[A-Za-z]:\\')
            try {
                if ($rootIsDrive) { $rootFull = $rootSpec.ToUpperInvariant() }
                elseif ($rootIsAbs) { $rootFull = ConvertTo-CacheSluiceNormalPath $rootSpec }
                else { $rootFull = Expand-CacheSluiceRulePath -Path $rootSpec }
            } catch { continue }
            $scanRoot = if ($rootIsDrive -or $rootIsAbs) { $rootSpec } else { [string]$r.root }
            $dirs = @(Get-CacheSluiceMatchingDirs -Root $scanRoot -Pattern ([string]$r.path))
            foreach ($dir in $dirs) {
                if ($candidates.Count -ge $MaxCandidates) { $truncated = $true; break }
                $allowed = Test-CacheSluicePathAllowed -Path $dir -Root $rootFull
                if (-not $allowed.Ok) { continue }
                $lower = $dir.ToLowerInvariant()
                if ($seenPaths.ContainsKey($lower)) { continue }
                $meta = $null
                try { $meta = Get-CacheSluiceTreeMeta -Path $dir } catch { continue }
                if ($null -eq $meta -or $meta.Files -le 0) { continue }
                $expired = $true
                try {
                    $expDate = [datetime]::ParseExact([string]$r.expiresAt, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
                    $expired = ($expDate.Date -lt $Now.Date)
                } catch { $expired = $true }
                $markerOk = Test-CacheSluiceMarkerPresent -Dir $dir -Markers $r.markers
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
                    Key = Get-CacheSluiceCandidateKey -AppId $appId -RuleId ([string]$r.id) -Path $dir -ContentAware ([bool]$EnableContentAnalysis)
                    AppId = $appId
                    AppName = $appName
                    Category = [string](Get-CacheSluiceProp $app 'category' 'app')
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
        if ($truncated) { break }
    }
    if (-not $SkipGeneric -and -not $truncated) {
        foreach ($gc in @(Get-CacheSluiceGenericCacheCandidates -ExistingPaths $seenPaths -MaxCandidates 60 -ContentAware ([bool]$EnableContentAnalysis))) {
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
            $m = Get-CacheSluiceAppMatch -App $invApp -Rule $app
            if ($m.Kind -ne 'none') { $any = $true; break }
        }
        if ($any) { $invMatched++ } else { $ignoredLow++ }
    }
    $sw.Stop()
    # Advisory lightweight classifier: never changes Tier/Deletable/path guards.
    $modelFile = Join-Path (Split-Path -Parent ([string]$db.RuleFile)) 'cache-classifier.json'
    $hasClassifier = [bool](Get-Command Get-CacheSluiceClassifierAdvice -ErrorAction SilentlyContinue)
    foreach ($cand in $candidates) {
        $adv = $null
        if ($hasClassifier -and (Test-Path -LiteralPath $modelFile)) {
            try {
                $adv = Get-CacheSluiceClassifierAdvice -Path ([string]$cand.Path) -Label ([string]$cand.Label) -AppName ([string]$cand.AppName) `
                    -Tier ([string]$cand.Tier) -Running ([bool]$cand.Running) -Expired ([bool]$cand.Expired) `
                    -Reason ([string]$cand.Reason) -Never ([string[]]@($cand.Never)) -ModelFile $modelFile
            } catch { $adv = $null }
        }
        $cand | Add-Member -NotePropertyName AiScore -NotePropertyValue $(if ($null -ne $adv -and $null -ne $adv.AiScore) { [double]$adv.AiScore } else { [double]0 }) -Force
        $cand | Add-Member -NotePropertyName AiHint -NotePropertyValue $(if ($null -ne $adv) { [string]$adv.AiHint } else { '' }) -Force
        $cand | Add-Member -NotePropertyName AiReason -NotePropertyValue $(if ($null -ne $adv) { [string]$adv.AiReason } else { '' }) -Force
        $cand | Add-Member -NotePropertyName AiModel -NotePropertyValue $(if ($null -ne $adv -and $null -ne $adv.PSObject.Properties['AiModel']) { [string]$adv.AiModel } else { '' }) -Force
    }
    # Experimental (Beta, opt-in) KB content evidence: advisory only, can only veto/downgrade.
    # It never upgrades a non-deletable candidate and never bypasses PathGuard/never/running guards.
    $contentModel = $ContentModelFile
    if ([string]::IsNullOrWhiteSpace($contentModel)) {
        try { $contentModel = Join-Path (Split-Path -Parent ([string]$db.RuleFile)) 'cache-content-cnn.json' } catch { $contentModel = '' }
    }
    $hasContent = ([bool]$EnableContentAnalysis) -and [bool](Get-Command Get-CacheSluiceContentAdvice -ErrorAction SilentlyContinue)
    foreach ($cand in $candidates) {
        $cadv = $null
        if ($hasContent) {
            try { $cadv = Get-CacheSluiceContentAdvice -Path ([string]$cand.Path) -ModelFile $contentModel } catch { $cadv = $null }
        }
        $cAvailable = ($null -ne $cadv) -and [bool](Get-CacheSluiceProp $cadv 'Available' $false)
        $cClass = ''; $cSafety = ''; $cHint = ''; $cScore = [double]0; $cReason = ''; $cVersion = ''; $cFiles = 0; $cVeto = $false
        if ($cAvailable) {
            $cClass = [string](Get-CacheSluiceProp $cadv 'ContentClass' '')
            $cSafety = [string](Get-CacheSluiceProp $cadv 'ContentSafety' '')
            $cHint = [string](Get-CacheSluiceProp $cadv 'ContentHint' '')
            $cScore = [double](Get-CacheSluiceProp $cadv 'ContentScore' 0)
            $cReason = [string](Get-CacheSluiceProp $cadv 'ContentReason' '')
            $cVersion = [string](Get-CacheSluiceProp $cadv 'ContentModelVersion' '')
            $cFiles = [int](Get-CacheSluiceProp $cadv 'ContentFilesAnalyzed' 0)
            if ($cSafety -eq 'block') {
                # Veto-only downgrade: never upgrades, only removes auto-deletability.
                $cVeto = $true
                if ($hasContent) {
                    if ([string]$cand.Tier -eq 'high') {
                        $cand.Tier = 'medium'
                        # Keep scan statistics consistent with the vetoed row state.
                        $highCount--
                        $highBytes -= [int64]$cand.SizeBytes
                        $mediumCount++
                        $mediumBytes += [int64]$cand.SizeBytes
                    }
                    $cand.Deletable = $false
                    $oldReason = [string]$cand.Reason
                    $extra = '实验性内容识别（Beta）：疑似用户数据，已否决自动可清理状态'
                    if ([string]::IsNullOrWhiteSpace($oldReason)) { $cand.Reason = $extra }
                    elseif ($oldReason.IndexOf('实验性内容识别', [System.StringComparison]::Ordinal) -lt 0) { $cand.Reason = $oldReason.TrimEnd('；') + '；' + $extra }
                }
            }
        } else {
            if ($hasContent) {
                $cReason = if ($null -ne $cadv -and [string](Get-CacheSluiceProp $cadv 'ContentReason' '')) { [string](Get-CacheSluiceProp $cadv 'ContentReason' '') } else { '内容识别不可用（中性降级）' }
            } elseif ([bool]$EnableContentAnalysis) {
                $cReason = '内容识别不可用（中性降级）'
            }
        }
        $cand | Add-Member -NotePropertyName ContentClass -NotePropertyValue $cClass -Force
        $cand | Add-Member -NotePropertyName ContentSafety -NotePropertyValue $cSafety -Force
        $cand | Add-Member -NotePropertyName ContentHint -NotePropertyValue $cHint -Force
        $cand | Add-Member -NotePropertyName ContentScore -NotePropertyValue ([double]$cScore) -Force
        $cand | Add-Member -NotePropertyName ContentReason -NotePropertyValue $cReason -Force
        $cand | Add-Member -NotePropertyName ContentModelVersion -NotePropertyValue $cVersion -Force
        $cand | Add-Member -NotePropertyName ContentFilesAnalyzed -NotePropertyValue ([int]$cFiles) -Force
        $cand | Add-Member -NotePropertyName ContentVeto -NotePropertyValue ([bool]$cVeto) -Force
    }
    $dbInfo = [pscustomobject]@{
        Version = [string]$db.DbVersion
        PublishedAt = [string]$db.PublishedAt
        SchemaVersion = [int]$db.SchemaVersion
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

function Invoke-CacheSluiceCacheDelete {
    param(
        [string]$RuleFile = '',
        [string[]]$Keys = @(),
        [string]$SelectionFile = '',
        [object[]]$Inventory = $null,
        [datetime]$Now = (Get-Date),
        [switch]$Apply,
        [switch]$EnableContentAnalysis,
        [string]$ContentModelFile = '',
        [scriptblock]$BeforeItemAction = $null
    )
    $contentEnabled = [bool]$EnableContentAnalysis
    if (-not [string]::IsNullOrWhiteSpace($SelectionFile)) {
        $raw = [System.IO.File]::ReadAllText($SelectionFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($raw -isnot [array] -and $null -ne $raw.PSObject.Properties['enableContent'] -and [bool]$raw.enableContent) { $contentEnabled = $true }
        if ($null -ne $raw.keys) { $Keys = @($raw.keys | ForEach-Object { [string]$_ }) }
        elseif ($raw -is [array]) { $Keys = @($raw | ForEach-Object { [string]$_ }) }
    }
    $keys = @($Keys | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
    if ($keys.Count -eq 0) { return [pscustomobject]@{ Ok = $true; Applied = [bool]$Apply; Selected = 0; Items = @(); DeletedFiles = 0; DeletedBytes = [int64]0; SkippedFiles = 0; Errors = 0; Notes = @() } }
    Reset-CacheSluiceProcessCache
    $scan = Get-CacheSluiceCacheScan -RuleFile $RuleFile -Inventory $Inventory -Now $Now -EnableContentAnalysis:$contentEnabled -ContentModelFile $ContentModelFile
    $byKey = @{}
    foreach ($it in @($scan.Items)) { $byKey[[string]$it.Key] = $it }
    $script:CacheSluiceEvents = New-Object System.Collections.Generic.List[string]
    $script:CacheSluiceManifestRows = New-Object System.Collections.Generic.List[object]
    $script:CacheSluiceManifestEnabled = $false
    $outItems = New-Object System.Collections.Generic.List[object]
    $totalDeletedFiles = 0; $totalDeletedBytes = [int64]0; $totalSkipped = 0; $totalErrors = 0
    $notes = New-Object System.Collections.Generic.List[string]
    foreach ($key in $keys) {
        if (-not $byKey.ContainsKey($key)) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-not-found'; Message = '当前扫描中未找到该候选（可能已被删除或环境变化，或内容分析状态不一致）'; DeletedFiles = 0; DeletedBytes = [int64]0 })
            continue
        }
        $cand = $byKey[$key]
        if ($null -ne $BeforeItemAction) { try { & $BeforeItemAction $key $cand } catch { } }
        if ([bool](Get-CacheSluiceProp $cand 'ContentVeto' $false)) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-content-veto'; Message = ('实验性内容识别（Beta）已否决该项：' + [string]$cand.Reason); DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        if (-not $cand.Deletable) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-not-deletable'; Message = [string]$cand.Reason; DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        # Re-check running state for this specific candidate right before any destructive work
        # (the scan snapshot may be stale after a long selection loop).
        if ($Apply) {
            $procs = @()
            if ($null -ne $cand.PSObject.Properties['ProcessNames']) { $procs = @($cand.ProcessNames) }
            $pr = Test-CacheSluiceProcessesRunning -Processes ([string[]]$procs) -Fresh
            if ($pr.Running) {
                [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-running'; Message = ('应用运行中（' + (@($pr.Matches) -join ', ') + '），关闭后重试'); DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
                continue
            }
        }
        $allowed = Test-CacheSluicePathAllowed -Path ([string]$cand.Path) -Root ([string]$cand.Root)
        if (-not $allowed.Ok) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'skipped-unsafe'; Message = [string]$allowed.Reason; DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        if (-not $Apply) {
            [void]$outItems.Add([pscustomobject]@{ Key = $key; Status = 'planned'; Message = ''; DeletedFiles = 0; DeletedBytes = [int64]0; Path = [string]$cand.Path })
            continue
        }
        $stats = New-CacheSluiceStats
        try {
            Invoke-CacheSluiceDirContents -Dir ([string]$cand.Path) -Root ([string]$cand.Path) -Apply $true -Cutoff (Get-Date) -MinAge 0 -ExcludeNames ([string[]]@($cand.Never)) -Stats $stats -RuleId ([string]$cand.RuleId)
        } catch {
            $stats['Errors'] = [int64]$stats['Errors'] + 1
            Add-CacheSluiceNote -Stats $stats -Message ('删除失败: ' + [string]$cand.Path + ' (' + $_.Exception.Message + ')')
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
