"""Shared constants/helpers for the experimental KB content CNN pipeline (v2).

Pure local/offline; only numpy is required. No network, no external services.
The sampling layout here MUST match build/ContentCnn.cs byte-for-byte:
  - total sample: 4096 bytes -> 64x64 byte image
  - files <= 4096 bytes: whole file, zero padded to 4096
  - larger files: 4 blocks of 1024 bytes at offsets 0, 1/3, 2/3 and (size - 1024)
Input normalization: float32(byte)/255.0 - 0.5

Model v2 (`res-se-mbconv-v2`) has two independent heads:
  - a fine-grained content head (22 content types) aggregated to the coarse
    cache_artifact / unknown / user_data classes by `FINE_TO_CLASS`;
  - a deletion-safety head (clean / review / block).
The safety decision uses calibrated probabilities (temperature scaling fitted on
the validation split) and cost-sensitive thresholds fitted on the validation
split; the rule is mirrored exactly in build/ContentCnn.cs and in
`decide_from_probs` below.
"""
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SAMPLE_BYTES = 4096
BLOCK_BYTES = 1024
IMAGE_W = 64
IMAGE_H = 64

# Coarse labels (kept aligned with the v1 public field meanings).
CLASS_LABELS = ["cache_artifact", "unknown", "user_data"]
SAFETY_LABELS = ["clean", "review", "block"]
CLASS_INDEX = {name: i for i, name in enumerate(CLASS_LABELS)}
SAFETY_INDEX = {name: i for i, name in enumerate(SAFETY_LABELS)}

# Fine-grained content head labels. 0-9 -> cache_artifact, 10-18 -> user_data,
# 19-21 -> unknown.
FINE_LABELS = [
    "cache_chromium_index",
    "cache_chromium_data",
    "cache_leveldb",
    "cache_sqlite",
    "cache_shader",
    "cache_dump",
    "cache_package",
    "cache_font",
    "cache_text",
    "cache_other",
    "user_browser_db",
    "user_chat_db",
    "user_personal_db",
    "user_local_storage",
    "user_config",
    "user_documents",
    "user_media",
    "user_save",
    "user_text",
    "unknown_random",
    "unknown_binary",
    "unknown_text",
]
FINE_TO_CLASS = [0] * 10 + [2] * 9 + [1] * 3
FINE_INDEX = {name: i for i, name in enumerate(FINE_LABELS)}
assert len(FINE_LABELS) == len(FINE_TO_CLASS)

# Default decision thresholds (tuned on the validation split by the trainer and
# written into the exported model JSON; C# reads them from there).
THRESHOLDS = {"clean": 0.85, "block": 0.55, "user": 0.80, "conf": 0.60, "entropy": 0.85}
TEMPERATURES = {"safety": 1.0, "fine": 1.0}

# Content-only handcrafted feature branch (v2 hybrid). Only the 4096-byte
# content sample is used: no path, filename, size-from-metadata or any other
# file metadata. The exact order and semantics are mirrored byte-for-byte in
# build/ContentCnn.cs and covered by the model hash.
FEATURE_KIND = "handcrafted-content-v1"
MAGIC_NAMES = sorted([
    "sqlite", "sqlite_wal", "zip", "pdf", "png", "jpg", "gzip", "mdmp", "mz",
    "elf", "macho", "wasm", "ar", "dxbc", "dxil", "woff2", "woff", "ttf", "otf",
    "chromium_index", "chromium_simple", "leveldb_table", "v8", "xml", "html",
    "json", "7z", "rar",
])
FEATURE_KEYWORDS = [
    "create table", "cookies", "logins", "password", "history", "urls",
    "bookmarks", "local storage", "localstorage", "indexeddb", "message",
    "chat", "save", "settings", "config", "[settings]", "word/document",
    "xl/workbook", "ppt/", "[content_types]", "nuspec", "dist-info",
    "make-fetch-happen", "cache_entries", "cache_v1", "integrity", "sha512",
    "shader", "leveldb", "cache://", "http/1.1 200", "content-type",
    "def ", "class ", "function ", "import ", "namespace ", "using ",
    "select ", "utf-8", "user", "scratch", "notes", "mdmp", "dxbc",
    "kernel32", "ntdll", "minidump", "xmlns", "sheet", "slide",
    "font", "woff", "glyf", "package", "node_modules", "composer",
    "go object", "dxil", "glsl", "nv_cache", "amdcache", "d3dscache",
]
FEATURE_DIM = 9 + len(MAGIC_NAMES) + len(FEATURE_KEYWORDS) + 16
MODEL_SCHEMA_VERSION = 2
MODEL_ARCH = "res-se-mbconv-v2"
MODEL_TYPE = "kb-res-se-mbconv-cnn"
MODEL_VERSION = "cache-cnn-2026.12.24-v2"
INPUT_BYTES = SAMPLE_BYTES
INPUT_W = IMAGE_W
INPUT_H = IMAGE_H

DATASET_SCHEMA = {
    "schemaVersion": 2,
    "description": "Synthetic content-safety dataset (v2) for the experimental CacheSluice KB CNN. No real user data is included.",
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
        "fine": FINE_LABELS,
        "fineToClass": FINE_TO_CLASS,
        "definition": "coarse: cache_artifact=clean=0, unknown=review=1, user_data=block=2; fine: indices 0-9 cache, 10-18 user, 19-21 unknown (see fineToClass)",
    },
    "fields": ["inputs(uint8 N,4096)", "class_idx(int8)", "safety_idx(int8)", "fine_idx(int8)",
               "family", "source", "template", "split"],
    "splits": "train/val/test app families are disjoint; validation and test families use template styles (value vocabulary/format variants) that never appear in training; the locked test split is evaluated only by the final run",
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
    """Hand-crafted format/entropy/rule features for the same-split baseline.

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
        "sqlite_wal": s[:4] in (b"\x37\x7f\x06\x82", b"\x37\x7f\x06\x83"),
        "zip": s.startswith(b"PK\x03\x04") or s.startswith(b"PK\x05\x06"),
        "pdf": s.startswith(b"%PDF-"),
        "png": s.startswith(b"\x89PNG\r\n\x1a\n"),
        "jpg": s.startswith(b"\xff\xd8\xff"),
        "gzip": s.startswith(b"\x1f\x8b"),
        "mdmp": s.startswith(b"MDMP"),
        "mz": s.startswith(b"MZ"),
        "elf": s.startswith(b"\x7fELF"),
        "macho": s[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce"),
        "wasm": s.startswith(b"\x00asm"),
        "ar": s.startswith(b"!<arch>\n"),
        "dxbc": b"DXBC" in s[:64],
        "dxil": b"DXIL" in s[:128],
        "woff2": s.startswith(b"wOF2"),
        "woff": s.startswith(b"wOFF"),
        "ttf": s.startswith(b"\x00\x01\x00\x00"),
        "otf": s.startswith(b"OTTO"),
        "chromium_index": s.startswith(b"\xc3\xca\x03\xc1"),
        "chromium_simple": s.startswith(b"\x30\x5c\x72\xa7\x1b\x6d\xfb\xfc"),
        "leveldb_table": b"\x57\xfb\x80\x8b\x24\x75\x47\xdb" in s[-64:],
        "v8": s.startswith(b"V8CC") or b"V8 code cache" in s[:256],
        "xml": s.lstrip()[:5].lower() == b"<?xml",
        "html": b"<!doctype html" in low[:256] or b"<html" in low[:256],
        "json": s.lstrip()[:1] in (b"{", b"[") and printable > 0.85,
        "7z": s.startswith(b"7z\xbc\xaf\x27\x1c"),
        "rar": s.startswith(b"Rar!"),
    }
    assert set(magics) == set(MAGIC_NAMES)
    feats.extend(1.0 if magics[k] else 0.0 for k in MAGIC_NAMES)
    low_txt = low
    for kw in FEATURE_KEYWORDS:
        feats.append(1.0 if kw.lower().encode("utf-8") in low_txt else 0.0)
    # coarse byte-value histogram (16 bins)
    hist = [0] * 16
    for b in s:
        hist[b >> 4] += 1
    feats.extend(v / n for v in hist)
    return [float(x) for x in feats]


# ---------------------------------------------------------------------------
# v2 decision rule (shared by export, evaluation and the C# implementation)
# ---------------------------------------------------------------------------
def softmax_np(z, axis=-1):
    import numpy as np
    z = np.asarray(z, dtype=np.float64)
    z = z - z.max(axis=axis, keepdims=True)
    e = np.exp(z)
    return e / e.sum(axis=axis, keepdims=True)


def aggregate_fine_np(p_fine):
    import numpy as np
    p_fine = np.asarray(p_fine, dtype=np.float64)
    out = np.zeros((p_fine.shape[0], len(CLASS_LABELS)), dtype=np.float64)
    for j, c in enumerate(FINE_TO_CLASS):
        out[:, c] += p_fine[:, j]
    return out


def normalized_entropy_np(p):
    import numpy as np
    p = np.asarray(p, dtype=np.float64)
    ent = -(p * np.log(np.clip(p, 1e-12, 1.0))).sum(axis=1)
    return np.clip(ent / math.log(len(SAFETY_LABELS)), 0.0, 1.0)


def decide_from_probs(p_fine, p_safety, thresholds):
    """Vectorised v2 decision rule. Mirrors build/ContentCnn.cs exactly.

    p_fine: (N, len(FINE_LABELS)) calibrated fine-content probabilities.
    p_safety: (N, 3) calibrated safety probabilities (clean/review/block).
    Returns dict with cls (coarse content argmax), safety, pclean, pblock,
    p_user, p_cache, clean_score, conf, entropy.
    """
    import numpy as np
    th_clean = float(thresholds["clean"])
    th_block = float(thresholds["block"])
    th_user = float(thresholds["user"])
    th_conf = float(thresholds["conf"])
    th_ent = float(thresholds["entropy"])
    pc = aggregate_fine_np(p_fine)
    ps = np.asarray(p_safety, dtype=np.float64)
    pclean = ps[:, SAFETY_INDEX["clean"]]
    pblock = ps[:, SAFETY_INDEX["block"]]
    puser = pc[:, CLASS_INDEX["user_data"]]
    pcache = pc[:, CLASS_INDEX["cache_artifact"]]
    conf = ps.max(axis=1)
    ent = normalized_entropy_np(ps)
    is_block = (pblock >= th_block) | (puser >= th_user)
    can_clean = (pclean >= th_clean) & (pcache >= th_clean) & (conf >= th_conf) & (ent <= th_ent) & (~is_block)
    safety = np.where(is_block, SAFETY_INDEX["block"],
                      np.where(can_clean, SAFETY_INDEX["clean"], SAFETY_INDEX["review"])).astype(np.int64)
    cls = pc.argmax(axis=1).astype(np.int64)
    clean_score = np.minimum(pclean, pcache)
    review_conf = np.clip(1.0 - np.maximum(pblock, pclean), 0.0, 1.0)
    safety_conf = np.where(is_block, pblock, np.where(can_clean, clean_score, review_conf))
    return {
        "cls": cls, "safety": safety, "pclean": pclean.astype(np.float64),
        "pblock": pblock.astype(np.float64), "puser": puser.astype(np.float64),
        "pcache": pcache.astype(np.float64), "clean_score": clean_score.astype(np.float64),
        "conf": safety_conf.astype(np.float64), "entropy": ent.astype(np.float64),
        "coarse_probs": pc.astype(np.float64),
    }


def legacy_decision_from_probs(pc, ps, th_clean=0.70, th_block=0.70):
    """v1 decision rule (aligned 3-class heads, geometric mean), kept for the
    old-model comparison and legacy ablation."""
    import numpy as np
    g = np.sqrt(np.clip(pc, 1e-9, 1.0) * np.clip(ps, 1e-9, 1.0)).astype(np.float64)
    p_avg = g / g.sum(axis=1, keepdims=True)
    pclean = p_avg[:, 0]
    pblock = p_avg[:, 2]
    safety = np.where(pblock >= th_block, SAFETY_INDEX["block"],
                      np.where(pclean >= th_clean, SAFETY_INDEX["clean"], SAFETY_INDEX["review"])).astype(np.int64)
    conf = np.where(safety == SAFETY_INDEX["block"], pblock,
                    np.where(safety == SAFETY_INDEX["clean"], pclean,
                             np.clip(1.0 - np.maximum(pblock, pclean), 0.0, 1.0)))
    cls = np.asarray(pc, dtype=np.float64).argmax(axis=1).astype(np.int64)
    return {"cls": cls, "safety": safety, "pclean": pclean, "pblock": pblock,
            "clean_score": pclean, "conf": conf, "coarse_probs": np.asarray(pc, dtype=np.float64)}
