"""Shared constants/helpers for the experimental KB content CNN pipeline.

Pure local/offline; only numpy is required. No network, no external services.
The sampling layout here MUST match build/ContentCnn.cs byte-for-byte:
  - total sample: 4096 bytes -> 64x64 byte image
  - files <= 4096 bytes: whole file, zero padded to 4096
  - larger files: 4 blocks of 1024 bytes at offsets 0, 1/3, 2/3 and (size - 1024)
Input normalization: float32(byte)/255.0 - 0.5
"""
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SAMPLE_BYTES = 4096
BLOCK_BYTES = 1024
IMAGE_W = 64
IMAGE_H = 64

# Orders are aligned on purpose: cache_artifact=clean=0, unknown=review=1, user_data=block=2.
CLASS_LABELS = ["cache_artifact", "unknown", "user_data"]
SAFETY_LABELS = ["clean", "review", "block"]
CLASS_INDEX = {name: i for i, name in enumerate(CLASS_LABELS)}
SAFETY_INDEX = {name: i for i, name in enumerate(SAFETY_LABELS)}

# Decision thresholds (also written into the model JSON; C# reads them there).
THRESHOLDS = {"clean": 0.70, "block": 0.70}
MODEL_SCHEMA_VERSION = 1
MODEL_ARCH = "ds-conv-v1"
INPUT_BYTES = SAMPLE_BYTES
INPUT_W = IMAGE_W
INPUT_H = IMAGE_H

DATASET_SCHEMA = {
    "schemaVersion": 1,
    "description": "Synthetic content-safety dataset for the experimental CacheSluice KB CNN. No real user data is included.",
    "sampling": {
        "sampleBytes": SAMPLE_BYTES,
        "blockBytes": BLOCK_BYTES,
        "layout": "files <= 4096 bytes are read whole and zero padded; larger files contribute 4 blocks of 1024 bytes at offsets 0, (size-1024)//3, (2*(size-1024))//3, size-1024",
        "notReadFullFile": True,
    },
    "inputShape": [1, IMAGE_H, IMAGE_W],
    "normalization": "byte/255.0 - 0.5",
    "labels": {
        "contentClass": CLASS_LABELS,
        "safety": SAFETY_LABELS,
        "definition": "aligned index order: cache_artifact=clean=0, unknown=review=1, user_data=block=2; cache_artifact=regenerable cache/log/dump/package-cache content; user_data=cookies/logins/chat/saves/documents/configs/source; unknown=random/empty/other binary",
    },
    "fields": ["inputs(uint8 N,4096)", "class_idx(int8)", "safety_idx(int8)", "family", "source", "split"],
    "splits": "grouped by app family (every 4th family held out as test); source breakdown is reported in the evaluation",
    "license_note": "synthetic fixtures only; generated deterministically from config/app-rules.json + built-in templates",
}


def sample_bytes(data: bytes) -> bytes:
    """Return the fixed 4096-byte model input for a file's bytes."""
    n = len(data)
    if n <= SAMPLE_BYTES:
        return data + b"\x00" * (SAMPLE_BYTES - n)
    parts = [data[0:BLOCK_BYTES]]
    span = n - BLOCK_BYTES
    offs = [span // 3, (2 * span) // 3, n - BLOCK_BYTES]
    for off in offs:
        parts.append(data[off:off + BLOCK_BYTES])
    return b"".join(parts)


def sample_file(path) -> bytes:
    """Read at most 4096 bytes from a file (random access, never the whole file)."""
    with open(path, "rb") as f:
        f.seek(0, 2)
        size = f.tell()
        if size <= SAMPLE_BYTES:
            f.seek(0)
            data = f.read(size)
            return data + b"\x00" * (SAMPLE_BYTES - len(data))
        parts = []
        f.seek(0)
        parts.append(f.read(BLOCK_BYTES))
        span = size - BLOCK_BYTES
        for off in (span // 3, (2 * span) // 3, size - BLOCK_BYTES):
            f.seek(off)
            parts.append(f.read(BLOCK_BYTES))
        return b"".join(parts)


def bytes_to_input(sample: bytes):
    import numpy as np
    arr = np.frombuffer(sample, dtype=np.uint8).astype(np.float32) / 255.0 - 0.5
    return arr.reshape(1, IMAGE_H, IMAGE_W)


def _entropy(sample: bytes) -> float:
    if not sample:
        return 0.0
    counts = [0] * 256
    for b in sample:
        counts[b] += 1
    n = float(len(sample))
    h = 0.0
    for c in counts:
        if c:
            p = c / n
            h -= p * math.log2(p)
    return h / 8.0


def baseline_features(sample: bytes):
    """Hand-crafted format/entropy/rule features for the teacher baseline.

    Uses only the 4096-byte sample. Returns a fixed-length float list.
    """
    s = bytes(sample)
    n = len(s) or 1
    low = s.lower()
    printable = sum(1 for b in s if 32 <= b <= 126 or b in (9, 10, 13)) / n
    nul = s.count(0) / n
    high = sum(1 for b in s if b >= 128) / n
    alpha = sum(1 for b in s if (65 <= b <= 90 or 97 <= b <= 122)) / n
    digit = sum(1 for b in s if 48 <= b <= 57) / n
    spaces = s.count(32) / n
    newline = s.count(10) / n
    ent = _entropy(s)
    feats = [
        ent, printable, nul, high, alpha, digit, spaces, newline,
        float(len(s)),
    ]
    magics = {
        "sqlite": s.startswith(b"SQLite format 3\x00"),
        "zip": s.startswith(b"PK\x03\x04") or s.startswith(b"PK\x05\x06"),
        "pdf": s.startswith(b"%PDF-"),
        "png": s.startswith(b"\x89PNG\r\n\x1a\n"),
        "jpg": s.startswith(b"\xff\xd8\xff"),
        "gzip": s.startswith(b"\x1f\x8b"),
        "mdmp": s.startswith(b"MDMP"),
        "mz": s.startswith(b"MZ"),
        "elf": s.startswith(b"\x7fELF"),
        "ar": s.startswith(b"!<arch>\n"),
        "dxbc": b"DXBC" in s[:64],
        "chromium_index": s.startswith(b"\xc3\xca\x03\xc1"),
        "chromium_simple": s.startswith(b"\x30\x5c\x72\xa7\x1b\x6d\xfb\xfc"),
        "v8": s.startswith(b"V8CC") or b"V8 code cache" in s[:256],
        "xml": s.lstrip()[:5].lower() == b"<?xml",
        "html": b"<!doctype html" in low[:256] or b"<html" in low[:256],
        "json": s.lstrip()[:1] in (b"{", b"[") and printable > 0.85,
    }
    feats.extend(1.0 if magics[k] else 0.0 for k in sorted(magics))
    keywords = [
        "create table", "cookies", "logins", "password", "history", "urls",
        "bookmarks", "local storage", "localstorage", "indexeddb", "message",
        "chat", "save", "settings", "config", "[settings]", "word/document",
        "xl/workbook", "ppt/", "[content_types]", "nuspec", "dist-info",
        "make-fetch-happen", "cache_entries", "cache_v1", "integrity", "sha512",
        "shader", "leveldb", "cache://", "http/1.1 200", "content-type",
        "def ", "class ", "function ", "import ", "namespace ", "using ",
        "select ", "utf-8", "user", "scratch", "notes", "mdmp", "dxbc",
        "kernel32", "ntdll", "minidump", "xmlns", "sheet", "slide",
    ]
    for kw in keywords:
        feats.append(1.0 if kw.encode("utf-8") in low else 0.0)
    # coarse byte-value histogram (16 bins)
    hist = [0] * 16
    for b in s:
        hist[b >> 4] += 1
    feats.extend(v / n for v in hist)
    return [float(x) for x in feats]
