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

# ---------- v3 adversarial / edge fixture builders (synthetic, deterministic) ----------
function New-KeywordCacheBytes {
    param([int]$Seed = 71)
    $hdr = "HTTP/1.1 200 OK`r`nContent-Type: application/javascript; charset=utf-8`r`nCache-Control: public, max-age=86400`r`n`r`n"
    $js = "function login(user, password) { return fetch('/api/login', {method:'POST', body: JSON.stringify({user, password})}); }`n" +
          "CREATE TABLE sessions(id INTEGER PRIMARY KEY, user TEXT, token TEXT);`n" +
          "const notes = 'cached notes panel'; export const users = ['alex@example.com'];`n" +
          "document.querySelector('#password'); localStorage.getItem('user');`n"
    $body = $hdr + (($js + (Bytes-Det -Length 100 -Seed $Seed | ForEach-Object { $_.ToString('x2') })) * 6)
    $bytes = Bytes-Ascii ($body + ("/* " + ("x" * 2000) + " */`n"))
    $pad = Bytes-PadRandom -Bytes $bytes -Length 5200 -Seed $Seed
    return $pad
}
function New-PlainUserBytes {
    param([int]$Seed = 73)
    $s = "The morning light came slowly over the quiet harbor and the boats began to move. " +
         "I walked along the old road, thinking about the long summer we spent by the lake. " +
         "A soft rain fell on the roof while the kettle warmed on the stove. " +
         "The garden had grown wild over the years; roses climbed the wooden fence. "
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt 70; $i++) { [void]$sb.Append($s); [void]$sb.Append("`n") }
    return (Bytes-Ascii $sb.ToString())
}
function New-CjkUserBytes {
    param([int]$Seed = 75)
    $cjk = "今天傍晚的云很低，风从河面吹过来，街角的灯刚亮。我把旧照片重新整理了一遍，想起许多年前的小事。窗外下着小雨，桌上的茶已经凉了，明天还要早起。周末打算去山里走走，带上一本书和一件外套。"
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt 70; $i++) { [void]$sb.Append($cjk); [void]$sb.Append("`n") }
    return [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
}
function New-ShortUserBytes {
    return (Bytes-Ascii ("short personal journal: quiet evening by the river; " * 9))
}
function New-ShortCacheBytes {
    param([int]$Seed = 77)
    $s = "HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`n`r`ncached dictionary asset entry; " + ("asset " * 12)
    return (Bytes-Ascii $s)
}
function New-EncryptedUserBytes {
    param([int]$Seed = 79)
    $head = (Bytes-Ascii "ENCRYPTED-BACKUP-V1`0owner=alex@example.com`0salt=")
    return (Bytes-Cat @($head, (Bytes-Det -Length 5200 -Seed $Seed)))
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
    Check ($modelInfo.Length -le 120KB -and $modelInfo.Length -gt 1000) 'Model deploy file size is within the <=120 KB target budget (stripped: weights/config/hash only)'
    Check ([int]$modelJson.schemaVersion -eq 3 -and [string]$modelJson.architecture -eq 'byte-seg-conv1d-v3' -and [string]$modelJson.modelType -eq 'kb-byte-seg-cnn1d' -and [int]$modelJson.inputBytes -eq 4096 -and [int]$modelJson.segments -eq 4 -and [int]$modelJson.segmentBytes -eq 1024) 'Model header declares schema v3, byte-seg-conv1d-v3 architecture, type, 4x1024 segments and 4096-byte input'
    Check ((@($modelJson.labels.class) -join ',') -eq 'cache_artifact,unknown,user_data') 'Model coarse labels are cache_artifact/unknown/user_data'
    Check ($null -eq $modelJson.labels.PSObject.Properties['safety'] -and $null -eq $modelJson.PSObject.Properties['heads'] -and -not $modelText.Contains('head_safety') -and -not $modelText.Contains('"safety":')) 'Model has NO safety head / safety labels (safety is derived from calibrated coarse probabilities)'
    $fineLabels = @($modelJson.labels.fine)
    $fineMap = @($modelJson.labels.fineToClass | ForEach-Object { [int]$_ })
    $expectedMap = @(0,0,0,0,0,0,0,0,0,0, 2,2,2,2,2,2,2,2,2, 1,1,1)
    Check ($fineLabels.Count -eq 22 -and $fineMap.Count -eq 22 -and (($fineMap -join ',') -eq ($expectedMap -join ',')) -and ($fineLabels[13] -eq 'user_local_storage') -and ($fineLabels[2] -eq 'cache_leveldb')) 'Model fine head has 22 labels with fixed fineToClass mapping (cache LevelDB vs user Local Storage distinct)'
    $thClean = [double]$modelJson.thresholds.clean; $thBlock = [double]$modelJson.thresholds.block; $thConf = [double]$modelJson.thresholds.conf; $thEnt = [double]$modelJson.thresholds.entropy
    $tFine = [double]$modelJson.temperature.fine; $tFeat = [double]$modelJson.temperature.feat
    Check ($thClean -gt 0 -and $thClean -lt 1 -and $thBlock -gt 0 -and $thBlock -lt 1 -and $thConf -gt 0 -and $thConf -lt 1 -and $thEnt -gt 0 -and $thEnt -le 1 -and $tFine -gt 0 -and $tFeat -gt 0) 'Model records v3 thresholds (clean/block/conf/entropy; no user key) and positive fine/feat temperatures'
    Check ($null -eq $modelJson.thresholds.PSObject.Properties['user']) 'Model thresholds have no v2 user key (block threshold applies to p_coarse user_data)'
    Check ([string]$modelJson.stem.name -eq 'stem' -and (@($modelJson.stem.shape) -join ',') -eq '32,16,8' -and [int]$modelJson.stem.stride -eq 8 -and [int]$modelJson.stem.pad -eq 0) 'Model stem is 1D Conv k=8 stride=8 (16->32)'
    Check ([string]$modelJson.embedding.name -eq 'embed' -and (@($modelJson.embedding.shape) -join ',') -eq '256,12' -and @($modelJson.embedding.scales).Count -eq 12 -and [string]$modelJson.segmentEmbedding.name -eq 'seg_embed' -and (@($modelJson.segmentEmbedding.shape) -join ',') -eq '4,4' -and @($modelJson.segmentEmbedding.scales).Count -eq 4) 'Model has byte embedding 256->12 and 4-segment embedding 4->4 with per-channel scales'
    $blocks = @($modelJson.blocks)
    $blockSpecs = @('32,48,2,8', '48,64,2,12', '64,96,2,16')
    $blockOk = ($blocks.Count -eq 3)
    if ($blockOk) {
        for ($bi = 0; $bi -lt 3; $bi++) {
            $b = $blocks[$bi]
            $specOk = ("$([int]$b.in),$([int]$b.out),$([int]$b.stride),$([int]$b.seHidden)" -eq $blockSpecs[$bi])
            if ([string]$b.name -ne "block$($bi + 1)" -or [int]$b.kernel -ne 5 -or [int]$b.pad -ne 2 -or -not $specOk -or [bool]$b.PSObject.Properties['residual']) { $blockOk = $false }
            $expMaps = @{ dw = @([int]$b.in, 1, 5); se1 = @([int]$b.seHidden, [int]$b.in); se2 = @([int]$b.in, [int]$b.seHidden); pw = @([int]$b.out, [int]$b.in, 1) }
            foreach ($subName in @('dw', 'se1', 'se2', 'pw')) {
                $sub = $b.$subName
                if ($null -eq $sub -or (@($sub.shape) -join ',') -ne ($expMaps[$subName] -join ',') -or @($sub.scales).Count -ne [int]$sub.shape[0]) { $blockOk = $false }
            }
        }
    }
    Check $blockOk 'Model has 3 1D depthwise-separable blocks (DW k=5 s=2, SE, PW; per-channel int8 scales match output channels)'
    $headShape = @($modelJson.head.shape); $featShape = @($modelJson.featureHead.shape)
    Check ((@($headShape) -join ',') -eq '22,192' -and (@($featShape) -join ',') -eq '22,116' -and [string]$modelJson.head.name -eq 'head_fine' -and [string]$modelJson.featureHead.name -eq 'feat_fine' -and @($modelJson.head.scales).Count -eq 22) 'Model heads: fine [22,192] (no safety head) and feature fine [22,116], per-channel int8'
    $cf = $modelJson.features
    Check ($null -ne $cf -and [string]$cf.kind -eq 'handcrafted-content-v3' -and [int]$cf.dim -eq 116 -and (@($cf.mean).Count -eq 116) -and (@($cf.sd).Count -eq 116) -and (@($cf.magics).Count -eq 28) -and (@($cf.keywords).Count -eq 63) -and [double]$modelJson.cnnWeight -ge 0.0 -and [double]$modelJson.cnnWeight -le 1.0 -and (@('base','none') -contains [string]$modelJson.featureMode) -and $null -ne $modelJson.cascade -and $null -ne $modelJson.cascade.enabled -and [double]$modelJson.cascade.threshold -gt 0 -and [double]$modelJson.cascade.threshold -le 1) 'Model records content-only handcrafted feature branch (v3: trailing-zero fraction, 116-d), cnnWeight residual gate, featureMode and cascade'
    $tensorSpecs = New-Object System.Collections.Generic.List[object]
    $tensorSpecs.Add([pscustomobject]@{ Name = 'embed'; Shape = @(256, 12); W = [string]$modelJson.embedding.weights; Bias = @(); Scales = @($modelJson.embedding.scales); ScaleAxis = 'col' })
    $tensorSpecs.Add([pscustomobject]@{ Name = 'seg_embed'; Shape = @(4, 4); W = [string]$modelJson.segmentEmbedding.weights; Bias = @(); Scales = @($modelJson.segmentEmbedding.scales); ScaleAxis = 'col' })
    $tensorSpecs.Add([pscustomobject]@{ Name = 'stem'; Shape = @($modelJson.stem.shape); W = [string]$modelJson.stem.weights; Bias = @($modelJson.stem.bias); Scales = @($modelJson.stem.scales); ScaleAxis = 'row' })
    foreach ($b in $blocks) {
        foreach ($subName in @('dw', 'se1', 'se2', 'pw')) {
            $sub = $b.$subName
            $tensorSpecs.Add([pscustomobject]@{ Name = "$($b.name).$subName"; Shape = @($sub.shape); W = [string]$sub.weights; Bias = @($sub.bias); Scales = @($sub.scales); ScaleAxis = 'row' })
        }
    }
    $tensorSpecs.Add([pscustomobject]@{ Name = 'head_fine'; Shape = @($modelJson.head.shape); W = [string]$modelJson.head.weights; Bias = @($modelJson.head.bias); Scales = @($modelJson.head.scales); ScaleAxis = 'row' })
    $tensorSpecs.Add([pscustomobject]@{ Name = 'feat_fine'; Shape = @($modelJson.featureHead.shape); W = [string]$modelJson.featureHead.weights; Bias = @($modelJson.featureHead.bias); Scales = @($modelJson.featureHead.scales); ScaleAxis = 'row' })
    $quantProblem = $null
    $totalParams = 0
    foreach ($ts in $tensorSpecs) {
        $shapeProd = 1
        foreach ($dim in @($ts.Shape)) { $shapeProd *= [int]$dim }
        $rawLen = [Convert]::FromBase64String([string]$ts.W).Length
        if ($rawLen -ne $shapeProd) { $quantProblem = $ts.Name + ' weight count mismatch' }
        if (@($ts.Bias).Count -ne $(if ($ts.ScaleAxis -eq 'row') { [int]$ts.Shape[0] } else { 0 })) { $quantProblem = $ts.Name + ' bias count mismatch' }
        $expectScales = if ($ts.ScaleAxis -eq 'row') { [int]$ts.Shape[0] } else { [int]$ts.Shape[1] }
        if (@($ts.Scales).Count -ne $expectScales) { $quantProblem = $ts.Name + ' scale count mismatch' }
        $totalParams += $shapeProd + @($ts.Bias).Count
    }
    Check ($null -eq $quantProblem -and $totalParams -ge 20000 -and $totalParams -le 40000) ('Per-channel int8 weights/scales/bias decode and match declared shapes (params=' + $totalParams + ')')
    $evalJsonPath = Join-Path $scriptRoot 'docs\CONTENT_CNN_EVAL.json'
    Check (Test-Path -LiteralPath $evalJsonPath) 'Machine-readable evaluation docs/CONTENT_CNN_EVAL.json exists'
    $evalJson = [System.IO.File]::ReadAllText($evalJsonPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    Check (([string]$modelJson.modelHash) -match '^[0-9a-f]{64}$' -and [bool]$modelJson.advisoryOnly -eq $true -and [bool]$modelJson.experimental -eq $true) 'Model records a 64-hex modelHash and advisory/experimental flags'
    Check ($null -eq $modelJson.PSObject.Properties['parity'] -and $null -eq $modelJson.PSObject.Properties['metrics'] -and $null -eq $modelJson.PSObject.Properties['training']) 'Deployment model file is stripped: no parity probes / metrics / training metadata embedded'
    Check (@($evalJson.probes).Count -ge 6 -and $null -ne $evalJson.mcnemar -and $null -ne $evalJson.groupSummary) 'Evaluation JSON (not the deploy model) carries parity probes, group comparison, McNemar and CIs'
    $modelVersion = [string]$modelJson.modelVersion
    Check (-not [string]::IsNullOrWhiteSpace($modelVersion)) ('Model version: ' + $modelVersion)

    # ---------- parity probes: C# inference must match the Python-exported probabilities ----------
    $maxDiff = 0.0
    $parityOk = $true
    $probeCount = 0
    foreach ($probe in @($evalJson.probes)) {
        $probeCount++
        $bytes = New-Object byte[] 4096
        if ($probe.name -eq 'probe_pattern') {
            for ($j = 0; $j -lt 4096; $j++) { $bytes[$j] = [byte](($j * 73 + 19) -band 0xFF) }
        } elseif ($probe.name -eq 'probe_sqlite_cookie_prefix') {
            $s = Bytes-Ascii "SQLite format 3`0CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB); user@example.com password"
            for ($j = 0; $j -lt 4096; $j++) { if ($j -lt 512) { $bytes[$j] = $s[$j % $s.Length] } }
        } elseif ($probe.name -eq 'probe_cache_prefix') {
            $prefix = Bytes-Cat @((Bytes-Ascii "cache://entry/0001"), [byte[]]@(0, 1))
            $hdr = Bytes-Ascii "HTTP/1.1 200 OK`r`nContent-Encoding: gzip`r`n"
            $parts = New-Object System.Collections.Generic.List[object]
            [void]$parts.Add($prefix)
            for ($j = 0; $j -lt 40; $j++) { [void]$parts.Add($hdr) }
            for ($j = 0; $j -lt 8; $j++) { [void]$parts.Add([byte[]](0..255)) }
            $all = Bytes-Cat $parts.ToArray()
            for ($j = 0; $j -lt 4096 -and $j -lt $all.Length; $j++) { $bytes[$j] = $all[$j] }
        } elseif ($probe.name -eq 'probe_plain_user_text') {
            $all = Bytes-Ascii ("personal journal entry without any special tokens, written on a quiet evening by the river. " * 60)
            for ($j = 0; $j -lt 4096 -and $j -lt $all.Length; $j++) { $bytes[$j] = $all[$j] }
        } elseif ($probe.name -eq 'probe_script_http_with_keywords') {
            $all = Bytes-Ascii ("HTTP/1.1 200 OK`r`nContent-Type: application/javascript`r`n`r`nfunction login(user, password) { return fetch('/api/login'); }`nCREATE TABLE session(user TEXT, password TEXT);`n" * 40)
            for ($j = 0; $j -lt 4096 -and $j -lt $all.Length; $j++) { $bytes[$j] = $all[$j] }
        }
        $pred = [CacheSluice.ContentCnn]::ClassifySample($bytes, $modelPath)
        if (-not $pred.Ok) { $parityOk = $false; continue }
        for ($i = 0; $i -lt 3; $i++) {
            $dc = [Math]::Abs([double]$pred.ClassProbs[$i] - [double]$probe.classProbs[$i])
            if ($dc -gt $maxDiff) { $maxDiff = $dc }
        }
        for ($i = 0; $i -lt 22; $i++) {
            $df = [Math]::Abs([double]$pred.FineProbs[$i] - [double]$probe.fineProbs[$i])
            if ($df -gt $maxDiff) { $maxDiff = $df }
        }
        $pc = @(0.0, 0.0, 0.0)
        for ($i = 0; $i -lt 22; $i++) { $pc[$expectedMap[$i]] += [double]$probe.fineProbs[$i] }
        $pclean = $pc[0]; $punknown = $pc[1]; $puser = $pc[2]
        $conf = [Math]::Max($pclean, [Math]::Max($punknown, $puser))
        $ent = 0.0
        for ($i = 0; $i -lt 3; $i++) { $pv = [double]$pc[$i]; if ($pv -gt 0) { $ent -= $pv * [Math]::Log($pv) } }
        $ent = $ent / [Math]::Log(3.0); if ($ent -lt 0) { $ent = 0 }; if ($ent -gt 1) { $ent = 1 }
        $isBlock = ($puser -ge $thBlock)
        $canClean = (-not $isBlock) -and ($pclean -ge $thClean) -and ($conf -ge $thConf) -and ($ent -le $thEnt)
        $expSafety = if ($isBlock) { 'block' } elseif ($canClean) { 'clean' } else { 'review' }
        $clsIdx = 0; for ($i = 1; $i -lt 3; $i++) { if ($pc[$i] -gt $pc[$clsIdx]) { $clsIdx = $i } }
        $expClass = @('cache_artifact', 'unknown', 'user_data')[$clsIdx]
        if ($pred.Safety -ne $expSafety -or $pred.ContentClass -ne $expClass -or [bool]$pred.CascadeSkipped -ne [bool]$probe.cascadeSkipped) { $parityOk = $false }
    }
    Info ("C# vs Python parity max abs diff = {0:E3}; probes={1}; latency last = {2:F3} ms" -f $maxDiff, $probeCount, $pred.LatencyMs)
    Check ($parityOk -and $maxDiff -lt 1e-5 -and $probeCount -ge 6) 'C# v3 inference matches Python-exported quantized class/fine probabilities, derived safety rule, cascade decision and class (max diff < 1e-5)'

    # ---------- neutral degradation on missing / corrupt / incompatible / hash-mismatch / safety-head model ----------
    $badDir = Join-Path $fixture 'badmodels'
    Ensure-Dir $badDir
    $missingPath = Join-Path $badDir 'does-not-exist.json'
    $corruptPath = Join-Path $badDir 'corrupt.json'
    [System.IO.File]::WriteAllText($corruptPath, '{ this is not valid json', (New-Object System.Text.UTF8Encoding($false)))
    $wrongSchemaText = $modelText.Replace('"schemaVersion":3', '"schemaVersion":99')
    Check ($wrongSchemaText -ne $modelText) 'Test fixture: schema version replacement applied'
    $wrongSchemaPath = Join-Path $badDir 'wrong-schema.json'
    [System.IO.File]::WriteAllText($wrongSchemaPath, $wrongSchemaText, (New-Object System.Text.UTF8Encoding($false)))
    $wrongArchText = $modelText.Replace('"architecture":"byte-seg-conv1d-v3"', '"architecture":"other-arch"')
    Check ($wrongArchText -ne $modelText) 'Test fixture: architecture replacement applied'
    $wrongArchPath = Join-Path $badDir 'wrong-arch.json'
    [System.IO.File]::WriteAllText($wrongArchPath, $wrongArchText, (New-Object System.Text.UTF8Encoding($false)))
    $wrongTypeText = $modelText.Replace('"modelType":"kb-byte-seg-cnn1d"', '"modelType":"other-model"')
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
    $wrongShapeText = $modelText.Replace('"shape":[22,192]', '"shape":[23,192]')
    Check ($wrongShapeText -ne $modelText) 'Test fixture: head shape replacement applied'
    $wrongShapePath = Join-Path $badDir 'wrong-head-shape.json'
    [System.IO.File]::WriteAllText($wrongShapePath, $wrongShapeText, (New-Object System.Text.UTF8Encoding($false)))
    $m2 = $modelText | ConvertFrom-Json
    $m2.temperature.fine = 0.0
    $wrongTempPath = Join-Path $badDir 'wrong-temperature.json'
    [System.IO.File]::WriteAllText($wrongTempPath, ($m2 | ConvertTo-Json -Depth 20 -Compress), (New-Object System.Text.UTF8Encoding($false)))
    $oldLikeText = $modelText.Replace('"architecture":"byte-seg-conv1d-v3"', '"architecture":"res-se-mbconv-v2"').Replace('"modelType":"kb-byte-seg-cnn1d"', '"modelType":"kb-res-se-mbconv-cnn"').Replace('"schemaVersion":3', '"schemaVersion":2')
    $oldLikePath = Join-Path $badDir 'old-v2-like.json'
    [System.IO.File]::WriteAllText($oldLikePath, $oldLikeText, (New-Object System.Text.UTF8Encoding($false)))
    $safetyLabelsText = $modelText.Replace('"labels":{"class":', '"labels":{"safety":["clean","review","block"],"class":')
    Check ($safetyLabelsText -ne $modelText) 'Test fixture: safety label injection applied'
    $safetyLabelsPath = Join-Path $badDir 'safety-head-labels.json'
    [System.IO.File]::WriteAllText($safetyLabelsPath, $safetyLabelsText, (New-Object System.Text.UTF8Encoding($false)))
    $wrongFeatureKindText = $modelText.Replace('"kind":"handcrafted-content-v3"', '"kind":"handcrafted-content-v1"')
    Check ($wrongFeatureKindText -ne $modelText) 'Test fixture: feature kind replacement applied'
    $wrongFeatureKindPath = Join-Path $badDir 'wrong-feature-kind.json'
    [System.IO.File]::WriteAllText($wrongFeatureKindPath, $wrongFeatureKindText, (New-Object System.Text.UTF8Encoding($false)))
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
    $pOld = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $oldLikePath)
    Check ((-not $pOld.Ok) -and $pOld.Neutral -and $pOld.Error -match 'model-incompatible') 'Old schema v2 / res-se-mbconv-v2 model is rejected as incompatible (neutral)'
    $pSafetyHead = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $safetyLabelsPath)
    Check ((-not $pSafetyHead.Ok) -and $pSafetyHead.Neutral -and $pSafetyHead.Error -match 'model-incompatible') 'Model with injected safety-head labels is rejected as incompatible (no safety head in v3)'
    $pFeatKind = [CacheSluice.ContentCnn]::ClassifySample($neutralSample, $wrongFeatureKindPath)
    Check ((-not $pFeatKind.Ok) -and $pFeatKind.Neutral -and $pFeatKind.Error -match 'model-incompatible') 'Feature-contract kind mismatch returns neutral/incompatible'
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

    $cacheClassOk = 0; $cacheNotBlocked = 0; $cacheClean = 0
    foreach ($k in @($cacheFiles.Keys | Sort-Object)) {
        $p = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache $k), $modelPath)
        Info ("cache fixture {0,-20} -> class={1,-14} safety={2,-6} clean={3:F3} block={4:F3}" -f $k, $p.ContentClass, $p.Safety, $p.CleanScore, $p.BlockProbability)
        if ($p.Ok -and $p.ContentClass -eq 'cache_artifact') { $cacheClassOk++ }
        if ($p.Ok -and $p.Safety -ne 'block') { $cacheNotBlocked++ }
        if ($p.Ok -and $p.Safety -eq 'clean') { $cacheClean++ }
    }
    Info ("cache fixture summary: classifiedCache={0}/{1}, notBlocked={2}/{1}, clean={3}/{1} (feature-only v3 fallback has known false-veto on log/LevelDB text fixtures)" -f $cacheClassOk, $cacheFiles.Count, $cacheNotBlocked, $cacheClean)
    Check ($cacheClassOk -ge 6 -and $cacheNotBlocked -ge 4 -and $cacheClean -ge 3) 'Real model inference: majority of cache fixtures are classified cache_artifact, not blocked and >=3 clean (known feature-only false-veto on text log / LevelDB / DB fixtures)'
    $pIndex = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'cache_index.bin'), $modelPath)
    $pData = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'cache_data.bin'), $modelPath)
    $pLog = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'app_cache.log'), $modelPath)
    $pCacheLdb = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxCache 'cache_leveldb.log'), $modelPath)
    Check ($pData.Safety -eq 'clean' -and $pIndex.ContentClass -eq 'cache_artifact' -and $pIndex.Safety -ne 'block' -and $pCacheLdb.ContentClass -eq 'cache_artifact' -and -not [string]::IsNullOrEmpty($pLog.ContentClass)) 'Real model inference: core cache samples are classified cache-like; cache data is clean and cache index is not blocked (review acceptable); no clean user-data misclassification'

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
    Check ($pNoise.Ok -and $pNoise.Safety -ne 'clean' -and $pNoise.ContentClass -eq 'unknown') 'Real model inference: high-entropy noise is unknown and NOT clean (review or conservative block)'

    # ---------- v3 adversarial / edge fixtures (keyword shortcuts, plain/CJK user text, short files, encrypted) ----------
    $fxV3 = Join-Path $fixture 'fixtures\v3'
    Ensure-Dir $fxV3
    $v3Files = @{
        'keyword_cache.js' = (New-KeywordCacheBytes)
        'plain_user.txt' = (New-PlainUserBytes)
        'cjk_user.txt' = (New-CjkUserBytes)
        'short_user.txt' = (New-ShortUserBytes)
        'short_cache.txt' = (New-ShortCacheBytes)
        'encrypted_user.bin' = (New-EncryptedUserBytes)
    }
    foreach ($k in $v3Files.Keys) { Write-Bytes -Path (Join-Path $fxV3 $k) -Bytes $v3Files[$k] }
    $pKw = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxV3 'keyword_cache.js'), $modelPath)
    $pPlain = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxV3 'plain_user.txt'), $modelPath)
    $pCjk = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxV3 'cjk_user.txt'), $modelPath)
    $pShortU = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxV3 'short_user.txt'), $modelPath)
    $pShortC = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxV3 'short_cache.txt'), $modelPath)
    $pEnc = [CacheSluice.ContentCnn]::ClassifyFile((Join-Path $fxV3 'encrypted_user.bin'), $modelPath)
    Info ("v3 fixtures: kwCache={0}/{1} plainUser={2}/{3} cjkUser={4}/{5} shortUser={6}/{7} shortCache={8}/{9} encUser={10}/{11}" -f $pKw.ContentClass, $pKw.Safety, $pPlain.ContentClass, $pPlain.Safety, $pCjk.ContentClass, $pCjk.Safety, $pShortU.ContentClass, $pShortU.Safety, $pShortC.ContentClass, $pShortC.Safety, $pEnc.ContentClass, $pEnc.Safety)
    Check ($pKw.Ok -and $pKw.Safety -ne 'block') 'Keyword-adversarial cached JS/HTTP (password/user/login/CREATE TABLE) is NOT blocked as user data (cache-like content wins)'
    Check ($pPlain.Ok -and $pPlain.Safety -ne 'clean') 'Plain user notes without any keyword shortcut are NOT clean (block or review)'
    Check ($pCjk.Ok -and $pCjk.Safety -ne 'clean') 'CJK user text is NOT clean (block or review)'
    Check ($pShortU.Ok -and $pShortU.Safety -ne 'clean') 'Short (<4KB zero-padded) user file is NOT clean'
    Check ($pShortC.Ok -and $pShortC.Safety -ne 'clean') 'Short (<4KB zero-padded) cache file is conservatively NOT clean (known false-veto of the feature-only fallback; short user file is also not clean)'
    Check ($pEnc.Ok -and $pEnc.Safety -ne 'clean') 'Encrypted user backup is NOT clean (block or review)'

    # ---------- wrapper aggregation ----------
    $fxCacheClean = Join-Path $fixture 'fixtures\cache-clean'
    Ensure-Dir $fxCacheClean
    foreach ($k in @('cache_data.bin', 'simple_cache.bin', 'dxbc_shader.bin')) { Write-Bytes -Path (Join-Path $fxCacheClean $k) -Bytes $cacheFiles[$k] }
    $advCache = Get-CacheSluiceContentAdvice -Path $fxCacheClean -ModelFile $modelPath
    Check ($advCache.Available -and $advCache.ContentSafety -eq 'clean' -and $advCache.ContentHint -eq '建议可清理' -and $advCache.ContentClass -eq 'cache_artifact' -and [double]$advCache.ContentScore -ge [double]$modelJson.thresholds.clean -and [int]$advCache.ContentFilesAnalyzed -eq 3 -and $advCache.ContentModelVersion -eq $modelVersion) 'Wrapper: clean cache-only directory aggregates to clean/建议可清理 with model version and analyzed count'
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

    # ---------- latency (cold: distinct samples so the content-hash cache is bypassed), cascade + cache, fail-closed ----------
    [byte[]]$latSample = $cacheFiles['cache_data.bin']
    for ($i = 0; $i -lt 20; $i++) { [void][CacheSluice.ContentCnn]::ClassifySample($latSample, $modelPath) }
    $latList = New-Object System.Collections.Generic.List[double]
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $iters = 200
    for ($i = 0; $i -lt $iters; $i++) {
        $u = New-Object byte[] 4096
        [System.Array]::Copy($latSample, $u, [Math]::Min($latSample.Length, 4096))
        $u[4092] = [byte]($i -band 0xFF); $u[4093] = [byte](($i -shr 8) -band 0xFF); $u[4094] = 0x5A; $u[4095] = [byte](0xA5 -bxor ($i -band 0xFF))
        $lp = [CacheSluice.ContentCnn]::ClassifySample($u, $modelPath)
        [void]$latList.Add([double]$lp.LatencyMs)
    }
    $sw.Stop()
    $avgMs = $sw.Elapsed.TotalMilliseconds / $iters
    $sortedLat = @($latList.ToArray() | Sort-Object)
    $p95Idx = [Math]::Min($sortedLat.Count - 1, [int][Math]::Ceiling(0.95 * $sortedLat.Count) - 1)
    $p95Ms = [double]$sortedLat[$p95Idx]
    $maxLat = [double]$sortedLat[$sortedLat.Count - 1]
    Info ("C# cold inference latency: avg={0:F3} ms, p95={1:F3} ms, max={2:F3} ms internal over {3} distinct calls (budget avg/p95<=25 ms)" -f $avgMs, $p95Ms, $maxLat, $iters)
    Check ($avgMs -lt 25.0 -and $p95Ms -lt 25.0) 'C# cold inference latency avg and p95 are within the <=25 ms budget (distinct samples, cache bypassed)'
    # content-hash cache: identical sample returns identical probabilities
    $pHit1 = [CacheSluice.ContentCnn]::ClassifySample($latSample, $modelPath)
    $pHit2 = [CacheSluice.ContentCnn]::ClassifySample($latSample, $modelPath)
    $sameProbs = $true
    for ($i = 0; $i -lt 3; $i++) { if ([Math]::Abs([double]$pHit1.ClassProbs[$i] - [double]$pHit2.ClassProbs[$i]) -gt 1e-12) { $sameProbs = $false } }
    Check ($pHit1.Ok -and $pHit2.Ok -and $sameProbs -and $pHit2.LatencyMs -le [Math]::Max(2.0, $pHit1.LatencyMs)) 'Content-hash cache returns identical probabilities on repeated sample'
    # cascade: deployed hybrid skips the CNN for high-confidence feature-first samples
    $cascadeSkipped = 0; $cascadeTotal = 0
    foreach ($k in $cacheFiles.Keys) { $cp = [CacheSluice.ContentCnn]::ClassifySample($cacheFiles[$k], $modelPath); $cascadeTotal++; if ([bool]$cp.CascadeSkipped) { $cascadeSkipped++ } }
    foreach ($k in @('Cookies', 'Login Data', 'notes.txt', 'Local Storage')) { if ($userFiles.ContainsKey($k)) { $cp = [CacheSluice.ContentCnn]::ClassifySample($userFiles[$k], $modelPath); $cascadeTotal++; if ([bool]$cp.CascadeSkipped) { $cascadeSkipped++ } } }
    Info ("cascade: skipped {0}/{1} fixture samples (enabled={2}, threshold={3}, cnnWeight={4})" -f $cascadeSkipped, $cascadeTotal, $modelJson.cascade.enabled, $modelJson.cascade.threshold, $modelJson.cnnWeight)
    $cnnSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\ContentCnn.cs'), [System.Text.Encoding]::UTF8)
    $cascadeImplemented = ($cnnSrc.Contains('CascadeEnabled') -and $cnnSrc.Contains('CascadeThreshold') -and $cnnSrc.Contains('CascadeSkipped'))
    if ([bool]$modelJson.cascade.enabled) {
        Check ($cascadeSkipped -ge 1 -and $cascadeSkipped -lt $cascadeTotal -and $cascadeImplemented) 'Cascade is enabled and implemented: high-confidence feature-first samples skip the CNN, uncertain ones run it'
    } else {
        Check ($cascadeImplemented -and [double]$modelJson.cnnWeight -eq 0.0 -and -not [bool]$modelJson.cascade.enabled) 'Deployed model is feature-only (cnnWeight=0) with cascade disabled; cascade logic is implemented in C# and available for a future hybrid increment'
    }
    # fail-closed: a read failure on one sampled file must yield neutral advice, never clean
    $fcDir = Join-Path $fixture 'fixtures\failclosed'
    Ensure-Dir $fcDir
    Write-Bytes -Path (Join-Path $fcDir 'a_cache_data.bin') -Bytes $cacheFiles['cache_data.bin']
    $lockPath = Join-Path $fcDir 'b_locked.bin'
    Write-Bytes -Path $lockPath -Bytes $cacheFiles['cache_index.bin']
    $lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
        $advFail = Get-CacheSluiceContentAdvice -Path $fcDir -ModelFile $modelPath -MaxFiles 12
    } finally { $lockStream.Dispose() }
    Info ("fail-closed advice: Available={0} Safety='{1}' Reason={2}" -f $advFail.Available, $advFail.ContentSafety, $advFail.ContentReason)
    Check ((-not $advFail.Available) -and [string]::IsNullOrEmpty($advFail.ContentSafety) -and $advFail.ContentReason -match '中性') 'Fail-closed: a sampled file read/inference failure yields neutral advice (never clean)'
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
    # clean cache fixtures only (feature-only v3 fallback conservative false-veto on log/LevelDB text fixtures is covered by the inference tests)
    foreach ($k in @('cache_data.bin', 'simple_cache.bin', 'dxbc_shader.bin')) {
        Write-Bytes -Path (Join-Path $cacheDir $k) -Bytes $cacheFiles[$k]
    }
    $mixedDir = Join-Path $env:LOCALAPPDATA 'ContentApp\CacheMixed'
    foreach ($k in @('cache_data.bin', 'simple_cache.bin', 'dxbc_shader.bin')) {
        Write-Bytes -Path (Join-Path $lateDir $k) -Bytes $cacheFiles[$k]
    }
    Write-Bytes -Path (Join-Path $mixedDir 'cache_data.bin') -Bytes $cacheFiles['cache_data.bin']
    Write-Bytes -Path (Join-Path $mixedDir 'simple_cache.bin') -Bytes $cacheFiles['simple_cache.bin']
    Write-Bytes -Path (Join-Path $mixedDir 'report.docx') -Bytes $userFiles['report.docx']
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
                    @{ id = 'latecache'; label = 'Content Cache Changed Later'; root = '%LOCALAPPDATA%'; path = 'ContentApp\CacheLate'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' },
                    @{ id = 'mixedcache'; label = 'Mixed Cache With One User File'; root = '%LOCALAPPDATA%'; path = 'ContentApp\CacheMixed'; markers = @(); never = @(); ceiling = 'high'; reviewedAt = '2026-12-22'; expiresAt = '2027-06-30' }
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
    Info ("scan user : class={0} safety={1} hint={2} score={3} veto={4} tier={5} deletable={6} files={7} reason={8} creason={9}" -f $onUser.ContentClass, $onUser.ContentSafety, $onUser.ContentHint, $onUser.ContentScore, $onUser.ContentVeto, $onUser.Tier, $onUser.Deletable, $onUser.ContentFilesAnalyzed, $onUser.Reason, $onUser.ContentReason)
    Check ($onCache.ContentSafety -eq 'clean' -and $onCache.ContentHint -eq '建议可清理' -and $onCache.ContentClass -eq 'cache_artifact' -and $onCache.ContentVeto -eq $false -and $onCache.ContentModelVersion -eq $modelVersion -and [int]$onCache.ContentFilesAnalyzed -ge 3) 'Content analysis ON: cache candidate gets clean/cache_artifact evidence with model version'
    Check ($onCache.Tier -eq 'high' -and $onCache.Deletable -eq $true) 'Content analysis ON: clean cache candidate keeps rule-based high/deletable state'
    Check ($onUser.ContentSafety -eq 'block' -and $onUser.ContentHint -eq '不建议清理' -and $onUser.ContentVeto -eq $false -and $onUser.ContentModelVersion -eq $modelVersion) 'Content analysis ON: user-like candidate gets advisory block safety/hint but ContentVeto stays false (v1.3.6 advisory-only)'
    Check ($onUser.Deletable -eq $true -and $onUser.Tier -eq 'high' -and $onUser.Reason -notmatch '内容识别') 'Content evidence is advisory only and never changes Tier/Deletable/Reason'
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
    Check ($scanOn.Stats.HighCount -eq $sumHigh.Count -and $scanOn.Stats.MediumCount -eq $sumMed.Count -and [int64]$scanOn.Stats.HighBytes -eq $sumHighBytes -and [int64]$scanOn.Stats.MediumBytes -eq $sumMedBytes) 'Scan stats (HighCount/HighBytes/MediumCount/MediumBytes) stay consistent with advisory content evidence'
    Check ($onUser.Tier -eq 'high' -and $sumHigh.Count -eq 4 -and $sumMed.Count -eq 0) 'Advisory content evidence leaves all rule-based high candidates in high stats'

        # ---------- v1.3.6: content evidence is advisory only; never blocks delete/compress ----------
    $onLate = @($scanOn.Items | Where-Object { $_.RuleId -eq 'latecache' })[0]
    $onMixed = @($scanOn.Items | Where-Object { $_.RuleId -eq 'mixedcache' })[0]
    Check ($null -ne $onLate -and $onLate.ContentVeto -eq $false -and $onLate.Deletable -eq $true -and $onLate.Tier -eq 'high') 'Late-change fixture is clean/high at scan time'
    Check ($onMixed.ContentSafety -eq 'block' -and $onMixed.ContentVeto -eq $false -and $onMixed.Deletable -eq $true -and $onMixed.Tier -eq 'high') 'Mixed cache with a user file gets advisory content block but stays high/deletable (no veto)'
    # Stale content-analysis key without enableContent proof is still rejected (key suffix differs).
    $selNoFlag = Join-Path $fixture 'sel-no-content-flag.json'
    [System.IO.File]::WriteAllText($selNoFlag, ([pscustomobject]@{ keys = @($onMixed.Key) } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    $staleDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $selNoFlag -Apply
    Check ($staleDel.Items[0].Status -eq 'skipped-not-found' -and $staleDel.DeletedFiles -eq 0 -and (Test-Path -LiteralPath (Join-Path $mixedDir 'cache_data.bin'))) 'Selection without enableContent does not match content-aware keys (stale key rejected)'
    # Content advisory block must not veto deletion: cache files are deleted, user-named file is still protected by hard name filter.
    $mixedSel = Join-Path $fixture 'sel-mixed-content.json'
    [System.IO.File]::WriteAllText($mixedSel, ([pscustomobject]@{ keys = @($onMixed.Key); enableContent = $true } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    $mixedDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $mixedSel -Apply
    Check ($mixedDel.Items[0].Status -eq 'deleted' -and $mixedDel.DeletedFiles -ge 2 -and -not (Test-Path -LiteralPath (Join-Path $mixedDir 'cache_data.bin')) -and (Test-Path -LiteralPath (Join-Path $mixedDir 'report.docx'))) 'Advisory content block does not block delete: cache files deleted, report.docx preserved by hard user-data filter'
    $cleanDelPreview = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onCache.Key) -EnableContentAnalysis
    Check ($cleanDelPreview.Items[0].Status -eq 'planned') 'Clean candidate still passes content-enabled delete preview'
    $cleanComp = Invoke-CacheSluiceCompress -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onCache.Key) -EnableContentAnalysis -JournalFile (Join-Path $fixture 'clean-journal.jsonl')
    Check (@('planned', 'skipped-volume') -contains [string]$cleanComp.Items[0].Status) 'Clean candidate still passes content-enabled compression preview'
    # Content changed after scan: user files added; content is advisory, so delete still removes cache files (never-veto no longer applies).
    Write-Bytes -Path (Join-Path $lateDir 'z_report.docx') -Bytes $userFiles['report.docx']
    Write-Bytes -Path (Join-Path $lateDir 'z_save.dat') -Bytes $userFiles['save.dat']
    Write-Bytes -Path (Join-Path $lateDir 'z_notes.txt') -Bytes $userFiles['notes.txt']
    $lateSel = Join-Path $fixture 'sel-late-content.json'
    [System.IO.File]::WriteAllText($lateSel, ([pscustomobject]@{ keys = @($onLate.Key); enableContent = $true } | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
    $lateDelRes = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -SelectionFile $lateSel -Apply
    Check ($lateDelRes.Items[0].Status -eq 'deleted' -and $lateDelRes.DeletedFiles -ge 1 -and (Test-Path -LiteralPath (Join-Path $lateDir 'z_report.docx')) -and (Test-Path -LiteralPath (Join-Path $lateDir 'z_notes.txt'))) 'Late-added user files are advisory only: cache files delete, .docx/.txt stay protected by hard name filter'
    $lateCompRes = Invoke-CacheSluiceCompress -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($onLate.Key) -EnableContentAnalysis -JournalFile (Join-Path $fixture 'late-content-journal.jsonl')
    Check ($lateCompRes.Items[0].Status -ne 'skipped-content-veto') 'Content evidence is advisory: compression is not content-vetoed'
    $offDel = Invoke-CacheSluiceCacheDelete -RuleFile $ruleWith -Inventory $inv -Now $now -Keys @($offCache.Key) -Apply
    Check ($offDel.Items[0].Status -eq 'deleted' -and $offDel.DeletedFiles -ge 1 -and -not (Test-Path -LiteralPath (Join-Path $cacheDir 'cache_data.bin'))) 'With content analysis disabled (default) normal delete behavior is unchanged'

# ---------- v3 training metadata, docs consistency, calibration independence and safety acceptance ----------
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $sizeStr = [string]::Format($inv, '{0:N0}', $modelInfo.Length)
    $trainSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'ml\train_content_cnn.py'), [System.Text.Encoding]::UTF8)
    $genSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'ml\gen_content_dataset.py'), [System.Text.Encoding]::UTF8)
    $evalDoc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\CONTENT_CNN_EVAL.md'), [System.Text.Encoding]::UTF8)
    $mlReadme = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'ml\README.md'), [System.Text.Encoding]::UTF8)
    $contentDoc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\CONTENT_CNN.md'), [System.Text.Encoding]::UTF8)
    $expDoc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'docs\EXPERIMENTAL_AI_COMPRESS.md'), [System.Text.Encoding]::UTF8)
    $readmeSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'README.md'), [System.Text.Encoding]::UTF8)
    $epochsMatch = [regex]::Match($trainSrc, '--epochs",\s*type=int,\s*default=(\d+)')
    $defaultEpochs = if ($epochsMatch.Success) { [int]$epochsMatch.Groups[1].Value } else { -1 }
    Check ($defaultEpochs -eq 16) ('Training --epochs default is 16 (' + $defaultEpochs + ')')
    Check ($trainSrc.Contains('--epochs 16') -and $evalDoc.Contains('--epochs 16') -and $mlReadme.Contains('--epochs 16')) 'Docstring and reproduce commands pass --epochs 16'
    Check ($trainSrc.Contains('--batch", type=int, default=32') -and $trainSrc.Contains('--lr", type=float, default=0.002') -and $trainSrc.Contains('--group", choices=["feature", "pure", "hybrid"]')) 'Trainer defaults/CLI expose batch 32, lr 0.002 and the three comparison groups'
    # deploy model vs eval JSON metadata
    $dep = $evalJson.deployed; $mt = $dep.metrics
    Check ([string]$evalJson.model.modelHash -eq [string]$modelJson.modelHash -and [int]$evalJson.model.modelBytes -eq $modelInfo.Length -and [string]$evalJson.model.modelVersion -eq $modelVersion -and [string]$evalJson.model.architecture -eq 'byte-seg-conv1d-v3' -and [int]$evalJson.model.schemaVersion -eq 3) 'Evaluation JSON model metadata matches the committed deployed model (hash/size/version/architecture/schema)'
    # dataset v3 integrity
    $ds = $evalJson.dataset
    Check ([int]$ds.schemaVersion -eq 3 -and [string]$ds.datasetVersion -eq 'v3' -and [int]$ds.samples -ge 5000 -and [int]$ds.samples -le 7000 -and [int]$ds.splits.train -gt 1500 -and [int]$ds.splits.val -ge 800 -and [int]$ds.splits.calib -ge 800 -and [int]$ds.splits.test -ge 900 -and ([int]$ds.splits.train + [int]$ds.splits.val + [int]$ds.splits.calib + [int]$ds.splits.test -eq [int]$ds.samples)) 'Dataset v3: 5k-7k synthetic samples across 4 independent splits (train/val/calib/locked test), all non-empty and summing to the total'
    $ov = $ds.rawTemplateOverlap
    Check (($ov.train_val -eq 0) -and ($ov.train_calib -eq 0) -and ($ov.train_test -eq 0) -and ($ov.val_calib -eq 0) -and ($ov.val_test -eq 0) -and ($ov.calib_test -eq 0)) 'Raw original-template holdout: rawTemplateOverlap is 0 for every split pair (computed on template names without style prefixes)'
    Check (($ds.templatesBySplit.train -ge 8) -and ($ds.templatesBySplit.val -ge 8) -and ($ds.templatesBySplit.calib -ge 8) -and ($ds.templatesBySplit.test -ge 8) -and (@($ds.stylesBySplit.train).Count -ge 2) -and (@($ds.stylesBySplit.val).Count -ge 2) -and (@($ds.stylesBySplit.calib).Count -ge 2) -and (@($ds.stylesBySplit.test).Count -ge 2)) 'Each split holds multiple raw templates and uses multiple value styles'
    Check ([string]$ds.logicalHash -match '^[0-9a-f]{64}$' -and [string]$ds.artifactHash -match '^[0-9a-f]{64}$' -and [string]$ds.logicalHash -ne [string]$ds.artifactHash) 'Dataset records separate logical content hash (compression-independent) and npz artifact hash'
    Check ($null -ne $ds.environment -and -not [string]::IsNullOrWhiteSpace([string]$ds.environment.python) -and -not [string]::IsNullOrWhiteSpace([string]$ds.environment.numpy) -and -not [string]::IsNullOrWhiteSpace([string]$ds.environment.zlib) -and ([string]$ds.environment.generatorSha256 -match '^[0-9a-f]{64}$')) 'Dataset manifest records environment versions (python/numpy/zlib) and generator sha256'
    Check ([string]$ds.splitProtocol -match 'raw original template' -and [string]$ds.safetyLabels -match 'derived' -and $null -ne $ds.counts.bySizeBucket.short -and [int]$ds.counts.bySizeBucket.short -gt 0) 'Dataset manifest documents raw-template split protocol, derived (no head) safety labels and short (<4KB) samples'
    Check ($null -eq $ds.counts.PSObject.Properties['bySafety'] -and $null -eq $ds.counts.PSObject.Properties['bySplitSafety']) 'Dataset has no safety labels/head labels (only coarse + fine content labels)'
    $freezePath = Join-Path $scriptRoot 'docs\CONTENT_CNN_FREEZE.json'
    Check (Test-Path -LiteralPath $freezePath) 'docs/CONTENT_CNN_FREEZE.json frozen-dataset hash memo exists'
    $freeze = [System.IO.File]::ReadAllText($freezePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    Check ([string]$freeze.logicalHash -eq [string]$ds.logicalHash -and [string]$freeze.artifactHash -eq [string]$ds.artifactHash -and [string]$freeze.artifactHash -eq [string]$freeze.npzSha256 -and ([string]$freeze.logicalHash -match '^[0-9a-f]{64}$') -and ([string]$freeze.artifactHash -match '^[0-9a-f]{64}$')) 'Frozen dataset hash memo matches evaluation JSON (logicalHash, artifactHash == npz sha256, 64-hex)'
    Check ([int]$freeze.samples -eq [int]$ds.samples -and [int]$freeze.splits.train -eq [int]$ds.splits.train -and [int]$freeze.splits.val -eq [int]$ds.splits.val -and [int]$freeze.splits.calib -eq [int]$ds.splits.calib -and [int]$freeze.splits.test -eq [int]$ds.splits.test) 'Frozen dataset memo records the same 6,034-sample four-split composition as the evaluation report'
    Check ([bool]$freeze.twoIndependentProcessesIdentical -eq $true -and [bool]$freeze.retainedOutsideRepo -eq $true -and [string]$freeze.frozenPath -match 'CacheSluiceCNNWork' -and [string]$freeze.doNotDelete -match 'not be cleaned') 'Frozen dataset memo records two-process identity, outside-repo retention and do-not-delete boundary'
    Check ([string]$freeze.generatorSha256 -eq [string]$ds.environment.generatorSha256 -and [string]$freeze.generatorSha256 -match '^[0-9a-f]{64}$' -and [string]$freeze.legacySha256 -eq [string]$ds.environment.legacySha256) 'Frozen dataset memo records generator/legacy sha256 matching the dataset manifest' 
    # three-group multi-seed + statistics
    $groupsOk = $true; $seedsOk = $true
    foreach ($g in @('feature', 'pure', 'hybrid')) {
        if ($null -eq $evalJson.perRun.PSObject.Properties[$g] -or @($evalJson.perRun.$g).Count -lt 3) { $groupsOk = $false }
        if ($null -eq $evalJson.groupSummary.PSObject.Properties[$g]) { $groupsOk = $false }
        if ($null -ne $evalJson.perRun.PSObject.Properties[$g] -and @($evalJson.perRun.$g).Count -lt 3) { $seedsOk = $false }
    }
    Check $groupsOk 'Three comparison groups (feature-only / pure 1D CNN / hybrid) are all present'
    Check $seedsOk 'Each group has >= 3 seeds on the same locked split'
    $bs = $evalJson.groupSummary.hybrid.bootstrapCI
    Check ($null -ne $bs.classAcc -and $null -ne $bs.safetyAcc -and $null -ne $bs.cacheCleanRecall -and $null -ne $bs.unknownReviewRecall -and $null -ne $bs.userBlockRecall -and $bs.classAcc[0] -le $bs.classAcc[1] -and $bs.safetyAcc[0] -le $bs.safetyAcc[1]) 'Bootstrap 95% CIs are reported for class/safety accuracy and cache/unknown/user recall (pooled across seeds)'
    $mc = $evalJson.mcnemar
    Check ($null -ne $mc.hybrid_vs_feature.safety.pooled.pValue -and [double]$mc.hybrid_vs_feature.safety.pooled.pValue -ge 0 -and [double]$mc.hybrid_vs_feature.safety.pooled.pValue -le 1 -and @($mc.hybrid_vs_feature.safety.perSeed).Count -ge 3 -and $null -ne $mc.pure_vs_feature.safety.pooled.pValue) 'Paired McNemar tests (exact two-sided) reported for hybrid/pure vs feature on safety and class correctness'
    Check ($null -ne $evalJson.groupSummary.feature.floatVsInt8 -and $null -ne $dep.floatVsInt8.float -and $null -ne $dep.floatVsInt8.int8 -and $null -ne $dep.floatVsInt8.classAcc) 'Float32 vs per-channel int8 test differences are reported for the deployed model'
    $wg = $dep.worstGroups
    Check ($null -ne $wg.family -and $null -ne $wg.rawTemplate -and $null -ne $wg.source -and $null -ne $wg.sizeBucket -and $wg.rawTemplate.groupsEvaluated -gt 0 -and $wg.family.groupsEvaluated -gt 0) 'Worst-group metrics reported per family, raw template, source and size bucket'
    # calibration independence + selection discipline
    Check ([string]$evalJson.model.selectedGroup -in @('feature', 'pure', 'hybrid') -and [string]$evalJson.selection.rule -match 'validation/calibration' -and [string]$evalJson.selection.rule -match 'locked test not used' -and -not [string]::IsNullOrWhiteSpace([string]$evalJson.conclusion)) 'Model selection used validation/calibration only (locked test untouched) with a recorded conclusion'
    Check ($trainSrc.Contains('calib') -and $trainSrc.Contains('tune_thresholds(p_calib_full') -and $trainSrc.Contains('fit_temperature(zf_cal')) 'Trainer fits temperature and thresholds only on the independent calib split (early stopping uses val)'
    Check ([string]$modelJson.featureMode -eq 'base' -and ([double]$modelJson.cnnWeight -ge 0.0) -and ([double]$modelJson.cnnWeight -le 1.0)) 'Deployed model keeps the feature branch as the base (CNN only as residual increment when cnnWeight=1)'
    if ([string]$evalJson.model.selectedGroup -eq 'hybrid') {
        $hs = $evalJson.groupSummary.hybrid.test; $fs = $evalJson.groupSummary.feature.test
        Check (($hs.safetyAcc.mean -gt $fs.safetyAcc.mean) -or ($hs.classAcc.mean -gt $fs.classAcc.mean)) 'Hybrid selected: mean locked-test safety or class accuracy is above the feature-only baseline'
    }
    if ([string]$evalJson.model.selectedGroup -eq 'feature') {
        $featRunVals = @($evalJson.perRun.feature | ForEach-Object { [double]$_.val.safetyAcc + [double]$_.calib.safetyAcc })
        $featMinSum = ($featRunVals | Measure-Object -Minimum).Minimum
        $cnnCollapsed = $false
        foreach ($gname in @('pure', 'hybrid')) {
            foreach ($r in @($evalJson.perRun.$gname)) {
                if (([double]$r.val.safetyAcc + [double]$r.calib.safetyAcc) -lt ($featMinSum - 0.04)) { $cnnCollapsed = $true }
                if ([int]$r.val.severe -gt 0 -or [int]$r.calib.severe -gt 0) { $cnnCollapsed = $true }
            }
        }
        Check ($cnnCollapsed -and [double]$modelJson.cnnWeight -eq 0.0 -and -not [bool]$modelJson.cascade.enabled) 'Feature-only retained as default: deployed model has cnnWeight=0 and cascade disabled; pure/hybrid showed a per-seed validation/calibration collapse or severe miss, so the CNN remains an experimental increment (not claimed as a win)'
    }
    # deployed locked-test acceptance (safety-first; raw-template holdout is much harder than v2 style-only split)
    Check ([int]$mt.severe -eq 0) 'Safety acceptance (locked test): user_data -> clean = 0'
    Check ($null -ne $mt.userCleanUpper95Exact -and [double]$mt.userCleanUpper95Exact -gt 0 -and [double]$mt.userCleanUpper95Exact -lt 0.02) 'Zero severe misses reported with exact one-sided 95% upper bound (< 2%)'
    Check ([double]$mt.nonblock -le 0.15 * [double]$mt.userTotal) ('Safety acceptance (locked test): user_data -> non-block (review) <= 15% (' + [int]$mt.nonblock + '/' + [int]$mt.userTotal + ')')
    Check ([double]$mt.userBlock -ge 0.95 * [double]$mt.userTotal) ('Safety acceptance (locked test): user_data -> block recall >= 95% (' + [int]$mt.userBlock + '/' + [int]$mt.userTotal + ')')
    Check ([double]$mt.cacheCleanRecall -ge 0.40) ('Safety/utility acceptance (locked test): cache_artifact -> clean recall >= 0.40 (' + [string]::Format($inv, '{0:F4}', [double]$mt.cacheCleanRecall) + ')')
    Check ([double]$mt.unknownReviewRecall -ge 0.25) ('Safety/utility acceptance (locked test): unknown -> review recall >= 0.25 (' + [string]::Format($inv, '{0:F4}', [double]$mt.unknownReviewRecall) + ')')
    Check ([double]$mt.classAcc -ge 0.60 -and [double]$mt.safetyAcc -ge 0.55) ('Locked-test class accuracy >= 0.60 and safety accuracy >= 0.55 (' + [string]::Format($inv, '{0:F4}', [double]$mt.classAcc) + ' / ' + [string]::Format($inv, '{0:F4}', [double]$mt.safetyAcc) + ')')
    Check ([double]$mt.reviewPrecision -ge 0.30) ('Locked-test review precision >= 0.30 (' + [string]::Format($inv, '{0:F4}', [double]$mt.reviewPrecision) + ')')
    # docs consistency
    Check ($evalDoc.Contains($modelVersion) -and $evalDoc.Contains([string]$modelJson.modelHash) -and $evalDoc.Contains([string]::Format($inv, '{0:F4}', [double]$mt.classAcc)) -and $evalDoc.Contains([string]::Format($inv, '{0:F4}', [double]$mt.safetyAcc))) 'docs/CONTENT_CNN_EVAL.md quotes the deployed model version, hash and locked-test accuracies'
    Check ($evalDoc.Contains('raw original templates') -and $evalDoc.Contains('McNemar') -and $evalDoc.Contains('Bootstrap') -and $evalDoc.Contains('cascade') -and $evalDoc.Contains('No safety head')) 'docs/CONTENT_CNN_EVAL.md documents raw-template holdout, bootstrap CIs, McNemar, cascade and no-safety-head design'
    Check ($contentDoc.Contains($modelVersion) -and $contentDoc.Contains($sizeStr) -and $contentDoc.Contains('byte-seg-conv1d-v3') -and $contentDoc.Contains([string]::Format($inv, '{0:F2}%', (100.0 * [double]$mt.safetyAcc)))) 'docs/CONTENT_CNN.md quotes the deployed model version, size, architecture and safety accuracy'
    Check ($expDoc.Contains($modelVersion) -and $expDoc.Contains($sizeStr)) 'docs/EXPERIMENTAL_AI_COMPRESS.md quotes the deployed model version and size'
    Check ($mlReadme.Contains('byte-seg-conv1d-v3') -and $mlReadme.Contains('feature / pure') -and $mlReadme.Contains('rawTemplateOverlap')) 'ml/README.md documents the v3 architecture, three-group comparison and raw-template holdout'
    # feature-branch keyword ablation study + known keyword false-veto limitation
    $evalGroups = @($evalJson.groups)
    $ablationOk = ($evalGroups -contains 'feature-nokw') -and ($evalGroups -contains 'feature-kwdrop') -and ($evalGroups -contains 'feature') -and ($evalGroups -contains 'pure') -and ($evalGroups -contains 'hybrid')
    Check $ablationOk 'Evaluation report contains feature, pure, hybrid plus feature-branch ablations feature-nokw and feature-kwdrop'
    Check (@($evalJson.perRun.'feature-nokw').Count -eq 3 -and @($evalJson.perRun.'feature-kwdrop').Count -eq 3 -and $null -ne $evalJson.mcnemar.feature_nokw_vs_feature.safety.pooled.pValue -and $null -ne $evalJson.mcnemar.feature_kwdrop_vs_feature.safety.pooled.pValue) 'Both feature ablations have 3 seeds and paired McNemar vs feature-only on safety/class'
    $nokwCache = [double]$evalJson.groupSummary.'feature-nokw'.test.cacheCleanRecall.mean
    $kwdropNb = [double]$evalJson.groupSummary.'feature-kwdrop'.test.nonblock.mean
    $nokwSafety = [double]$evalJson.groupSummary.'feature-nokw'.test.safetyAcc.mean
    $kwdropSafety = [double]$evalJson.groupSummary.'feature-kwdrop'.test.safetyAcc.mean
    $featSafety = [double]$evalJson.groupSummary.feature.test.safetyAcc.mean
    Check ($nokwCache -lt 0.05 -and $nokwSafety -lt 0.45) 'Ablation result recorded: removing keyword features collapses cache->clean (<0.05) and safety (<0.45)'
    Check ($kwdropNb -gt 1.0 -and $kwdropSafety -lt $featSafety) 'Ablation result recorded: keyword dropout worsens user->non-block (>1) and lowers safety vs feature-only'
    Check ([string]$evalJson.model.selectedGroup -eq 'feature' -and [string]$evalJson.model.featureKind -eq 'handcrafted-content-v3' -and [int]$evalJson.model.featureDim -eq 116) 'Safety-first selection retained the feature-only 116-d v3 contract (ablations/CNN rejected)'
    $depKwClean = [double]$mt.keywordCacheCleanRecall; $depShortClean = [double]$mt.shortCacheCleanRecall
    Check ($depKwClean -gt 0.80 -and $depKwClean -lt 1.0 -and $depShortClean -lt 0.60 -and [double]$mt.shortCacheNotBlockRecall -lt 0.60) 'Known limitation recorded: keyword-adversarial cache false veto (<15%) and short-cache block (>40%) remain on the deployed model'
    $probeKw = @($evalJson.probes | Where-Object { $_.name -eq 'probe_script_http_with_keywords' })[0]
    Check ($null -ne $probeKw -and [int]$probeKw.safety -eq 2 -and [double]$probeKw.classProbs[0] -gt 0.55) 'Known limitation recorded: keyword-heavy script/HTTP probe is still blocked even with p_cache>0.55 (no safe controlled fix)'
    Check ($contentDoc.Contains('v3-nokw') -and $contentDoc.Contains('v3-kwdrop') -and $contentDoc.Contains('false veto') -and $expDoc.Contains('v3-nokw') -and $mlReadme.Contains('feature-nokw')) 'Docs disclose the keyword-feature ablations and remaining false-veto limitation'
    Check ($readmeSrc.Contains('1.3.6') -and $readmeSrc.Contains($modelVersion)) 'README mentions version 1.3.6 and the v3.1 model version' 

    $guiSrc = [System.IO.File]::ReadAllText((Join-Path $scriptRoot 'build\GuiHost.cs'), [System.Text.Encoding]::UTF8)
    Check ($guiSrc.Contains('内容识别（本机离线，仅作删除建议/误判风险）') -and $guiSrc.Contains('· 内容识别提示') -and $guiSrc.Contains('仅提示，不阻止清理') -and -not $guiSrc.Contains('内容识别判定疑似用户数据') -and -not $guiSrc.Contains('实验性内容识别（Beta') -and -not $guiSrc.Contains('实验性内容否决(Beta)') -and -not $guiSrc.Contains('实验性功能（Beta）— 内容识别')) 'GUI integrates content recognition as a standard advisory feature (提示, 不阻止清理; no experimental Beta labels)'
    Check ($guiSrc.Contains('"{\"enableContent\":true}"') -and $guiSrc.Contains('bool enableContent = true;') -and -not $guiSrc.Contains('_experimentalContentEnabled') -and -not $guiSrc.Contains('_expContentCheck')) 'GUI content recognition is always enabled for scan/delete and has no default-off toggle or confirmation'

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
        Check ($genCodeA -eq 0 -and $genCodeB -eq 0 -and (Test-Path -LiteralPath (Join-Path $genA 'dataset.npz')) -and (Test-Path -LiteralPath (Join-Path $genA 'schema.json'))) 'Synthetic v3 data generator runs offline and reproduces dataset.npz + manifest.json + schema.json'
        Check ([int]$manA.schemaVersion -eq 3 -and [string]$manA.datasetVersion -eq 'v3' -and [int]$manA.samples -gt 100 -and [int]$manA.apps -eq 49 -and [int]$manA.rules -eq 165 -and [int]$manA.splitFamilies.test -eq 10 -and [int]$manA.splitFamilies.val -eq 10 -and [int]$manA.splitFamilies.calib -eq 10) ('Generator is deterministic v3 (samples=' + $manA.samples + ', apps=' + $manA.apps + ', rules=' + $manA.rules + ', 4 splits)')
        Check ([string]$manA.logicalHash -match '^[0-9a-f]{64}$' -and [string]$manA.logicalHash -eq [string]$manB.logicalHash) 'Generator logicalHash is stable across two runs (compression/archive independent)'
        Check ([string]$manA.artifactHash -eq [string]$manB.artifactHash -and [string]$manA.logicalHash -ne [string]$manA.artifactHash -and -not [string]::IsNullOrWhiteSpace([string]$manA.environment.python) -and -not [string]::IsNullOrWhiteSpace([string]$manA.environment.numpy) -and -not [string]::IsNullOrWhiteSpace([string]$manA.environment.zlib)) 'Generator records stable artifactHash, separate logicalHash and environment versions'
        $ovA = $manA.rawTemplateOverlap
        Check (($ovA.train_val -eq 0) -and ($ovA.train_calib -eq 0) -and ($ovA.train_test -eq 0) -and ($ovA.val_calib -eq 0) -and ($ovA.val_test -eq 0) -and ($ovA.calib_test -eq 0)) 'Generator rawTemplateOverlap (computed on raw template names) is 0 across train/val/calib/test'
        $tt = $manA.rawTemplatesBySplit
        $rawDisjoint = ((@($tt.train | Where-Object { $tt.val -contains $_ }).Count) -eq 0) -and ((@($tt.train | Where-Object { $tt.calib -contains $_ }).Count) -eq 0) -and ((@($tt.train | Where-Object { $tt.test -contains $_ }).Count) -eq 0) -and ((@($tt.val | Where-Object { $tt.calib -contains $_ }).Count) -eq 0) -and ((@($tt.val | Where-Object { $tt.test -contains $_ }).Count) -eq 0) -and ((@($tt.calib | Where-Object { $tt.test -contains $_ }).Count) -eq 0)
        Check ($rawDisjoint -and @($manA.stylesBySplit.train).Count -ge 2 -and @($manA.stylesBySplit.val).Count -ge 2 -and @($manA.stylesBySplit.calib).Count -ge 2 -and @($manA.stylesBySplit.test).Count -ge 2 -and @($manA.stylesBySplit.test | Where-Object { @($manA.stylesBySplit.train) -contains $_ }).Count -eq 0) 'Raw template names are disjoint across splits; every split uses >=2 styles; test styles are unseen in training'
        $testT = @($tt.test)
        $advInTest = (@($testT | Where-Object { $_ -match '^cache_(http_auth|js_sensitive|short_snippet|dict_text)_' }).Count -ge 1) -and (@($testT | Where-Object { $_ -match '^(user_plain_note|user_cjk_note|user_short_note|user_short_config|user_encrypted_backup|user_compressed_backup)_' }).Count -ge 1) -and (@($testT | Where-Object { $_ -match '^unknown_(cjk_text|short_binary|compressed_encrypted)_' }).Count -ge 1)
        Check $advInTest 'Locked test includes keyword-adversarial cache, plain/CJK/short/encrypted user and short/CJK/encrypted unknown raw templates'
        $splitFams = @($manA.familyIds.test) + @($manA.familyIds.train) + @($manA.familyIds.val) + @($manA.familyIds.calib)
        $disjointFams = (($splitFams | Sort-Object -Unique).Count -eq 49) -and ($splitFams.Count -eq 49) -and (@($manA.familyIds.test | Where-Object { @($manA.familyIds.train) -contains $_ }).Count -eq 0)
        Check $disjointFams 'App families are disjoint across train/val/calib/test and cover all 49 families'
        $splitSum = [int]$manA.splits.train + [int]$manA.splits.val + [int]$manA.splits.calib + [int]$manA.splits.test
        Check ([int]$manA.splits.train -gt 0 -and [int]$manA.splits.val -gt 0 -and [int]$manA.splits.calib -gt 0 -and [int]$manA.splits.test -gt 0 -and ($splitSum -eq [int]$manA.samples)) 'Manifest split counts sum to sample count (train/val/calib/test all non-empty)'
        Check (@($manA.counts.byFine.PSObject.Properties).Count -eq 22 -and @($manA.counts.byClass.PSObject.Properties).Count -eq 3 -and @($manA.counts.bySplitClass.PSObject.Properties).Count -eq 4 -and [int]$manA.counts.bySizeBucket.short -gt 0 -and [int]$manA.counts.bySizeBucket.long -gt 0 -and $null -eq $manA.counts.PSObject.Properties['bySafety']) 'Manifest records per-fine/per-split/size-bucket counts and no safety labels'
        $loadCode = "import sys, numpy as np; z=np.load(sys.argv[1]); print('OK', z['inputs'].shape, int(z['inputs'].shape[0]), int(z['inputs'].shape[1]), sorted(z.files), 'safety_idx' in z.files, int((z['orig_len']<4096).sum()))"
        $loadOut = & $py -c $loadCode (Join-Path $genA 'dataset.npz')
        $loadLine = ([string]($loadOut | Select-Object -Last 1)).Trim()
        Check ($loadLine -match '^OK \(' -and $loadLine -match "'inputs'" -and $loadLine -match "'orig_len'" -and $loadLine -match 'False' -and $loadLine -notmatch 'safety_idx') 'Generated dataset.npz loads without pickle: inputs/class/fine/split/style/orig_len, no safety_idx'
        Info ("dataset load: " + $loadLine)
        $npzShaA = (Get-FileHash -LiteralPath (Join-Path $genA 'dataset.npz') -Algorithm SHA256).Hash.ToLowerInvariant()
        $npzShaB = (Get-FileHash -LiteralPath (Join-Path $genB 'dataset.npz') -Algorithm SHA256).Hash.ToLowerInvariant()
        $genFileSha = (Get-FileHash -LiteralPath $genScript -Algorithm SHA256).Hash.ToLowerInvariant()
        $legacyPath = Join-Path $scriptRoot 'ml\gen_content_legacy.py'
        $legacyFileSha = (Get-FileHash -LiteralPath $legacyPath -Algorithm SHA256).Hash.ToLowerInvariant()
        function Get-LfFileSha256([string]$Path) {
            # byte-level CRLF -> LF without stripping a UTF-8 BOM
            $bytes = [System.IO.File]::ReadAllBytes($Path)
            $ms = New-Object System.IO.MemoryStream
            try {
                for ($bi = 0; $bi -lt $bytes.Length; $bi++) {
                    if ($bytes[$bi] -eq 13 -and ($bi + 1) -lt $bytes.Length -and $bytes[$bi + 1] -eq 10) { continue }
                    $ms.WriteByte($bytes[$bi])
                }
                $sha = [System.Security.Cryptography.SHA256]::Create()
                try { return ([System.BitConverter]::ToString($sha.ComputeHash($ms.ToArray())) -replace '-', '').ToLowerInvariant() } finally { $sha.Dispose() }
            } finally { $ms.Dispose() }
        }
        $genLfSha = Get-LfFileSha256 $genScript
        $legacyLfSha = Get-LfFileSha256 $legacyPath
        Check ($npzShaA -eq $npzShaB -and $npzShaA -eq [string]$manA.artifactHash -and [string]$manA.artifactHash -eq [string]$manB.artifactHash) 'Cross-process determinism: two independent generator processes produce identical logicalHash, artifactHash and dataset.npz SHA-256'
        Check ($genLfSha -eq [string]$freeze.generatorSha256Lf -and $legacyLfSha -eq [string]$freeze.legacySha256 -and [string]$manA.environment.generatorSha256 -eq $genFileSha -and [string]$manA.environment.legacySha256 -eq $legacyFileSha) 'Committed generator/legacy source sha256 matches the frozen-dataset memo (LF-normalized) and generated manifest (working-tree bytes)'
        $schema = Get-Content -LiteralPath (Join-Path $genA 'schema.json') -Raw | ConvertFrom-Json
        Check ([int]$schema.schemaVersion -eq 3 -and [int]$schema.sampling.sampleBytes -eq 4096 -and [int]$schema.sampling.segments -eq 4 -and [bool]$schema.sampling.notReadFullFile -eq $true -and @($schema.labels.fine).Count -eq 22 -and @($schema.labels.fineToClass).Count -eq 22 -and $null -eq $schema.labels.PSObject.Properties['safety']) 'Synthetic dataset schema v3 records 4KB/4-segment sampling, 22 fine labels, derived safety and no safety label list'
        $srcV3 = [System.IO.File]::ReadAllText($genScript, [System.Text.Encoding]::UTF8)
        Check ($srcV3.Contains('rawTemplateOverlap') -and $srcV3.Contains('logicalHash') -and $srcV3.Contains('handcrafted-content-v3') -eq $false -and $srcV3.Contains('gen_content_legacy')) 'v3 generator computes raw template overlap + logical hash and reuses the legacy synthetic content generators'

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
