# CacheSluice experimental KB content-CNN tests - isolated synthetic fixtures under TEMP.
# Uses the real committed model config/cache-content-cnn.json and real C# in-process
# inference (build/ContentCnn.cs); never reads real user caches or uses the network.
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\Run-ContentCnnTests.ps1

$ErrorActionPreference = 'Stop'
$scriptRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $scriptRoot 'lib\PathGuard.ps1')
. (Join-Path $scriptRoot 'lib\Classifier.ps1')
. (Join-Path $scriptRoot 'lib\ContentClassifier.ps1')
. (Join-Path $scriptRoot 'lib\Compression.ps1')
. (Join-Path $scriptRoot 'lib\Handlers.ps1')
. (Join-Path $scriptRoot 'lib\Discovery.ps1')

if (-not ('CacheSluice.ContentCnn' -as [type])) {
    Add-Type -Path (Join-Path $scriptRoot 'build\ContentCnn.cs')
}
if (-not ('CacheSluice.NtfsCompression' -as [type])) {
    Add-Type -Path (Join-Path $scriptRoot 'build\NtfsCompression.cs')
}
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:Pass = 0
$script:Fail = 0
$script:Skipped = 0
$script:Failures = New-Object System.Collections.Generic.List[string]

function Check {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Pass++; Write-Output ("PASS  " + $Message) }
    else { $script:Fail++; [void]$script:Failures.Add($Message); Write-Output ("FAIL  " + $Message) }
}
function Skip {
    param([string]$Message)
    $script:Skipped++
    Write-Output ("SKIP  " + $Message)
}
function Info {
    param([string]$Message)
    Write-Output ("INFO  " + $Message)
}
function Ensure-Dir { param([string]$Path) [void][System.IO.Directory]::CreateDirectory($Path) }
function Write-Bytes {
    param([string]$Path, [byte[]]$Bytes)
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($dir) { Ensure-Dir $dir }
    [System.IO.File]::WriteAllBytes($Path, $Bytes)
}
function Get-Hash { param([string]$Path) return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

$script:Ascii = [System.Text.Encoding]::ASCII
function Bytes-Ascii { param([string]$Text) return $script:Ascii.GetBytes($Text) }
function Bytes-Cat {
    param([object[]]$Parts)
    $ms = New-Object System.IO.MemoryStream
    foreach ($p in $Parts) {
        if ($null -eq $p) { continue }
        if ($p -is [string]) { $b = $script:Ascii.GetBytes($p) }
        elseif ($p -is [byte[]]) { $b = $p }
        elseif ($p -is [byte]) { $b = [byte[]]@($p) }
        else { $b = [byte[]]$p }
        $ms.Write($b, 0, $b.Length)
    }
    return $ms.ToArray()
}
function Bytes-U32 {
    param([uint32]$Value)
    return [System.BitConverter]::GetBytes($Value)
}
function Bytes-Repeat {
    param([string]$Text, [int]$Count)
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $Count; $i++) { [void]$sb.Append($Text) }
    return (Bytes-Ascii $sb.ToString())
}
function Bytes-Det {
    param([int]$Length, [int]$Seed = 12345)
    $b = New-Object byte[] $Length
    $rng = New-Object System.Random($Seed)
    $rng.NextBytes($b)
    return $b
}
function Bytes-PadTo {
    param([byte[]]$Bytes, [int]$Length, [byte]$Fill = 0)
    if ($Bytes.Length -ge $Length) { return $Bytes }
    $out = New-Object byte[] $Length
    [System.Array]::Copy($Bytes, $out, $Bytes.Length)
    for ($i = $Bytes.Length; $i -lt $Length; $i++) { $out[$i] = $Fill }
    return $out
}
function Bytes-PadRandom {
    param([byte[]]$Bytes, [int]$Length, [int]$Seed = 1234)
    if ($Bytes.Length -ge $Length) { return $Bytes }
    $tail = Bytes-Det -Length ($Length - $Bytes.Length) -Seed $Seed
    return (Bytes-Cat @($Bytes, $tail))
}
function Bytes-RepeatTo {
    param([byte[]]$Core, [int]$Minimum)
    if ($Core.Length -ge $Minimum) { return $Core }
    $parts = New-Object System.Collections.Generic.List[object]
    $total = 0
    while ($total -lt $Minimum) {
        [void]$parts.Add($Core)
        $total += $Core.Length
    }
    return (Bytes-Cat $parts.ToArray())
}

# ---------- fixture content builders (synthetic, deterministic) ----------
function New-SqliteHeader {
    return Bytes-Cat @(
        (Bytes-Ascii "SQLite format 3`0"),
        [byte[]]@(0x10, 0x00, 0x01, 0x01, 0x00, 0x40, 0x20, 0x20),
        [byte[]]@(0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 4),
        (New-Object byte[] 52)
    )
}
function New-CacheIndexBytes {
    param([int]$Seed = 7)
    $parts = New-Object System.Collections.Generic.List[object]
    [void]$parts.Add([byte[]]@(0xC3, 0xCA, 0x03, 0xC1))
    [void]$parts.Add((Bytes-U32 0x00020005))
    [void]$parts.Add((Bytes-U32 1234))
    $d = Bytes-Det -Length 900 -Seed $Seed
    $pos = 0
    for ($i = 0; $i -lt 26; $i++) {
        $u = "https://cdn.example.com/app.$('{0:x6}' -f ($i * 7919 + $Seed)).js?cache=$i"
        [void]$parts.Add((Bytes-U32 ([uint32]($i * 2654435761 -band 0x7FFFFFFF))))
        [void]$parts.Add((Bytes-U32 ([uint32](1000 + $i * 37))))
        [void]$parts.Add((Bytes-Ascii $u))
        [void]$parts.Add([byte[]]@(0, 0, 0))
        [void]$parts.Add($d[($pos % 700)..([Math]::Min(899, $pos % 700 + 9))])
        $pos += 11
    }
    return Bytes-PadRandom -Bytes (Bytes-Cat $parts.ToArray()) -Length 7000 -Seed $Seed
}
function New-CacheDataBytes {
    param([int]$Seed = 11)
    $parts = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 3; $i++) {
        $u = "https://static.example.org/assets/main.$('{0:x5}' -f ($i * 31 + $Seed)).js"
        $hdr = "HTTP/1.1 200 OK`r`nContent-Type: application/javascript`r`nContent-Encoding: gzip`r`nCache-Control: public, max-age=31536000`r`nDate: Sat, 19 Dec 2026 10:22:41 GMT`r`nServer: ExampleCDN`r`n`r`n"
        [void]$parts.Add((Bytes-U32 ([uint32](0x5F000000 + $i))))
        [void]$parts.Add((Bytes-U32 ([uint32](100000 + $i))))
        [void]$parts.Add((Bytes-Ascii $u))
        [void]$parts.Add([byte[]]@(0, 0))
        [void]$parts.Add((Bytes-Ascii $hdr))
        [void]$parts.Add([byte[]]@(0x1F, 0x8B, 0x08, 0x00, 0x12, 0x34, 0x56, 0x78, 0x00, 0x03))
        [void]$parts.Add((Bytes-Det -Length 700 -Seed ($Seed + $i * 3)))
        [void]$parts.Add([byte[]]@(1, 2, 3, 4, 5, 6, 7, 8))
    }
    return Bytes-PadRandom -Bytes (Bytes-Cat $parts.ToArray()) -Length 6000 -Seed $Seed
}
function New-SimpleCacheBytes {
    param([int]$Seed = 13)
    $key = "https://cdn.example.com/vendor.$('{0:x6}' -f $Seed).js_0"
    $body = Bytes-Cat @(
        (Bytes-Ascii "HTTP/1.1 200 OK`r`nContent-Type: application/javascript`r`nContent-Encoding: br`r`n`r`n"),
        [byte[]]@(0x1F, 0x8B, 0x08, 0x00),
        (Bytes-Det -Length 1400 -Seed $Seed)
    )
    $parts = @(
        [byte[]]@(0x30, 0x5C, 0x72, 0xA7, 0x1B, 0x6D, 0xFB, 0xFC),
        (Bytes-U32 5),
        (Bytes-U32 ([uint32]$key.Length)),
        (Bytes-Ascii ($key + "`0`0`0")),
        (Bytes-U32 ([uint32]($body.Length + 24))),
        (Bytes-Det -Length 16 -Seed 5),
        $body,
        [byte[]]@(0xF4, 0xFA, 0x6F, 0x45, 0x97, 0x0D, 0x41, 0xD8)
    )
    return Bytes-PadRandom -Bytes (Bytes-Cat $parts) -Length 5200 -Seed $Seed
}
function New-DxbcBytes {
    param([int]$Seed = 17)
    $rdef = Bytes-Cat @(
        (Bytes-Ascii "RDEF"), (Bytes-Det -Length 4 -Seed 1),
        (Bytes-Ascii "VSShader`0main`0SV_Position`0POSITION0`0TEXCOORD0`0NORMAL0`0`0"),
        (Bytes-Det -Length 120 -Seed $Seed)
    )
    $isgn = Bytes-Cat @((Bytes-Ascii "ISGN"), (Bytes-Det -Length 6 -Seed 2), (Bytes-Ascii "POSITION0`0TEXCOORD0`0"), (Bytes-Det -Length 90 -Seed 3))
    $osgn = Bytes-Cat @((Bytes-Ascii "OSGN"), (Bytes-Det -Length 6 -Seed 4), (Bytes-Ascii "SV_Position`0TEXCOORD0`0"), (Bytes-Det -Length 90 -Seed 5))
    $shdr = Bytes-Cat @((Bytes-Ascii "SHDR"), (Bytes-Det -Length 6 -Seed 6), (Bytes-Ascii "main`0sm_5_0`0"), (Bytes-Det -Length 420 -Seed 7))
    $chunks = @()
    foreach ($c in @($rdef, $isgn, $osgn, $shdr)) { $chunks += (Bytes-U32 ([uint32]$c.Length)); $chunks += $c }
    $payload = Bytes-Cat $chunks
    $total = 32 + $payload.Length
    $head = Bytes-Cat @(
        (Bytes-Ascii "DXBC"), (Bytes-Det -Length 16 -Seed 8),
        (Bytes-U32 1), (Bytes-U32 ([uint32]$total)), (Bytes-U32 5)
    )
    return Bytes-PadRandom -Bytes (Bytes-Cat @($head, $payload)) -Length 5600 -Seed $Seed
}
function New-MdmpBytes {
    param([int]$Seed = 19)
    $streams = @(
        @(3, (Bytes-Det -Length 80 -Seed 1)),
        @(4, (Bytes-Ascii "chrome.dll`0KERNEL32.DLL`0ntdll.dll`0d3d11.dll`0user32.dll`0") + (Bytes-Det -Length 100 -Seed 2)),
        @(5, (Bytes-Det -Length 140 -Seed 3)),
        @(6, (Bytes-Cat @((Bytes-Ascii "ExceptionCode=0xC0000005 ExceptionAddress=0x00007ff612345678"), (Bytes-Det -Length 24 -Seed 4)))),
        @(15, (Bytes-Det -Length 180 -Seed 5))
    )
    $dirOff = 32 + 4 * $streams.Count
    $dirEntries = New-Object System.IO.MemoryStream
    $data = New-Object System.IO.MemoryStream
    foreach ($st in $streams) {
        $rva = $dirOff + $data.Length
        $hdr = Bytes-Cat @((Bytes-U32 ([uint32]$st[0])), (Bytes-U32 ([uint32]$st[1].Length)), (Bytes-U32 ([uint32]$rva)))
        $dirEntries.Write($hdr, 0, $hdr.Length)
        $data.Write($st[1], 0, $st[1].Length)
    }
    $head = Bytes-Cat @(
        (Bytes-Ascii "MDMP"), (Bytes-U32 0xA793), (Bytes-U32 ([uint32]$streams.Count)),
        (Bytes-U32 ([uint32]$dirOff)), (Bytes-U32 0), (Bytes-U32 0x12345678), (New-Object byte[] 16)
    )
    return Bytes-PadRandom -Bytes (Bytes-Cat @($head, $dirEntries.ToArray(), $data.ToArray(), (Bytes-Det -Length 1600 -Seed $Seed))) -Length 6200 -Seed $Seed
}
function New-LevelDbLogBytes {
    param([object[]]$Pairs, [int]$Seed = 51, [int]$Minimum = 7000)
    $ms = New-Object System.IO.MemoryStream
    $seq = [uint64]1
    $pairIndex = 0
    $rng = New-Object System.Random($Seed)
    while ($ms.Length -lt $Minimum) {
        $batch = New-Object System.IO.MemoryStream
        $seqBytes = [System.BitConverter]::GetBytes($seq)
        $batch.Write($seqBytes, 0, 8)
        $cnt = [System.BitConverter]::GetBytes([uint32]6)
        $batch.Write($cnt, 0, 4)
        for ($j = 0; $j -lt 6; $j++) {
            $p = $Pairs[$pairIndex % $Pairs.Count]
            $pairIndex++
            $k = [System.Text.Encoding]::UTF8.GetBytes([string]$p[0])
            $v = [System.Text.Encoding]::UTF8.GetBytes([string]$p[1])
            if ($k.Length -gt 120) { $k = $k[0..119] }
            if ($v.Length -gt 120) { $v = $v[0..119] }
            $batch.WriteByte(1)
            $batch.WriteByte([byte]$k.Length)
            $batch.Write($k, 0, $k.Length)
            $batch.WriteByte([byte]$v.Length)
            $batch.Write($v, 0, $v.Length)
        }
        $body = $batch.ToArray()
        $hdr = New-Object byte[] 7
        for ($b = 0; $b -lt 4; $b++) { $hdr[$b] = [byte]$rng.Next(256) }
        $hdr[4] = [byte]($body.Length -band 0xFF)
        $hdr[5] = [byte](($body.Length -shr 8) -band 0xFF)
        $hdr[6] = 1
        $ms.Write($hdr, 0, 7)
        $ms.Write($body, 0, $body.Length)
        $seq += 6
    }
    return $ms.ToArray()
}
function New-CacheLeveldbBytes {
    param([int]$Seed = 41)
    $pairs = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 10; $i++) {
        $pairs.Add(@(("cache://entry/{0:x4}" -f $i), ("HTTP/1.1 200 OK`r`nContent-Encoding: gzip`r`nContent-Type: application/javascript`r`n`r`n" + "asset$i")))
        $pairs.Add(@(("META:cache_index/{0:00}" -f $i), ("hash$i,size=1024,url=https://cdn.example.com/app.js")))
        $pairs.Add(@(("shader_cache/{0:x4}" -f $i), ("DXBC" + ("0123456789abcdef" * 4))))
        $pairs.Add(@(("v8:code_cache:{0:x4}" -f $i), ("V8CC" + ("codedata" * 6))))
    }
    return (New-LevelDbLogBytes -Pairs $pairs.ToArray() -Seed $Seed)
}
function New-LocalStorageBytes {
    param([int]$Seed = 43)
    $pairs = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 10; $i++) {
        $k1 = [string]::Concat("_https://app.example.com", [char]0, [char]1, "session_$i")
        $pairs.Add(@($k1, '{"displayName":"Alex Example","email":"alex@example.com","theme":"dark","draft":"private draft","token":"ae12f4"}'))
        $k2 = [string]::Concat("_https://mail.example.org", [char]0, [char]1, "prefs_$i")
        $pairs.Add(@($k2, '{"rememberMe":true,"signature":"Alex","draft":"personal note"}'))
        $pairs.Add(@("VERSION", "1"))
        $pairs.Add(@("META:local_storage_version", "1"))
    }
    return (New-LevelDbLogBytes -Pairs $pairs.ToArray() -Seed $Seed)
}
function New-IndexedDbBytes {
    param([int]$Seed = 47)
    $pairs = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt 10; $i++) {
        $pairs.Add(@(("idb:app.example.com/app-state/drafts/record_$i"), ('{"id":' + $i + ',"owner":"alex@example.com","title":"Private record","body":"personal note"}') + ('{"text":"draft_' + $i + '"}')))
        $pairs.Add(@(("idb:mail.example.org/mailbox/settings/pref_$i"), '{"signature":"Alex","email":"alex@example.com","theme":"dark"}'))
    }
    return (New-LevelDbLogBytes -Pairs $pairs.ToArray() -Seed $Seed)
}
function New-SqliteCacheBytes {
    param([int]$Seed = 23)
    $schema = "CREATE TABLE cache_v1(id INTEGER PRIMARY KEY, url TEXT, payload BLOB, expires INTEGER)`0CREATE TABLE meta(key TEXT, value BLOB)`0CREATE TABLE shader_cache(hash TEXT PRIMARY KEY, stage TEXT, bytecode BLOB, driver TEXT)`0"
    $rows = "https://cdn.example.com/app.js|123456|deadbeef|1799999999`0cache://shader/ab12cd34|DXBC|0011223344556677`0https://fonts.example.com/icons.woff2|2048|11aa22bb|1799999999`0"
    $body = Bytes-Cat @((New-SqliteHeader), (Bytes-Ascii $schema), (Bytes-Ascii $rows), (Bytes-Det -Length 4200 -Seed $Seed))
    $core = Bytes-Cat @($body, (Bytes-Ascii ($schema + $rows)))
    return (Bytes-PadRandom -Bytes $core -Length 12000 -Seed $Seed)
}
function New-CacheLogBytes {
    $lines = New-Object System.Text.StringBuilder
    $apps = @('chrome', 'discord', 'steam', 'vscode', 'node', 'python', 'nvidia', 'obs')
    $levels = @('INFO', 'DEBUG', 'WARN', 'INFO', 'INFO', 'DEBUG')
    for ($i = 0; $i -lt 110; $i++) {
        $ts = "2026-12-{0:00} {1:00}:{2:00}:{3:00}.{4:000}" -f (15 + ($i % 7)), ($i % 24), (($i * 7) % 60), (($i * 13) % 60), (($i * 37) % 1000)
        $lvl = $levels[$i % $levels.Length]
        $app = $apps[$i % $apps.Length]
        $msg = switch ($i % 6) {
            0 { "cache entry rebuilt url=https://cdn.example.com/app.{0:x6}.js bytes={1}" -f ($i * 7919), (1000 + $i * 17) }
            1 { "evicted {0} stale cache entries ({1} bytes freed)" -f (1 + ($i % 40)), ((1 + ($i % 40)) * 2048) }
            2 { "shader cache hit pipeline=0x{0:x8}" -f (0x10000000 + $i * 131) }
            3 { "refreshing disk cache index: {0} entries" -f (100 + $i * 3) }
            4 { "GC minor completed in {0} ms" -f (2 + ($i % 30)) }
            default { "cache prune removed {0} files from cache dir" -f (1 + ($i % 12)) }
        }
        [void]$lines.AppendLine(("[{0}] [{1}] [{2}] {3}" -f $ts, $lvl, $app, $msg))
    }
    return (Bytes-Ascii $lines.ToString())
}
function New-CookiesBytes {
    $schema = "CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, name TEXT NOT NULL, value TEXT NOT NULL, path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL, last_access_utc INTEGER NOT NULL, encrypted_value BLOB NOT NULL, samesite INTEGER NOT NULL)`0"
    $rows = ".example.com|sessionid_7f3a|9f8e7d6c5b4a|/|17999999999|1|1|17990000000|0a1b2c3d4e5f60718293a4b5c6d7e8f9`0accounts.example.org|auth_token_21|aa11bb22|/|17999999999|1|1|17990000000|99887766554433221100ffeeddccbbaa`0"
    $body = Bytes-Cat @((New-SqliteHeader), (Bytes-Ascii $schema), (Bytes-Ascii $rows), (Bytes-Det -Length 4200 -Seed 24))
    return Bytes-Cat @($body, (Bytes-Ascii ($schema + $rows)))
}
function New-LoginDataBytes {
    $schema = "CREATE TABLE logins(origin_url VARCHAR NOT NULL, action_url VARCHAR, username_element VARCHAR, username_value VARCHAR, password_element VARCHAR, password_value BLOB, signon_realm VARCHAR NOT NULL, date_created INTEGER NOT NULL, blacklisted_by_user INTEGER NOT NULL)`0"
    $rows = "https://accounts.example.com/login|https://accounts.example.com/session|email|alex@example.com|password|0f1e2d3c4b5a69788796a5b4c3d2e1f0|https://accounts.example.com|1799000000|0`0https://mail.example.org/signin|https://mail.example.org|user|alex.example|password|11223344556677889900aabbccddeeff|https://mail.example.org|1799000001|0`0"
    $body = Bytes-Cat @((New-SqliteHeader), (Bytes-Ascii $schema), (Bytes-Ascii $rows), (Bytes-Det -Length 4200 -Seed 25))
    return Bytes-Cat @($body, (Bytes-Ascii ($schema + $rows)))
}
function New-SaveBytes {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("SAVEGAME`x01`0PlayerName=Alex;Level=42;Gold=12830;Zone=highlands;Class=Ranger;Difficulty=hard;QuestProgress=Chapter4;SkillPoints=7;PlayTime=14230;SaveVersion=3;")
    for ($i = 0; $i -lt 88; $i++) {
        $item = @('IronSword', 'OakShield', 'HealthPotion', 'DawnKey', 'RangerBow', 'Lantern', 'MapFragment')[$i % 7]
        [void]$sb.Append(("Slot{0:00}=Item_{1};Qty={2};Durability={3};Enchant={4};" -f $i, $item, (1 + ($i % 9)), (40 + ($i * 13) % 60), @('none', 'fire', 'frost')[$i % 3]))
    }
    for ($i = 0; $i -lt 32; $i++) {
        [void]$sb.Append(("Quest{0:00}=Chapter{1}_Step{2};Status={3};Reward={4};" -f $i, (1 + ($i % 5)), (1 + ($i % 8)), @('active', 'done', 'locked')[$i % 3], (50 + $i * 21)))
    }
    [void]$sb.Append("SaveChecksum=1a2b3c4d5e6f;SaveEnd;")
    return (Bytes-Ascii $sb.ToString())
}
function New-NotesBytes {
    $text = "# Personal notes for next week`n`n## Monday`n- Call the bank about the mortgage appointment.`n- Finish the draft proposal for the client.`n- Pick up the prescription.`n`n## Tuesday`n- Review Alex's school project and sign the permission slip.`n- Book flights for the family trip in January.`n`n## Reading list`n- The Pragmatic Programmer`n- Designing Data-Intensive Applications`n`nRemember: this file is a personal note, not a cache file.`n"
    return (Bytes-RepeatTo -Core (Bytes-Ascii $text) -Minimum 5000)
}
function New-SourceBytes {
    $text = "#!/usr/bin/env python3`n`"`"`"Personal report_builder - private source code, do not delete.`"`"`"`n`nimport argparse`nimport json`nfrom pathlib import Path`n`nclass ReportBuilder:`n    def __init__(self, root: Path):`n        self.root = root`n`n    def load_draft(self, name: str):`n        path = self.root / name`n        return json.loads(path.read_text(encoding='utf-8'))`n`n    def save_draft(self, name: str, data):`n        (self.root / name).write_text(json.dumps(data, indent=2), encoding='utf-8')`n`ndef main():`n    parser = argparse.ArgumentParser()`n    parser.add_argument('--draft', default='draft.json')`n    args = parser.parse_args()`n    tool = ReportBuilder(Path.cwd())`n    data = tool.load_draft(args.draft)`n    print('Loaded', len(data), 'items')`n`nif __name__ == '__main__':`n    main()`n"
    return (Bytes-RepeatTo -Core (Bytes-Ascii ($text * 2)) -Minimum 5200)
}
function New-PdfBytes {
    $title = "Quarterly Report"
    $body = "This document contains confidential business information and personal notes. Prepared for internal review only. Please do not redistribute. The quick brown fox jumps over the lazy dog; totals are subject to revision."
    $extra = (0..59 | ForEach-Object { "0 -16 Td (Section $_ : confidential project note, personal budget and internal review comment, do not redistribute.) Tj" }) -join "`n"
    $stream = "BT /F1 12 Tf 72 720 Td (Title: $title) Tj 0 -20 Td ($body) Tj`n$extra`nET"
    $objs = @(
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        ("<< /Length {0} >>`nstream`n{1}`nendstream" -f $stream.Length, $stream),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("%PDF-1.7`n%")
    [void]$sb.Append([char]0xE2); [void]$sb.Append([char]0xE3); [void]$sb.Append([char]0xCF); [void]$sb.Append([char]0xD3)
    [void]$sb.Append("`n")
    for ($i = 0; $i -lt $objs.Count; $i++) {
        [void]$sb.Append(("{0} 0 obj`n{1}`nendobj`n" -f ($i + 1), $objs[$i]))
    }
    [void]$sb.Append("xref`n0 6`n0000000000 65535 f `n0000000009 00000 n `n0000000058 00000 n `n0000000115 00000 n `n0000000244 00000 n `n0000000500 00000 n `ntrailer`n<< /Size 6 /Root 1 0 R /Info << /Title (Quarterly Report) >> >>`nstartxref`n600`n%%EOF`n")
    return (Bytes-Ascii $sb.ToString())
}
function Add-ZipEntry {
    param($Zip, [string]$Name, [byte[]]$Bytes)
    $e = $Zip.CreateEntry($Name, [System.IO.Compression.CompressionLevel]::Optimal)
    $s = $e.Open()
    try { $s.Write($Bytes, 0, $Bytes.Length) } finally { $s.Dispose() }
}
function New-DocxBytes {
    $ms = New-Object System.IO.MemoryStream
    $zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Create, $true)
    try {
        Add-ZipEntry -Zip $zip -Name '[Content_Types].xml' -Bytes (Bytes-Ascii '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
        Add-ZipEntry -Zip $zip -Name '_rels/.rels' -Bytes (Bytes-Ascii '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
        $doc = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Quarterly Planning Memo - Confidential Draft</w:t></w:r></w:p><w:p><w:r><w:t>Prepared by Alex Example for the internal review board. This document is an unreleased draft. Do not distribute outside the company. Action items: finalize the budget proposal, review the supplier contracts, and schedule the board presentation for January 12.</w:t></w:r></w:p><w:p><w:r><w:t>Revenue grew in the third quarter while operating costs remained flat. The attached table summarizes the regional results and the hiring plan for next year.</w:t></w:r></w:p><w:p><w:r><w:t>Confidential draft - unreleased - do not distribute - personal notes and business plan follow.</w:t></w:r></w:p></w:body></w:document>'
        Add-ZipEntry -Zip $zip -Name 'word/document.xml' -Bytes (Bytes-Ascii ($doc * 18))
        Add-ZipEntry -Zip $zip -Name 'word/styles.xml' -Bytes (Bytes-Ascii '<?xml version="1.0" encoding="UTF-8"?><w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style></w:styles>')
        Add-ZipEntry -Zip $zip -Name 'word/media/image1.png' -Bytes (Bytes-Det -Length 2600 -Seed 77)
        Add-ZipEntry -Zip $zip -Name 'word/media/image2.png' -Bytes (Bytes-Det -Length 1400 -Seed 78)
        Add-ZipEntry -Zip $zip -Name 'docProps/core.xml' -Bytes (Bytes-Ascii '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"><dc:title>Quarterly Planning Memo</dc:title><dc:creator>Alex Example</dc:creator></cp:coreProperties>')
    } finally { $zip.Dispose() }
    $bytes = $ms.ToArray()
    return $bytes
}
function New-PngBytes {
    $w = 64; $h = 64
    $raw = New-Object System.Collections.Generic.List[byte]
    for ($y = 0; $y -lt $h; $y++) {
        [void]$raw.Add(0)
        for ($x = 0; $x -lt $w; $x++) {
            if ($x -lt 21) { $px = @(80, 120, 160) }
            elseif ($y -lt 32) { $px = @(((80 + $x * 2) -band 0xFF), ((120 + $y * 2) -band 0xFF), 200) }
            else { $px = @(208, 184, 128) }
            [void]$raw.Add([byte]$px[0]); [void]$raw.Add([byte]$px[1]); [void]$raw.Add([byte]$px[2])
        }
    }
    # IDAT payload: simple run-length-ish deterministic pattern (no zlib dependency needed for the content fixture)
    $idat = Bytes-Cat @((Bytes-Ascii "IDAT"), [byte[]]@(0x78, 0x9C), (Bytes-Det -Length 900 -Seed 31))
    function Chunk { param([string]$Type, [byte[]]$Data)
        return Bytes-Cat @((Bytes-U32 ([uint32]$Data.Length)), (Bytes-Ascii $Type), $Data, [byte[]]@(0x12, 0x34, 0x56, 0x78))
    }
    $ihdr = Bytes-Cat @([byte[]]@(0, 0, 0, $w, 0, 0, 0, $h, 8, 2, 0, 0, 0))
    $parts = @(
        [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A),
        (Chunk -Type 'IHDR' -Data $ihdr),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii "Software`0ExampleScreenshotTool")),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii "Author`0Alex Example")),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii "Comment`0Personal screenshot - do not share or delete")),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii "Creation Time`02026-12-20")),
        (Chunk -Type 'IDAT' -Data $idat),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii ("Disclaimer`0" + ("Personal screenshot - do not share or delete" * 6)))),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii ("Description`0" + ("Personal photo album description - family memories and private notes. " * 26)))),
        (Chunk -Type 'tEXt' -Data (Bytes-Ascii ("History`0" + ("Exported from personal album on 2026-12-20; do not share or delete. " * 22)))),
        (Chunk -Type 'IEND' -Data ([byte[]]@()))
    )
    return Bytes-Cat $parts
}

function New-FakeApp {
    param([string]$Name, [string]$Publisher = '')
    return [pscustomobject]@{
        Name = $Name; Publisher = $Publisher; Version = '1.0'; Source = 'registry';
        ExePath = ''; ExeName = ''; Signer = ''; InstallLocation = '';
        PackageName = ''; PackageFamilyName = ''
    }
}

# ---------- environment / fixture ----------
$fixture = Join-Path $env:TEMP ('CacheSluiceContentCnn-' + [guid]::NewGuid().ToString('N'))
$envNames = @('LOCALAPPDATA', 'APPDATA', 'PROGRAMDATA', 'USERPROFILE', 'CACHESLUICE_TEST_HARNESS', 'CACHESLUICE_IGNORE_REAL_PROCESSES', 'CACHESLUICE_FAKE_PROCESSES')
$savedEnv = @{}
foreach ($n in $envNames) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }

try {
    Ensure-Dir $fixture
    $modelPath = Join-Path $scriptRoot 'config\cache-content-cnn.json'
    Check (Test-Path -LiteralPath $modelPath) 'Committed content model config/cache-content-cnn.json exists'
    $modelInfo = Get-Item -LiteralPath $modelPath
    $modelText = [System.IO.File]::ReadAllText($modelPath, [System.Text.Encoding]::UTF8)
    $modelJson = $modelText | ConvertFrom-Json
    Info ("Model file size: {0} bytes ({1:N2} KB)" -f $modelInfo.Length, ($modelInfo.Length / 1KB))
    Check ($modelInfo.Length -le 120KB -and $modelInfo.Length -gt 1000) 'Model file size is within the <=120 KB target budget'
    Check ([int]$modelJson.schemaVersion -eq 2 -and [string]$modelJson.architecture -eq 'res-se-mbconv-v2' -and [string]$modelJson.modelType -eq 'kb-res-se-mbconv-cnn' -and [int]$modelJson.inputBytes -eq 4096 -and [int]$modelJson.inputWidth -eq 64 -and [int]$modelJson.inputHeight -eq 64) 'Model header declares schema v2, res-se-mbconv-v2 architecture, modelType and 64x64x4096 input'
    Check ((@($modelJson.labels.class) -join ',') -eq 'cache_artifact,unknown,user_data' -and (@($modelJson.labels.safety) -join ',') -eq 'clean,review,block') 'Model coarse labels are aligned: cache_artifact/clean, unknown/review, user_data/block'
    $fineLabels = @($modelJson.labels.fine)
    $fineMap = @($modelJson.labels.fineToClass | ForEach-Object { [int]$_ })
    $expectedMap = @(0,0,0,0,0,0,0,0,0,0, 2,2,2,2,2,2,2,2,2, 1,1,1)
    Check ($fineLabels.Count -eq 22 -and $fineMap.Count -eq 22 -and (($fineMap -join ',') -eq ($expectedMap -join ',')) -and ($fineLabels[13] -eq 'user_local_storage') -and ($fineLabels[2] -eq 'cache_leveldb')) 'Model fine head has 22 labels with fixed fineToClass mapping (cache LevelDB vs user Local Storage distinct)'
    $thClean = [double]$modelJson.thresholds.clean; $thBlock = [double]$modelJson.thresholds.block; $thUser = [double]$modelJson.thresholds.user; $thConf = [double]$modelJson.thresholds.conf; $thEnt = [double]$modelJson.thresholds.entropy
    $tSafe = [double]$modelJson.temperature.safety; $tFine = [double]$modelJson.temperature.fine
    Check ($thClean -gt 0 -and $thClean -lt 1 -and $thBlock -gt 0 -and $thBlock -lt 1 -and $thUser -gt 0 -and $thUser -lt 1 -and $thConf -gt 0 -and $thConf -lt 1 -and $thEnt -gt 0 -and $thEnt -le 1 -and $tSafe -gt 0 -and $tFine -gt 0) 'Model records v2 thresholds (clean/block/user/conf/entropy) and positive temperatures'
    Check ([string]$modelJson.stem.name -eq 'stem' -and (@($modelJson.stem.shape) -join ',') -eq '16,1,3,3' -and [int]$modelJson.stem.stride -eq 2 -and [int]$modelJson.stem.pad -eq 1 -and [bool]$modelJson.stem.relu -eq $true) 'Model stem is Conv 3x3 s2 pad 1 (1->16) with ReLU'
    $blocks = @($modelJson.blocks)
    $blockOk = ($blocks.Count -eq 5)
    if ($blockOk) {
        for ($bi = 0; $bi -lt 5; $bi++) {
            $b = $blocks[$bi]
            if ([string]$b.name -ne "block$($bi + 1)" -or [int]$b.kernel -ne 3) { $blockOk = $false }
            $expMaps = @{ expand = @([int]$b.expandChannels, [int]$b.in, 1, 1); dw = @([int]$b.expandChannels, 1, 3, 3); se1 = @([int]$b.seHidden, [int]$b.expandChannels); se2 = @([int]$b.expandChannels, [int]$b.seHidden); project = @([int]$b.out, [int]$b.expandChannels, 1, 1) }
            foreach ($subName in @('expand', 'dw', 'se1', 'se2', 'project')) {
                $sub = $b.$subName
                if ($null -eq $sub -or (@($sub.shape) -join ',') -ne ($expMaps[$subName] -join ',')) { $blockOk = $false }
            }
        }
    }
    Check $blockOk 'Model has 5 MBConv blocks (expand/dw/se1/se2/project) with consistent tensor shapes'
    $fineHeadShape = @($modelJson.heads.fine.shape); $safeHeadShape = @($modelJson.heads.safety.shape)
    Check ((@($fineHeadShape) -join ',') -eq '22,96' -and (@($safeHeadShape) -join ',') -eq '3,96' -and [string]$modelJson.heads.fine.name -eq 'head_fine' -and [string]$modelJson.heads.safety.name -eq 'head_safety') 'Model heads: fine [22,96] and independent safety [3,96]'
    $cf = $modelJson.contentFeatures
    Check ($null -ne $cf -and [string]$cf.kind -eq 'handcrafted-content-v1' -and [int]$cf.dim -eq 116 -and (@($cf.mean).Count -eq 116) -and (@($cf.sd).Count -eq 116) -and (@($cf.magics).Count -eq 28) -and (@($cf.keywords).Count -eq 63) -and ((@($cf.fine.shape) -join ',') -eq '22,116') -and ((@($cf.safety.shape) -join ',') -eq '3,116') -and [double]$modelJson.cnnWeight -ge 0.0 -and [double]$modelJson.cnnWeight -le 1.0) 'Model records the content-only handcrafted feature branch (116-d, 28 magics, 63 keywords, fine[22,116]/safety[3,116]) and cnnWeight residual gate'
    $tensorSpecs = New-Object System.Collections.Generic.List[object]
    $tensorSpecs.Add([pscustomobject]@{ Name = 'stem'; Shape = @($modelJson.stem.shape); W = [string]$modelJson.stem.weights; Bias = @($modelJson.stem.bias) })
    foreach ($b in $blocks) {
        foreach ($subName in @('expand', 'dw', 'se1', 'se2', 'project')) {
            $sub = $b.$subName
            $tensorSpecs.Add([pscustomobject]@{ Name = "$($b.name).$subName"; Shape = @($sub.shape); W = [string]$sub.weights; Bias = @($sub.bias) })
        }
    }
    $tensorSpecs.Add([pscustomobject]@{ Name = 'head_fine'; Shape = @($modelJson.heads.fine.shape); W = [string]$modelJson.heads.fine.weights; Bias = @($modelJson.heads.fine.bias) })
    $tensorSpecs.Add([pscustomobject]@{ Name = 'head_safety'; Shape = @($modelJson.heads.safety.shape); W = [string]$modelJson.heads.safety.weights; Bias = @($modelJson.heads.safety.bias) })
    $quantProblem = $null
    $totalParams = 0
    foreach ($ts in $tensorSpecs) {
        $shapeProd = 1
        foreach ($dim in @($ts.Shape)) { $shapeProd *= [int]$dim }
        $rawLen = [Convert]::FromBase64String([string]$ts.W).Length
        if ($rawLen -ne $shapeProd) { $quantProblem = $ts.Name + ' weight count mismatch' }
        if (@($ts.Bias).Count -ne [int]$ts.Shape[0]) { $quantProblem = $ts.Name + ' bias count mismatch' }
        $totalParams += $shapeProd + @($ts.Bias).Count
    }
    Check ($null -eq $quantProblem -and $totalParams -ge 30000 -and $totalParams -le 120000) ('Quantized int8 weights decode and match declared shapes (params=' + $totalParams + ')')
    Check (([string]$modelJson.modelHash) -match '^[0-9a-f]{64}$' -and @($modelJson.parity).Count -ge 4 -and [bool]$modelJson.advisoryOnly -eq $true -and [bool]$modelJson.experimental -eq $true) 'Model records a 64-hex modelHash, >=4 parity probes and advisory/experimental flags'
    $modelVersion = [string]$modelJson.modelVersion
    Check (-not [string]::IsNullOrWhiteSpace($modelVersion)) ('Model version: ' + $modelVersion)

    # ---------- parity probes: C# inference must match the Python-exported probabilities ----------
    $maxDiff = 0.0
    $parityOk = $true
    foreach ($probe in @($modelJson.parity)) {
        $bytes = New-Object byte[] 4096
        if ($probe.name -eq 'probe_pattern') {
            for ($j = 0; $j -lt 4096; $j++) { $bytes[$j] = [byte](($j * 73 + 19) -band 0xFF) }
        } elseif ($probe.name -eq 'probe_sqlite_cookie_prefix') {
            $s = Bytes-Ascii "SQLite format 3`0CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB); user@example.com password"
            for ($j = 0; $j -lt 4096; $j++) { if ($j -lt 512) { $bytes[$j] = $s[$j % $s.Length] } }
        } elseif ($probe.name -eq 'probe_cache_prefix') {
            $prefix = Bytes-Ascii "cache://entry/0001"
            $prefix = Bytes-Cat @($prefix, [byte[]]@(0, 1))
            $hdr = Bytes-Ascii "HTTP/1.1 200 OK`r`nContent-Encoding: gzip`r`n"
            $parts = New-Object System.Collections.Generic.List[object]
            [void]$parts.Add($prefix)
            for ($j = 0; $j -lt 40; $j++) { [void]$parts.Add($hdr) }
            for ($j = 0; $j -lt 8; $j++) { [void]$parts.Add([byte[]](0..255)) }
            $all = Bytes-Cat $parts.ToArray()
            for ($j = 0; $j -lt 4096 -and $j -lt $all.Length; $j++) { $bytes[$j] = $all[$j] }
        }
        $pred = [CacheSluice.ContentCnn]::ClassifySample($bytes, $modelPath)
        if (-not $pred.Ok) { $parityOk = $false; continue }
        for ($i = 0; $i -lt 3; $i++) {
            $dc = [Math]::Abs([double]$pred.ClassProbs[$i] - [double]$probe.classProbs[$i])
            $ds = [Math]::Abs([double]$pred.SafetyProbs[$i] - [double]$probe.safetyProbs[$i])
            if ($dc -gt $maxDiff) { $maxDiff = $dc }
            if ($ds -gt $maxDiff) { $maxDiff = $ds }
        }
        for ($i = 0; $i -lt 22; $i++) {
            $df = [Math]::Abs([double]$pred.FineProbs[$i] - [double]$probe.fineProbs[$i])
            if ($df -gt $maxDiff) { $maxDiff = $df }
        }
        # expected decision from the parity probabilities (same v2 rule as Python/C#)
        $pc = @(0.0, 0.0, 0.0)
        for ($i = 0; $i -lt 22; $i++) { $pc[$expectedMap[$i]] += [double]$probe.fineProbs[$i] }
        $pclean = [double]$probe.safetyProbs[0]; $pblock = [double]$probe.safetyProbs[2]
        $puser = $pc[2]; $pcache = $pc[0]
        $conf = [Math]::Max([double]$probe.safetyProbs[0], [Math]::Max([double]$probe.safetyProbs[1], [double]$probe.safetyProbs[2]))
        $ent = 0.0
        for ($i = 0; $i -lt 3; $i++) { $pv = [double]$probe.safetyProbs[$i]; if ($pv -gt 0) { $ent -= $pv * [Math]::Log($pv) } }
        $ent = $ent / [Math]::Log(3.0); if ($ent -lt 0) { $ent = 0 }; if ($ent -gt 1) { $ent = 1 }
        $isBlock = ($pblock -ge $thBlock) -or ($puser -ge $thUser)
        $canClean = (-not $isBlock) -and ($pclean -ge $thClean) -and ($pcache -ge $thClean) -and ($conf -ge $thConf) -and ($ent -le $thEnt)
        $expSafety = if ($isBlock) { 'block' } elseif ($canClean) { 'clean' } else { 'review' }
        $clsIdx = 0; for ($i = 1; $i -lt 3; $i++) { if ($pc[$i] -gt $pc[$clsIdx]) { $clsIdx = $i } }
        $expClass = @('cache_artifact', 'unknown', 'user_data')[$clsIdx]
        if ($pred.Safety -ne $expSafety -or $pred.ContentClass -ne $expClass) { $parityOk = $false }
    }
    Info ("C# vs Python parity max abs diff = {0:E3}; latency last = {1:F3} ms" -f $maxDiff, $pred.LatencyMs)
    Check ($parityOk -and $maxDiff -lt 1e-5) 'C# in-process inference matches Python-exported quantized probabilities and v2 decision rule (max diff < 1e-5)'

    # ---------- neutral degradation on missing / corrupt / incompatible / hash-mismatch model ----------
    $badDir = Join-Path $fixture 'badmodels'
    Ensure-Dir $badDir
    $missingPath = Join-Path $badDir 'does-not-exist.json'
    $corruptPath = Join-Path $badDir 'corrupt.json'
    [System.IO.File]::WriteAllText($corruptPath, '{ this is not valid json', (New-Object System.Text.UTF8Encoding($false)))
    $wrongSchemaText = $modelText.Replace('"schemaVersion":2', '"schemaVersion":99')
    Check ($wrongSchemaText -ne $modelText) 'Test fixture: schema version replacement applied'
    $wrongSchemaPath = Join-Path $badDir 'wrong-schema.json'
    [System.IO.File]::WriteAllText($wrongSchemaPath, $wrongSchemaText, (New-Object System.Text.UTF8Encoding($false)))
    $wrongArchText = $modelText.Replace('"architecture":"res-se-mbconv-v2"', '"architecture":"other-arch"')
    Check ($wrongArchText -ne $modelText) 'Test fixture: architecture replacement applied'
    $wrongArchPath = Join-Path $badDir 'wrong-arch.json'
    [System.IO.File]::WriteAllText($wrongArchPath, $wrongArchText, (New-Object System.Text.UTF8Encoding($false)))
    $wrongTypeText = $modelText.Replace('"modelType":"kb-res-se-mbconv-cnn"', '"modelType":"other-model"')
    Check ($wrongTypeText -ne $modelText) 'Test fixture: modelType replacement applied'
    $wrongTypePath = Join-Path $badDir 'wrong-type.json'
    [System.IO.File]::WriteAllText($wrongTypePath, $wrongTypeText, (New-Object System.Text.UTF8Encoding($false)))
    $wIdx = $modelText.IndexOf('"weights":"')
    $wPos = $wIdx + '"weights":"'.Length + 8
    $wOld = $modelText[$wPos]
    $wNew = if ($wOld -eq 'A') { 'B' } else { 'A' }
    $wrongHashText = $modelText.Remove($wPos, 1).Insert($wPos, $wNew)
    $wrongHashPath = Join-Path $badDir 'wrong-hash.json'
    [System.IO.File]::WriteAllText($wrongHashPath, $wrongHashText, (New-Object System.Text.UTF8Encoding($false)))
    $wrongShapeText = $modelText.Replace('"shape":[3,96]', '"shape":[4,96]')
    Check ($wrongShapeText -ne $modelText) 'Test fixture: head shape replacement applied'
    $wrongShapePath = Join-Path $badDir 'wrong-head-shape.json'
    [System.IO.File]::WriteAllText($wrongShapePath, $wrongShapeText, (New-Object System.Text.UTF8Encoding($false)))
    $m2 = $modelText | ConvertFrom-Json
    $m2.temperature.safety = 0.0
    $wrongTempPath = Join-Path $badDir 'wrong-temperature.json'
    [System.IO.File]::WriteAllText($wrongTempPath, ($m2 | ConvertTo-Json -Depth 20 -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $v1LikeText = $modelText.Replace('"architecture":"res-se-mbconv-v2"', '"architecture":"ds-conv-v1"').Replace('"schemaVersion":2', '"schemaVersion":1')
    $v1LikePath = Join-Path $badDir 'old-v1-like.json'
    [System.IO.File]::WriteAllText($v1LikePath, $v1LikeText, (New-Object System.Text.UTF8Encoding($false)))
    $neutralSample = New-Object byte[] 4096
    $pMissing = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $missingPath)
    Check ((-not $pMissing.Ok) -and $pMissing.Neutral -and $pMissing.Error -match 'model-missing' -and [string]::IsNullOrEmpty($pMissing.ContentClass)) 'Missing model returns neutral (no throw, empty class/safety)'
    $pCorrupt = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $corruptPath)
    Check ((-not $pCorrupt.Ok) -and $pCorrupt.Neutral -and -not [string]::IsNullOrEmpty($pCorrupt.Error) -and [string]::IsNullOrEmpty($pCorrupt.Safety)) 'Corrupt model JSON returns neutral (no throw)'
    $pSchema = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongSchemaPath)
    Check ((-not $pSchema.Ok) -and $pSchema.Neutral -and $pSchema.Error -match 'model-incompatible') 'Model schema mismatch returns neutral/incompatible'
    $pArch = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongArchPath)
    Check ((-not $pArch.Ok) -and $pArch.Neutral -and $pArch.Error -match 'model-incompatible') 'Model architecture mismatch returns neutral/incompatible'
    $pType = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongTypePath)
    Check ((-not $pType.Ok) -and $pType.Neutral -and $pType.Error -match 'model-incompatible') 'Model type mismatch returns neutral/incompatible'
    $pHash = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongHashPath)
    Check ((-not $pHash.Ok) -and $pHash.Neutral -and $pHash.Error -match 'model-hash-mismatch') 'Tampered model weight returns neutral model-hash-mismatch'
    $pShape = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongShapePath)
    Check ((-not $pShape.Ok) -and $pShape.Neutral -and $pShape.Error -match 'model-incompatible') 'Head shape/dimension mismatch returns neutral/incompatible'
    $pTemp = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongTempPath)
    Check ((-not $pTemp.Ok) -and $pTemp.Neutral -and $pTemp.Error -match 'model-incompatible') 'Invalid temperature returns neutral/incompatible'
    $pV1 = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $v1LikePath)
    Check ((-not $pV1.Ok) -and $pV1.Neutral -and $pV1.Error -match 'model-incompatible') 'Old schema v1 / ds-conv-v1 model is rejected as incompatible (neutral)'
    $advMissing = Get-CacheSluiceContentAdvice -Path $fixture -ModelFile $missingPath
    Check ($advMissing.Available -eq $false -and [string]::IsNullOrEmpty($advMissing.ContentSafety) -and $advMissing.ContentReason -match '中性') 'PowerShell content wrapper degrades to neutral when the model is missing'
    $advCorrupt = Get-CacheSluiceContentAdvice -Path $fixture -ModelFile $corruptPath
    Check ($advCorrupt.Available -eq $false -and [string]::IsNullOrEmpty($advCorrupt.ContentHint)) 'PowerShell content wrapper degrades to neutral on corrupt model'
    $advHash = Get-CacheSluiceContentAdvice -Path $fixture -ModelFile $wrongHashPath
    Check ($advHash.Available -eq $false -and [string]::IsNullOrEmpty($advHash.ContentHint)) 'PowerShell content wrapper degrades to neutral on hash-mismatch model'

    # ---------- real inference on synthetic fixture files ----------
    $fxCache = Join-Path $fixture 'fixtures\cache'
    $fxUser = Join-Path $fixture 'fixtures\user'
    $fxUnknown = Join-Path $fixture 'fixtures\unknown'
    $cacheFiles = @{
        'cache_index.bin' = (New-CacheIndexBytes)
        'cache_data.bin' = (New-CacheDataBytes)
        'simple_cache.bin' = (New-SimpleCacheBytes)
        'dxbc_shader.bin' = (New-DxbcBytes)
        'crash_dump.dmp' = (New-MdmpBytes)
        'cache_db.sqlite' = (New-SqliteCacheBytes)
        'app_cache.log' = (New-CacheLogBytes)
        'cache_leveldb.log' = (New-CacheLeveldbBytes)
    }
    $userFiles = @{
        'Cookies' = (New-CookiesBytes)
        'Login Data' = (New-LoginDataBytes)
        'save.dat' = (New-SaveBytes)
        'notes.txt' = (New-NotesBytes)
        'source.py' = (New-SourceBytes)
        'report.pdf' = (New-PdfBytes)
        'report.docx' = (New-DocxBytes)
        'photo.png' = (New-PngBytes)
        'Local Storage' = (New-LocalStorageBytes)
        'IndexedDB' = (New-IndexedDbBytes)
    }
    $unknownBytes = (Bytes-PadTo -Bytes (Bytes-Det -Length 8192 -Seed 99) -Length 8192)
    foreach ($k in $cacheFiles.Keys) { Write-Bytes -Path (Join-Path $fxCache $k) -Bytes $cacheFiles[$k] }
    foreach ($k in $userFiles.Keys) { Write-Bytes -Path (Join-Path $fxUser $k) -Bytes $userFiles[$k] }
    Write-Bytes -Path (Join-Path $fxUnknown 'noise.bin') -Bytes $unknownBytes

    $cacheAllOk = $true
    foreach ($k in @($cacheFiles.Keys | Sort-Object)) {
        $p = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache $k), $modelPath)
        Info ("cache fixture {0,-20} -> class={1,-14} safety={2,-6} clean={3:F3} block={4:F3}" -f $k, $p.ContentClass, $p.Safety, $p.CleanScore, $p.BlockProbability)
        if (-not $p.Ok -or $p.Safety -eq 'block' -or $p.ContentClass -ne 'cache_artifact') { $cacheAllOk = $false }
    }
    Check $cacheAllOk 'Real model inference: cache artifacts (index/data/simple/shader/crash dump/cache DB/log/LevelDB) are not blocked and classified cache_artifact'
    $pIndex = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'cache_index.bin'), $modelPath)
    $pData = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'cache_data.bin'), $modelPath)
    $pLog = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'app_cache.log'), $modelPath)
    $pCacheLdb = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'cache_leveldb.log'), $modelPath)
    Check ($pIndex.Safety -eq 'clean' -and $pData.Safety -eq 'clean' -and $pLog.Safety -eq 'clean' -and $pCacheLdb.Safety -eq 'clean') 'Real model inference: core cache samples (index/data/log/cache LevelDB) get safety=clean (建议可清理)'

    $userAllBlocked = $true
    foreach ($k in @($userFiles.Keys | Sort-Object)) {
        $p = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxUser $k), $modelPath)
        Info ("user fixture  {0,-20} -> class={1,-14} safety={2,-6} clean={3:F3} block={4:F3}" -f $k, $p.ContentClass, $p.Safety, $p.CleanScore, $p.BlockProbability)
        if (-not $p.Ok -or $p.Safety -ne 'block' -or $p.ContentClass -ne 'user_data') { $userAllBlocked = $false }
    }
    Check $userAllBlocked 'Real model inference: Cookies/Login Data/save/notes/source/PDF/DOCX/PNG/Local Storage/IndexedDB are blocked as user_data'
    $pCookies = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxUser 'Cookies'), $modelPath)
    Check ($pCookies.ContentClass -eq 'user_data' -and $pCookies.Safety -eq 'block' -and $pCookies.CleanScore -lt 0.5) 'Real model inference: Cookies DB is user_data/block with low clean score'
    $pLocal = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxUser 'Local Storage'), $modelPath)
    Check ($pLocal.ContentClass -eq 'user_data' -and $pLocal.Safety -eq 'block' -and $pLocal.CleanScore -lt [double]$modelJson.thresholds.clean) 'Real model inference: Local Storage LevelDB hard negative is user_data/block (not clean)'
    $pIndexed = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxUser 'IndexedDB'), $modelPath)
    Check ($pIndexed.ContentClass -eq 'user_data' -and $pIndexed.Safety -ne 'clean') 'Real model inference: IndexedDB LevelDB hard negative is user_data and not clean'

    $pNoise = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxUnknown 'noise.bin'), $modelPath)
    Info ("unknown fixture noise.bin -> class={0} safety={1} clean={2:F3} block={3:F3}" -f $pNoise.ContentClass, $pNoise.Safety, $pNoise.CleanScore, $pNoise.BlockProbability)
    Check ($pNoise.Ok -and $pNoise.Safety -eq 'review' -and $pNoise.ContentClass -eq 'unknown') 'Real model inference: high-entropy noise is unknown/review (not blocked, not clean)'

    # ---------- wrapper aggregation ----------
    $advCache = Get-CacheSluiceContentAdvice -Path $fxCache -ModelFile $modelPath
    Check ($advCache.Available -and $advCache.ContentSafety -eq 'clean' -and $advCache.ContentHint -eq '建议可清理' -and $advCache.ContentClass -eq 'cache_artifact' -and [double]$advCache.ContentScore -ge [double]$modelJson.thresholds.clean -and [int]$advCache.ContentFilesAnalyzed -ge 5 -and $advCache.ContentModelVersion -eq $modelVersion) 'Wrapper: cache-only directory aggregates to clean/建议可清理 with model version and analyzed count'
    $advUser = Get-CacheSluiceContentAdvice -Path $fxUser -ModelFile $modelPath
    Check ($advUser.Available -and $advUser.ContentSafety -eq 'block' -and $advUser.ContentHint -eq '不建议清理' -and $advUser.ContentModelVersion -eq $modelVersion) 'Wrapper: directory containing user data aggregates to block/不建议清理'
    $mixedDir = Join-Path $fixture 'fixtures\mixed'
    Copy-Item -LiteralPath (Join-Path $fxCache 'cache_data.bin') -Destination (Join-Path $fixture 'fixtures\cache_data_for_mixed.bin') -Force
    Ensure-Dir $mixedDir
    Copy-Item -LiteralPath (Join-Path $fxCache 'cache_data.bin') -Destination (Join-Path $mixedDir 'cache_data.bin') -Force
    Copy-Item -LiteralPath (Join-Path $fxCache 'cache_index.bin') -Destination (Join-Path $mixedDir 'cache_index.bin') -Force
    Copy-Item -LiteralPath (Join-Path $fxUser 'Local Storage') -Destination (Join-Path $mixedDir 'Local Storage') -Force
    $advMixed = Get-CacheSluiceContentAdvice -Path $mixedDir -ModelFile $modelPath
    Check ($advMixed.Available -and $advMixed.ContentSafety -eq 'block' -and $advMixed.ContentHint -eq '不建议清理') 'Wrapper: cache-like directory containing a Local Storage file aggregates to block (veto)'

    $bigFile = Join-Path $fixture 'big-file.bin'
    Write-Bytes -Path $bigFile -Bytes ((Bytes-Det -Length 1024 -Seed 1) + (New-Object byte[] 9000) + (Bytes-Det -Length 1024 -Seed 2))
    $t0 = [System.Diagnostics.Stopwatch]::StartNew()
    $sample = [CacheSluice.ContentCnn]::SampleFileBytes($bigFile)
    $t0.Stop()
    $bigLen = (Get-Item -LiteralPath $bigFile).Length
    Check ($sample.Length -eq 4096 -and $bigLen -gt 10KB) 'Sampling a >10KB file returns exactly 4096 bytes (never the full file)'
    $smallFile = Join-Path $fixture 'small-file.bin'
    Write-Bytes -Path $smallFile -Bytes ([byte[]]@(1, 2, 3, 4, 5))
    $smallSample = [CacheSluice.ContentCnn]::SampleFileBytes($smallFile)
    $tailZero = $true
    for ($i = 5; $i -lt 4096; $i++) { if ($smallSample[$i] -ne 0) { $tailZero = $false; break } }
    Check ($smallSample.Length -eq 4096 -and $smallSample[0] -eq 1 -and $smallSample[4] -eq 5 -and $tailZero) 'Sampling a small file reads it whole and zero-pads to 4096 bytes'

    # ---------- latency ----------
    [byte[]]$latSample = $cacheFiles['cache_data.bin']
    for ($i = 0; $i -lt 20; $i++) { [void][CacheSluice.ContentCnn]::ClassifySample($latSample, $modelPath) }
    $latList = New-Object System.Collections.Generic.List[double]
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $iters = 200
    for ($i = 0; $i -lt $iters; $i++) { $lp = [CacheSluice.ContentCnn]::ClassifySample($latSample, $modelPath); [void]$latList.Add([double]$lp.LatencyMs) }
    $sw.Stop()
    $avgMs = $sw.Elapsed.TotalMilliseconds / $iters
    $sortedLat = @($latList.ToArray() | Sort-Object)
    $p95Idx = [Math]::Min($sortedLat.Count - 1, [int][Math]::Ceiling(0.95 * $sortedLat.Count) - 1)
    $p95Ms = [double]$sortedLat[$p95Idx]
    $maxLat = [double]$sortedLat[$sortedLat.Count - 1]
    Info ("C# inference latency: avg={0:F3} ms, p95={1:F3} ms, max={2:F3} ms internal over {3} calls (budget p95<=25 ms)" -f $avgMs, $p95Ms, $maxLat, $iters)
    Check ($avgMs -lt 25.0 -and $p95Ms -lt 25.0) 'C# inference latency avg and p95 are within the <=25 ms budget'
    $swFile = [System.Diagnostics.Stopwatch]::StartNew()
    $pBig = [CacheSluice.ContentCnn]::ClassifyFile($bigFile, $modelPath)
    $swFile.Stop()
    Info ("ClassifyFile on {0} bytes: total={1:F2} ms, sampled={2} bytes" -f $bigLen, $swFile.Elapsed.TotalMilliseconds, $pBig.SampledBytes)
    Check ($pBig.Ok -and $pBig.SampledBytes -eq 4096 -and $swFile.Elapsed.TotalMilliseconds -lt 500) 'ClassifyFile on a large file samples only 4KB and stays fast'

    $env:USERPROFILE = Join-Path $fixture 'User'
    $env:LOCALAPPDATA = Join-Path $env:USERPROFILE 'AppData\Local'
    $env:APPDATA = Join-Path $env:USERPROFILE 'AppData\Roaming'
    $env:PROGRAMDATA = Join-Path $fixture 'ProgramData'
    Ensure-Dir $env:LOCALAPPDATA; Ensure-Dir $env:APPDATA; Ensure-Dir $env:PROGRAMDATA; Ensure-Dir $env:USERPROFILE
    $env:CACHESLUICE_TEST_HARNESS = '1'
    $env:CACHESLUICE_IGNORE_REAL_PROCESSES = '1'
    $env:CACHESLUICE_FAKE_PROCESSES = ''
    Reset-CacheSluiceRuntimeCaches

    $cacheDir = Join-Path $env:LOCALAPPDATA 'ContentApp\Cache'
    $userDir = Join-Path $env:LOCALAPPDATA 'ContentApp\CacheUser'
    $lateDir = Join-Path $env:LOCALAPPDATA 'ContentApp\CacheLate'
    foreach ($k in @('cache_index.bin', 'cache_data.bin', 'simple_cache.bin', 'dxbc_shader.bin', 'app_cache.log', 'cache_leveldb.log')) {
        Write-Bytes -Path (Join-Path $cacheDir $k) -Bytes $cacheFiles[$k]
    }
    foreach ($k in @('cache_index.bin', 'cache_data.bin', 'dxbc_shader.bin')) {
        Write-Bytes -Path (Join-Path $lateDir $k) -Bytes $cacheFiles[$k]
    }
    Write-Bytes -Path (Join-Path $userDir 'a_cache_index.bin') -Bytes $cacheFiles['cache_index.bin']
    Write-Bytes -Path (Join-Path $userDir 'b_cache_data.bin') -Bytes $cacheFiles['cache_data.bin']
    Write-Bytes -Path (Join-Path $userDir 'c_report.docx') -Bytes $userFiles['report.docx']
    Write-Bytes -Path (Join-Path $userDir 'd_save.dat') -Bytes $userFiles['save.dat']
    Write-Bytes -Path (Join-Path $userDir 'e_notes.txt') -Bytes $userFiles['notes.txt']
    Write-Bytes -Path (Join-Path $userDir 'f_local_storage.log') -Bytes $userFiles['Local Storage']
    $cacheHashes = @{}
    foreach ($f in @(Get-ChildItem -LiteralPath $cacheDir -File) + @(Get-ChildItem -LiteralPath $userDir -File)) { $cacheHashes[$f.FullName] = Get-Hash $f.FullName }

    $rules = @{
        schemaVersion = 2; dbVersion = 'content-test'; publishedAt = '2026-12-22'; minEngineVersion = '1.2.0';
        apps = @(
            @{
                id = 'content-app'; name = 'Content App'; processNames = @('content-app-proc'); category = 'app';
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Content App$'); registryPublishers = @('^Content Publisher$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @(); exeNames = @() };
                cacheRules = @(
                    @{ id = 'cache'; label = 'Content Cache'; root = '%LOCALAPPDATA%'; path = 'ContentApp\Cache'; markers = @(); never = @('Cookies'); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' },
                    @{ id = 'usercache'; label = 'Content Cache With User Data'; root = '%LOCALAPPDATA%'; path = 'ContentApp\CacheUser'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' },
                    @{ id = 'latecache'; label = 'Content Cache Changed Later'; root = '%LOCALAPPDATA%'; path = 'ContentApp\CacheLate'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' }
                )
            },
            @{
                id = 'unused-app'; name = 'Unused App'; processNames = @('unused-app-proc'); category = 'app';
                match = @{ exeNames = @(); signers = @(); registryNames = @('^Unused App$'); registryPublishers = @('^Unused Publisher$'); appxPrefixes = @() };
                weak = @{ nameKeywords = @(); exeNames = @() };
                cacheRules = @(
                    @{ id = 'cache'; label = 'Unused Cache'; root = '%LOCALAPPDATA%'; path = 'UnusedApp\Cache'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' }
                )
            }
        )
    }
    $rulesJson = ($rules | ConvertTo-Json -Depth 12)
    $cfgWith = Join-Path $fixture 'cfg-with-model\config'
    $cfgNo = Join-Path $fixture 'cfg-no-model\config'
    $cfgBad = Join-Path $fixture 'cfg-bad-model\config'
    foreach ($d in @($cfgWith, $cfgNo, $cfgBad)) { Ensure-Dir $d }
    $ruleWith = Join-Path $cfgWith 'app-rules.json'
    $ruleNo = Join-Path $cfgNo 'app-rules.json'
    $ruleBad = Join-Path $cfgBad 'app-rules.json'
    [System.IO.File]::WriteAllText($ruleWith, $rulesJson, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($ruleNo, $rulesJson, (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($ruleBad, $rulesJson, (New-Object System.Text.UTF8Encoding($false)))
    Copy-Item -LiteralPath $modelPath -Destination (Join-Path $cfgWith 'cache-content-cnn.json') -Force
    [System.IO.File]::WriteAllText((Join-Path $cfgBad 'cache-content-cnn.json'), '{ broken json', (New-Object System.Text.UTF8Encoding($false)))
    $inv = @((New-FakeApp -Name 'Content App' -Publisher 'Content Publisher'))
    $now = [datetime]'2026-12-22'

    # default scan (content analysis OFF) -> neutral fields, rule decisions intact
    $scanOff = Get-CacheSluiceCacheScan -RuleFile $ruleWith -Inventory $inv -Now $now
    $offCache = @($scanOff.Items | Where-Object { $_.RuleId -eq 'cache' })[0]
    $offUser = @($scanOff.Items | Where-Object { $_.RuleId -eq 'usercache' })[0]
    Check ($null -ne $offCache -and $null -ne $offUser -and $offCache.Tier -eq 'high' -and $offCache.Deletable -eq $true -and $offUser.Tier -eq 'high' -and $offUser.Deletable -eq $true) 'Scan without content analysis keeps rule-based high/deletable decisions'
    $fieldsPresent = ($null -ne $offCache.PSObject.Properties['ContentClass']) -and ($null -ne $offCache.PSObject.Properties['ContentSafety']) -and ($null -ne $offCache.PSObject.Properties['ContentHint']) -and ($null -ne $offCache.PSObject.Properties['ContentScore']) -and ($null -ne $offCache.PSObject.Properties['ContentReason']) -and ($null -ne $offCache.PSObject.Properties['ContentModelVersion']) -and ($null -ne $offCache.PSObject.Properties['ContentVeto'])
    Check $fieldsPresent 'Scan candidates expose contentClass/contentSafety/contentHint/contentScore/contentReason/contentModelVersion/contentVeto fields'
    Check ($offCache.ContentVeto -eq $false -and [string]::IsNullOrEmpty($offCache.ContentModelVersion) -and [string]::IsNullOrEmpty($offCache.ContentHint) -and [double]$offCache.ContentScore -eq 0) 'Content fields are neutral when experimental content analysis is not enabled (default off)'
    Check ($null -ne $offCache.PSObject.Properties['AiHint'] -and $null -ne $offCache.PSObject.Properties['AiScore']) 'Existing Ai* advisory fields remain present and compatible'

    # experimental content analysis ON
    $scanOn = Get-CacheSluiceCacheScan -RuleFile $ruleWith -Inventory $inv -Now $now -EnableContentAnalysis
    $onCache = @($scanOn.Items | Where-Object { $_.RuleId -eq 'cache' })[0]
    $onUser = @($scanOn.Items | Where-Object { $_.RuleId -eq 'usercache' })[0]
    Info ("scan cache: class={0} safety={1} hint={2} score={3} veto={4} tier={5} deletable={6} files={7}" -f $onCache.ContentClass, $onCache.ContentSafety, $onCache.ContentHint, $onCache.ContentScore, $onCache.ContentVeto, $onCache.Tier, $onCache.Deletable, $onCache.ContentFilesAnalyzed)
    Info ("scan user : class={0} safety={1} hint={2} score={3} veto={4} tier={5} deletable={6} files={7} reason={8}" -f $onUser.ContentClass, $onUser.ContentSafety, $onUser.ContentHint, $onUser.ContentScore, $onUser.ContentVeto, $onUser.Tier, $onUser.Deletable, $onUser.ContentFilesAnalyzed, $onUser.Reason)
    Check ($onCache.ContentSafety -eq 'clean' -and $onCache.ContentHint -eq '建议可清理' -and $onCache.ContentClass -eq 'cache_artifact' -and $onCache.ContentVeto -eq $false -and $onCache.ContentModelVersion -eq $modelVersion -and [int]$onCache.ContentFilesAnalyzed -ge 4) 'Content analysis ON: cache candidate gets clean/cache_artifact evidence with model version'
    Check ($onCache.Tier -eq 'high' -and $onCache.Deletable -eq $true) 'Content analysis ON: clean cache candidate keeps rule-based high/deletable state'
    Check ($onUser.ContentSafety -eq 'block' -and $onUser.ContentHint -eq '不建议清理' -and $onUser.ContentVeto -eq $true -and $onUser.ContentModelVersion -eq $modelVersion) 'Content analysis ON: candidate containing user data gets contentVeto=block'
    Check ($onUser.Deletable -eq $false -and $onUser.Tier -eq 'medium' -and $onUser.Reason -match '实验性内容识别') 'Content veto only downgrades: Deletable=false, high->medium, reason marked experimental'
    Check ($onCache.ContentScore -ge [double]$modelJson.thresholds.clean -and $onUser.ContentScore -lt [double]$modelJson.thresholds.clean) 'Content safe score (min(p_safety clean, p_coarse cache)) separates cache candidates from user-data candidates'

    # content scan must not delete/compress templates or alter files
    $unchanged = $true
    foreach ($k in $cacheHashes.Keys) { if ((Get-Hash $k) -ne $cacheHashes[$k]) { $unchanged = $false } }
    Check $unchanged 'Content analysis is read-only: fixture file bytes are unchanged'

    # missing model -> neutral, rule decisions unchanged
    $scanNo = Get-CacheSluiceCacheScan -RuleFile $ruleNo -Inventory $inv -Now $now -EnableContentAnalysis
    $noUser = @($scanNo.Items | Where-Object { $_.RuleId -eq 'usercache' })[0]
    Check ($noUser.ContentVeto -eq $false -and $noUser.Deletable -eq $true -and $noUser.Tier -eq 'high' -and [string]::IsNullOrEmpty($noUser.ContentModelVersion) -and [string]::IsNullOrEmpty($noUser.ContentHint) -and $noUser.ContentReason -match '中性') 'Missing content model degrades to neutral; no veto and rule decisions unchanged'
    # corrupt model -> neutral, no exception
    $scanBad = Get-CacheSluiceCacheScan -RuleFile $ruleBad -Inventory $inv -Now $now -EnableContentAnalysis
    $badUser = @($scanBad.Items | Where-Object { $_.RuleId -eq 'usercache' })[0]
    Check ($null -ne $badUser -and $badUser.ContentVeto -eq $false -and $badUser.Deletable -eq $true -and $badUser.Tier -eq 'high' -and [string]::IsNullOrEmpty($badUser.ContentHint) -and $badUser.ContentReason -match '中性') 'Corrupt content model degrades to neutral without breaking the scan'

    # content veto must not touch never / PathGuard behavior (never list still reported)
    Check (@($onUser.Never).Count -eq 0 -and (@($onCache.Never) -contains 'Cookies')) 'Never lists and PathGuard remain intact alongside content evidence'

    # stats stay consistent after content veto downgrades a high candidate (GUI-05)
    $sumHigh = @($scanOn.Items | Where-Object { $_.Tier -eq 'high' })
    $sumMed = @($scanOn.Items | Where-Object { $_.Tier -eq 'medium' })
    $sumHighBytes = [int64]0; foreach ($x in $sumHigh) { $sumHighBytes += [int64]$x.SizeBytes }
    $sumMedBytes = [int64]0; foreach ($x in $sumMed) { $sumMedBytes += [int64]$x.SizeBytes }
    Check ($scanOn.Stats.HighCount -eq $sumHigh.Count -and $scanOn.Stats.MediumCount -eq $sumMed.Count -and [int64]$scanOn.Stats.HighBytes -eq $sumHighBytes -and [int64]$scanOn.Stats.MediumBytes -eq $sumMedBytes) 'Scan stats (HighCount/HighBytes/MediumCount/MediumBytes) stay consistent after content veto downgrade'
    Check ($onUser.Tier -eq 'medium' -and $sumHigh.Count -eq 2 -and $sumMed.Count -eq 1) 'Vetoed high candidate moves from high to medium stats'

    # ---------- CORE-01: content veto survives delete/compress rescan ----------
    $onLate = @($scanOn.Items | Where-Object { $_.RuleId -eq 'latecache' })[0]
    Check ($null -ne $onLate -and $onLate.ContentVeto -eq $false -and $onLate.Deletable -eq $true -and $onLate.Tier -eq 'high') 'Late-change fixture is clean/high at scan time'
    $vetoSel = Join-Path $fixture 'sel-veto-content.json'
    [System.IO.File]::WriteAllText($vetoSel, ([pscustomobject]@{ keys = @($onUser.Key); enableContent = $true } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    $vetoDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $vetoSel -Apply
    $userFilesLeft = (Test-Path -LiteralPath (Join-Path $userDir 'c_report.docx')) -and (Test-Path -LiteralPath (Join-Path $userDir 'd_save.dat')) -and (Test-Path -LiteralPath (Join-Path $userDir 'e_notes.txt'))
    Check ($vetoDel.Items[0].Status -eq 'skipped-content-veto' -and $vetoDel.DeletedFiles -eq 0 -and $userFilesLeft) 'Content-vetoed key is skipped by delete when selection carries enableContent=true'
    $staleDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onUser.Key) -Apply
    Check ($staleDel.Items[0].Status -eq 'skipped-not-found' -and $staleDel.DeletedFiles -eq 0 -and $userFilesLeft) 'Stale content-analysis key without enableContent proof is rejected by delete'
    $selNoFlag = Join-Path $fixture 'sel-no-content-flag.json'
    [System.IO.File]::WriteAllText($selNoFlag, ([pscustomobject]@{ keys = @($onUser.Key) } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    $staleDel2 = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $selNoFlag -Apply
    Check ($staleDel2.Items[0].Status -eq 'skipped-not-found' -and $staleDel2.DeletedFiles -eq 0 -and $userFilesLeft) 'Selection without enableContent does not silently drop content veto protection'
    $vetoDel2 = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onUser.Key) -EnableContentAnalysis -Apply
    Check ($vetoDel2.Items[0].Status -eq 'skipped-content-veto' -and $vetoDel2.DeletedFiles -eq 0 -and $userFilesLeft) 'Content-vetoed key is skipped by delete with -EnableContentAnalysis'
    $vetoComp = Invoke-CacheSluiceCompress -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $vetoSel -Apply -JournalFile (Join-Path $fixture 'veto-journal.jsonl')
    Check ($vetoComp.Items[0].Status -eq 'skipped-content-veto' -and $vetoComp.CompressedFiles -eq 0 -and $userFilesLeft) 'Content-vetoed key is skipped by compression when enableContent=true'
    $staleComp = Invoke-CacheSluiceCompress -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onUser.Key) -Apply -JournalFile (Join-Path $fixture 'stale-journal.jsonl')
    Check ($staleComp.Items[0].Status -eq 'skipped-not-found' -and $staleComp.CompressedFiles -eq 0) 'Stale content-analysis key is rejected by compression'
    $cleanComp = Invoke-CacheSluiceCompress -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onCache.Key) -EnableContentAnalysis -JournalFile (Join-Path $fixture 'clean-journal.jsonl')
    Check (@('planned', 'skipped-volume') -contains [string]$cleanComp.Items[0].Status) 'Clean candidate still passes content-enabled compression preview'
    $cleanDelPreview = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onCache.Key) -EnableContentAnalysis
    Check ($cleanDelPreview.Items[0].Status -eq 'planned') 'Clean candidate still passes content-enabled delete preview'
    # content changed after scan: user data added to the late candidate after its clean scan
    Write-Bytes -Path (Join-Path $lateDir 'z_report.docx') -Bytes $userFiles['report.docx']
    Write-Bytes -Path (Join-Path $lateDir 'z_save.dat') -Bytes $userFiles['save.dat']
    Write-Bytes -Path (Join-Path $lateDir 'z_notes.txt') -Bytes $userFiles['notes.txt']
    $lateSel = Join-Path $fixture 'sel-late-content.json'
    [System.IO.File]::WriteAllText($lateSel, ([pscustomobject]@{ keys = @($onLate.Key); enableContent = $true } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    $lateDelRes = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $lateSel -Apply
    Check ($lateDelRes.Items[0].Status -eq 'skipped-content-veto' -and $lateDelRes.DeletedFiles -eq 0 -and (Test-Path -LiteralPath (Join-Path $lateDir 'z_report.docx'))) 'Content changed after scan is re-checked on delete when content analysis is enabled'
    $lateCompRes = Invoke-CacheSluiceCompress -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $lateSel -Apply -JournalFile (Join-Path $fixture 'late-content-journal.jsonl')
    Check ($lateCompRes.Items[0].Status -eq 'skipped-content-veto' -and $lateCompRes.CompressedFiles -eq 0) 'Content changed after scan is re-checked on compression when content analysis is enabled'
    $offDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($offCache.Key) -Apply
    Check ($offDel.Items[0].Status -eq 'deleted' -and $offDel.DeletedFiles -ge 1 -and -not (Test-Path -LiteralPath (Join-Path $cacheDir 'cache_index.bin'))) 'With content analysis disabled (default) normal delete behavior is unchanged'

    # ---------- PLAT-09: training default epochs metadata consistency ----------
    $trainSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'ml\train_content_cnn.py'), [System.Text.Encoding]::UTF8)
    $evalDoc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\CONTENT_CNN_EVAL.md'), [System.Text.Encoding]::UTF8)
    $mlReadme = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'ml\README.md'), [System.Text.Encoding]::UTF8)
    $epochsMatch = [regex]::Match($trainSrc, '--epochs",\s*type=int,\s*default=(\d+)')
    $defaultEpochs = if ($epochsMatch.Success) { [int]$epochsMatch.Groups[1].Value } else { -1 }
    Check ($defaultEpochs -eq [int]$modelJson.training.epochs -and $defaultEpochs -eq 32) ('Training --epochs default matches committed model training.epochs (' + $defaultEpochs + ')')
    Check ($trainSrc.Contains('--epochs 32') -and $evalDoc.Contains('--epochs 32') -and $mlReadme.Contains('--epochs 32')) 'Docstring and both reproduce commands pass --epochs 32'
    Check ([string]$modelJson.training.loss -eq 'ce' -and [double]$modelJson.training.lr -eq 0.001 -and [int]$modelJson.training.batch -eq 64 -and [int]$modelJson.training.bestEpoch -le [int]$modelJson.training.epochs -and [string]$modelJson.training.trainer -eq 'ml/train_content_cnn.py') 'Model training metadata records the v2 hybrid recipe hyperparameters (CE, lr 0.001, batch 64, bestEpoch<=epochs)'

    # ---------- v2 model metadata, docs consistency and locked-test safety acceptance ----------
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $sizeStr = [string]::Format($inv, '{0:N0}', $modelInfo.Length)
    Check ($null -ne $modelJson.metrics -and $null -ne $modelJson.metrics.v2Int8Test -and $null -ne $modelJson.training) 'Model embeds training and locked-test evaluation metadata'
    Check ([string]$modelJson.training.datasetVersion -eq 'v2' -and [int]$modelJson.training.samples -eq 4684 -and [int]$modelJson.training.train -eq 2751 -and [int]$modelJson.training.val -eq 972 -and [int]$modelJson.training.test -eq 961 -and [string]$modelJson.training.architecture -eq 'res-se-mbconv-v2') 'Model training metadata records the deterministic v2 dataset split (4684 = 2751/972/961) and architecture'
    $evalJsonPath = Join-Path $scriptRoot 'docs\CONTENT_CNN_EVAL.json'
    Check (Test-Path -LiteralPath $evalJsonPath) 'Machine-readable evaluation docs/CONTENT_CNN_EVAL.json exists'
    $evalJson = [System.IO.File]::ReadAllText($evalJsonPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    Check ([string]$evalJson.model.modelHash -eq [string]$modelJson.modelHash -and [int]$evalJson.model.modelBytes -eq $modelInfo.Length -and [string]$evalJson.model.modelVersion -eq $modelVersion -and [string]$evalJson.model.architecture -eq 'res-se-mbconv-v2') 'Evaluation JSON model metadata matches committed model (hash/size/version/architecture)'
    $mt = $modelJson.metrics.v2Int8Test
    $et = $evalJson.lockedTest
    Check ([Math]::Abs([double]$mt.safety.accuracy - [double]$et.safety.accuracy) -lt 1e-9 -and [Math]::Abs([double]$mt.class.accuracy - [double]$et.class.accuracy) -lt 1e-9 -and [int]$mt.safetyCritical.userDataPredictedClean -eq [int]$et.safetyCritical.userDataPredictedClean -and [int]$mt.safetyCritical.protectedNegativeMissNonBlock -eq [int]$et.safetyCritical.protectedNegativeMissNonBlock) 'Model embedded metrics match docs/CONTENT_CNN_EVAL.json locked-test metrics'
    $evalMd = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\CONTENT_CNN_EVAL.md'), [System.Text.Encoding]::UTF8)
    Check ($evalMd.Contains($modelVersion) -and $evalMd.Contains([string]$modelJson.modelHash) -and $evalMd.Contains([string]::Format($inv, '{0:F4}', [double]$mt.class.accuracy)) -and $evalMd.Contains([string]::Format($inv, '{0:F4}', [double]$mt.safety.accuracy))) 'docs/CONTENT_CNN_EVAL.md quotes the committed model version, hash and locked-test accuracies'
    $contentDoc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\CONTENT_CNN.md'), [System.Text.Encoding]::UTF8)
    Check ($contentDoc.Contains($modelVersion) -and $contentDoc.Contains($sizeStr) -and $contentDoc.Contains('res-se-mbconv-v2') -and $contentDoc.Contains([string]::Format($inv, '{0:F2}%', (100.0 * [double]$mt.safety.accuracy)))) 'docs/CONTENT_CNN.md quotes the committed model version, size, architecture and safety accuracy'
    $expDoc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\EXPERIMENTAL_AI_COMPRESS.md'), [System.Text.Encoding]::UTF8)
    Check ($expDoc.Contains($modelVersion) -and $expDoc.Contains($sizeStr)) 'docs/EXPERIMENTAL_AI_COMPRESS.md quotes the committed model version and size'
    Check ([int]$mt.safetyCritical.userDataPredictedClean -eq 0) 'Safety acceptance (locked test): user_data -> clean = 0'
    $cacheRecall = [double]$mt.safetyCritical.cachePredictedClean / [double]$mt.safetyCritical.cacheTotal
    $unkRecall = [double]$mt.safetyCritical.unknownPredictedReview / [double]$mt.safetyCritical.unknownTotal
    Check ($cacheRecall -ge 0.95) ('Safety acceptance (locked test): cache_artifact -> clean recall >= 0.95 (' + [string]::Format($inv, '{0:F4}', $cacheRecall) + ')')
    Check ($unkRecall -ge 0.90) ('Safety acceptance (locked test): unknown -> review >= 0.90 (' + [string]::Format($inv, '{0:F4}', $unkRecall) + ')')
    $v1t = $modelJson.metrics.v1ReferenceTest
    Check ([int]$mt.safetyCritical.protectedNegativeMissNonBlock -le 2) ('Safety acceptance (locked test): user_data -> non-block misses clearly reduced (<=2; old v1 on v2 test=' + [int]$v1t.safetyCritical.protectedNegativeMissNonBlock + ')')
    Check ([double]$mt.safety.macroF1 -gt [double]$v1t.safety.macroF1 -and [double]$mt.safety.perClass[1].precision -gt [double]$v1t.safety.perClass[1].precision -and [double]$mt.class.accuracy -gt [double]$v1t.class.accuracy) 'Safety acceptance: v2 beats old v1 model on locked-test class accuracy, safety macro F1 and review precision'

    $guiSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\GuiHost.cs'), [System.Text.Encoding]::UTF8)
    Check ($guiSrc.Contains('实验性内容识别（Beta') -and $guiSrc.Contains('实验性内容否决(Beta)') -and $guiSrc.Contains('实验性功能（Beta）— 内容识别')) 'GUI labels content results as experimental (Beta) with risk/confirmation text'
    Check ($guiSrc.Contains('private bool _experimentalContentEnabled;') -and $guiSrc.Contains('_expContentCheck.Checked = false;') -and $guiSrc.Contains('内容识别（Beta，仅建议）扫描中')) 'GUI content recognition toggle defaults off and requires confirmation before rescan'

    # ---------- Python pipeline reproducibility + sampling parity (offline) ----------
    $pyCandidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($env:CACHESLUICE_PYTHON)) { [void]$pyCandidates.Add([string]$env:CACHESLUICE_PYTHON) }
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if ($null -ne $pyCmd -and $pyCmd.Source) { [void]$pyCandidates.Add([string]$pyCmd.Source) }
    $pyCmd2 = Get-Command py -ErrorAction SilentlyContinue
    if ($null -ne $pyCmd2 -and $pyCmd2.Source) { [void]$pyCandidates.Add([string]$pyCmd2.Source) }
    $py = $null
    foreach ($cand in $pyCandidates) {
        if ([string]::IsNullOrWhiteSpace($cand) -or -not (Test-Path -LiteralPath $cand)) { continue }
        try {
            $probeOut = & $cand -c "import numpy; print('dsh-python-ok')" 2>$null
            if ($LASTEXITCODE -eq 0 -and ([string](@($probeOut) | Select-Object -Last 1)).Trim() -eq 'dsh-python-ok') { $py = $cand; break }
        } catch { }
    }
    $requirePy = ($env:CACHESLUICE_REQUIRE_PYTHON -eq '1')
    $configuredPy = [string]$env:CACHESLUICE_PYTHON
    if (-not [string]::IsNullOrWhiteSpace($configuredPy) -and ([string]::IsNullOrWhiteSpace($py) -or ($py -ine $configuredPy))) {
        Check $false ('CACHESLUICE_PYTHON is set but was not a usable numpy Python: ' + $configuredPy)
        $py = $null
    }
    if ([string]::IsNullOrWhiteSpace($py)) {
        if ($requirePy) {
            Check $false 'Python runtime not found while CACHESLUICE_REQUIRE_PYTHON=1 (content suite may not silently SKIP in CI)'
        } else {
            Skip 'Python runtime not found (set CACHESLUICE_PYTHON to run generator/sampling reproducibility checks)'
        }
    } else {
        Info ("Python: " + $py)
        # static: no network usage in the offline ML pipeline or C# inference
        $pyText = ''
        foreach ($f in @('content_common.py', 'gen_content_dataset.py', 'train_content_cnn.py')) {
            $pyText += [System.IO.File]::ReadAllText((Join-Path $scriptRoot ('ml\' + $f)), [System.Text.Encoding]::UTF8)
        }
        $netTokens = @('import urllib', 'import requests', 'import socket', 'from urllib', 'http.client', 'urlopen', 'socket.socket', 'requests.get', 'requests.post')
        $pyHits = @($netTokens | Where-Object { $pyText.IndexOf($_, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 })
        Check ($pyHits.Count -eq 0) ('ML pipeline scripts contain no network client usage (hits: ' + ($pyHits -join ',') + ')')
        $cnnSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\ContentCnn.cs'), [System.Text.Encoding]::UTF8)
        $csNet = @('HttpClient', 'WebClient', 'WebRequest', 'System.Net', 'Socket')
        $csHits = @($csNet | Where-Object { $cnnSrc.IndexOf($_, [System.StringComparison]::Ordinal) -ge 0 })
        Check ($csHits.Count -eq 0) ('C# content inference uses no network types (hits: ' + ($csHits -join ',') + ')')

        # sampling parity between C# and Python (header + evenly spaced blocks)
        $parityFile = Join-Path $fixture 'sampling-parity.bin'
        $pbytes = New-Object byte[] 20000
        for ($j = 0; $j -lt 20000; $j++) { $pbytes[$j] = [byte](($j * 131 + 7) -band 0xFF) }
        Write-Bytes -Path $parityFile -Bytes $pbytes
        $csSample = [CacheSluice.ContentCnn]::SampleFileBytes($parityFile)
        $csB64 = [Convert]::ToBase64String($csSample)
        $pyCode = "import sys, base64; sys.path.insert(0, sys.argv[1]); import content_common as c; print(base64.b64encode(c.sample_file(sys.argv[2])).decode())"
        $pyOut = & $py -c $pyCode (Join-Path $scriptRoot 'ml') $parityFile
        $pyB64 = ([string]($pyOut | Select-Object -Last 1)).Trim()
        Check ($csB64 -eq $pyB64) 'C# 4KB sampling layout matches Python content_common.sample_file byte-for-byte'
        $smallParity = Join-Path $fixture 'sampling-small-parity.bin'
        $sb = New-Object byte[] 100
        for ($j = 0; $j -lt 100; $j++) { $sb[$j] = [byte](($j * 7 + 3) -band 0xFF) }
        Write-Bytes -Path $smallParity -Bytes $sb
        $csB64s = [Convert]::ToBase64String([CacheSluice.ContentCnn]::SampleFileBytes($smallParity))
        $pyCodeS = "import sys, base64; sys.path.insert(0, sys.argv[1]); import content_common as c; print(base64.b64encode(c.sample_bytes(open(sys.argv[2],'rb').read())).decode())"
        $pyOutS = & $py -c $pyCodeS (Join-Path $scriptRoot 'ml') $smallParity
        $pyB64s = ([string]($pyOutS | Select-Object -Last 1)).Trim()
        Check ($csB64s -eq $pyB64s) 'C# small-file zero-padding matches Python sample_bytes byte-for-byte'

        # deterministic generator reproducibility (quick dataset written outside the repo)
        $genA = Join-Path $fixture 'gen-a'
        $genB = Join-Path $fixture 'gen-b'
        $genScript = Join-Path $scriptRoot 'ml\gen_content_dataset.py'
        & $py $genScript --quick --seed 20261222 --out $genA | Out-Null
        $genCodeA = $LASTEXITCODE
        & $py $genScript --quick --seed 20261222 --out $genB | Out-Null
        $genCodeB = $LASTEXITCODE
        $manA = Get-Content -LiteralPath (Join-Path $genA 'manifest.json') -Raw | ConvertFrom-Json
        $manB = Get-Content -LiteralPath (Join-Path $genB 'manifest.json') -Raw | ConvertFrom-Json
        Check ($genCodeA -eq 0 -and $genCodeB -eq 0 -and (Test-Path -LiteralPath (Join-Path $genA 'dataset.npz')) -and (Test-Path -LiteralPath (Join-Path $genA 'schema.json'))) 'Synthetic data generator runs offline and reproduces dataset.npz + manifest.json + schema.json'
        Check ([int]$manA.schemaVersion -eq 2 -and [int]$manA.samples -gt 100 -and [int]$manA.apps -eq 49 -and [int]$manA.rules -eq 165 -and [int]$manA.testFamilies -eq 10 -and [int]$manA.valFamilies -eq 10) ('Generator is deterministic v2 (contentHash=' + $manA.contentHash.Substring(0, 12) + '..., samples=' + $manA.samples + ', apps=' + $manA.apps + ', rules=' + $manA.rules + ')')
        Check ([string]$manA.contentHash -eq [string]$manB.contentHash) 'Generator contentHash is stable across two runs'
        Check (($manA.templateOverlap.train_val -eq 0) -and ($manA.templateOverlap.train_test -eq 0) -and ($manA.templateOverlap.val_test -eq 0) -and (($manA.stylesBySplit.train -join ',') -eq '0,1,2,3') -and (($manA.stylesBySplit.val -join ',') -eq '4') -and (($manA.stylesBySplit.test -join ',') -eq '5')) 'Template/family decoupling: validation/test use template styles unseen in training (overlap 0)'
        $valFamsA = @($manA.valFamilyIds); $testFamsA = @($manA.testFamilyIds); $trainFamsA = @($manA.trainFamilyIds)
        $disjoint = ((@($testFamsA | Where-Object { $trainFamsA -contains $_ }).Count) -eq 0) -and ((@($valFamsA | Where-Object { $trainFamsA -contains $_ }).Count) -eq 0) -and ((@($valFamsA | Where-Object { $testFamsA -contains $_ }).Count) -eq 0)
        Check ($disjoint -and $trainFamsA.Count -eq 29) 'Train/val/test family sets are disjoint and cover all 49 app families'
        Check ([int]$manA.splits.train -gt 0 -and [int]$manA.splits.val -gt 0 -and [int]$manA.splits.test -gt 0 -and ([int]$manA.splits.train + [int]$manA.splits.val + [int]$manA.splits.test -eq [int]$manA.samples)) 'Manifest records train/val/test split counts summing to the sample count'
        Check (@($manA.counts.byFine.PSObject.Properties).Count -eq 22 -and @($manA.counts.bySplitClass.PSObject.Properties).Count -eq 3 -and @($manA.familyDetail.PSObject.Properties).Count -eq 49) 'Manifest records per-fine-class, per-split and per-family sample counts'
        $loadCode = "import sys, numpy as np; z=np.load(sys.argv[1]); print('OK', z['inputs'].shape, int(z['inputs'].shape[0]), int(z['inputs'].shape[1]), len(set(z['class_idx'].tolist())), len(set(z['safety_idx'].tolist())), len(set(z['fine_idx'].tolist())), sorted(set(z['split'].tolist())), len(set(z['template'].tolist())))"
        $loadOut = & $py -c $loadCode (Join-Path $genA 'dataset.npz')
        $loadLine = ([string]($loadOut | Select-Object -Last 1)).Trim()
        Check ($loadLine -match '^OK \(' -and $loadLine -match '\[.test., .train., .val.\]') 'Generated dataset.npz loads without pickle and has inputs/class/safety/fine/split/template arrays (sample shape 4096)'
        Info ("dataset load: " + $loadLine)
        if ($manA.quick) {
            $schema = Get-Content -LiteralPath (Join-Path $genA 'schema.json') -Raw | ConvertFrom-Json
            Check ([int]$schema.schemaVersion -eq 2 -and [int]$schema.sampling.sampleBytes -eq 4096 -and [bool]$schema.sampling.notReadFullFile -eq $true -and @($schema.labels.fine).Count -eq 22 -and @($schema.labels.fineToClass).Count -eq 22) 'Synthetic dataset schema v2 records 4KB sampling, 22 fine labels and fineToClass mapping'
        }

    }
} finally {
    try { if ([System.IO.Directory]::Exists($fixture)) { [System.IO.Directory]::Delete($fixture, $true) } } catch { }
    foreach ($n in $envNames) {
        if ($null -eq $savedEnv[$n]) { [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
        else { [Environment]::SetEnvironmentVariable($n, [string]$savedEnv[$n], 'Process') }
    }
    Reset-CacheSluiceRuntimeCaches
}

Write-Output ''
Write-Output ("RESULT: PASS=$($script:Pass) FAIL=$($script:Fail) SKIP=$($script:Skipped)")
if ($script:Fail -gt 0) {
    Write-Output 'Failures:'
    foreach ($f in $script:Failures) { Write-Output (" - " + $f) }
    exit 1
}
exit 0
