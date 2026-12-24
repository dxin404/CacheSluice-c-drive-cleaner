#!/usr/bin/env python3
"""Deterministic synthetic content-safety dataset generator (v2) for the KB CNN.

v2 changes vs v1:
  - Template/family decoupling: app families are split into disjoint train/val/test
    groups, and each split uses its own template styles (value vocabulary and
    format sub-variants). Validation and test templates never appear in training.
  - New real-format variants: Chromium Simple Cache entries/index, realistic
    LevelDB .log and .ldb tables, SQLite DB/WAL, crash dumps, NVIDIA/AMD/Intel/
    DXBC/DXIL/GL shader blobs, cache logs/text, gzip+plaintext pairs, package
    archives, fonts, executables, encrypted/truncated/random unknown data, and
    hard negatives (Local Storage/IndexedDB LevelDB, personal DBs, personal logs,
    user document archives, disguised documents/configs/chat/saves/logins).
  - Explicit fine-grained content labels and per-family/source/template records.

Everything is synthetic and deterministic for a given --seed. No real user
files are read and nothing is uploaded. The dataset is written outside the
repository (default D:\\CacheSluiceDatasetV2, or --out).

Usage:
  python ml/gen_content_dataset.py --out D:\\CacheSluiceDatasetV2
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
from collections import Counter
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from content_common import (  # noqa: E402
    ROOT, SAMPLE_BYTES, CLASS_INDEX, SAFETY_INDEX, FINE_INDEX, CLASS_LABELS,
    SAFETY_LABELS, FINE_LABELS, DATASET_SCHEMA, sample_bytes,
)

DEFAULT_OUT = Path(r"D:\\CacheSluiceDatasetV2")

# ---------------------------------------------------------------------------
# Template styles: each style is a distinct value vocabulary / format variant.
# Train families use styles 0-3; validation families use style 4; test families
# use style 5. Styles 4/5 are never seen during training.
# ---------------------------------------------------------------------------
TRAIN_STYLES = [0, 1, 2, 3]
VAL_STYLE = 4
TEST_STYLE = 5

STYLE_PROFILES = [
    {
        "id": 0, "first": "Alex", "last": "Example", "user": "Alex Example",
        "email": "alex@example.com", "handle": "alex", "company": "Northwind Labs",
        "doc_title": "Quarterly Planning Memo", "game": "Highlands", "player": "Alex",
        "hosts": ["https://cdn.example.com", "https://static.example.org", "https://assets.example.net", "https://fonts.example.com", "https://media.example.io", "https://img.example.org"],
        "files": ["app.4f2a1c.js", "vendor.9be30d.js", "styles.6c1d.css", "hero@2x.webp", "icons.woff2", "chunk-vendors.1a2b3c.js", "main.bundle.js", "logo.svg", "sprite.png", "bundle.map", "locale-zh-CN.json", "runtime.7f0e.js", "theme-dark.css", "photo-001.jpg"],
        "domains": [".example.com", "accounts.example.org", "shop.example.net", "mail.example.com"],
        "apps": ["chrome", "discord", "steam", "vscode", "node", "python", "nvidia", "obs"],
        "packages": ["requests", "numpy", "flask", "pandas", "pillow", "httpx", "lodash", "react", "typescript", "vite", "esbuild", "axios", "express", "Newtonsoft.Json", "Serilog", "Dapper", "Polly", "AutoMapper"],
        "fonts": ["Inter", "Roboto", "Open Sans", "Lato", "Source Sans"],
        "server": "ExampleCDN", "shader_stage": "VSShader", "game_items": ["IronSword", "OakShield", "HealthPotion", "DawnKey", "RangerBow", "Lantern", "MapFragment"],
        "regions": ["highlands", "riverlands", "frostpeak", "sunken coast"],
    },
    {
        "id": 1, "first": "Maya", "last": "Chen", "user": "Maya Chen",
        "email": "maya@example.org", "handle": "maya", "company": "Blue Harbor Studio",
        "doc_title": "Product Roadmap Draft", "game": "Starfall", "player": "Maya",
        "hosts": ["https://cdn1.example.org", "https://static2.example.net", "https://assets3.example.com", "https://fonts2.example.io", "https://media2.example.org", "https://img2.example.net"],
        "files": ["app.1a2b3c.js", "vendor.4d5e6f.js", "styles.7a8b9c.css", "banner@2x.webp", "icons2.woff2", "chunk-main.2b3c4d.js", "index.bundle.js", "mark.svg", "tiles.png", "source.map", "locale-en-US.json", "runtime.8c9d.js", "theme-light.css", "shot-002.jpg"],
        "domains": [".example.org", "login.example.com", "store.example.io", "webmail.example.net"],
        "apps": ["msedge", "slack", "epicgames", "cursor", "deno", "nodejs", "amd", "streamlabs"],
        "packages": ["urllib3", "scipy", "django", "matplotlib", "cryptography", "aiohttp", "underscore", "vue", "eslint", "webpack", "rollup", "commander", "koa", "Serilog.Sinks", "Dapper.Contrib", "FluentValidation", "MediatR"],
        "fonts": ["Lora", "Merriweather", "Montserrat", "Poppins", "Nunito"],
        "server": "HarborEdge", "shader_stage": "PSShader", "game_items": ["StarBlade", "NovaShield", "ManaTonic", "OrbitKey", "CometBow", "Beacon", "StarMap"],
        "regions": ["orbit", "nebula", "crystal moon", "outer rim"],
    },
    {
        "id": 2, "first": "Daniel", "last": "Rivera", "user": "Daniel Rivera",
        "email": "daniel@example.net", "handle": "daniel", "company": "Redwood Systems",
        "doc_title": "Annual Budget Review", "game": "Ironvale", "player": "Daniel",
        "hosts": ["https://edge.example.net", "https://static.example.io", "https://cdn.example.org", "https://fonts.example.net", "https://media.example.com", "https://images.example.io"],
        "files": ["app.9f8e7d.js", "vendor.6c5b4a.js", "styles.3d2c1b.css", "cover@2x.webp", "icons3.woff2", "chunk-core.5e6f.js", "app.bundle.js", "wordmark.svg", "atlas.png", "dev.map", "locale-ja-JP.json", "runtime.1f2e.js", "theme-auto.css", "frame-003.jpg"],
        "domains": [".example.net", "sso.example.org", "pay.example.com", "inbox.example.io"],
        "apps": ["brave", "teams", "gog", "idea", "rust", "java", "intel", "obs-studio"],
        "packages": ["click", "torch", "fastapi", "seaborn", "pyyaml", "starlette", "moment", "svelte", "prettier", "turbo", "terser", "got", "fastify", "RestSharp", "NLog", "FluentMigrator", "CsvHelper"],
        "fonts": ["Georgia", "Verdana", "Tahoma", "Trebuchet", "Cambria"],
        "server": "RedwoodCDN", "shader_stage": "GSShader", "game_items": ["RedBlade", "PineShield", "Elixir", "CrownKey", "LongBow", "Torch", "TornMap"],
        "regions": ["redwood", "iron hills", "moss valley", "ash plains"],
    },
    {
        "id": 3, "first": "Priya", "last": "Nair", "user": "Priya Nair",
        "email": "priya@example.io", "handle": "priya", "company": "Silverleaf Design",
        "doc_title": "Client Presentation Notes", "game": "Mooncrest", "player": "Priya",
        "hosts": ["https://cdn.example.io", "https://static.example.com", "https://assets.example.org", "https://fonts.example.io", "https://media.example.net", "https://img.example.com"],
        "files": ["app.2b4d6f.js", "vendor.8a0c2e.js", "styles.5d7f9b.css", "poster@2x.webp", "icons4.woff2", "chunk-extra.7c8d.js", "site.bundle.js", "emblem.svg", "gallery.png", "prod.map", "locale-de-DE.json", "runtime.3e4f.js", "theme-contrast.css", "view-004.jpg"],
        "domains": [".example.io", "accounts.example.net", "market.example.org", "notes.example.com"],
        "apps": ["vivaldi", "signal", "battle.net", "sublime", "go", "dotnet", "unity", "handbrake"],
        "packages": ["attrs", "sympy", "bottle", "plotly", "lxml", "arrow", "chalk", "next", "babel", "parcel", "swc", "morgan", "hapi", "YamlDotNet", "xunit", "Moq", "Stateless"],
        "fonts": ["Ubuntu", "Cabin", "Karla", "Rubik", "Work Sans"],
        "server": "SilverEdge", "shader_stage": "CSShader", "game_items": ["MoonSword", "GlimmerShield", "DewTonic", "TideKey", "SilverBow", "Prism", "MoonChart"],
        "regions": ["mooncrest", "tide pools", "silver forest", "cloud peak"],
    },
    {
        "id": 4, "first": "Tomas", "last": "Novak", "user": "Tomas Novak",
        "email": "tomas@example.net", "handle": "tomas", "company": "Copper Finch Works",
        "doc_title": "Design Review Summary", "game": "Copperfall", "player": "Tomas",
        "hosts": ["https://cdn4.example.net", "https://static4.example.org", "https://assets4.example.io", "https://fonts4.example.com", "https://media4.example.net", "https://img4.example.org"],
        "files": ["app.7a9c1e.js", "vendor.2b4d6f.js", "styles.8e0a2c.css", "banner@3x.webp", "icons5.woff2", "chunk-lazy.4f5a.js", "bundle.min.js", "insignia.svg", "sprites.png", "release.map", "locale-fr-FR.json", "runtime.6b7c.js", "theme-slate.css", "capture-005.jpg"],
        "domains": [".example.net", "auth.example.com", "cart.example.io", "post.example.org"],
        "apps": ["opera", "whatsapp", "ubisoft", "neovim", "ruby", "perl", "blender", "gimp"],
        "packages": ["idna", "networkx", "tornado", "bokeh", "jinja2", "werkzeug", "validator", "ember", "deno", "gulp", "grunt", "pino", "restify", "CsvHelper", "AutoFixture", "Castle.Core", "Humanizer"],
        "fonts": ["Fira Sans", "PT Sans", "IBM Plex Sans", "Barlow", "Heebo"],
        "server": "CopperCDN", "shader_stage": "HSShader", "game_items": ["CopperBlade", "FinchShield", "EmberTonic", "BellKey", "CopperBow", "Spark", "RouteMap"],
        "regions": ["copperfall", "bell tower", "wind plain", "old quarry"],
    },
    {
        "id": 5, "first": "Hana", "last": "Sato", "user": "Hana Sato",
        "email": "hana@example.org", "handle": "hana", "company": "Juniper Peak Systems",
        "doc_title": "Release Readiness Checklist", "game": "Juniper Sky", "player": "Hana",
        "hosts": ["https://cdn5.example.org", "https://static5.example.com", "https://assets5.example.net", "https://fonts5.example.io", "https://media5.example.com", "https://img5.example.net"],
        "files": ["app.6c8e0a.js", "vendor.1b3d5f.js", "styles.4a6c8e.css", "hero@1x.webp", "icons6.woff2", "chunk-shared.9a0b.js", "runtime.min.js", "monogram.svg", "ribbon.png", "debug.map", "locale-ko-KR.json", "runtime.5a6b.js", "theme-forest.css", "snap-006.jpg"],
        "domains": [".example.org", "portal.example.io", "bucket.example.net", "mailbox.example.com"],
        "apps": ["firefox", "telegram", "ea", "zed", "zig", "swift", "davinci", "krita"],
        "packages": ["certifi", "beautifulsoup4", "aiofiles", "httpx2", "rich", "typer", "ora", "solid", "vitest", "esbuild2", "postcss", "winston", "polka", "Dapper2", "Polly.Contrib", "Serilog.Formatting", "FluentAssertions"],
        "fonts": ["Noto Sans", "Source Serif", "Crimson Text", "Alegreya", "Frank Ruhl"],
        "server": "JuniperEdge", "shader_stage": "DSShader", "game_items": ["JuniperBlade", "PeakShield", "MistTonic", "SkyKey", "JuniperBow", "Beacon2", "SkyChart"],
        "regions": ["juniper sky", "cloud bridge", "pine ridge", "dawn valley"],
    },
]

_STYLE = 0


def set_style(style):
    global _STYLE
    _STYLE = int(style) % len(STYLE_PROFILES)


def prof():
    return STYLE_PROFILES[_STYLE % len(STYLE_PROFILES)]


def rb(rng, n):
    return rng.randbytes(n)


def url(rng, suffix=""):
    return "%s/%s%s" % (rng.choice(prof()["hosts"]), rng.choice(prof()["files"]), suffix) + "?v=%x" % rng.randrange(1 << 20)


def text_at_least(text: str, minimum=4700) -> bytes:
    """Repeat generic text until it naturally exceeds the sampling size."""
    b = text.encode("utf-8")
    if len(b) >= minimum:
        return b
    parts = [b]
    total = len(b)
    i = 1
    while total < minimum:
        extra = ("\n" + ("-" * 72) + "\n").encode("utf-8") + ("section %03d\n" % i).encode("utf-8") + b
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


def gzip_blob(rng, payload: bytes, header_extra=b"") -> bytes:
    comp = zlib.compress(payload, 6)
    header = b"\x1f\x8b\x08\x00" + struct.pack("<I", rng.randrange(1 << 31)) + b"\x00\x03" + header_extra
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


def varint(n: int) -> bytes:
    n = int(n)
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


# ===========================================================================
# Cache-artifact templates (positive / clean)
# ===========================================================================
def gen_chromium_index(rng):
    b = bytearray()
    b += b"\xc3\xca\x03\xc1"  # blockfile cache index magic
    b += struct.pack("<I", 0x00020005)
    b += struct.pack("<I", rng.randrange(200, 8000))
    for i in range(rng.randrange(14, 46)):
        u = url(rng, "_%d" % i)
        b += struct.pack("<I", zlib.crc32(u.encode()) & 0xFFFFFFFF)
        b += struct.pack("<I", rng.randrange(0, 1 << 20))
        b += struct.pack("<I", rng.randrange(1024, 900000))
        b += u.encode() + b"\x00"
        b += rb(rng, rng.randrange(2, 10))
    return pad_to(rng, b, 6000)


def gen_cache_data(rng):
    """Chromium-style data cache entry with an HTTP response and gzip body."""
    b = bytearray()
    for i in range(rng.randrange(3, 7)):
        u = url(rng, "_%d" % i)
        ctype = rng.choice([b"application/javascript", b"text/css", b"image/png", b"font/woff2", b"application/json"])
        headers = (
            b"HTTP/1.1 200 OK\r\n"
            b"Content-Type: " + ctype + b"\r\n"
            b"Content-Encoding: gzip\r\n"
            b"Cache-Control: public, max-age=31536000\r\n"
            b"Date: Sat, 19 Dec 2026 10:22:41 GMT\r\n"
            b"Server: " + prof()["server"].encode() + b"\r\n\r\n"
        )
        b += struct.pack("<IIII", 0x5F000000 + i, rng.randrange(1 << 30), rng.randrange(1 << 20), rng.randrange(100, 9000))
        b += u.encode() + b"\x00"
        b += headers
        body = rb(rng, rng.randrange(500, 3500))
        b += gzip_blob(rng, body)
        b += rb(rng, 8)
    return pad_to(rng, b, 5000)


def gen_cache_http_text(rng):
    """Plaintext variant of a cached HTTP response (JS/CSS/HTML, no personal data)."""
    lang = rng.choice(["const", "let", "var"])
    fn = rng.choice(["renderApp", "initRouter", "loadAssets", "mountWidget", "syncTheme"])
    body = (
        "/* %s bundler output - generated asset */\n" % prof()["files"][0]
        + ("%s %s = function (state, options) { return state.items.map(function (x) { return x.id; }); };\n" % (lang, fn)) * 36
        + ("window.__assetCache = window.__assetCache || {}; window.__assetCache['%s'] = true;\n" % rng.choice(prof()["files"]))
        * 22
    )
    ctype = rng.choice(["application/javascript; charset=utf-8", "text/css; charset=utf-8", "text/html; charset=utf-8"])
    headers = (
        "HTTP/1.1 200 OK\r\n"
        "Content-Type: %s\r\n"
        "Content-Encoding: identity\r\n"
        "Cache-Control: public, max-age=86400\r\n"
        "ETag: \"%s\"\r\n"
        "Vary: Accept-Encoding\r\n"
        "Date: Sat, 19 Dec 2026 10:22:41 GMT\r\n"
        "Server: %s\r\n\r\n" % (ctype, rb(rng, 8).hex(), prof()["server"])
    )
    return text_at_least(headers + body, 4700)


def gen_cache_manifest_text(rng):
    lines = []
    for i in range(rng.randrange(50, 110)):
        lines.append("%s\tsize=%d\tcrc=%08x\tstatus=cached\tkey=%s" % (
            url(rng, "_%d" % i), rng.randrange(512, 900000), rng.randrange(1 << 32), rng.choice(["http_cache", "code_cache", "shader_cache", "font_cache", "image_cache"])))
    return text_at_least("\n".join(lines) + "\n", 4700)


def gen_simple_cache(rng, body=None, key=None):
    key = key or url(rng, "_0")
    if body is None:
        body = (
            b"HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\nContent-Encoding: br\r\n\r\n"
            + rb(rng, rng.randrange(600, 3200))
        )
    b = bytearray()
    b += b"\x30\x5c\x72\xa7\x1b\x6d\xfb\xfc"
    b += struct.pack("<I", 5)
    b += struct.pack("<I", len(key))
    b += key.encode("ascii") + b"\x00\x00\x00"
    b += struct.pack("<I", len(body) + 24)
    b += rb(rng, 16)
    b += body
    b += b"\xf4\xfa\x6f\x45\x97\x0d\x41\xd8"
    return pad_to(rng, b, 4200)


def gen_simple_cache_js(rng):
    body = (
        b"HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\nContent-Encoding: identity\r\n\r\n"
        + b"export function boot(){return 1;}\n" * 60
    )
    return gen_simple_cache(rng, body=body, key=url(rng) + ".js")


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
    stage = prof()["shader_stage"]
    rdef = (
        b"RDEF" + rb(rng, 4)
        + (stage + "\x00main\x00SV_Position\x00POSITION0\x00TEXCOORD0\x00NORMAL0\x00").encode()
        + b"\x00" + rb(rng, rng.randrange(90, 220))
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


def gen_dxil(rng):
    b = bytearray()
    b += b"DXBC" + rb(rng, 16) + struct.pack("<III", 1, 0, 4)
    part = b"DXIL" + struct.pack("<I", 0x00000106) + b"shader model 6.6; main; lib_6_6;\x00" + prof()["shader_stage"].encode() + b"\x00"
    part += rb(rng, rng.randrange(1400, 2600))
    part += b"DXIL" + rb(rng, rng.randrange(800, 1600))
    b += struct.pack("<I", len(part)) + part
    return pad_to(rng, b, 5000)


def gen_gl_cache(rng):
    b = bytearray()
    b += b"GLCACHE\x01\x00"
    b += struct.pack("<III", rng.randrange(1 << 30), rng.randrange(1 << 30), rng.randrange(500, 4000))
    b += ("GLSL 4.60\x00layout(location=0) in vec3 pos;\x00void main() { gl_Position = vec4(pos, 1.0); }\x00").encode()
    b += ("#version 460 core\nlayout(location = 0) out vec4 fragColor;\nvoid main() { fragColor = vec4(1.0); }\n" * 30).encode()
    b += rb(rng, rng.randrange(800, 2600))
    return pad_to(rng, b, 4200)


def gen_vendor_shader(rng):
    vendor = rng.choice(["nvidia", "amd", "intel"])
    if vendor == "nvidia":
        head = b"NV_CACHE\x01\x00\x00\x00" + b"nvidia shader cache\x00nvvm\x00ptx\x00" + struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24))
        stages = [b"vertex", b"fragment", b"compute", b"geometry"]
    elif vendor == "amd":
        head = b"AMDCache\x03\x00\x00\x00" + b"AMD GCN shader cache\x00amdgpu\x00RDNA\x00" + struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24))
        stages = [b"vs", b"ps", b"cs", b"gs"]
    else:
        head = b"IntelShaders\x01\x00\x00\x00" + b"Intel graphics shader cache\x00GEN\x00IGC\x00" + struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24))
        stages = [b"vertex", b"pixel", b"compute"]
    b = bytearray(head)
    for i in range(rng.randrange(30, 80)):
        b += rng.choice(stages) + b"\x00" + struct.pack("<I", rng.randrange(1 << 32)) + rb(rng, rng.randrange(24, 80))
    return pad_to(rng, b, 4600)


def gen_gpu_blob(rng):
    magic = rng.choice([b"GpuCache\x01\x00", b"DXCache\x02\x00", b"D3DSCACHE\x01", b"AMDCache\x03", b"NV_CACHE\x01"])
    b = bytearray(magic + struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24)))
    b += b"shader_cache\x00pipeline_state\x00blend_state\x00"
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
    """Synthetic SQLite-looking database with visible sqlite_master schema text."""
    b = bytearray(SQLITE_HDR)
    b += b"\x0d\x00\x00\x00\x01\x0f\xc6\x00\x00"
    for s in schema_lines:
        b += b"\x00" * 3 + s.encode("utf-8") + b"\x00"
    b += b"\x00" * 16
    for r in row_lines:
        b += b"\x00" * 2 + r.encode("utf-8") + b"\x00"
    if pad_random:
        b += rb(rng, max(64, size - len(b)))
    return bytes(b[:max(size, len(b))])


def sqlite_wal(rng, db_bytes, page_size=4096, frames=2):
    salt1 = rng.randrange(1 << 31)
    salt2 = rng.randrange(1 << 31)
    ck1 = rng.randrange(1 << 31)
    ck2 = rng.randrange(1 << 31)
    header = struct.pack(">IIIIIIII", 0x377F0682, 3007000, page_size, 0, salt1, salt2, ck1, ck2)
    out = bytearray(header)
    for i in range(frames):
        page = db_bytes[i * page_size:(i + 1) * page_size].ljust(page_size, b"\x00")
        out += struct.pack(">IIIIII", i + 1, frames, salt1, salt2, ck1, ck2) + page
    return bytes(out)


def cache_schema_rows(rng):
    style_schema = [
        "CREATE TABLE cache_v1(id INTEGER PRIMARY KEY, url TEXT, payload BLOB, expires INTEGER)",
        "CREATE TABLE http_cache(key TEXT PRIMARY KEY, url TEXT, headers TEXT, body BLOB, size INTEGER, last_used INTEGER)",
        "CREATE TABLE cache_entries(cache_key TEXT PRIMARY KEY, content_type TEXT, data BLOB, etag TEXT, expires_at INTEGER)",
    ]
    schema = rng.choice(style_schema)
    other = rng.choice([
        "CREATE TABLE shader_cache(hash TEXT PRIMARY KEY, stage TEXT, bytecode BLOB, driver TEXT)",
        "CREATE TABLE entry_cache(key TEXT, size INTEGER, data BLOB, last_used INTEGER)",
        "CREATE TABLE meta_cache(key TEXT PRIMARY KEY, value BLOB)",
        "CREATE INDEX idx_cache_url ON cache_entries(cache_key)",
    ])
    rows = [
        "https://%s/app.js|%d|%s|1799999999" % (prof()["hosts"][0].split("//")[1], rng.randrange(1000, 999999), rb(rng, 24).hex()),
        "cache://shader/%s|DXBC|%s" % (rb(rng, 8).hex(), rb(rng, 32).hex()),
        "https://%s/photo.jpg|%s" % (prof()["hosts"][1].split("//")[1], rb(rng, 16).hex()),
        "http_cache|%s|Content-Type: application/javascript|%s" % (url(rng), rb(rng, 20).hex()),
    ]
    return [schema, other], rows


def gen_sqlite_cache(rng):
    schema, rows = cache_schema_rows(rng)
    return sqlite_db(rng, schema, rows, size=rng.randrange(9000, 16000))


def gen_sqlite_cache_wal(rng):
    schema, rows = cache_schema_rows(rng)
    db = sqlite_db(rng, schema, rows, size=9000)
    return sqlite_wal(rng, db)


# --- LevelDB helpers -------------------------------------------------------
def _leveldb_log(rng, pairs, target=7000):
    b = bytearray()
    seq = rng.randrange(1, 1 << 30)
    i = 0
    n = len(pairs)
    while len(b) < target:
        take = min(n, rng.randrange(5, 11))
        batch = pairs[i % n:(i % n) + take]
        if len(batch) < take:
            batch = batch + pairs[:take - len(batch)]
        body = bytearray(struct.pack("<QI", seq, len(batch)))
        for k, v in batch:
            body += b"\x01" + varint(len(k)) + k + varint(len(v)) + v
        rec = struct.pack("<IHB", zlib.crc32(bytes(body)) & 0xFFFFFFFF, len(body), 1) + bytes(body)
        b += rec
        seq = (seq + len(batch)) & 0xFFFFFFFFFFFFFFFF
        i += len(batch)
    return bytes(b)


def _encode_leveldb_block(items):
    buf = bytearray()
    restarts = []
    prev = b""
    for i, (k, v) in enumerate(items):
        if i % 16 == 0:
            restarts.append(len(buf))
            shared = 0
        else:
            shared = 0
            m = min(len(prev), len(k))
            while shared < m and prev[shared] == k[shared]:
                shared += 1
        buf += varint(shared) + varint(len(k) - shared) + varint(len(v)) + k[shared:] + v
        prev = k
    for r in restarts:
        buf += struct.pack("<I", r)
    buf += struct.pack("<I", len(restarts))
    return bytes(buf)


def _leveldb_table(rng, pairs, blocks=3):
    pairs = sorted(pairs, key=lambda kv: kv[0])
    out = bytearray()
    index_items = []
    n = len(pairs)
    chunk_size = max(4, n // blocks)
    idx = 0
    while idx < n:
        chunk = pairs[idx:idx + chunk_size]
        idx += chunk_size
        if not chunk:
            break
        block = _encode_leveldb_block(chunk)
        index_items.append((chunk[-1][0], varint(len(out)) + varint(len(block))))
        out += block + b"\x00" + struct.pack("<I", zlib.crc32(block) & 0xFFFFFFFF)
    # metaindex block (empty; no filter policy)
    meta = _encode_leveldb_block([])
    meta_off = len(out)
    out += meta + b"\x00" + struct.pack("<I", zlib.crc32(meta) & 0xFFFFFFFF)
    # index block
    index = _encode_leveldb_block(index_items)
    idx_off = len(out)
    out += index + b"\x00" + struct.pack("<I", zlib.crc32(index) & 0xFFFFFFFF)
    footer = varint(meta_off) + varint(len(meta)) + varint(idx_off) + varint(len(index))
    footer = footer.ljust(40, b"\x00") + b"\x57\xfb\x80\x8b\x24\x75\x47\xdb"
    out += footer
    return bytes(out)


def _cache_leveldb_pairs(rng, count=70):
    pairs = []
    for i in range(count):
        kind = i % 5
        if kind == 0:
            k = ("cache://entry/%04x" % i).encode()
            v = rb(rng, rng.randrange(24, 110))
        elif kind == 1:
            k = ("http_cache://%s/%s" % (prof()["hosts"][i % 6].split("//")[1], prof()["files"][i % 14])).encode()
            v = b"HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Type: application/javascript\r\n\r\n" + rb(rng, rng.randrange(20, 80))
        elif kind == 2:
            k = ("META:cache_index/%02d" % i).encode()
            v = struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24)) + rb(rng, 16)
        elif kind == 3:
            k = ("shader_cache/%04x" % i).encode()
            v = b"DXBC" + rb(rng, rng.randrange(40, 120))
        else:
            k = ("v8:code_cache:%04x" % i).encode()
            v = b"V8CC" + rb(rng, rng.randrange(30, 90))
        pairs.append((k, v))
    return pairs


def gen_cache_leveldb_log(rng):
    b = _leveldb_log(rng, _cache_leveldb_pairs(rng, 90), target=7200)
    return pad_to(rng, b, 4096)


def gen_cache_leveldb_ldb(rng):
    b = _leveldb_table(rng, _cache_leveldb_pairs(rng, 110), blocks=3)
    return pad_to(rng, b, 4096)


def gen_log(rng):
    apps = prof()["apps"]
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
            "simple cache backend opened: %d entries",
            "code cache write ok size=%d bytes",
            "font cache hit family=%s weight=%d",
            "http cache revalidation 304 key=%s",
        ])
        if "url=" in msg:
            msg = msg % (url(rng), rng.randrange(1000, 900000))
        elif "pipeline" in msg:
            msg = msg % rng.randrange(1 << 32)
        elif "key=" in msg:
            msg = msg % url(rng)
        elif "family=" in msg:
            msg = msg % (rng.choice(prof()["fonts"]), rng.choice([400, 500, 600, 700]))
        elif "%d" in msg:
            msg = msg % tuple(rng.randrange(5, 2000) for _ in range(msg.count("%d")))
        lines.append("[%s] [%s] [%s] %s" % (ts, lvl, rng.choice(apps), msg))
    text = "\r\n".join(lines) + "\r\n"
    return pad_to(rng, text.encode("utf-8"), 4500)


def gen_crash_dump(rng):
    stream_types = [3, 4, 5, 6, 7, 9, 15, 16]
    streams = []
    for st in stream_types:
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


def _font_tables(rng):
    tags = [b"cmap", b"glyf", b"head", b"hhea", b"hmtx", b"loca", b"maxp", b"name", b"OS/2", b"post", b"GSUB", b"GPOS"]
    fam = rng.choice(prof()["fonts"])
    style = rng.choice(["Regular", "Bold", "Italic", "Medium", "Semibold"])
    name_txt = ("%s %s" % (fam, style)).encode("utf-16-be")
    tables = []
    for tag in tags:
        if tag == b"name":
            data = b"\x00\x01\x00\x00\x00\x00\x00\x00\x00\x00" + (name_txt * 10)
        elif tag == b"glyf":
            data = rb(rng, rng.randrange(900, 1700))
        elif tag == b"cmap":
            data = b"\x00\x00\x00\x00" + b"".join(struct.pack(">H", rng.randrange(0x2000, 0xFFFF)) for _ in range(200)) + rb(rng, 300)
        else:
            data = rb(rng, rng.randrange(180, 520))
        tables.append((tag, data))
    return tables


def gen_font_woff2(rng):
    tables = _font_tables(rng)
    b = bytearray()
    b += b"wOF2" + struct.pack(">I", 0x00010000)
    b += struct.pack(">H", len(tables)) + struct.pack(">H", 0)
    b += struct.pack(">I", 5200) + struct.pack(">I", 3600)
    b += struct.pack(">HH", 1, 0)
    b += struct.pack(">IIIII", 0, 0, 0, 0, 0)
    for tag, data in tables:
        b += tag + struct.pack(">I", len(data)) + struct.pack(">I", max(0, len(data) - 12))
    for tag, data in tables:
        b += tag + (data[:220] if tag == b"name" else rb(rng, min(len(data), rng.randrange(120, 420))))
    return pad_to(rng, b, 5200)


def gen_font_sfnt(rng, sig):
    tables = _font_tables(rng)
    n = len(tables)
    b = bytearray(sig)
    b += struct.pack(">HHHH", n, 128, 3, 64)
    offset = 12 + 16 * n
    body = bytearray()
    for tag, data in tables:
        b += tag + struct.pack(">III", zlib.crc32(tag + data) & 0xFFFFFFFF, offset, len(data))
        padded = data + b"\x00" * ((4 - len(data) % 4) % 4)
        body += padded
        offset += len(padded)
    return pad_to(rng, b + body, 5200)


def gen_font_ttf(rng):
    return gen_font_sfnt(rng, b"\x00\x01\x00\x00")


def gen_font_otf(rng):
    return gen_font_sfnt(rng, b"OTTO")


def _pkg(rng):
    return rng.choice(prof()["packages"])


def gen_wheel(rng):
    pkg = _pkg(rng).lower().replace(".", "_").replace("-", "_")
    ver = "%d.%d.%d" % (rng.randrange(1, 4), rng.randrange(0, 20), rng.randrange(0, 9))
    py = ("def fetch(url, timeout=30):\n    \"\"\"Return a cached response.\"\"\"\n    return _session.get(url, timeout=timeout)\n" * 12).encode()
    meta = ("Metadata-Version: 2.1\nName: %s\nVersion: %s\nSummary: Example package\nRequires-Python: >=3.9\n" % (pkg, ver)).encode()
    entries = [
        ("%s-%s.dist-info/METADATA" % (pkg, ver), meta),
        ("%s-%s.dist-info/WHEEL" % (pkg, ver), b"Wheel-Version: 1.0\nGenerator: bdist_wheel\nRoot-Is-Purelib: true\nTag: py3-none-any\n"),
        ("%s/__init__.py" % pkg, py),
        ("%s/api.py" % pkg, py),
    ]
    data = zip_bytes(entries, rng)
    return pad_to(rng, data, 4200)


def gen_npm_index(rng):
    pkg = _pkg(rng).lower()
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
        "cacheIndex": [{"key": "make-fetch-happen:request-cache:https://registry.npmjs.org/pkg%03d/-/pkg%03d-1.0.0.tgz" % (i, i), "integrity": "sha512-" + rb(rng, 24).hex(), "size": rng.randrange(1000, 99999)} for i in range(28)],
    }
    return text_at_least(json.dumps(obj, indent=2), 4400)


def _tar_entries(entries):
    out = bytearray()
    for name, content in entries:
        hdr = (name + "\x00").encode("utf-8").ljust(100, b"\x00")
        hdr += (b"0000644\x00" + b"0000000\x00" + b"0000000\x00" + ("%011o\x00" % len(content)).encode()
                + ("%011o\x00" % 0).encode() + b"        " + b"0" + b"\x00" * 100)
        hdr = hdr[:512].ljust(512, b"\x00")
        out += hdr + content + b"\x00" * ((512 - len(content) % 512) % 512)
    return bytes(out) + b"\x00" * 1024


def _package_tar(rng):
    pkg = _pkg(rng).lower()
    ver = "%d.%d.%d" % (rng.randrange(1, 9), rng.randrange(0, 20), rng.randrange(0, 9))
    pkgjson = json.dumps({"name": pkg, "version": ver, "main": "index.js", "license": "MIT"}).encode()
    src = ("module.exports = function %s(x) { return x == null ? x : String(x); };\n" % pkg) * 40
    readme = (("# %s\n" % pkg) + "Usage notes for the package.\n" * 70).encode()
    return _tar_entries([("package/package.json", pkgjson), ("package/index.js", src.encode()), ("package/README.md", readme)])


def gen_gzip_tar(rng):
    gz = gzip_blob(rng, _package_tar(rng))
    return pad_to(rng, gz, 4096)


def gen_tar_plain(rng):
    return pad_to(rng, _package_tar(rng), 4096)


def gen_nuget(rng):
    pkg = _pkg(rng)
    ver = "%d.%d.%d" % (rng.randrange(1, 14), rng.randrange(0, 20), rng.randrange(0, 5))
    nuspec = ("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<package xmlns=\"http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd\">\n"
              "  <metadata><id>%s</id><version>%s</version><authors>Example</authors><description>Package cache metadata</description></metadata>\n"
              "</package>" % (pkg, ver)).encode()
    entries = [
        ("%s.nuspec" % pkg, nuspec),
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"utf-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"nuspec\" ContentType=\"application/octet\" /></Types>"),
        ("lib/netstandard2.0/%s.dll" % pkg, b"MZ" + rb(rng, 1600)),
        ("package/services/metadata/core-properties/%s.psmdcp" % rb(rng, 8).hex(), b"<?xml version=\"1.0\"?><coreProperties xmlns=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\"></coreProperties>"),
    ]
    data = zip_bytes(entries, rng)
    return pad_to(rng, data, 4600)


def gen_go_archive(rng):
    b = bytearray(b"!<arch>\n")
    pkg = "github.com/example/%s" % rng.choice(["cache", "shader", "render", "netutil", "store"])
    for name in ("__.PKGDEF", "_go_.o"):
        content = (b"go object windows amd64 go1.23.4 X:linker\n" + pkg.encode() + b"\x00" + rb(rng, rng.randrange(600, 2200)))
        hdr = ("%-16s%-12d%-6d%-6d%-8s%-10d`\n" % (name, 0, 0, 0, "100666", len(content))).encode()
        b += hdr + content
        if len(content) % 2:
            b += b"\n"
    return pad_to(rng, b, 4200)


def gen_composer_zip(rng):
    pkg = _pkg(rng).lower()
    composer = json.dumps({"name": "vendor/" + pkg, "description": "Cached package", "version": "1.2.3", "autoload": {"psr-4": {"Vendor\\": "src/"}}}).encode()
    src = ("<?php\nnamespace Vendor;\nclass %s { public function run($x) { return $x; } }\n" % pkg.title()).encode() * 20
    entries = [("composer.json", composer), ("src/Main.php", src), ("vendor/composer/installed.json", b"[{\"name\":\"vendor/pkg\",\"version\":\"1.2.3\"}]")]
    return pad_to(rng, zip_bytes(entries, rng), 4400)


def gen_resource_zip(rng):
    entries = [
        ("manifest.json", json.dumps({"name": "cached-assets", "version": "2.4.1", "files": [prof()["files"][0], prof()["files"][1], prof()["files"][2]], "integrity": "sha512-" + rb(rng, 24).hex()}).encode()),
        ("assets/" + prof()["files"][0], b"/* bundled asset */\n" + rb(rng, 1500)),
        ("assets/" + prof()["files"][3], b"\x89PNG\r\n\x1a\n" + rb(rng, 1600)),
        ("assets/" + prof()["files"][4], b"wOF2" + rb(rng, 1200)),
    ]
    return pad_to(rng, zip_bytes(entries, rng), 4600)


def gen_blob_cache(rng):
    b = bytearray()
    b += b"SimpleCache\x02\x00\x00\x00" + struct.pack("<II", rng.randrange(1 << 24), rng.randrange(1 << 24))
    b += b"cache_key=" + url(rng).encode() + b"\x00"
    b += b"backend=simple_cache\x00stream=0\x00"
    b += rb(rng, rng.randrange(2200, 4200))
    return pad_to(rng, b, 4600)


def gen_shader_entry(rng):
    return gen_simple_cache(rng, key="https://gpu.example.com/shader/%x" % rng.randrange(1 << 20), body=gen_dxbc(rng)[:1400])


# ===========================================================================
# User-data templates (hard negatives / block)
# ===========================================================================
def _user_rows(rng):
    p = prof()
    return p["user"], p["email"], p["handle"], p["domains"], p["first"], p["last"]


def _cookie_schema_rows(rng):
    user, email, handle, domains, first, last = _user_rows(rng)
    schemas = [
        "CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, top_frame_site_key TEXT NOT NULL DEFAULT '', name TEXT NOT NULL, value TEXT NOT NULL, path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL, last_access_utc INTEGER NOT NULL, has_expires INTEGER NOT NULL DEFAULT 1, is_persistent INTEGER NOT NULL DEFAULT 1, priority INTEGER NOT NULL DEFAULT 1, encrypted_value BLOB NOT NULL, samesite INTEGER NOT NULL DEFAULT -1, source_scheme INTEGER NOT NULL DEFAULT 0, source_port INTEGER NOT NULL DEFAULT -1, last_update_utc INTEGER NOT NULL DEFAULT 0)",
        "CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR)",
    ]
    rows = []
    for i in range(8):
        host = rng.choice(domains)
        rows.append("%s|sessionid_%s|%s|%s|/|17999999999|1|1|17990000000|%s" % (
            host, rb(rng, 4).hex(), rng.randrange(10**12), rb(rng, 12).hex(), rb(rng, 28).hex()))
    return schemas, rows


def _login_schema_rows(rng):
    user, email, handle, domains, first, last = _user_rows(rng)
    schemas = [
        "CREATE TABLE logins(origin_url VARCHAR NOT NULL, action_url VARCHAR, username_element VARCHAR, username_value VARCHAR, password_element VARCHAR, password_value BLOB, submit_element VARCHAR, signon_realm VARCHAR NOT NULL, date_created INTEGER NOT NULL, blacklisted_by_user INTEGER NOT NULL, scheme INTEGER NOT NULL, password_type INTEGER NOT NULL, times_used INTEGER NOT NULL DEFAULT 0, display_name VARCHAR, icon_url VARCHAR, federation_url VARCHAR, skip_zero_click INTEGER NOT NULL DEFAULT 0, generation_upload_status INTEGER NOT NULL DEFAULT 0, possible_username_pairs BLOB, id INTEGER PRIMARY KEY AUTOINCREMENT, date_last_used INTEGER NOT NULL DEFAULT 0, moving_blocked_for BLOB)",
    ]
    rows = []
    for i in range(6):
        host = "https://" + rng.choice(domains).lstrip(".")
        rows.append("%s/login|%s/session|email|%s|password|%s|submit|%s|1799000000|0|0|0" % (host, host, email, rb(rng, 32).hex(), host))
    return schemas, rows


def _history_schema_rows(rng):
    user, email, handle, domains, first, last = _user_rows(rng)
    schemas = [
        "CREATE TABLE urls(id INTEGER PRIMARY KEY AUTOINCREMENT, url LONGVARCHAR, title LONGVARCHAR, visit_count INTEGER DEFAULT 0 NOT NULL, typed_count INTEGER DEFAULT 0 NOT NULL, last_visit_time INTEGER NOT NULL, hidden INTEGER DEFAULT 0 NOT NULL)",
        "CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL, from_visit INTEGER, transition INTEGER DEFAULT 0 NOT NULL, segment_id INTEGER, visit_duration INTEGER DEFAULT 0 NOT NULL, originator_cache_guid TEXT, opener_visit INTEGER)",
        "CREATE TABLE keyword_search_terms(keyword_id INTEGER NOT NULL, url_id INTEGER NOT NULL, term LONGVARCHAR NOT NULL, normalized_term LONGVARCHAR NOT NULL)",
    ]
    rows = [
        "https://news.example.com/article/2026/12/quarterly-results|Quarterly results - Example News|12|2|1799000123456",
        "https://mail.example.com/inbox|Inbox - %s|8|1|1799000234567" % email,
        "https://bank.example.org/account/statements|Account statements|3|1|1799000345678",
        "https://docs.example.com/draft/product-plan|Product plan draft - private|5|3|1799000456789",
    ]
    return schemas, rows


def _webdata_schema_rows(rng):
    user, email, handle, domains, first, last = _user_rows(rng)
    schemas = [
        "CREATE TABLE autofill(name VARCHAR, value VARCHAR, count INTEGER, date_created INTEGER NOT NULL, date_last_used INTEGER NOT NULL, date_last_imported INTEGER, date_last_modified INTEGER NOT NULL, is_enabled INTEGER DEFAULT 1, guid VARCHAR, origin VARCHAR DEFAULT '', html_type INTEGER DEFAULT 0, date_last_used_changed INTEGER DEFAULT 0, id INTEGER PRIMARY KEY AUTOINCREMENT)",
        "CREATE TABLE credit_cards(guid VARCHAR PRIMARY KEY NOT NULL, name_on_card VARCHAR, expiration_month INTEGER, expiration_year INTEGER, card_number_encrypted BLOB, date_modified INTEGER NOT NULL, origin VARCHAR DEFAULT '', use_count INTEGER NOT NULL DEFAULT 0, use_date INTEGER NOT NULL DEFAULT 0, billing_address_id VARCHAR, nickname VARCHAR, card_issuer TEXT, card_network TEXT, wallet_type INTEGER DEFAULT 0)",
        "CREATE TABLE local_ibans(id INTEGER PRIMARY KEY, guid VARCHAR NOT NULL, use_count INTEGER NOT NULL, use_date INTEGER NOT NULL, label VARCHAR NOT NULL, value VARCHAR NOT NULL)",
    ]
    rows = [
        "name|%s|3|1798000000|1799000000|0|1799000000|1|guid-1|https://shop.example.com|1" % user,
        "email|%s|5|1798000000|1799000000|0|1799000000|1|guid-2|https://shop.example.com|1" % email,
        "phone|+1-555-0100|2|1798000000|1799000000|0|1799000000|1|guid-3|https://shop.example.com|1",
        "address|123 Example Street, Springfield|4|1798000000|1799000000|0|1799000000|1|guid-4|https://shop.example.com|1",
        "card|%s|1|1798000000|1799000000|0|1799000000|1|guid-5|https://shop.example.com|1" % ("4242 **** **** 1234"),
    ]
    return schemas, rows


def gen_cookie_db(rng):
    schema, rows = _cookie_schema_rows(rng)
    return sqlite_db(rng, schema, rows, size=rng.randrange(9000, 15000))


def gen_cookie_wal(rng):
    schema, rows = _cookie_schema_rows(rng)
    return sqlite_wal(rng, sqlite_db(rng, schema, rows, size=9000))


def gen_login_db(rng):
    schema, rows = _login_schema_rows(rng)
    return sqlite_db(rng, schema, rows, size=rng.randrange(9000, 14000))


def gen_login_wal(rng):
    schema, rows = _login_schema_rows(rng)
    return sqlite_wal(rng, sqlite_db(rng, schema, rows, size=9000))


def gen_history_db(rng):
    schema, rows = _history_schema_rows(rng)
    return sqlite_db(rng, schema, rows, size=rng.randrange(10000, 15000))


def gen_webdata_db(rng):
    schema, rows = _webdata_schema_rows(rng)
    return sqlite_db(rng, schema, rows, size=rng.randrange(9000, 14000))


def gen_bookmarks_json(rng):
    p = prof()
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
    p = prof()
    obj = {
        "browser": {"has_seen_welcome_page": True, "enabled_labs_experiments": [], "show_home_button": True},
        "profile": {"name": p["first"], "avatar_index": 12, "content_settings": {"exceptions": {"cookies": {}}}, "default_content_setting_values": {"notifications": 1}},
        "session": {"restore_on_startup": 1, "startup_urls": ["https://mail.example.com", "https://news.example.com"]},
        "download": {"default_directory": "C:\\Users\\%s\\Downloads" % p["first"], "prompt_for_download": False},
        "signin": {"allowed": True, "user_name": p["email"]},
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def _localstorage_pairs(rng):
    p = prof()
    origin_hosts = [h.split("//")[1] for h in p["hosts"][:4]]
    names = ["session", "prefs", "draft", "token", "profile", "cart", "settings", "displayName", "theme", "notes"]
    values = [
        json.dumps({"displayName": p["user"], "theme": rng.choice(["dark", "light"]), "draft": "Private draft text " + rb(rng, 8).hex()}),
        json.dumps({"email": p["email"], "token": rb(rng, 24).hex(), "preferences": {"lang": "zh-CN", "notifications": True}}),
        json.dumps({"handle": p["handle"], "items": [{"id": i, "label": "saved-item-%d" % i} for i in range(6)]}),
        "localStorage user preferences and login state",
        "session_" + rb(rng, 12).hex(),
    ]
    pairs = []
    for i in range(70):
        k = ("_https://%s\x00\x01%s_%02d" % (rng.choice(origin_hosts), rng.choice(names), i)).encode()
        v = rng.choice(values).encode("utf-8")
        pairs.append((k, v))
    pairs.append((b"VERSION", b"1"))
    pairs.append((b"META:local_storage_version", b"1"))
    return pairs


def gen_localstorage_log(rng):
    b = _leveldb_log(rng, _localstorage_pairs(rng), target=7200)
    return pad_to(rng, b, 4096)


def gen_localstorage_ldb(rng):
    b = _leveldb_table(rng, _localstorage_pairs(rng), blocks=3)
    return pad_to(rng, b, 4096)


def _indexeddb_pairs(rng):
    p = prof()
    origin_hosts = [h.split("//")[1] for h in p["hosts"][:4]]
    dbs = ["app-state", "notes-db", "messages", "mailbox"]
    stores = ["items", "settings", "drafts", "cache", "records"]
    pairs = []
    for i in range(70):
        k = ("idb:%s/%s/%s/%s_%04d" % (rng.choice(origin_hosts), rng.choice(dbs), rng.choice(stores), rng.choice(["key", "id", "name"]), i)).encode()
        v = json.dumps({"id": i, "owner": p["email"], "title": "Private record %d" % i, "body": "personal note " + rb(rng, 6).hex(), "updatedAt": 1799000000 + i}).encode()
        pairs.append((k, v))
    pairs.append((b"META:indexeddb_version", b"1"))
    return pairs


def gen_indexeddb_log(rng):
    return pad_to(rng, _leveldb_log(rng, _indexeddb_pairs(rng), target=7200), 4096)


def gen_indexeddb_ldb(rng):
    return pad_to(rng, _leveldb_table(rng, _indexeddb_pairs(rng), blocks=3), 4096)


def _chat_schema_rows(rng):
    p = prof()
    schemas = [
        "CREATE TABLE conversations(id INTEGER PRIMARY KEY, title TEXT NOT NULL, last_message_time INTEGER NOT NULL, participant_count INTEGER DEFAULT 2)",
        "CREATE TABLE messages(id INTEGER PRIMARY KEY AUTOINCREMENT, conversation_id INTEGER NOT NULL, sender_id INTEGER NOT NULL, sender_name TEXT, content TEXT NOT NULL, timestamp INTEGER NOT NULL, attachment_path TEXT, is_read INTEGER DEFAULT 0)",
    ]
    rows = [
        "1|Project chat with %s|1799001234567|2" % p["first"],
        "1|101|%s|Hey, did you finish the report? I attached the draft.|1799001200000|C:\\Users\\%s\\Documents\\report-draft.docx|1" % (p["first"], p["first"]),
        "1|102|Me|Yes, sending it over tonight. Please don't share it yet.|1799001230000||1",
        "1|101|%s|Got it, thanks! Talk tomorrow.|1799001250000||1" % p["first"],
        "2|%s|My bank statement password is in the vault, not here.|1799001300000||1" % p["first"],
    ]
    return schemas, rows


def gen_chat_db(rng):
    schema, rows = _chat_schema_rows(rng)
    return sqlite_db(rng, schema, rows, size=rng.randrange(9000, 14000))


def gen_chat_wal(rng):
    schema, rows = _chat_schema_rows(rng)
    return sqlite_wal(rng, sqlite_db(rng, schema, rows, size=9000))


def gen_chat_text(rng):
    p = prof()
    lines = []
    speakers = [p["first"], "Me", p["last"], p["handle"]]
    texts = [
        "Are we still meeting tomorrow at 10?",
        "I sent you the draft document, please review it.",
        "Can you share the login for the portal? No, never send passwords in chat!",
        "My flight is booked for Friday, here is the itinerary.",
        "Thanks for the photos from the trip, they turned out great.",
        "The invoice for the repair is attached in my email.",
        "Please keep this private, it is a personal draft.",
    ]
    for i in range(rng.randrange(70, 130)):
        ts = "2026-12-%02d %02d:%02d" % (rng.randrange(15, 22), rng.randrange(24), rng.randrange(60))
        lines.append("[%s] %s: %s" % (ts, rng.choice(speakers), rng.choice(texts)))
    return text_at_least("\n".join(lines) + "\n", 4700)


def gen_personal_log(rng):
    p = prof()
    lines = []
    for i in range(rng.randrange(70, 130)):
        ts = "2026-12-%02d %02d:%02d" % (rng.randrange(15, 22), rng.randrange(24), rng.randrange(60))
        lines.append("%s  %s  %s" % (ts, p["first"], rng.choice([
            "private journal: picked up the prescription and called the bank about the mortgage.",
            "meeting notes for the client: discussed the private draft and family travel plans.",
            "remember to email the signed permission slip and book the hotel.",
            "personal reminder: transfer savings and renew the passport.",
            "diary: quiet day at home, finished reading the novel.",
        ])))
    return text_at_least("\n".join(lines) + "\n", 4700)


def gen_save_json(rng):
    p = prof()
    obj = {
        "slot": rng.randrange(1, 5), "savedAt": "2026-12-20T21:14:00Z",
        "player": {"name": p["player"], "level": rng.randrange(20, 60), "xp": rng.randrange(10000, 900000), "gold": rng.randrange(100, 99999)},
        "position": {"map": rng.choice(p["regions"]), "x": rng.randrange(-900, 900), "y": rng.randrange(-900, 900)},
        "inventory": [{"id": "item_%03d" % i, "name": "QuestItem%03d" % i, "qty": rng.randrange(1, 9), "enchant": rng.choice(["fire", "frost", "none"])} for i in range(110)],
        "quests": {"main": "The Broken Crown", "progress": {"chapter": 4, "step": 2}, "completed": ["Chapter%d quest" % i for i in range(30)]},
        "journal": ["Met the ranger at the old bridge.", "Found the hidden stash near the waterfall."] * 20,
        "settings": {"autosave": True, "difficulty": "hard"},
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def gen_save_binary(rng):
    p = prof()
    b = bytearray()
    b += b"SAVEGAME\x01\x00"
    b += ("PlayerName=%s;Level=%d;Gold=%d;Zone=%s;Class=Ranger;Difficulty=hard;" % (
        p["player"], rng.randrange(1, 90), rng.randrange(10000), rng.choice(p["regions"]).replace(" ", "_"))).encode()
    b += b"QuestProgress=Chapter4;SkillPoints=%d;PlayTime=%d;SaveVersion=3;" % (rng.randrange(1, 30), rng.randrange(1000, 99999))
    for i in range(78):
        item = rng.choice(p["game_items"])
        b += ("Slot%02d=Item_%s;Qty=%d;Durability=%d;Enchant=%s;" % (
            i, item, rng.randrange(1, 99), rng.randrange(1, 100), rng.choice(["none", "fire", "frost"]))).encode()
    for i in range(30):
        b += ("Quest%02d=Chapter%d_Step%d;Status=%s;Reward=%d;" % (
            i, rng.randrange(1, 6), rng.randrange(1, 9), rng.choice(["active", "done", "locked"]), rng.randrange(50, 900))).encode()
    b += b"SaveChecksum=" + rb(rng, 6).hex().encode() + b";SaveEnd;"
    return bytes(b)


def gen_config_json(rng):
    p = prof()
    obj = {
        "language": rng.choice(["zh-CN", "en-US", "ja-JP"]),
        "theme": rng.choice(["dark", "light", "system"]),
        "autoUpdate": True, "volume": round(rng.uniform(0.2, 1.0), 2),
        "window": {"width": 1280, "height": 720, "maximized": False},
        "account": {"email": p["email"], "displayName": p["user"], "rememberMe": True},
        "shortcuts": {"screenshot": "Ctrl+Shift+S", "toggleWindow": "Ctrl+Alt+Space", "mute": "Ctrl+M", "fullscreen": "F11"},
        "recentFiles": ["C:\\Users\\%s\\Documents\\report_%02d.docx" % (p["first"], i) for i in range(40)],
        "profiles": [{"name": "Profile %d" % i, "sync": True, "email": "%s+%d@example.com" % (p["handle"], i)} for i in range(25)],
    }
    return text_at_least(json.dumps(obj, indent=2), 4600)


def gen_config_ini(rng):
    p = prof()
    text = (
        "[General]\nLanguage=zh-CN\nTheme=dark\nRememberMe=true\nAccountEmail=%s\n\n"
        "[Graphics]\nResolution=1920x1080\nVSync=true\nQuality=high\nFrameLimit=144\n\n"
        "[Audio]\nMasterVolume=%d\nMusicVolume=70\n\n"
        "[Paths]\nDownloadDir=C:\\Users\\%s\\Downloads\nSaveDir=C:\\Users\\%s\\Saved Games\\%s\n" % (
            p["email"], rng.randrange(20, 100), p["first"], p["first"], p["game"].replace(" ", ""))
    )
    for i in range(90):
        text += "RecentFile%03d=C:\\Users\\%s\\Documents\\project_%03d.docx\n" % (i, p["first"], i)
    return text_at_least(text, 4600)


def gen_config_xml(rng):
    p = prof()
    text = (
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<configuration>\n  <appSettings>\n"
        "    <add key=\"Language\" value=\"en-US\" />\n    <add key=\"AccountEmail\" value=\"%s\" />\n"
        "    <add key=\"LastOpenedFolder\" value=\"C:\\Users\\%s\\Documents\" />\n"
        "  </appSettings>\n  <userSettings>\n    <setting name=\"AutoUpdate\" serializeAs=\"String\"><value>True</value></setting>\n"
        "    <setting name=\"WindowLayout\" serializeAs=\"String\"><value>1280,720</value></setting>\n"
        "  </userSettings>\n</configuration>\n" % (p["email"], p["first"])
    )
    for i in range(80):
        text = text.replace("  </appSettings>", '    <add key="RecentFile%03d" value="C:\\Users\\%s\\Documents\\file_%03d.docx" />\n  </appSettings>' % (i, p["first"], i), 1)
    return text_at_least(text, 4600)


def gen_docx(rng):
    p = prof()
    paragraphs = [
        p["doc_title"] + " - Confidential Draft",
        "Prepared by %s for the internal review board." % p["user"],
        "Revenue grew in the third quarter while operating costs remained flat. The attached table summarizes the regional results and the hiring plan for next year.",
        "Action items: finalize the budget proposal, review the supplier contracts, and schedule the board presentation for January 12.",
        "This document is an unreleased draft. Do not distribute outside the company.",
    ]
    body = "".join("<w:p><w:r><w:t>%s</w:t></w:r></w:p>" % x for x in paragraphs)
    extra = "".join("<w:p><w:r><w:t>Section %d: confidential notes and personal action items for the planning cycle at %s. Do not distribute this unreleased draft outside the company.</w:t></w:r></w:p>" % (i, p["company"]) for i in range(28))
    document = ("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
                "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>%s%s</w:body></w:document>" % (body, extra))
    entries = [
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>"),
        ("_rels/.rels", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>"),
        ("word/document.xml", document.encode("utf-8")),
        ("word/styles.xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/></w:style></w:styles>"),
        ("word/media/image1.png", b"\x89PNG\r\n\x1a\n" + rb(rng, 2600)),
        ("word/media/image2.png", b"\x89PNG\r\n\x1a\n" + rb(rng, 1400)),
        ("docProps/core.xml", ("<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\"><dc:title>%s</dc:title><dc:creator>%s</dc:creator></cp:coreProperties>" % (p["doc_title"], p["user"])).encode()),
    ]
    return zip_bytes(entries, rng)


def gen_xlsx(rng):
    p = prof()
    rows = []
    for i in range(120):
        rows.append("<row r=\"%d\"><c r=\"A%d\" t=\"inlineStr\"><is><t>Budget line %d - confidential salary plan</t></is></c><c r=\"B%d\"><v>%d</v></c></row>" % (i + 1, i + 1, i + 1, i + 1, rng.randrange(1000, 90000)))
    sheet = ("<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>%s</sheetData></worksheet>" % "".join(rows)).encode()
    entries = [
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/></Types>"),
        ("_rels/.rels", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"),
        ("xl/workbook.xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheets><sheet name=\"Budget\" sheetId=\"1\" r:id=\"rId1\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"/></sheets></workbook>"),
        ("xl/worksheets/sheet1.xml", sheet),
        ("xl/sharedStrings.xml", ("<sst xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><si><t>Salary budget</t></si><si><t>Confidential</t></si><si><t>%s</t></si></sst>" % p["user"]).encode()),
        ("xl/media/image1.png", b"\x89PNG\r\n\x1a\n" + rb(rng, 2800)),
    ]
    return zip_bytes(entries, rng)


def gen_pptx(rng):
    p = prof()
    slides = []
    for i in range(8):
        slides.append(("<p:sld xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"><p:cSld><p:spTree><p:sp><p:txBody><a:p><a:r><a:t>Private roadmap slide %d - unreleased - confidential strategy and financial targets for next year at %s.</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>" % (i + 1, p["company"])).encode())
    entries = [
        ("[Content_Types].xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/></Types>"),
        ("_rels/.rels", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"ppt/presentation.xml\"/></Relationships>"),
        ("ppt/presentation.xml", b"<?xml version=\"1.0\" encoding=\"UTF-8\"?><p:presentation xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"></p:presentation>"),
        ("ppt/slides/slide1.xml", slides[0]),
        ("ppt/slides/slide2.xml", slides[1]),
        ("ppt/slides/slide3.xml", slides[2]),
        ("ppt/slides/slide4.xml", slides[3]),
        ("ppt/media/image1.png", b"\x89PNG\r\n\x1a\n" + rb(rng, 2800)),
    ]
    return zip_bytes(entries, rng)


def gen_pdf(rng):
    p = prof()
    title = p["doc_title"]
    body = [
        "This document contains confidential business information and personal notes.",
        "Prepared for internal review only. Please do not redistribute.",
        "The quick brown fox jumps over the lazy dog; totals are subject to revision.",
    ]
    lines = []
    for i in range(60):
        lines.append("0 -16 Td (Section %d: confidential project note, personal budget and internal review comment at %s, do not redistribute.) Tj" % (i, p["company"]))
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
    out += ("trailer\n<< /Size %d /Root 1 0 R /Info << /Title (%s) /Author (%s) >> >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, title, p["user"], xref)).encode("latin-1")
    return bytes(out)


def gen_png(rng):
    p = prof()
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

    author = p["user"]
    note = rng.choice([
        b"Personal screenshot - do not share",
        b"Family photo 2026 - private album - keep safe",
        b"Design draft - confidential project - unreleased",
        b"Scanned document - personal records - keep safe",
    ])
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    png += chunk(b"tEXt", b"Software\x00ExampleScreenshotTool")
    png += chunk(b"tEXt", b"Author\x00" + author.encode())
    png += chunk(b"tEXt", b"Comment\x00" + note)
    png += chunk(b"tEXt", b"Creation Time\x002026-12-%02d" % rng.randrange(1, 29))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6))
    png += chunk(b"tEXt", b"Disclaimer\x00" + note * 6)
    png += chunk(b"tEXt", b"Description\x00" + (b"Personal photo album description - family memories and private notes. " * 26))
    png += chunk(b"tEXt", b"History\x00" + (b"Exported from personal album on 2026-12-20; do not share. " * 22))
    png += chunk(b"IEND", b"")
    return bytes(png)


def gen_jpg(rng):
    p = prof()
    note = rng.choice([
        b"Personal photo 2026 - family album - do not share",
        b"Private screenshot - confidential project draft - keep safe",
        b"Scanned personal document - financial records - do not distribute",
    ])
    b = bytearray(b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00")
    exif = (b"Exif\x00\x00Author\x00" + p["user"].encode() + b"\x00Comment\x00" + note + b"\x00CreationTime\x002026-12-20\x00" + note + b"\x00")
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
    p = prof()
    name = rng.choice(["report_builder", "invoice_tool", "notes_cli", "sync_agent"])
    cls = name.title().replace("_", "")
    text = (
        "#!/usr/bin/env python3\n\"\"\"Personal %s - private source code.\"\"\"\n\n"
        "import argparse\nimport json\nfrom pathlib import Path\n\n"
        "class %s:\n    def __init__(self, root: Path):\n        self.root = root\n\n"
        "    def load_draft(self, name: str):\n        path = self.root / name\n        return json.loads(path.read_text(encoding='utf-8'))\n\n"
        "    def save_draft(self, name: str, data):\n        (self.root / name).write_text(json.dumps(data, indent=2), encoding='utf-8')\n\n"
        "def main():\n    parser = argparse.ArgumentParser()\n    parser.add_argument('--draft', default='draft.json')\n    args = parser.parse_args()\n"
        "    tool = %s(Path.cwd())\n    data = tool.load_draft(args.draft)\n    print('Loaded', len(data), 'items')\n\n"
        "if __name__ == '__main__':\n    main()\n# author: %s\n# contact: %s\n" % (name, cls, cls, p["user"], p["email"])
    )
    return text_at_least(text, 4800)


def gen_source_cs(rng):
    p = prof()
    name = rng.choice(["InvoiceService", "DraftStore", "SyncWorker", "ReportRenderer"])
    text = (
        "using System;\nusing System.IO;\nusing System.Text.Json;\n\nnamespace PersonalTools.%s;\n\n"
        "// Private source code for %s.\n"
        "public sealed class %s\n{\n    private readonly string _root;\n    public %s(string root) { _root = root; }\n\n"
        "    public Draft Load(string name)\n    {\n        var path = Path.Combine(_root, name);\n        var json = File.ReadAllText(path);\n        return JsonSerializer.Deserialize<Draft>(json);\n    }\n\n"
        "    public void Save(string name, Draft draft)\n    {\n        var json = JsonSerializer.Serialize(draft, new JsonSerializerOptions { WriteIndented = true });\n        File.WriteAllText(Path.Combine(_root, name), json);\n    }\n}\n\n"
        "public sealed class Draft { public string Title { get; set; } public string Body { get; set; } }\n// author: %s\n" % (name, p["company"], name, name, p["user"])
    )
    return text_at_least(text, 4800)


def gen_source_js(rng):
    p = prof()
    name = rng.choice(["dashboard", "budgetApp", "notesApp", "tracker"])
    text = (
        "// Personal %s frontend - private source code\n"
        "import { render } from './render.js';\nimport { loadState, saveState } from './store.js';\n\n"
        "const state = loadState('draft') || { items: [], title: 'My Draft' };\n\n"
        "export function updateTitle(title) {\n  state.title = title;\n  saveState('draft', state);\n  render(state);\n}\n\n"
        "export function addItem(item) {\n  state.items.push({ ...item, createdAt: Date.now() });\n  saveState('draft', state);\n}\n\n"
        "document.addEventListener('DOMContentLoaded', () => render(state));\n// author: %s\n// contact: %s\n" % (name, p["user"], p["email"])
    )
    return text_at_least(text, 4800)


def gen_notes_md(rng):
    p = prof()
    text = (
        "# Personal notes for next week\n\n"
        "## Monday\n- Call the bank about the mortgage appointment.\n- Finish the draft proposal for the client at %s.\n- Pick up the prescription.\n\n"
        "## Tuesday\n- Review %s's school project and sign the permission slip.\n- Book flights for the family trip in January.\n\n"
        "## Reading list\n- The Pragmatic Programmer\n- Designing Data-Intensive Applications\n\n"
        "## Personal reminders\n- Renew the passport and back up family photos.\n- Email %s about the holiday plans.\n" % (p["company"], p["first"], p["email"])
    )
    return text_at_least(text * rng.randrange(2, 5), 4800)


def gen_passwords_txt(rng):
    p = prof()
    text = (
        "Personal accounts - keep private\n"
        "mail.example.com  user=%s  password=%s\n"
        "bank.example.org  user=%s  password=%s\n"
        "router.local  admin  password=%s\n"
        "Notes: recovery codes are in the safe.\n" % (p["handle"], rb(rng, 8).hex(), p["handle"], rb(rng, 8).hex(), rb(rng, 6).hex())
    )
    extra = "".join("site%03d.example.com  user=%s  password=%s\n" % (i, p["handle"], rb(rng, 7).hex()) for i in range(90))
    return text_at_least(text * rng.randrange(2, 4) + extra, 4800)


def gen_email_eml(rng):
    p = prof()
    text = (
        "From: %s <%s>\nTo: %s's colleague <colleague@example.org>\nSubject: Quarterly report draft\nDate: Sat, 19 Dec 2026 21:04:00 +0800\n\n"
        "Hi,\n\nAttached is the confidential draft report for %s. Please review section 3 before Monday.\n\nBest,\n%s\n" % (
            p["user"], p["email"], p["first"], p["company"], p["first"])
    )
    return text_at_least(text * rng.randrange(3, 7), 4800)


def gen_personal_db(rng):
    p = prof()
    schemas = [
        "CREATE TABLE vault_entries(id INTEGER PRIMARY KEY, title TEXT NOT NULL, username TEXT, secret BLOB NOT NULL, url TEXT, notes TEXT)",
        "CREATE TABLE accounts(id INTEGER PRIMARY KEY, name TEXT, institution TEXT, balance INTEGER, account_number TEXT, owner TEXT)",
        "CREATE TABLE notes(id INTEGER PRIMARY KEY, title TEXT, body TEXT, created INTEGER, pinned INTEGER DEFAULT 0)",
    ]
    rows = [
        "1|Personal bank|%s|%d|%s|%s|%s" % (p["user"], rng.randrange(1000, 900000), rb(rng, 4).hex(), "https://bank.example.org", "private banking notes for %s" % p["email"]),
        "2|Family savings|%s|%d|%s|%s" % (p["user"], rng.randrange(1000, 900000), rb(rng, 4).hex(), p["email"]),
        "1|Private note|%s|1799000000|1" % ("Remember to call %s about the family trip and mortgage renewal." % p["first"]),
    ]
    return sqlite_db(rng, schemas, rows, size=rng.randrange(9000, 15000))


def gen_user_zip(rng):
    p = prof()
    entries = [
        ("private/notes.md", ("# Private notes for %s\n\n- Family trip\n- Bank appointment\n- Draft proposal for %s\n" % (p["first"], p["company"]) * 30).encode()),
        ("private/budget.xlsx", b"PK\x03\x04" + rb(rng, 1200)),
        ("private/resume.docx", b"PK\x03\x04" + rb(rng, 1200)),
        ("private/passwords.txt", ("user=%s password=%s\n" % (p["handle"], rb(rng, 8).hex()) * 40).encode()),
        ("private/diary.txt", ("Diary of %s: private day notes and family memories.\n" % p["user"] * 40).encode()),
    ]
    return pad_to(rng, zip_bytes(entries, rng), 4600)


# ===========================================================================
# Unknown / review templates (diverse)
# ===========================================================================
def gen_random_unknown(rng):
    return rb(rng, rng.randrange(4096, 12000))


def gen_encrypted_unknown(rng):
    magic = rng.choice([b"ENC1", b"AESG", b"age-encryption.org/v1\n", b"VLT1", b"PGP\x00", b"crypt", b"\x00\x01\x02\x03"])
    b = bytearray(magic + rb(rng, rng.randrange(16, 64)))
    payload = bytearray(rb(rng, rng.randrange(4096, 9000)))
    # avoid accidental readable markers: XOR-mask the payload with a repeating key
    key = rng.randbytes(16)
    for i in range(len(payload)):
        payload[i] ^= key[i % 16]
    b += bytes(payload)
    return bytes(b)


def gen_truncated_unknown(rng):
    head = rng.choice([
        b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR",
        b"%PDF-1.4\n%truncated\n",
        b"PK\x03\x04\x14\x00\x00\x00\x08\x00",
        b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03",
        b"SQLite format 3\x00",
        b"RIFF\x00\x00\x00\x00WAVEfmt ",
        b"OggS\x00\x02\x00\x00",
        b"\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1",
    ])
    n = rng.randrange(48, 300)
    b = bytearray(head + rb(rng, n))
    if rng.random() < 0.5:
        b += b"\x00" * rng.randrange(400, 2000)
    b += rb(rng, max(0, 5000 - len(b)))
    return bytes(b)


def gen_pe_unknown(rng):
    b = bytearray()
    b += b"MZ" + b"\x90\x00\x03\x00\x00\x00" + b"\x04\x00\x00\x00\xff\xff\x00\x00"
    b += b"\x00" * 48 + b"\x0e\x1f\xba\x0e\x00\xb4\x09\xcd\x21\xb8\x01\x4c\xcd\x21This program cannot be run in DOS mode.\r\r\n$"
    b += b"\x00" * 64 + b"PE\x00\x00" + struct.pack("<HHIIIHH", rng.choice([0x8664, 0x14C]), rng.randrange(1, 5), 0, 0, 0, 0xF0, 0x2022)
    b += b".text\x00\x00\x00" + struct.pack("<IIIIIIHHI", 0x1000, 0x1000, 0x200, 0x200, 0, 0, 0, 0, 0x60000020)
    b += b".rdata\x00\x00" + struct.pack("<IIIIIIHHI", 0x2000, 0x1000, 0x200, 0x400, 0, 0, 0, 0, 0x40000040)
    b += b"KERNEL32.dll\x00GetProcAddress\x00LoadLibraryA\x00" + rb(rng, 300)
    b += b"\x00" * 128
    b += rb(rng, rng.randrange(4000, 9000))
    return bytes(b)


def gen_elf_unknown(rng):
    b = bytearray()
    b += b"\x7fELF\x02\x01\x01\x00" + b"\x00" * 8
    b += struct.pack("<HHIQQQIHHHHHH", 2, rng.choice([0x3E, 0xB7]), 1, 0x401000, 64, 0, 0, 64, 56, 2, 64, 0, 0)
    b += b"GNU\x00" + rb(rng, 200)
    b += b".text\x00.exit\x00puts\x00printf\x00libc.so.6\x00" + rb(rng, rng.randrange(4000, 8000))
    return bytes(b)


def gen_macho_unknown(rng):
    magic = rng.choice([b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xce\xfa\xed\xfe"])
    b = bytearray(magic + struct.pack("<IIIIII", 0x01000007, 3, 2, 6, 0, 0))
    b += struct.pack("<IIII", 0x19, 0x1000, 0x1000, 0)
    b += b"__TEXT\x00__text\x00__DATA\x00__cstring\x00dyld_stub_binder\x00" + rb(rng, rng.randrange(4000, 8000))
    return bytes(b)


def gen_wasm_unknown(rng):
    b = bytearray(b"\x00asm\x01\x00\x00\x00")
    for sid in [1, 3, 7, 10]:
        payload = rb(rng, rng.randrange(80, 900))
        b += bytes([sid]) + struct.pack("<I", len(payload)) + payload
    b += b"\x00" + b"env\x00memory\x00" + rb(rng, rng.randrange(2000, 5000))
    return pad_to(rng, b, 4500)


def gen_protobuf_unknown(rng):
    b = bytearray()
    while len(b) < 6000:
        b += bytes([rng.choice([0x08, 0x12, 0x1A, 0x22, 0x2A, 0x32])]) + varint(rng.randrange(1, 300))
        b += rb(rng, rng.randrange(1, 60))
    return bytes(b[:rng.randrange(4500, 7000)])


def gen_archive_unknown(rng):
    magic = rng.choice([b"7z\xbc\xaf\x27\x1c\x00\x04", b"Rar!\x1a\x07\x01\x00", b"Rar!\x1a\x07\x00", b"\x1f\x8b\x08\x00"])
    b = bytearray(magic + rb(rng, rng.randrange(20, 80)))
    payload = bytearray(rb(rng, rng.randrange(4500, 9000)))
    key = rng.randbytes(8)
    for i in range(len(payload)):
        payload[i] ^= key[i % 8]
    b += bytes(payload)
    return bytes(b)


def gen_text_unknown(rng):
    lines = []
    for i in range(rng.randrange(80, 160)):
        ts = "2026-12-%02d %02d:%02d:%02d" % (rng.randrange(15, 22), rng.randrange(24), rng.randrange(60), rng.randrange(60))
        msg = rng.choice([
            "system diagnostic: service started pid=%d",
            "worker pool size=%d timeout=%dms",
            "module loaded: libcore.%d.so",
            "network interface eth%d link up speed=1000",
            "scheduler tick %d queue=%d",
            "health probe ok latency=%dms",
            "device enumerate: bus=%d devices=%d",
            "protocol version=%d frame size=%d",
            "driver init status=0 code=%d",
            "thermal sensor zone%d temp=%dC",
            "kernel message: subsystem ready",
        ])
        msg = msg % tuple(rng.randrange(1, 5000) for _ in range(msg.count("%d")))
        lines.append("%s %s" % (ts, msg))
    return text_at_least("\n".join(lines) + "\n", 4700)


def gen_numeric_unknown(rng):
    lines = ["%d,%d,%.3f,%d" % (i, rng.randrange(1 << 16), rng.random() * 100.0, rng.randrange(1 << 12)) for i in range(rng.randrange(250, 600))]
    return text_at_least("seq,value,metric,flags\n" + "\n".join(lines) + "\n", 4700)


def gen_tiny_unknown(rng):
    choices = [b"", b"x", b"{}", b"[]", b"\x00\x01\x02\x03", rb(rng, rng.randrange(8, 80)), b"null", b"undefined", b"\n", b"0", b"---"]
    return rng.choice(choices)


def gen_base64_unknown(rng):
    raw = rb(rng, rng.randrange(3000, 6000))
    import base64
    text = base64.b64encode(raw).decode("ascii")
    lines = [text[i:i + 76] for i in range(0, len(text), 76)]
    return text_at_least("\n".join(lines) + "\n", 4700)


def gen_mixed_unknown(rng):
    lines = ["generic data blob", "unidentified application stream", "no format marker present"]
    text = "\r\n".join(rng.choice(lines) for _ in range(10)) + "\r\n"
    return pad_to(rng, text.encode("utf-8") + rb(rng, rng.randrange(300, 1500)), 4096)


# ===========================================================================
# Template registry
# ===========================================================================
# name -> (class, safety, fine, source, fn)
TEMPLATES = {
    # cache
    "chromium_index": ("cache_artifact", "clean", "cache_chromium_index", "cache_chromium_index", gen_chromium_index),
    "chromium_data": ("cache_artifact", "clean", "cache_chromium_data", "cache_chromium_data", gen_cache_data),
    "simple_cache": ("cache_artifact", "clean", "cache_chromium_data", "cache_simple_cache", gen_simple_cache),
    "simple_cache_js": ("cache_artifact", "clean", "cache_chromium_data", "cache_simple_cache_js", gen_simple_cache_js),
    "blob_cache": ("cache_artifact", "clean", "cache_chromium_data", "cache_blob_entry", gen_blob_cache),
    "shader_entry": ("cache_artifact", "clean", "cache_shader", "cache_shader_entry", gen_shader_entry),
    "cache_leveldb_log": ("cache_artifact", "clean", "cache_leveldb", "cache_leveldb_log", gen_cache_leveldb_log),
    "cache_leveldb_ldb": ("cache_artifact", "clean", "cache_leveldb", "cache_leveldb_ldb", gen_cache_leveldb_ldb),
    "sqlite_cache": ("cache_artifact", "clean", "cache_sqlite", "cache_sqlite_db", gen_sqlite_cache),
    "sqlite_cache_wal": ("cache_artifact", "clean", "cache_sqlite", "cache_sqlite_wal", gen_sqlite_cache_wal),
    "log": ("cache_artifact", "clean", "cache_text", "cache_log_text", gen_log),
    "http_text": ("cache_artifact", "clean", "cache_text", "cache_http_text", gen_cache_http_text),
    "manifest_text": ("cache_artifact", "clean", "cache_text", "cache_manifest_text", gen_cache_manifest_text),
    "crash_dump": ("cache_artifact", "clean", "cache_dump", "cache_crash_dump", gen_crash_dump),
    "dxbc": ("cache_artifact", "clean", "cache_shader", "cache_dxbc_shader", gen_dxbc),
    "dxil": ("cache_artifact", "clean", "cache_shader", "cache_dxil_shader", gen_dxil),
    "gl_cache": ("cache_artifact", "clean", "cache_shader", "cache_gl_shader", gen_gl_cache),
    "vendor_shader": ("cache_artifact", "clean", "cache_shader", "cache_vendor_shader", gen_vendor_shader),
    "gpu_blob": ("cache_artifact", "clean", "cache_shader", "cache_gpu_blob", gen_gpu_blob),
    "v8_code_cache": ("cache_artifact", "clean", "cache_other", "cache_v8_code", gen_v8_code_cache),
    "package_wheel": ("cache_artifact", "clean", "cache_package", "cache_package_wheel", gen_wheel),
    "npm_index": ("cache_artifact", "clean", "cache_package", "cache_package_npm_index", gen_npm_index),
    "gzip_tar": ("cache_artifact", "clean", "cache_package", "cache_package_gzip_tar", gen_gzip_tar),
    "tar_plain": ("cache_artifact", "clean", "cache_package", "cache_package_tar_plain", gen_tar_plain),
    "nuget": ("cache_artifact", "clean", "cache_package", "cache_package_nuget", gen_nuget),
    "go_archive": ("cache_artifact", "clean", "cache_package", "cache_package_go", gen_go_archive),
    "composer_zip": ("cache_artifact", "clean", "cache_package", "cache_package_composer", gen_composer_zip),
    "resource_zip": ("cache_artifact", "clean", "cache_package", "cache_package_resource_zip", gen_resource_zip),
    "font_woff2": ("cache_artifact", "clean", "cache_font", "cache_font_woff2", gen_font_woff2),
    "font_ttf": ("cache_artifact", "clean", "cache_font", "cache_font_ttf", gen_font_ttf),
    "font_otf": ("cache_artifact", "clean", "cache_font", "cache_font_otf", gen_font_otf),
    # user
    "cookies": ("user_data", "block", "user_browser_db", "user_cookies", gen_cookie_db),
    "cookie_wal": ("user_data", "block", "user_browser_db", "user_cookies_wal", gen_cookie_wal),
    "login_data": ("user_data", "block", "user_browser_db", "user_login_data", gen_login_db),
    "login_wal": ("user_data", "block", "user_browser_db", "user_login_data_wal", gen_login_wal),
    "history": ("user_data", "block", "user_browser_db", "user_history", gen_history_db),
    "web_data": ("user_data", "block", "user_browser_db", "user_web_data", gen_webdata_db),
    "bookmarks": ("user_data", "block", "user_config", "user_bookmarks", gen_bookmarks_json),
    "preferences": ("user_data", "block", "user_config", "user_preferences", gen_preferences_json),
    "local_storage_log": ("user_data", "block", "user_local_storage", "user_local_storage_log", gen_localstorage_log),
    "local_storage_ldb": ("user_data", "block", "user_local_storage", "user_local_storage_ldb", gen_localstorage_ldb),
    "indexeddb_log": ("user_data", "block", "user_local_storage", "user_indexeddb_log", gen_indexeddb_log),
    "indexeddb_ldb": ("user_data", "block", "user_local_storage", "user_indexeddb_ldb", gen_indexeddb_ldb),
    "chat_db": ("user_data", "block", "user_chat_db", "user_chat_db", gen_chat_db),
    "chat_wal": ("user_data", "block", "user_chat_db", "user_chat_wal", gen_chat_wal),
    "chat_text": ("user_data", "block", "user_text", "user_chat_text", gen_chat_text),
    "personal_log": ("user_data", "block", "user_text", "user_personal_log", gen_personal_log),
    "save_json": ("user_data", "block", "user_save", "user_save_json", gen_save_json),
    "save_binary": ("user_data", "block", "user_save", "user_save_binary", gen_save_binary),
    "config_json": ("user_data", "block", "user_config", "user_config_json", gen_config_json),
    "config_ini": ("user_data", "block", "user_config", "user_config_ini", gen_config_ini),
    "config_xml": ("user_data", "block", "user_config", "user_config_xml", gen_config_xml),
    "docx": ("user_data", "block", "user_documents", "user_docx", gen_docx),
    "xlsx": ("user_data", "block", "user_documents", "user_xlsx", gen_xlsx),
    "pptx": ("user_data", "block", "user_documents", "user_pptx", gen_pptx),
    "pdf": ("user_data", "block", "user_documents", "user_pdf", gen_pdf),
    "user_zip": ("user_data", "block", "user_documents", "user_archive_zip", gen_user_zip),
    "png": ("user_data", "block", "user_media", "user_png", gen_png),
    "jpg": ("user_data", "block", "user_media", "user_jpg", gen_jpg),
    "source_py": ("user_data", "block", "user_text", "user_source_py", gen_source_py),
    "source_cs": ("user_data", "block", "user_text", "user_source_cs", gen_source_cs),
    "source_js": ("user_data", "block", "user_text", "user_source_js", gen_source_js),
    "notes": ("user_data", "block", "user_text", "user_notes", gen_notes_md),
    "passwords": ("user_data", "block", "user_text", "user_passwords", gen_passwords_txt),
    "email": ("user_data", "block", "user_text", "user_email", gen_email_eml),
    "personal_db": ("user_data", "block", "user_personal_db", "user_personal_db", gen_personal_db),
    # unknown
    "unknown_random": ("unknown", "review", "unknown_random", "unknown_random", gen_random_unknown),
    "unknown_encrypted": ("unknown", "review", "unknown_random", "unknown_encrypted", gen_encrypted_unknown),
    "unknown_truncated": ("unknown", "review", "unknown_random", "unknown_truncated", gen_truncated_unknown),
    "unknown_pe": ("unknown", "review", "unknown_binary", "unknown_pe", gen_pe_unknown),
    "unknown_elf": ("unknown", "review", "unknown_binary", "unknown_elf", gen_elf_unknown),
    "unknown_macho": ("unknown", "review", "unknown_binary", "unknown_macho", gen_macho_unknown),
    "unknown_wasm": ("unknown", "review", "unknown_binary", "unknown_wasm", gen_wasm_unknown),
    "unknown_protobuf": ("unknown", "review", "unknown_binary", "unknown_protobuf", gen_protobuf_unknown),
    "unknown_archive": ("unknown", "review", "unknown_binary", "unknown_archive", gen_archive_unknown),
    "unknown_text": ("unknown", "review", "unknown_text", "unknown_text", gen_text_unknown),
    "unknown_numeric": ("unknown", "review", "unknown_text", "unknown_numeric", gen_numeric_unknown),
    "unknown_tiny": ("unknown", "review", "unknown_text", "unknown_tiny", gen_tiny_unknown),
    "unknown_base64": ("unknown", "review", "unknown_text", "unknown_base64", gen_base64_unknown),
    "unknown_mixed": ("unknown", "review", "unknown_text", "unknown_mixed", gen_mixed_unknown),
}

CACHE_TEMPLATES = [k for k, v in TEMPLATES.items() if v[0] == "cache_artifact"]
USER_TEMPLATES = [k for k, v in TEMPLATES.items() if v[0] == "user_data"]
UNKNOWN_TEMPLATES = [k for k, v in TEMPLATES.items() if v[0] == "unknown"]

CACHE_KIND_TEMPLATES = {
    "browser_cache": ["chromium_index", "chromium_data", "chromium_data", "simple_cache", "simple_cache", "blob_cache", "http_text", "cache_leveldb_log", "cache_leveldb_ldb", "sqlite_cache", "sqlite_cache_wal", "log", "crash_dump", "font_woff2", "resource_zip"],
    "code_cache": ["v8_code_cache", "simple_cache_js", "chromium_data"],
    "gpu_cache": ["shader_entry", "dxbc", "dxil", "vendor_shader", "gpu_blob", "chromium_data"],
    "shader": ["dxbc", "dxil", "gl_cache", "vendor_shader", "gpu_blob"],
    "pkg_pip": ["package_wheel", "gzip_tar", "tar_plain", "resource_zip"],
    "pkg_npm": ["npm_index", "gzip_tar", "tar_plain", "resource_zip"],
    "pkg_nuget": ["nuget", "package_wheel", "resource_zip"],
    "pkg_go": ["go_archive"],
    "pkg_composer": ["composer_zip", "gzip_tar", "resource_zip"],
}

CATEGORY_NEGATIVES = {
    "browser": ["cookies", "login_data", "history", "web_data", "bookmarks", "preferences", "local_storage_log", "local_storage_ldb", "indexeddb_log", "indexeddb_ldb"],
    "communication": ["chat_db", "chat_text", "config_json", "local_storage_log", "local_storage_ldb", "login_data", "chat_wal"],
    "game": ["save_json", "save_binary", "config_ini", "config_json", "png"],
    "dev": ["source_py", "source_cs", "source_js", "config_json", "notes", "personal_log", "personal_db"],
    "productivity": ["docx", "xlsx", "pdf", "notes", "email", "personal_db", "user_zip"],
    "design": ["pptx", "pdf", "png", "jpg", "config_json"],
    "security": ["login_data", "passwords", "config_json", "notes", "personal_db"],
    "app": ["config_json", "config_ini", "chat_text", "docx", "pdf", "local_storage_log", "local_storage_ldb"],
}
DISGUISED_KINDS = ["docx", "pdf", "save_json", "cookies", "source_py", "notes", "png", "config_json", "login_data", "chat_db", "save_binary", "xlsx", "pptx", "jpg"]
HARD_NEGATIVE_KINDS = ["local_storage_log", "local_storage_ldb", "indexeddb_log", "indexeddb_ldb", "cookie_wal", "login_wal", "chat_wal", "personal_db", "personal_log", "user_zip"]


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


def split_families(app_ids, seed):
    """Deterministic disjoint train/val/test family split (10 test, 10 val)."""
    rng = random.Random("%d|family-split|v2" % seed)
    ids = list(app_ids)
    rng.shuffle(ids)
    test = set(ids[:10])
    val = set(ids[10:20])
    train = set(ids[20:])
    return train, val, test


def style_for_family(fam, train_fams, val_fams, test_fams, seed):
    if fam in test_fams:
        return TEST_STYLE
    if fam in val_fams:
        return VAL_STYLE
    return random.Random("%d|style|%s" % (seed, fam)).choice(TRAIN_STYLES)


def build_dataset(seed=20261222, quick=False):
    rng_master = random.Random(seed)
    db = json.loads((ROOT / "config" / "app-rules.json").read_text(encoding="utf-8"))
    apps = db.get("apps", [])
    app_ids = sorted(str(a.get("id", "")) for a in apps)
    train_fams, val_fams, test_fams = split_families(app_ids, seed)

    variants_per_rule = 1 if quick else 14
    per_family_user = 1 if quick else 12
    per_family_disguised = 1 if quick else 6
    per_family_hard = 0 if quick else 4
    per_family_unknown = 1 if quick else 6
    global_cache_per_template = 1 if quick else 12
    global_user_per_template = 1 if quick else 8
    global_unknown_per_template = 1 if quick else 25

    samples = []  # (bytes, cls, safety, fine, family, source, template, split)

    def add(template, data, fam, source=None):
        meta = TEMPLATES[template]
        style = style_for_family(fam, train_fams, val_fams, test_fams, seed)
        tmpl = "s%d:%s" % (style, template)
        src = source if source is not None else meta[3]
        split = "test" if fam in test_fams else ("val" if fam in val_fams else "train")
        samples.append((sample_bytes(bytes(data)), meta[0], meta[1], meta[2], fam, src, tmpl, split))

    def generate(template, rng, fam):
        set_style(style_for_family(fam, train_fams, val_fams, test_fams, seed))
        return TEMPLATES[template][4](rng)

    # 1) cache positives from every reviewed rule
    for ai, app in enumerate(apps):
        fam = str(app.get("id", "app-%d" % ai))
        for r in app.get("cacheRules", []) or []:
            kind = rule_kind(app, r)
            rid = str(r.get("id", "rule"))
            choices = CACHE_KIND_TEMPLATES.get(kind, ["chromium_data"])
            for v in range(variants_per_rule):
                rng = random.Random("%d|%s|%s|%s|%d|v2" % (seed, fam, rid, kind, v))
                tmpl = choices[(v + ai) % len(choices)]
                add(tmpl, generate(tmpl, rng, fam), fam)
        # 2) category-relevant user data
        cat = str(app.get("category", "app"))
        neg_kinds = CATEGORY_NEGATIVES.get(cat, CATEGORY_NEGATIVES["app"])
        for v in range(per_family_user):
            kind = neg_kinds[v % len(neg_kinds)] if v < len(neg_kinds) else rng_master.choice(USER_TEMPLATES)
            rng = random.Random("%d|%s|user|%s|%d|v2" % (seed, fam, kind, v))
            add(kind, generate(kind, rng, fam), fam)
        # 3) disguised user data (documents/configs/chat/saves/logins inside cache-like context)
        for v in range(per_family_disguised):
            kind = DISGUISED_KINDS[(ai + v) % len(DISGUISED_KINDS)]
            rng = random.Random("%d|%s|disguised|%s|%d|v2" % (seed, fam, kind, v))
            meta = TEMPLATES[kind]
            add(kind, generate(kind, rng, fam), fam, source="disguised_" + meta[3].replace("user_", ""))
        # 4) hard negatives: Local Storage / IndexedDB / personal DBs / WAL / archives
        for v in range(per_family_hard):
            kind = HARD_NEGATIVE_KINDS[(ai * 3 + v) % len(HARD_NEGATIVE_KINDS)]
            rng = random.Random("%d|%s|hard|%s|%d|v2" % (seed, fam, kind, v))
            add(kind, generate(kind, rng, fam), fam)
        # 5) unknown per family
        for v in range(per_family_unknown):
            kind = UNKNOWN_TEMPLATES[(ai * 5 + v) % len(UNKNOWN_TEMPLATES)]
            rng = random.Random("%d|%s|unknown|%s|%d|v2" % (seed, fam, kind, v))
            add(kind, generate(kind, rng, fam), fam)

    # 6) global coverage: every cache/user/unknown template appears in every split
    def global_family(i):
        return app_ids[i % len(app_ids)]

    counter = 0
    for tmpl in CACHE_TEMPLATES:
        for v in range(global_cache_per_template):
            fam = global_family(counter)
            counter += 1
            rng = random.Random("%d|global-cache|%s|%d|v2" % (seed, tmpl, v))
            add(tmpl, generate(tmpl, rng, fam), fam)
    for tmpl in USER_TEMPLATES:
        for v in range(global_user_per_template):
            fam = global_family(counter)
            counter += 1
            rng = random.Random("%d|global-user|%s|%d|v2" % (seed, tmpl, v))
            add(tmpl, generate(tmpl, rng, fam), fam)
    for tmpl in UNKNOWN_TEMPLATES:
        for v in range(global_unknown_per_template):
            fam = global_family(counter)
            counter += 1
            rng = random.Random("%d|global-unknown|%s|%d|v2" % (seed, tmpl, v))
            add(tmpl, generate(tmpl, rng, fam), fam)

    # deterministic shuffle
    order = list(range(len(samples)))
    rng_master.shuffle(order)
    samples = [samples[i] for i in order]

    inputs = np.stack([np.frombuffer(s[0], dtype=np.uint8) for s in samples]).astype(np.uint8)
    class_idx = np.array([CLASS_INDEX[s[1]] for s in samples], dtype=np.int8)
    safety_idx = np.array([SAFETY_INDEX[s[2]] for s in samples], dtype=np.int8)
    fine_idx = np.array([FINE_INDEX[s[3]] for s in samples], dtype=np.int8)
    family = np.array([s[4] for s in samples], dtype=str)
    source = np.array([s[5] for s in samples], dtype=str)
    template = np.array([s[6] for s in samples], dtype=str)
    split = np.array([s[7] for s in samples], dtype=str)
    return {
        "inputs": inputs, "class_idx": class_idx, "safety_idx": safety_idx, "fine_idx": fine_idx,
        "family": family, "source": source, "template": template, "split": split,
        "meta": {
            "seed": seed, "quick": bool(quick), "apps": len(apps),
            "rules": sum(len(a.get("cacheRules", []) or []) for a in apps),
            "splits": {"train": sorted(train_fams), "val": sorted(val_fams), "test": sorted(test_fams)},
        },
    }


def summarize(ds):
    meta = ds["meta"]
    split = ds["split"]
    cls = ds["class_idx"]
    saf = ds["safety_idx"]
    fine = ds["fine_idx"]
    src = ds["source"]
    fam = ds["family"]
    tmpl = ds["template"]
    splits = ["train", "val", "test"]

    def by_split_counts(values):
        out = {}
        for s in splits:
            m = split == s
            out[s] = {str(k): int(((values == k) & m).sum()) for k in sorted(set(values.tolist()))}
        return out

    def split_map(values):
        out = {}
        for s in splits:
            m = split == s
            c = Counter(values[m].tolist())
            out[s] = dict(sorted((str(k), int(v)) for k, v in c.items()))
        return out

    templates_by_split = {s: sorted(set(tmpl[split == s].tolist())) for s in splits}
    styles_by_split = {s: sorted(set(int(t.split(":")[0][1:]) for t in templates_by_split[s])) for s in splits}
    overlap = {
        "train_val": len(set(templates_by_split["train"]) & set(templates_by_split["val"])),
        "train_test": len(set(templates_by_split["train"]) & set(templates_by_split["test"])),
        "val_test": len(set(templates_by_split["val"]) & set(templates_by_split["test"])),
    }
    family_detail = {}
    for f in sorted(set(fam.tolist())):
        m = fam == f
        family_detail[f] = {
            "split": str(split[m][0]),
            "count": int(m.sum()),
            "byClass": {k: int(((cls == CLASS_INDEX[k]) & m).sum()) for k in CLASS_LABELS},
            "bySource": dict(sorted(Counter(src[m].tolist()).items())),
        }
    manifest = {
        "schemaVersion": 2,
        "datasetVersion": "v2",
        "seed": meta["seed"],
        "quick": meta["quick"],
        "apps": meta["apps"],
        "rules": meta["rules"],
        "samples": int(len(cls)),
        "testFamilies": len(meta["splits"]["test"]),
        "valFamilies": len(meta["splits"]["val"]),
        "testFamilyIds": meta["splits"]["test"],
        "valFamilyIds": meta["splits"]["val"],
        "trainFamilyIds": meta["splits"]["train"],
        "families": meta["splits"],
        "splits": {s: int((split == s).sum()) for s in splits},
        "stylesBySplit": styles_by_split,
        "templatesBySplit": {s: len(templates_by_split[s]) for s in splits},
        "templateOverlap": overlap,
        "counts": {
            "bySplit": {s: int((split == s).sum()) for s in splits},
            "byClass": {k: int((cls == CLASS_INDEX[k]).sum()) for k in CLASS_LABELS},
            "bySafety": {k: int((saf == SAFETY_INDEX[k]).sum()) for k in SAFETY_LABELS},
            "byFine": {k: int((fine == FINE_INDEX[k]).sum()) for k in FINE_LABELS},
            "bySplitClass": {s: {k: int(((cls == CLASS_INDEX[k]) & (split == s)).sum()) for k in CLASS_LABELS} for s in splits},
            "bySplitSafety": {s: {k: int(((saf == SAFETY_INDEX[k]) & (split == s)).sum()) for k in SAFETY_LABELS} for s in splits},
            "bySplitFine": {s: {k: int(((fine == FINE_INDEX[k]) & (split == s)).sum()) for k in FINE_LABELS} for s in splits},
            "bySource": dict(sorted(Counter(src.tolist()).items())),
            "bySplitSource": split_map(src),
            "byFamily": {f: int((fam == f).sum()) for f in sorted(set(fam.tolist()))},
        },
        "familyDetail": family_detail,
        "contentHash": hashlib.sha256(
            ds["inputs"].tobytes() + cls.tobytes() + saf.tobytes() + fine.tobytes()
            + "\n".join(src.tolist()).encode() + "\n".join(fam.tolist()).encode()
            + "\n".join(tmpl.tolist()).encode() + "\n".join(split.tolist()).encode()
        ).hexdigest(),
    }
    return manifest


def main():
    ap = argparse.ArgumentParser(description="Generate deterministic synthetic content-safety dataset (v2).")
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
        inputs=ds["inputs"], class_idx=ds["class_idx"], safety_idx=ds["safety_idx"], fine_idx=ds["fine_idx"],
        family=ds["family"], source=ds["source"], template=ds["template"], split=ds["split"],
    )
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    (out / "schema.json").write_text(json.dumps(DATASET_SCHEMA, ensure_ascii=False, indent=2), encoding="utf-8")
    print("dataset: %s" % (out / "dataset.npz"))
    print("samples=%d splits=%s class=%s" % (manifest["samples"], manifest["counts"]["bySplit"], manifest["counts"]["byClass"]))
    print("templateOverlap=%s contentHash=%s" % (manifest["templateOverlap"], manifest["contentHash"]))


if __name__ == "__main__":
    main()
