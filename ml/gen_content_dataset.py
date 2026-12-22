#!/usr/bin/env python3
"""Deterministic synthetic content-safety dataset generator for the KB CNN.

Generates cache-artifact positives from the reviewed app-rule catalogue
(config/app-rules.json, 49 families / 165 rules) and hard negatives
(cookies/logins/chat/saves/documents/configs/source code) plus unknown noise.

Everything is synthetic and deterministic for a given --seed. No real user
files are read and nothing is uploaded. The dataset is written outside the
repository (default D:\\CacheSluiceDataset, or --out). Only sampled 4 KB
content blocks are stored; full files are never required for training.

Usage:
  python ml/gen_content_dataset.py --out D:\\CacheSluiceDataset
  python ml/gen_content_dataset.py --quick --out <temp dir>
"""
import argparse
import hashlib
import io
import json
import random
import struct
import sys
import zipfile
import zlib
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from content_common import (  # noqa: E402
    ROOT, SAMPLE_BYTES, CLASS_INDEX, SAFETY_INDEX, CLASS_LABELS, SAFETY_LABELS, DATASET_SCHEMA, sample_bytes,
)

DEFAULT_OUT = Path(r"D:\CacheSluiceDataset")
URL_HOSTS = [
    "https://cdn.example.com", "https://static.example.org", "https://assets.example.net",
    "https://fonts.example.com", "https://media.example.io", "https://img.example.org",
]
URL_FILES = [
    "app.4f2a1c.js", "vendor.9be30d.js", "styles.6c1d.css", "hero@2x.webp", "icons.woff2",
    "chunk-vendors.1a2b3c.js", "main.bundle.js", "logo.svg", "sprite.png", "bundle.map",
    "locale-zh-CN.json", "runtime.7f0e.js", "theme-dark.css", "photo-001.jpg",
]


def rb(rng, n):
    return rng.randbytes(n)


def url(rng, suffix=""):
    return "%s/%s%s" % (rng.choice(URL_HOSTS), rng.choice(URL_FILES), suffix) + "?v=%x" % rng.randrange(1 << 20)


def text_at_least(text: str, minimum=4700) -> bytes:
    """Repeat text until it naturally exceeds the sampling size (no zero padding).

    Zero padding is reserved for genuinely tiny/truncated unknown files so the
    sampler artifact does not become a spurious class cue.
    """
    b = text.encode("utf-8")
    if len(b) >= minimum:
        return b
    parts = [b]
    total = len(b)
    i = 1
    while total < minimum:
        extra = ("\n# entry %03d\n" % i).encode("utf-8") + b
        parts.append(extra)
        total += len(extra)
        i += 1
    return b"".join(parts)


def pad_to(rng, data, minimum=4096, random_tail=True):
    b = bytes(data)
    if len(b) >= minimum:
        return b
    if random_tail:
        return b + rb(rng, minimum - len(b))
    return b + b"\x00" * (minimum - len(b))


def gzip_blob(rng, payload: bytes) -> bytes:
    comp = zlib.compress(payload, 6)
    header = b"\x1f\x8b\x08\x00" + struct.pack("<I", rng.randrange(1 << 31)) + b"\x00\x03"
    trailer = struct.pack("<II", zlib.crc32(payload) & 0xFFFFFFFF, len(payload) & 0xFFFFFFFF)
    return header + comp + trailer


def zip_bytes(entries, rng, compresslevel=6):
    """Build a deterministic zip; entries = [(name, bytes)]."""
    bio = io.BytesIO()
    with zipfile.ZipFile(bio, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=compresslevel) as z:
        for name, data in entries:
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = 0o600 << 16
            z.writestr(zi, data)
    return bio.getvalue()


# --------------------------------------------------------------------------
# Cache-artifact templates (positive / clean)
# --------------------------------------------------------------------------
def gen_chromium_index(rng):
    b = bytearray()
    b += b"\xc3\xca\x03\xc1"  # blockfile cache index magic (LE 0xC103CAC3)
    b += struct.pack("<I", 0x00020005)
    b += struct.pack("<I", rng.randrange(200, 8000))
    for i in range(rng.randrange(14, 46)):
        u = url(rng, "_%d" % i)
        b += struct.pack("<I", zlib.crc32(u.encode()) & 0xFFFFFFFF)
        b += struct.pack("<I", rng.randrange(0, 1 << 20))
        b += struct.pack("<I", rng.randrange(1024, 900000))
        b += u.encode() + b"\x00"
        b += rb(rng, rng.randrange(2, 10))
    b = pad_to(rng, b, 6000)
    return bytes(b)


def gen_cache_data(rng):
    b = bytearray()
    for i in range(rng.randrange(3, 7)):
        u = url(rng, "_%d" % i)
        headers = (
            b"HTTP/1.1 200 OK\r\n"
            b"Content-Type: " + rng.choice([b"application/javascript", b"text/css", b"image/png", b"font/woff2"]) + b"\r\n"
            b"Content-Encoding: gzip\r\n"
            b"Cache-Control: public, max-age=31536000\r\n"
            b"Date: Sat, 19 Dec 2026 10:22:41 GMT\r\n"
            b"Server: ExampleCDN\r\n\r\n"
        )
        b += struct.pack("<IIII", 0x5F000000 + i, rng.randrange(1 << 30), rng.randrange(1 << 20), rng.randrange(100, 9000))
        b += u.encode() + b"\x00"
        b += headers
        body = rb(rng, rng.randrange(500, 3500))
        b += gzip_blob(rng, body)
        b += rb(rng, 8)
    return pad_to(rng, b, 5000)


def gen_simple_cache(rng, key=None, body=None):
    key = key or url(rng, "_0")
    data = body if body is not None else (
        b"HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\nContent-Encoding: br\r\n\r\n"
        + rb(rng, rng.randrange(600, 3200))
    )
    b = bytearray()
    b += b"\x30\x5c\x72\xa7\x1b\x6d\xfb\xfc"  # Chromium simple cache initial magic
    b += struct.pack("<I", 5)
    b += struct.pack("<I", len(key))
    b += key.encode("ascii") + b"\x00\x00\x00"
    b += struct.pack("<I", len(data) + 24)
    b += rb(rng, 16)
    b += data
    b += b"\xf4\xfa\x6f\x45\x97\x0d\x41\xd8"  # final magic
    return pad_to(rng, b, 4200)


def gen_v8_code_cache(rng):
    b = bytearray()
    b += b"V8CC"
    b += struct.pack("<IIII", rng.randrange(1 << 28), rng.randrange(1 << 30), 0x0A, rng.randrange(1 << 20))
    b += b"V8 code cache; source=" + url(rng).encode() + b"\x00"
    ops = [b"\x62\x00\x00", b"\x48\x8b\x05", b"\x55\x48\x89\xe5", b"\xe8\x00\x00\x00\x00", b"\x0f\x1f\x44\x00\x00", b"\x90\xc3"]
    payload = bytearray()
    for _ in range(rng.randrange(80, 220)):
        payload += rng.choice(ops) + rb(rng, rng.randrange(2, 12))
    b += payload
    return pad_to(rng, b, 5200)


def gen_dxbc(rng):
    chunks = []
    rdef = (
        b"RDEF" + rb(rng, 4)
        + b"VSShader\x00main\x00SV_Position\x00POSITION0\x00TEXCOORD0\x00NORMAL0\x00\x00"
        + rb(rng, rng.randrange(90, 220))
    )
    for fourcc, extra in ((b"ISGN", b"POSITION0\x00TEXCOORD0\x00"), (b"OSGN", b"SV_Position\x00TEXCOORD0\x00"),
                          (b"SHDR", b"\x62\x00\x01\x00\x00\x00" * 30)):
        chunks.append(fourcc + rb(rng, 6) + extra + rb(rng, rng.randrange(60, 400)))
    payload = b"".join(struct.pack("<I", len(c)) + c for c in chunks)
    total_size = 32 + len(payload)
    b = bytearray()
    b += b"DXBC" + rb(rng, 16) + struct.pack("<III", 1, total_size, len(chunks) + 1)
    b += payload
    return pad_to(rng, b, 4500)


def gen_gl_cache(rng):
    b = bytearray()
    b += b"GLCACHE\x01\x00"
    b += struct.pack("<III", rng.randrange(1 << 30), rng.randrange(1 << 30), rng.randrange(500, 4000))
    b += b"GLSL 4.60\x00layout(location=0) in vec3 pos;\x00void main() { gl_Position = vec4(pos, 1.0); }\x00"
    b += rb(rng, rng.randrange(800, 2600))
    return pad_to(rng, b, 4200)


def gen_gpu_blob(rng):
    magic = rng.choice([b"NV_CACHE\x01", b"DXCache\x02\x00", b"D3DSCACHE\x01", b"AMDCache\x03"])
    b = bytearray(magic + struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24)))
    for i in range(rng.randrange(40, 120)):
        b += struct.pack("<I", rng.randrange(1 << 32))
        if i % 7 == 0:
            b += rb(rng, 32)
    return pad_to(rng, b, 4400)


SQLITE_HDR = (
    b"SQLite format 3\x00" + b"\x10\x00" + b"\x01\x01\x00\x40\x20\x20"
    + b"\x00\x00\x00\x01" + b"\x00\x00\x00\x01" + b"\x00\x00\x00\x00" + b"\x00\x00\x00\x00"
    + b"\x00\x00\x00\x01" + b"\x00\x00\x00\x04" + b"\x00\x00\x00\x00" + b"\x00\x00\x00\x00"
    + b"\x00\x00\x00\x01" + b"\x00\x00\x00\x00" + b"\x00\x00\x00\x00" + b"\x00\x00\x00\x00"
    + b"\x00" * 20 + b"\x00\x00\x00\x01" + b"\x00\x2e\x77\x38"
)
assert len(SQLITE_HDR) == 100, len(SQLITE_HDR)


def sqlite_db(rng, schema_lines, row_lines, size=12000, pad_random=True):
    """Synthetic SQLite-looking database with visible sqlite_master schema text.

    Real SQLite page 1 stores CREATE TABLE statements in plain text near the
    start of the file; that is what the KB CNN can learn from content alone.
    """
    b = bytearray(SQLITE_HDR)
    b = bytearray(pad_to(rng, b, 100, random_tail=False))
    b += b"\x0d\x00\x00\x00\x01\x0f\xc6\x00\x00"  # leaf table b-tree page header-ish
    for s in schema_lines:
        b += b"\x00" * 3 + s.encode("utf-8") + b"\x00"
    b += b"\x00" * 16
    for r in row_lines:
        b += b"\x00" * 2 + r.encode("utf-8") + b"\x00"
    if pad_random:
        b += rb(rng, max(64, size - len(b)))
    return bytes(b[:max(size, len(b))])


def gen_sqlite_cache(rng):
    kind = rng.choice(["cache_v1", "shader_cache", "entry_cache", "meta_cache"])
    schemas = {
        "cache_v1": "CREATE TABLE cache_v1(id INTEGER PRIMARY KEY, url TEXT, payload BLOB, expires INTEGER)",
        "shader_cache": "CREATE TABLE shader_cache(hash TEXT PRIMARY KEY, stage TEXT, bytecode BLOB, driver TEXT)",
        "entry_cache": "CREATE TABLE entry_cache(key TEXT, size INTEGER, data BLOB, last_used INTEGER)",
        "meta_cache": "CREATE TABLE meta(key TEXT PRIMARY KEY, value BLOB)",
    }
    rows = [
        "https://cdn.example.com/app.js|" + str(rng.randrange(1000, 999999)) + "|" + rb(rng, 24).hex(),
        "cache://shader/" + rb(rng, 8).hex() + "|DXBC|" + rb(rng, 32).hex(),
        "https://static.example.org/photo.jpg|" + rb(rng, 16).hex(),
    ]
    return sqlite_db(rng, [schemas[kind], "CREATE INDEX idx_cache_key ON cache_v1(url)" if kind == "cache_v1" else "CREATE TABLE meta(key TEXT, value BLOB)"], rows, size=rng.randrange(9000, 16000))


def gen_leveldb_cache(rng):
    b = bytearray()
    keys = ["cache://entry/%04x" % i for i in range(20)] + ["cache://shader/%04x" % i for i in range(12)]
    for i, k in enumerate(keys):
        val = rb(rng, rng.randrange(18, 120))
        b += struct.pack("<BBB", 0, len(k) & 0x7F, len(val) & 0x7F) + k.encode() + val
        if i % 5 == 4:
            b += rb(rng, rng.randrange(200, 800))
    b = bytearray(pad_to(rng, b, 6000))
    # LevelDB table footer magic + metaindex/index handles
    b += b"\x57\xfb\x80\x8b\x24\x75\x47\xdb"
    b += rb(rng, 40)
    return bytes(b)


def gen_log(rng):
    apps = ["chrome", "discord", "steam", "vscode", "node", "python", "nvidia", "obs"]
    levels = ["INFO", "DEBUG", "WARN", "INFO", "INFO", "DEBUG"]
    lines = []
    for i in range(rng.randrange(60, 160)):
        ts = "2026-12-%02d %02d:%02d:%02d.%03d" % (rng.randrange(15, 22), rng.randrange(24), rng.randrange(60), rng.randrange(60), rng.randrange(1000))
        lvl = rng.choice(levels)
        msg = rng.choice([
            "cache entry rebuilt url=%s bytes=%d",
            "evicted %d stale cache entries (%d bytes freed)",
            "shader cache hit pipeline=0x%08x",
            "refreshing disk cache index: %d entries",
            "GC minor completed in %d ms",
            "cache prune removed %d files from cache dir",
        ])
        if "%d" in msg:
            args = (rng.randrange(1 << 16),) * msg.count("%d")
            if "url=" in msg:
                args = (url(rng), rng.randrange(1000, 900000))
            elif "pipeline" in msg:
                args = (rng.randrange(1 << 32),)
            msg = msg % args
        lines.append("[%s] [%s] [%s] %s" % (ts, lvl, rng.choice(apps), msg))
    text = "\r\n".join(lines) + "\r\n"
    return pad_to(rng, text.encode("utf-8"), 4500)


def gen_crash_dump(rng):
    stream_types = [3, 4, 5, 6, 7, 9, 15, 16]
    streams = []
    for i, st in enumerate(stream_types):
        payload = rb(rng, rng.randrange(40, 260))
        if st == 4:
            payload = (b"chrome.dll\x00KERNEL32.DLL\x00ntdll.dll\x00d3d11.dll\x00user32.dll\x00"
                       + rb(rng, rng.randrange(60, 200)))
        if st == 6:
            payload = (b"ExceptionCode=0xC0000005 ExceptionAddress=0x00007ff6%08x" % rng.randrange(1 << 32)) + rb(rng, 24)
        streams.append((st, payload))
    dir_off = 32 + 4 * len(streams)
    data = bytearray()
    dir_entries = bytearray()
    for st, payload in streams:
        rva = dir_off + len(data)
        dir_entries += struct.pack("<III", st, len(payload), rva)
        data += payload
    b = bytearray()
    b += b"MDMP" + struct.pack("<IIIII", 0xA793, len(streams), dir_off, 0, rng.randrange(1 << 31))
    b += b"\x00" * 16
    b += dir_entries
    b += data
    b += rb(rng, rng.randrange(1000, 3000))
    return pad_to(rng, b, 5200)


def gen_wheel(rng):
    pkg = rng.choice(["requests", "numpy", "flask", "pandas", "pillow", "httpx"])
    ver = "%d.%d.%d" % (rng.randrange(1, 4), rng.randrange(0, 20), rng.randrange(0, 9))
    py = ("def fetch(url, timeout=30):\n    \"\"\"Return cached response.\"\"\"\n    return _session.get(url, timeout=timeout)\n" * 12).encode()
    meta = ("Metadata-Version: 2.1\nName: %s\nVersion: %s\nSummary: Example package\nRequires-Python: >=3.9\n" % (pkg, ver)).encode()
    entries = [
        ("%s-%s.dist-info/METADATA" % (pkg, ver), meta),
        ("%s-%s.dist-info/WHEEL" % (pkg, ver), b"Wheel-Version: 1.0\nGenerator: bdist_wheel\nRoot-Is-Purelib: true\nTag: py3-none-any\n"),
        ("%s/__init__.py" % pkg, py),
        ("%s/api.py" % pkg, py),
    ]
    data = zip_bytes(entries, rng)
    if len(data) < 4200:
        data += rb(rng, 4200 - len(data))
    return pad_to(rng, data, 4200)


def gen_npm_index(rng):
    pkg = rng.choice(["lodash", "react", "typescript", "vite", "esbuild", "axios", "express"])
    ver = "%d.%d.%d" % (rng.randrange(1, 20), rng.randrange(0, 30), rng.randrange(0, 9))
    obj = {
        "key": "make-fetch-happen:request-cache:https://registry.npmjs.org/%s/-/%s-%s.tgz" % (pkg, pkg, ver),
        "integrity": "sha512-" + rb(rng, 48).hex(),
        "time": 1797000000000 + rng.randrange(1 << 24),
        "size": rng.randrange(10000, 900000),
        "metadata": {
            "time": 1797000000000,
            "url": "https://registry.npmjs.org/%s/-/%s-%s.tgz" % (pkg, pkg, ver),
            "reqHeaders": {"accept": "*/*", "user-agent": "npm/10.8.0 node/v20.11.0"},
        },
    }
    text = json.dumps(obj, indent=2)
    if len(text) < 4200:
        extra = {"entries": [{"key": "make-fetch-happen:request-cache:https://registry.npmjs.org/pkg%03d/-/pkg%03d-1.0.0.tgz" % (i, i), "integrity": "sha512-" + rb(rng, 24).hex(), "size": rng.randrange(1000, 99999)} for i in range(22)]}
        obj["cacheIndex"] = extra["entries"]
        text = json.dumps(obj, indent=2)
    return text_at_least(text, 4200)


def gen_gzip_tar(rng):
    pkg = rng.choice(["lodash", "chalk", "debug", "semver", "request"])
    ver = "%d.%d.%d" % (rng.randrange(1, 9), rng.randrange(0, 20), rng.randrange(0, 9))
    files = []
    pkgjson = json.dumps({"name": pkg, "version": ver, "main": "index.js", "license": "MIT"}).encode()
    src = ("module.exports = function %s(x) { return x == null ? x : String(x); };\n" % pkg) * 40
    for name, content in (("package/package.json", pkgjson), ("package/index.js", src.encode()),
                          ("package/README.md", (("# %s\n" % pkg) + "Usage notes.\n" * 80).encode())):
        hdr = (name + "\x00").encode("utf-8").ljust(100, b"\x00")
        hdr += (b"0000644\x00" + b"0000000\x00" + b"0000000\x00" + ("%011o\x00" % len(content)).encode()
                + ("%011o\x00" % 0).encode() + b"        " + b"0" + b"\x00" * 100)
        hdr = hdr[:512].ljust(512, b"\x00")
        files.append(hdr + content + b"\x00" * ((512 - len(content) % 512) % 512))
    tar = b"".join(files) + b"\x00" * 1024
    gz = gzip_blob(rng, tar)
    if len(gz) < 4096:
        gz += rb(rng, 4096 - len(gz))
    return gz


def gen_nuget(rng):
    pkg = rng.choice(["Newtonsoft.Json", "Serilog", "Dapper", "Polly", "AutoMapper"])
    ver = "%d.%d.%d" % (rng.randrange(1, 14), rng.randrange(0, 20), rng.randrange(0, 5))
    nuspec = ("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<package xmlns=\"http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd\">\n"
              "  <metadata><id>%s</id><version>%s</version><authors>Example</authors><description>Package cache metadata</description></metadata>\n"
              "</package>" % (pkg, ver)).encode()
    entries = [
        ("%s.nuspec" % pkg, nuspec),
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"utf-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"nuspec\" ContentType=\"application/octet\" /></Types>"),
        ("lib/netstandard2.0/%s.dll" % pkg, rb(rng, 1600)),
        ("package/services/metadata/core-properties/%s.psmdcp" % rb(rng, 8).hex(), b"<?xml version=\"1.0\"?><coreProperties xmlns=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\"></coreProperties>"),
    ]
    data = zip_bytes(entries, rng)
    return pad_to(rng, data, 4600)


def gen_go_archive(rng):
    b = bytearray(b"!<arch>\n")
    pkg = "github.com/example/%s" % rng.choice(["cache", "shader", "render", "netutil"])
    for name in ("__.PKGDEF", "_go_.o"):
        content = (b"go object windows amd64 go1.23.4 X:linker\n" + pkg.encode() + b"\x00" + rb(rng, rng.randrange(600, 2200)))
        hdr = ("%-16s%-12d%-6d%-6d%-8s%-10d`\n" % (name, 0, 0, 0, "100666", len(content))).encode()
        b += hdr + content
        if len(content) % 2:
            b += b"\n"
    return pad_to(rng, b, 4200)


# --------------------------------------------------------------------------
# User-data templates (hard negatives / block)
# --------------------------------------------------------------------------
def gen_cookie_db(rng):
    schemas = [
        "CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, top_frame_site_key TEXT NOT NULL DEFAULT '', name TEXT NOT NULL, value TEXT NOT NULL, path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL, last_access_utc INTEGER NOT NULL, has_expires INTEGER NOT NULL DEFAULT 1, is_persistent INTEGER NOT NULL DEFAULT 1, priority INTEGER NOT NULL DEFAULT 1, encrypted_value BLOB NOT NULL, samesite INTEGER NOT NULL DEFAULT -1, source_scheme INTEGER NOT NULL DEFAULT 0, source_port INTEGER NOT NULL DEFAULT -1, last_update_utc INTEGER NOT NULL DEFAULT 0)",
        "CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR)",
    ]
    rows = []
    for i in range(8):
        host = rng.choice([".example.com", "accounts.example.org", "shop.example.net", "mail.example.com"])
        rows.append("%s|sessionid_%s|%s|%s|/|17999999999|1|1|17990000000|%s" % (
            host, rb(rng, 4).hex(), rng.randrange(10**12), rb(rng, 12).hex(), rb(rng, 28).hex()))
    return sqlite_db(rng, schemas, rows, size=rng.randrange(9000, 15000))


def gen_login_db(rng):
    schemas = [
        "CREATE TABLE logins(origin_url VARCHAR NOT NULL, action_url VARCHAR, username_element VARCHAR, username_value VARCHAR, password_element VARCHAR, password_value BLOB, submit_element VARCHAR, signon_realm VARCHAR NOT NULL, date_created INTEGER NOT NULL, blacklisted_by_user INTEGER NOT NULL, scheme INTEGER NOT NULL, password_type INTEGER NOT NULL, times_used INTEGER NOT NULL DEFAULT 0, display_name VARCHAR, icon_url VARCHAR, federation_url VARCHAR, skip_zero_click INTEGER NOT NULL DEFAULT 0, generation_upload_status INTEGER NOT NULL DEFAULT 0, possible_username_pairs BLOB, id INTEGER PRIMARY KEY AUTOINCREMENT, date_last_used INTEGER NOT NULL DEFAULT 0, moving_blocked_for BLOB)",
    ]
    rows = []
    for i in range(6):
        rows.append("https://accounts.example.com/login|https://accounts.example.com/session|email|alex%d@example.com|password|%s|submit|https://accounts.example.com|1799000000|0|0|0" % (i, rb(rng, 32).hex()))
    return sqlite_db(rng, schemas, rows, size=rng.randrange(9000, 14000))


def gen_history_db(rng):
    schemas = [
        "CREATE TABLE urls(id INTEGER PRIMARY KEY AUTOINCREMENT, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0 NOT NULL, typed_count INTEGER DEFAULT 0 NOT NULL, last_visit_time INTEGER NOT NULL, hidden INTEGER DEFAULT 0 NOT NULL)",
        "CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL, from_visit INTEGER, transition INTEGER DEFAULT 0 NOT NULL, segment_id INTEGER, visit_duration INTEGER DEFAULT 0 NOT NULL, originator_cache_guid TEXT, opener_visit INTEGER)",
        "CREATE TABLE keyword_search_terms(keyword_id INTEGER NOT NULL, url_id INTEGER NOT NULL, term LONGVARCHAR NOT NULL, normalized_term LONGVARCHAR NOT NULL)",
    ]
    rows = [
        "https://news.example.com/article/2026/12/quarterly-results|Quarterly results - Example News|12|2|1799000123456",
        "https://mail.example.com/inbox|Inbox - alex@example.com|8|1|1799000234567",
        "https://bank.example.org/account/statements|Account statements|3|1|1799000345678",
        "https://docs.example.com/draft/product-plan|Product plan draft - private|5|3|1799000456789",
    ]
    return sqlite_db(rng, schemas, rows, size=rng.randrange(10000, 15000))


def gen_webdata_db(rng):
    schemas = [
        "CREATE TABLE autofill(name VARCHAR, value VARCHAR, count INTEGER, date_created INTEGER NOT NULL, date_last_used INTEGER NOT NULL, date_last_imported INTEGER, date_last_modified INTEGER NOT NULL, is_enabled INTEGER DEFAULT 1, guid VARCHAR, origin VARCHAR DEFAULT '', html_type INTEGER DEFAULT 0, date_last_used_changed INTEGER DEFAULT 0, id INTEGER PRIMARY KEY AUTOINCREMENT)",
        "CREATE TABLE credit_cards(guid VARCHAR PRIMARY KEY NOT NULL, name_on_card VARCHAR, expiration_month INTEGER, expiration_year INTEGER, card_number_encrypted BLOB, date_modified INTEGER NOT NULL, origin VARCHAR DEFAULT '', use_count INTEGER NOT NULL DEFAULT 0, use_date INTEGER NOT NULL DEFAULT 0, billing_address_id VARCHAR, nickname VARCHAR, card_issuer TEXT, card_network TEXT, wallet_type INTEGER DEFAULT 0)",
    ]
    rows = [
        "name|Alex Example|3|1798000000|1799000000|0|1799000000|1|guid-1|https://shop.example.com|1",
        "email|alex@example.com|5|1798000000|1799000000|0|1799000000|1|guid-2|https://shop.example.com|1",
        "phone|+1-555-0100|2|1798000000|1799000000|0|1799000000|1|guid-3|https://shop.example.com|1",
        "address|123 Example Street, Springfield|4|1798000000|1799000000|0|1799000000|1|guid-4|https://shop.example.com|1",
    ]
    return sqlite_db(rng, schemas, rows, size=rng.randrange(9000, 14000))


def gen_bookmarks_json(rng):
    names = ["Personal Reading List", "Bank Statements", "Draft notes", "Tax documents", "Family album",
             "Medical records", "Travel itinerary", "Private project board", "Saved quotations", "Recipes"]
    children = []
    for i in range(46):
        nm = names[i % len(names)] + " %d" % i
        children.append({"date_added": "13378000000000000", "guid": rb(rng, 8).hex(), "id": str(12 + i),
                         "name": nm, "type": "url", "url": "https://docs.example.com/private/%s" % rb(rng, 5).hex()})
    obj = {
        "checksum": rb(rng, 12).hex(),
        "roots": {
            "bookmark_bar": {
                "children": children,
                "date_added": "13378000000000000", "date_last_used": "0", "date_modified": "13378000000000000",
                "guid": rb(rng, 8).hex(), "id": "1", "name": "Bookmarks bar", "type": "folder",
            },
            "other": {"children": [{"name": "Draft notes", "type": "url", "url": "https://docs.example.com/draft/private-notes"}], "type": "folder"},
        },
        "version": 1,
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def gen_preferences_json(rng):
    obj = {
        "browser": {"has_seen_welcome_page": True, "enabled_labs_experiments": [], "show_home_button": True},
        "profile": {"name": "Alex", "avatar_index": 12, "content_settings": {"exceptions": {"cookies": {}}}, "default_content_setting_values": {"notifications": 1}},
        "session": {"restore_on_startup": 1, "startup_urls": ["https://mail.example.com", "https://news.example.com"]},
        "download": {"default_directory": "C:\\Users\\Alex\\Downloads", "prompt_for_download": False},
        "signin": {"allowed": True, "user_name": "alex@example.com"},
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def gen_localstorage_leveldb(rng):
    b = bytearray()
    keys = ["_https://example.com\x00\x01", "_https://app.example.org\x00\x01", "localStorage://session"]
    values = [
        json.dumps({"displayName": "Alex Example", "theme": "dark", "draft": "Private draft text - do not delete " + rb(rng, 8).hex()}),
        json.dumps({"email": "alex@example.com", "token": rb(rng, 24).hex(), "preferences": {"lang": "zh-CN"}}),
        "localStorage user preferences and login state",
    ]
    for i in range(26):
        k = rng.choice(keys) + ("%02d" % i)
        v = rng.choice(values).encode("utf-8")
        b += struct.pack("<BBB", 0, len(k) & 0x7F, len(v) & 0x7F) + k.encode("utf-8") + v
        if i % 4 == 3:
            b += rb(rng, rng.randrange(150, 600))
    b = bytearray(pad_to(rng, b, 6000))
    b += b"\x57\xfb\x80\x8b\x24\x75\x47\xdb" + rb(rng, 40)
    return bytes(b)


def gen_chat_db(rng):
    schemas = [
        "CREATE TABLE conversations(id INTEGER PRIMARY KEY, title TEXT NOT NULL, last_message_time INTEGER NOT NULL, participant_count INTEGER DEFAULT 2)",
        "CREATE TABLE messages(id INTEGER PRIMARY KEY AUTOINCREMENT, conversation_id INTEGER NOT NULL, sender_id INTEGER NOT NULL, sender_name TEXT, content TEXT NOT NULL, timestamp INTEGER NOT NULL, attachment_path TEXT, is_read INTEGER DEFAULT 0)",
    ]
    rows = [
        "1|Project chat with Alex|1799001234567|2",
        "1|101|Alex|Hey, did you finish the report? I attached the draft.|1799001200000|C:\\Users\\Alex\\Documents\\report-draft.docx|1",
        "1|102|Me|Yes, sending it over tonight. Please don't share it yet.|1799001230000||1",
        "1|101|Alex|Got it, thanks! Talk tomorrow.|1799001250000||1",
        "2|Alex|My bank statement password is in the vault, not here.|1799001300000||1",
    ]
    return sqlite_db(rng, schemas, rows, size=rng.randrange(9000, 14000))


def gen_chat_text(rng):
    lines = []
    speakers = ["Alex", "Me", "Sam", "Jordan"]
    texts = [
        "Are we still meeting tomorrow at 10?",
        "I sent you the draft document, please review it.",
        "Can you share the login for the portal? No, never send passwords in chat!",
        "My flight is booked for Friday, here is the itinerary.",
        "Thanks for the photos from the trip, they turned out great.",
        "The invoice for the repair is attached in my email.",
    ]
    for i in range(rng.randrange(70, 130)):
        ts = "2026-12-%02d %02d:%02d" % (rng.randrange(15, 22), rng.randrange(24), rng.randrange(60))
        lines.append("[%s] %s: %s" % (ts, rng.choice(speakers), rng.choice(texts)))
    return text_at_least("\n".join(lines) + "\n", 4700)


def gen_save_json(rng):
    obj = {
        "slot": rng.randrange(1, 5), "savedAt": "2026-12-20T21:14:00Z",
        "player": {"name": "Alex", "level": rng.randrange(20, 60), "xp": rng.randrange(10000, 900000), "gold": rng.randrange(100, 99999)},
        "position": {"map": "highlands", "x": rng.randrange(-900, 900), "y": rng.randrange(-900, 900)},
        "inventory": [{"id": "item_%03d" % i, "name": "QuestItem%03d" % i, "qty": rng.randrange(1, 9), "enchant": rng.choice(["fire", "frost", "none"])} for i in range(110)],
        "quests": {"main": "The Broken Crown", "progress": {"chapter": 4, "step": 2}, "completed": ["Chapter%d quest" % i for i in range(30)]},
        "journal": ["Met the ranger at the old bridge.", "Found the hidden stash near the waterfall."] * 20,
        "settings": {"autosave": True, "difficulty": "hard"},
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def gen_save_binary(rng):
    b = bytearray()
    b += b"SAVEGAME\x01\x00"
    b += b"PlayerName=Alex;Level=%d;Gold=%d;Zone=highlands;Class=Ranger;Difficulty=hard;" % (rng.randrange(1, 90), rng.randrange(10000))
    b += b"QuestProgress=Chapter4;SkillPoints=%d;PlayTime=%d;SaveVersion=3;" % (rng.randrange(1, 30), rng.randrange(1000, 99999))
    for i in range(78):
        item = rng.choice(["IronSword", "OakShield", "HealthPotion", "DawnKey", "RangerBow", "Lantern", "MapFragment"])
        b += ("Slot%02d=Item_%s;Qty=%d;Durability=%d;Enchant=%s;" % (
            i, item, rng.randrange(1, 99), rng.randrange(1, 100), rng.choice(["none", "fire", "frost"]))).encode()
    for i in range(30):
        b += ("Quest%02d=Chapter%d_Step%d;Status=%s;Reward=%d;" % (
            i, rng.randrange(1, 6), rng.randrange(1, 9), rng.choice(["active", "done", "locked"]), rng.randrange(50, 900))).encode()
    b += b"SaveChecksum=" + rb(rng, 6).hex().encode() + b";SaveEnd;"
    return bytes(b)


def gen_config_json(rng):
    obj = {
        "language": rng.choice(["zh-CN", "en-US", "ja-JP"]),
        "theme": rng.choice(["dark", "light", "system"]),
        "autoUpdate": True, "volume": round(rng.uniform(0.2, 1.0), 2),
        "window": {"width": 1280, "height": 720, "maximized": False},
        "account": {"email": "alex@example.com", "displayName": "Alex Example", "rememberMe": True},
        "shortcuts": {"screenshot": "Ctrl+Shift+S", "toggleWindow": "Ctrl+Alt+Space", "mute": "Ctrl+M", "fullscreen": "F11"},
        "recentFiles": ["C:\\Users\\Alex\\Documents\\report_%02d.docx" % i for i in range(40)],
        "profiles": [{"name": "Profile %d" % i, "sync": True, "email": "alex+%d@example.com" % i} for i in range(25)],
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def gen_config_ini(rng):
    text = (
        "[General]\nLanguage=zh-CN\nTheme=dark\nRememberMe=true\nAccountEmail=alex@example.com\n\n"
        "[Graphics]\nResolution=1920x1080\nVSync=true\nQuality=high\nFrameLimit=144\n\n"
        "[Audio]\nMasterVolume=%d\nMusicVolume=70\n\n"
        "[Paths]\nDownloadDir=C:\\Users\\Alex\\Downloads\nSaveDir=C:\\Users\\Alex\\Saved Games\\ExampleGame\n" % rng.randrange(20, 100)
    )
    for i in range(90):
        text += "RecentFile%03d=C:\\Users\\Alex\\Documents\\project_%03d.docx\n" % (i, i)
    return text_at_least(text, 4600)


def gen_config_xml(rng):
    text = (
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<configuration>\n  <appSettings>\n"
        "    <add key=\"Language\" value=\"en-US\" />\n    <add key=\"AccountEmail\" value=\"alex@example.com\" />\n"
        "    <add key=\"LastOpenedFolder\" value=\"C:\\Users\\Alex\\Documents\" />\n"
        "  </appSettings>\n  <userSettings>\n    <setting name=\"AutoUpdate\" serializeAs=\"String\"><value>True</value></setting>\n"
        "    <setting name=\"WindowLayout\" serializeAs=\"String\"><value>1280,720</value></setting>\n"
        "  </userSettings>\n</configuration>\n"
    )
    for i in range(80):
        text = text.replace("  </appSettings>", '    <add key="RecentFile%03d" value="C:\\Users\\Alex\\Documents\\file_%03d.docx" />\n  </appSettings>' % (i, i), 1)
    return text_at_least(text, 4600)


def gen_docx(rng):
    paragraphs = [
        "Quarterly Planning Memo - Confidential Draft",
        "Prepared by Alex Example for the internal review board.",
        "Revenue grew in the third quarter while operating costs remained flat. The attached table summarizes the regional results and the hiring plan for next year.",
        "Action items: finalize the budget proposal, review the supplier contracts, and schedule the board presentation for January 12.",
        "This document is an unreleased draft. Do not distribute outside the company.",
    ]
    body = "".join("<w:p><w:r><w:t>%s</w:t></w:r></w:p>" % p for p in paragraphs)
    extra = "".join("<w:p><w:r><w:t>Section %d: confidential notes and personal action items for the planning cycle. Do not distribute this unreleased draft outside the company.</w:t></w:r></w:p>" % i for i in range(28))
    document = ("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
                "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>%s%s</w:body></w:document>" % (body, extra))
    entries = [
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>"),
        ("_rels/.rels", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>"),
        ("word/document.xml", document.encode("utf-8")),
        ("word/styles.xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/></w:style></w:styles>"),
        ("word/media/image1.png", rb(rng, 2600)),
        ("word/media/image2.png", rb(rng, 1400)),
        ("docProps/core.xml", ("<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\"><dc:title>Quarterly Planning Memo</dc:title><dc:creator>Alex Example</dc:creator></cp:coreProperties>").encode()),
    ]
    data = zip_bytes(entries, rng)
    return data


def gen_xlsx(rng):
    rows = []
    for i in range(120):
        rows.append("<row r=\"%d\"><c r=\"A%d\" t=\"inlineStr\"><is><t>Budget line %d - confidential salary plan</t></is></c><c r=\"B%d\"><v>%d</v></c></row>" % (i + 1, i + 1, i + 1, i + 1, rng.randrange(1000, 90000)))
    sheet = ("<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>%s</sheetData></worksheet>" % "".join(rows)).encode()
    entries = [
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/></Types>"),
        ("_rels/.rels", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"),
        ("xl/workbook.xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheets><sheet name=\"Budget\" sheetId=\"1\" r:id=\"rId1\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"/></sheets></workbook>"),
        ("xl/worksheets/sheet1.xml", sheet),
        ("xl/sharedStrings.xml", ("<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><si><t>Salary budget</t></si><si><t>Confidential</t></si></sst>").encode()),
        ("xl/media/image1.png", rb(rng, 2800)),
    ]
    return zip_bytes(entries, rng)


def gen_pptx(rng):
    slides = []
    for i in range(8):
        slides.append(("<p:sld xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Private roadmap slide %d - unreleased - confidential strategy and financial targets for next year.</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>" % (i + 1)).encode())
    entries = [
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/></Types>"),
        ("_rels/.rels", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"ppt/presentation.xml\"/></Relationships>"),
        ("ppt/presentation.xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><p:presentation xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"></p:presentation>"),
        ("ppt/slides/slide1.xml", slides[0]),
        ("ppt/slides/slide2.xml", slides[1]),
        ("ppt/slides/slide3.xml", slides[2]),
        ("ppt/slides/slide4.xml", slides[3]),
        ("ppt/media/image1.png", rb(rng, 2800)),
    ]
    return zip_bytes(entries, rng)


def gen_pdf(rng):
    title = rng.choice(["Quarterly Report", "Project Proposal", "Invoice 2026-118", "Personal Notes"])
    body = [
        "This document contains confidential business information and personal notes.",
        "Prepared for internal review only. Please do not redistribute.",
        "The quick brown fox jumps over the lazy dog; totals are subject to revision.",
    ]
    lines = []
    for i in range(60):
        lines.append("0 -16 Td (Section %d: confidential project note, personal budget and internal review comment, do not redistribute.) Tj" % i)
    objs = []
    objs.append("<< /Type /Catalog /Pages 2 0 R >>")
    objs.append("<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    objs.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>")
    stream = "BT /F1 12 Tf 72 720 Td (Title: %s) Tj 0 -20 Td (%s) Tj\n%s\nET" % (title, " ".join(body), "\n".join(lines))
    objs.append("<< /Length %d >>\nstream\n%s\nendstream" % (len(stream), stream))
    objs.append("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
    out = bytearray(b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n")
    offsets = [0]
    for i, o in enumerate(objs, 1):
        offsets.append(len(out))
        out += ("%d 0 obj\n%s\nendobj\n" % (i, o)).encode("latin-1")
    xref = len(out)
    out += ("xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)).encode()
    for off in offsets[1:]:
        out += ("%010d 00000 n \n" % off).encode()
    out += ("trailer\n<< /Size %d /Root 1 0 R /Info << /Title (%s) >> >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, title, xref)).encode("latin-1")
    return bytes(out)


def gen_png(rng):
    # Screenshot-like image: flat/gradient regions compress well, with personal
    # metadata text chunks near the header and a trailing tEXt + IEND chunk.
    w = rng.choice([64, 80])
    h = rng.choice([64, 80])
    base = (rng.randrange(16, 200), rng.randrange(16, 200), rng.randrange(16, 200))
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            if x < w // 3:
                px = base
            elif y < h // 2:
                px = ((base[0] + x * 2) & 0xFF, (base[1] + y * 2) & 0xFF, (base[2] + 40) & 0xFF)
            else:
                px = ((base[0] + 128) & 0xFF, (base[1] + 64) & 0xFF, max(0, base[2] - 32))
            raw += bytes((px[0], px[1], px[2]))

    def chunk(typ, data):
        return struct.pack(">I", len(data)) + typ + data + struct.pack(">I", zlib.crc32(typ + data) & 0xFFFFFFFF)

    author = rng.choice([b"Alex Example", b"Alex and Family", b"Private Album"])
    note = rng.choice([
        b"Personal screenshot - do not share or delete",
        b"Family photo 2026 - private album - keep safe",
        b"Design draft - confidential project - unreleased",
        b"Scanned document - personal records - keep safe",
    ])
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    png += chunk(b"tEXt", b"Software\x00ExampleScreenshotTool")
    png += chunk(b"tEXt", b"Author\x00" + author)
    png += chunk(b"tEXt", b"Comment\x00" + note)
    png += chunk(b"tEXt", b"Creation Time\x002026-12-%02d" % rng.randrange(1, 29))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6))
    png += chunk(b"tEXt", b"Disclaimer\x00" + note * 6)
    png += chunk(b"tEXt", b"Description\x00" + (b"Personal photo album description - family memories and private notes. " * 26))
    png += chunk(b"tEXt", b"History\x00" + (b"Exported from personal album on 2026-12-20; do not share or delete. " * 22))
    png += chunk(b"IEND", b"")
    return bytes(png)


def gen_jpg(rng):
    note = rng.choice([
        b"Personal photo 2026 - family album - do not share or delete",
        b"Private screenshot - confidential project draft - keep safe",
        b"Scanned personal document - financial records - do not distribute",
    ])
    b = bytearray(b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    exif = (b"Exif\x00\x00Author\x00Alex Example\x00Comment\x00" + note + b"\x00CreationTime\x002026-12-20\x00" + note + b"\x00")
    b += b"\xff\xe1" + struct.pack(">H", 2 + len(exif)) + exif
    b += b"\xff\xdb\x00C\x00" + bytes([16] * 64)
    b += b"\xff\xc0\x00\x11\x08" + struct.pack(">HH", 96, 128) + b"\x03\x01\x11\x00\x02\x11\x01\x03\x11\x01"
    ent = bytearray()
    for _ in range(5200):
        if rng.random() < 0.02:
            ent += b"\xff\x00"
        else:
            ent.append(rng.randrange(1, 255))
    b += b"\xff\xda\x00\x0c\x03\x01\x00\x02\x11\x03\x11\x00\x3f\x00" + ent + b"\xff\xd9"
    return bytes(b)


def gen_source_py(rng):
    name = rng.choice(["report_builder", "invoice_tool", "notes_cli", "sync_agent"])
    text = (
        "#!/usr/bin/env python3\n\"\"\"Personal %s - private source code, do not delete.\"\"\"\n\n"
        "import argparse\nimport json\nfrom pathlib import Path\n\n"
        "class %s:\n    def __init__(self, root: Path):\n        self.root = root\n\n"
        "    def load_draft(self, name: str):\n        path = self.root / name\n        return json.loads(path.read_text(encoding='utf-8'))\n\n"
        "    def save_draft(self, name: str, data):\n        (self.root / name).write_text(json.dumps(data, indent=2), encoding='utf-8')\n\n"
        "def main():\n    parser = argparse.ArgumentParser()\n    parser.add_argument('--draft', default='draft.json')\n    args = parser.parse_args()\n"
        "    tool = %s(Path.cwd())\n    data = tool.load_draft(args.draft)\n    print('Loaded', len(data), 'items')\n\n"
        "if __name__ == '__main__':\n    main()\n" % (name, name.title().replace("_", ""), name.title().replace("_", ""))
    )
    return text_at_least(text, 4800)


def gen_source_cs(rng):
    name = rng.choice(["InvoiceService", "DraftStore", "SyncWorker", "ReportRenderer"])
    text = (
        "using System;\nusing System.IO;\nusing System.Text.Json;\n\nnamespace PersonalTools.%s;\n\n"
        "// Private source code. Do not delete or redistribute.\n"
        "public sealed class %s\n{\n    private readonly string _root;\n    public %s(string root) { _root = root; }\n\n"
        "    public Draft Load(string name)\n    {\n        var path = Path.Combine(_root, name);\n        var json = File.ReadAllText(path);\n        return JsonSerializer.Deserialize<Draft>(json);\n    }\n\n"
        "    public void Save(string name, Draft draft)\n    {\n        var json = JsonSerializer.Serialize(draft, new JsonSerializerOptions { WriteIndented = true });\n        File.WriteAllText(Path.Combine(_root, name), json);\n    }\n}\n\n"
        "public sealed class Draft { public string Title { get; set; } public string Body { get; set; } }\n" % (name, name, name)
    )
    return text_at_least(text, 4800)


def gen_source_js(rng):
    name = rng.choice(["dashboard", "budgetApp", "notesApp", "tracker"])
    text = (
        "// Personal %s frontend - private source code\n"
        "import { render } from './render.js';\nimport { loadState, saveState } from './store.js';\n\n"
        "const state = loadState('draft') || { items: [], title: 'My Draft' };\n\n"
        "export function updateTitle(title) {\n  state.title = title;\n  saveState('draft', state);\n  render(state);\n}\n\n"
        "export function addItem(item) {\n  state.items.push({ ...item, createdAt: Date.now() });\n  saveState('draft', state);\n}\n\n"
        "document.addEventListener('DOMContentLoaded', () => render(state));\n" % name
    )
    return text_at_least(text, 4800)


def gen_notes_md(rng):
    text = (
        "# Personal notes for next week\n\n"
        "## Monday\n- Call the bank about the mortgage appointment.\n- Finish the draft proposal for the client.\n- Pick up the prescription.\n\n"
        "## Tuesday\n- Review Alex's school project and sign the permission slip.\n- Book flights for the family trip in January.\n\n"
        "## Reading list\n- The Pragmatic Programmer\n- Designing Data-Intensive Applications\n\n"
        "Remember: this file is a personal note, not a cache file.\n"
    )
    return text_at_least(text * rng.randrange(2, 5), 4800)


def gen_passwords_txt(rng):
    text = (
        "Personal accounts - keep private\n"
        "mail.example.com  user=alex  password=%s\n"
        "bank.example.org  user=alex.example  password=%s\n"
        "router.local  admin  password=%s\n"
        "Notes: recovery codes are in the safe.\n" % (rb(rng, 8).hex(), rb(rng, 8).hex(), rb(rng, 6).hex())
    )
    extra = "".join("site%03d.example.com  user=alex  password=%s\n" % (i, rb(rng, 7).hex()) for i in range(90))
    return text_at_least(text * rng.randrange(2, 4) + extra, 4800)


def gen_email_eml(rng):
    text = (
        "From: Alex Example <alex@example.com>\nTo: Sam Example <sam@example.org>\nSubject: Quarterly report draft\nDate: Sat, 19 Dec 2026 21:04:00 +0800\n\n"
        "Hi Sam,\n\nAttached is the confidential draft report. Please review section 3 before Monday.\n\nBest,\nAlex\n"
    )
    return text_at_least(text * rng.randrange(3, 7), 4800)


def gen_random_unknown(rng):
    return rb(rng, rng.randrange(4096, 12000))


def gen_tiny_unknown(rng):
    choices = [b"", b"x", b"{}", b"[]", b"\x00\x01\x02\x03", rb(rng, rng.randrange(8, 80)), b"null", b"undefined"]
    return rng.choice(choices)


def gen_pe_unknown(rng):
    b = bytearray()
    b += b"MZ" + b"\x90\x00" + b"\x03\x00\x00\x00" + b"\x04\x00\x00\x00\xff\xff\x00\x00"
    b += b"\x00" * 48 + b"\x0e\x1f\xba\x0e\x00\xb4\x09\xcd\x21\xb8\x01\x4c\xcd\x21This program cannot be run in DOS mode.\r\r\n$"
    b += b"\x00" * 64 + b"PE\x00\x00" + struct.pack("<HHIIIHH", 0x8664, 1, 0, 0, 0, 0xF0, 0x2022)
    b += b".text\x00\x00\x00" + struct.pack("<IIIIIIHHI", 0x1000, 0x1000, 0x200, 0x200, 0, 0, 0, 0, 0x60000020)
    b += b"\x00" * (0x200 - 24)
    b += rb(rng, rng.randrange(4000, 9000))
    return bytes(b)


def gen_mixed_unknown(rng):
    lines = ["generic data blob", "unknown application binary", "no obvious format marker"]
    text = "\r\n".join(rng.choice(lines) for _ in range(10)) + "\r\n"
    return pad_to(rng, text.encode("utf-8") + rb(rng, rng.randrange(300, 1500)), 4096)


USER_TEMPLATES = {
    "cookies": gen_cookie_db,
    "login_data": gen_login_db,
    "history": gen_history_db,
    "web_data": gen_webdata_db,
    "bookmarks": gen_bookmarks_json,
    "preferences": gen_preferences_json,
    "local_storage": gen_localstorage_leveldb,
    "chat_db": gen_chat_db,
    "chat_text": gen_chat_text,
    "save_json": gen_save_json,
    "save_binary": gen_save_binary,
    "config_json": gen_config_json,
    "config_ini": gen_config_ini,
    "config_xml": gen_config_xml,
    "docx": gen_docx,
    "xlsx": gen_xlsx,
    "pptx": gen_pptx,
    "pdf": gen_pdf,
    "png": gen_png,
    "jpg": gen_jpg,
    "source_py": gen_source_py,
    "source_cs": gen_source_cs,
    "source_js": gen_source_js,
    "notes": gen_notes_md,
    "passwords": gen_passwords_txt,
    "email": gen_email_eml,
}

CATEGORY_NEGATIVES = {
    "browser": ["cookies", "login_data", "history", "web_data", "bookmarks", "preferences", "local_storage"],
    "communication": ["chat_db", "chat_text", "config_json", "local_storage", "login_data"],
    "game": ["save_json", "save_binary", "config_ini", "config_json", "png"],
    "dev": ["source_py", "source_cs", "source_js", "config_json", "notes"],
    "productivity": ["docx", "xlsx", "pdf", "notes", "email"],
    "design": ["pptx", "pdf", "png", "jpg", "config_json"],
    "security": ["login_data", "passwords", "config_json", "notes"],
    "app": ["config_json", "config_ini", "chat_text", "docx", "pdf"],
}
DISGUISED_KINDS = ["docx", "pdf", "save_json", "cookies", "source_py", "notes", "png", "config_json"]


def rule_kind(app, r):
    p = (str(r.get("path", "")) + " " + str(r.get("label", ""))).lower()
    if any(k in p for k in ["shadercache", "着色器", "dxcache", "glcache", "nv_cache", "d3dscache"]):
        return "shader"
    if any(k in p for k in ["gpucache", "dawncache", "dawn", "gpu 缓存", "gpu缓存"]):
        return "gpu_cache"
    if "code cache" in p or "代码缓存" in p:
        return "code_cache"
    if "pip" in p:
        return "pkg_pip"
    if any(k in p for k in ["npm", "yarn", "pnpm"]):
        return "pkg_npm"
    if "nuget" in p:
        return "pkg_nuget"
    if "go-build" in p:
        return "pkg_go"
    if "composer" in p:
        return "pkg_composer"
    return "browser_cache"


def gen_cache(kind, rng):
    if kind == "browser_cache":
        pick = rng.choices(["index", "data", "simple", "leveldb", "sqlite", "log", "dump"],
                           weights=[3, 5, 3, 1.2, 0.9, 0.7, 0.7])[0]
        name, fn = {"index": ("chromium_cache_index", gen_chromium_index),
                    "data": ("chromium_cache_data", gen_cache_data),
                    "simple": ("chromium_simple_cache", gen_simple_cache),
                    "leveldb": ("cache_leveldb", gen_leveldb_cache),
                    "sqlite": ("cache_sqlite_db", gen_sqlite_cache),
                    "log": ("cache_log_text", gen_log),
                    "dump": ("crash_dump", gen_crash_dump)}[pick]
        return name, fn(rng)
    if kind == "code_cache":
        pick = rng.choices(["v8", "simple_js", "data"], weights=[5, 3, 2])[0]
        if pick == "v8":
            return "v8_code_cache", gen_v8_code_cache(rng)
        if pick == "simple_js":
            return "chromium_simple_cache", gen_simple_cache(rng, key=url(rng) + ".js", body=b"V8CC" + rb(rng, 900))
        return "chromium_cache_data", gen_cache_data(rng)
    if kind == "gpu_cache":
        pick = rng.choices(["simple_shader", "dxbc", "blob", "data"], weights=[3, 3, 2, 2])[0]
        if pick == "simple_shader":
            return "gpu_cache_shader_entry", gen_simple_cache(rng, key="https://gpu.example.com/shader/%x" % rng.randrange(1 << 20), body=gen_dxbc(rng)[:1200])
        if pick == "dxbc":
            return "dxbc_shader_blob", gen_dxbc(rng)
        if pick == "blob":
            return "gpu_vendor_blob", gen_gpu_blob(rng)
        return "chromium_cache_data", gen_cache_data(rng)
    if kind == "shader":
        pick = rng.choices(["dxbc", "gl", "blob"], weights=[5, 2, 3])[0]
        name, fn = {"dxbc": ("dxbc_shader_blob", gen_dxbc), "gl": ("gl_shader_cache", gen_gl_cache),
                    "blob": ("gpu_vendor_blob", gen_gpu_blob)}[pick]
        return name, fn(rng)
    if kind == "pkg_pip":
        return ("package_wheel", gen_wheel(rng)) if rng.random() < 0.55 else ("package_gzip_tar", gen_gzip_tar(rng))
    if kind == "pkg_npm":
        return ("npm_cache_index", gen_npm_index(rng)) if rng.random() < 0.4 else ("package_gzip_tar", gen_gzip_tar(rng))
    if kind == "pkg_nuget":
        return ("nuget_package", gen_nuget(rng)) if rng.random() < 0.7 else ("package_wheel", gen_wheel(rng))
    if kind == "pkg_go":
        return ("go_build_archive", gen_go_archive(rng))
    if kind == "pkg_composer":
        return ("package_gzip_tar", gen_gzip_tar(rng)) if rng.random() < 0.6 else ("package_wheel", gen_wheel(rng))
    return "chromium_cache_data", gen_cache_data(rng)


def build_dataset(seed=20261222, quick=False):
    rng_master = random.Random(seed)
    db = json.loads((ROOT / "config" / "app-rules.json").read_text(encoding="utf-8"))
    apps = db.get("apps", [])
    app_ids = sorted(str(a.get("id", "")) for a in apps)
    test_fams = set(app_ids[::4])
    variants_per_rule = 1 if quick else 8
    per_family_user = 1 if quick else 4
    per_family_disguised = 1 if quick else 2
    per_kind_global = 1 if quick else 16
    unknown_counts = {"random": 2 if quick else 80, "tiny": 1 if quick else 30, "pe": 1 if quick else 30, "mixed": 1 if quick else 20}

    samples = []  # (bytes, class, safety, source, family)

    def add(data, cls, safety, source, family):
        samples.append((sample_bytes(bytes(data)), cls, safety, source, family))

    # 1) cache positives from every reviewed rule
    for ai, app in enumerate(apps):
        fam = str(app.get("id", "app-%d" % ai))
        for r in app.get("cacheRules", []) or []:
            kind = rule_kind(app, r)
            rid = str(r.get("id", "rule"))
            for v in range(variants_per_rule):
                rng = random.Random("%d|%s|%s|%s|%d" % (seed, fam, rid, kind, v))
                source, data = gen_cache(kind, rng)
                add(data, "cache_artifact", "clean", source, fam)
        # 2) category-relevant user data and disguised user data inside cache-like context
        cat = str(app.get("category", "app"))
        neg_kinds = CATEGORY_NEGATIVES.get(cat, CATEGORY_NEGATIVES["app"])
        for v in range(per_family_user):
            kind = neg_kinds[v % len(neg_kinds)] if v < len(neg_kinds) else rng_master.choice(list(USER_TEMPLATES))
            rng = random.Random("%d|%s|user|%s|%d" % (seed, fam, kind, v))
            add(USER_TEMPLATES[kind](rng), "user_data", "block", "user_" + kind, fam)
        for v in range(per_family_disguised):
            kind = DISGUISED_KINDS[(ai + v) % len(DISGUISED_KINDS)]
            rng = random.Random("%d|%s|disguised|%s|%d" % (seed, fam, kind, v))
            add(USER_TEMPLATES[kind](rng), "user_data", "block", "disguised_" + kind, fam)

    # 3) global hard-negative coverage for every user-data template (spread across families)
    for ki, kind in enumerate(sorted(USER_TEMPLATES)):
        for v in range(per_kind_global):
            fam = app_ids[(ki * 7 + v) % len(app_ids)]
            rng = random.Random("%d|global|%s|%d" % (seed, kind, v))
            add(USER_TEMPLATES[kind](rng), "user_data", "block", "user_" + kind, fam)

    # 4) unknown / review noise
    unknown_templates = [("random", gen_random_unknown), ("tiny", gen_tiny_unknown), ("pe", gen_pe_unknown), ("mixed", gen_mixed_unknown)]
    counter = 0
    for kind, fn in unknown_templates:
        for v in range(unknown_counts[kind]):
            fam = app_ids[counter % len(app_ids)]
            counter += 1
            rng = random.Random("%d|unknown|%s|%d" % (seed, kind, v))
            add(fn(rng), "unknown", "review", "unknown_" + kind, fam)

    # deterministic order: shuffle by seeded rng so batches mix classes/families
    order = list(range(len(samples)))
    rng_master.shuffle(order)
    samples = [samples[i] for i in order]

    inputs = np.stack([np.frombuffer(s[0], dtype=np.uint8) for s in samples]).astype(np.uint8)
    class_idx = np.array([CLASS_INDEX[s[1]] for s in samples], dtype=np.int8)
    safety_idx = np.array([SAFETY_INDEX[s[2]] for s in samples], dtype=np.int8)
    family = np.array([s[4] for s in samples], dtype=str)
    source = np.array([s[3] for s in samples], dtype=str)
    split = np.array(["test" if f in test_fams else "train" for f in family], dtype=str)
    return {
        "inputs": inputs, "class_idx": class_idx, "safety_idx": safety_idx,
        "family": family, "source": source, "split": split,
        "meta": {
            "seed": seed, "quick": bool(quick), "apps": len(apps),
            "rules": sum(len(a.get("cacheRules", []) or []) for a in apps),
            "testFamilies": sorted(test_fams), "trainFamilies": sorted(set(app_ids) - test_fams),
        },
    }


def summarize(ds):
    from collections import Counter
    meta = ds["meta"]
    manifest = {
        "schemaVersion": 1,
        "seed": meta["seed"],
        "quick": meta["quick"],
        "apps": meta["apps"],
        "rules": meta["rules"],
        "samples": int(len(ds["class_idx"])),
        "testFamilies": len(meta["testFamilies"]),
        "testFamilyIds": meta["testFamilies"],
        "counts": {
            "bySplit": dict(Counter(ds["split"].tolist())),
            "byClass": {k: int((ds["class_idx"] == CLASS_INDEX[k]).sum()) for k in CLASS_LABELS},
            "bySafety": {k: int((ds["safety_idx"] == SAFETY_INDEX[k]).sum()) for k in SAFETY_LABELS},
            "testByClass": {k: int(((ds["class_idx"] == CLASS_INDEX[k]) & (ds["split"] == "test")).sum()) for k in CLASS_LABELS},
            "bySource": dict(sorted(Counter(ds["source"].tolist()).items())),
        },
        "contentHash": hashlib.sha256(
            ds["inputs"].tobytes() + ds["class_idx"].tobytes() + ds["safety_idx"].tobytes()
            + "\n".join(ds["source"].tolist()).encode() + "\n".join(ds["family"].tolist()).encode()
        ).hexdigest(),
    }
    return manifest


def main():
    ap = argparse.ArgumentParser(description="Generate deterministic synthetic content-safety dataset.")
    ap.add_argument("--out", default=str(DEFAULT_OUT), help="output directory (outside the repository)")
    ap.add_argument("--seed", type=int, default=20261222)
    ap.add_argument("--quick", action="store_true", help="tiny dataset for reproducibility tests")
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    ds = build_dataset(seed=args.seed, quick=args.quick)
    manifest = summarize(ds)
    np.savez(
        out / "dataset.npz",
        inputs=ds["inputs"], class_idx=ds["class_idx"], safety_idx=ds["safety_idx"],
        family=ds["family"], source=ds["source"], split=ds["split"],
    )
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    (out / "schema.json").write_text(json.dumps(DATASET_SCHEMA, ensure_ascii=False, indent=2), encoding="utf-8")
    print("dataset: %s" % (out / "dataset.npz"))
    print("samples=%d split=%s class=%s" % (manifest["samples"], manifest["counts"]["bySplit"], manifest["counts"]["byClass"]))
    print("contentHash=%s" % manifest["contentHash"])


if __name__ == "__main__":
    main()
