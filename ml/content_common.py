"""Shared constants/helpers for the experimental KB content pipeline (v3).

Pure local/offline; only numpy is required. No network, no external services.
The sampling layout here MUST match build/ContentCnn.cs byte-for-byte:
  - total sample: 4096 bytes -> 4 segments of 1024 bytes (header, mid1, mid2, tail)
  - files <= 4096 bytes: whole file, zero padded to 4096
  - larger files: 4 blocks of 1024 bytes at offsets 0, 1/3, 2/3 and (size - 1024)
Input normalization: float32(byte)/255.0 - 0.5 (CNN uses byte embedding).

Model v3 (`byte-seg-conv1d-v3`) has NO separate safety head. It predicts a
fine-grained content head (22 types) aggregated to three coarse classes
(cache_artifact / unknown / user_data); deletion-safety clean/review/block is
derived from the calibrated coarse probabilities plus confidence/entropy and
cost-sensitive thresholds fitted on an independent calibration split.
"""
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SAMPLE_BYTES = 4096
SEGMENTS = 4
SEGMENT_BYTES = 1024
IMAGE_W = 64
IMAGE_H = 64

# Coarse content labels (kept aligned with the public field meanings).
CLASS_LABELS = ["cache_artifact", "unknown", "user_data"]
# Safety recommendations are derived from coarse probabilities (no safety head).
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

# Default decision thresholds (tuned on the independent calibration split and
# written into the exported model JSON; C# reads them from there).
# Derived safety rule (mirrored in build/ContentCnn.cs):
#   block if p_coarse[user_data] >= thresholds.block
#   clean if not block and p_coarse[cache_artifact] >= thresholds.clean
#           and max(p_coarse) >= thresholds.conf and normalized_entropy(p_coarse) <= thresholds.entropy
#   else review
THRESHOLDS = {"clean": 0.80, "block": 0.50, "conf": 0.80, "entropy": 0.70}
TEMPERATURES = {"fine": 1.0}
MODEL_SCHEMA_VERSION = 3
MODEL_ARCH = "byte-seg-conv1d-v3"
MODEL_TYPE = "kb-byte-seg-cnn1d"
MODEL_VERSION = "cache-cnn-2026.12.24-v3.1"
INPUT_BYTES = SAMPLE_BYTES
INPUT_W = IMAGE_W
INPUT_H = IMAGE_H

# Content-only handcrafted feature branch (v3). Only the 4096-byte sample is
# used: no path, filename, metadata or original file size. Feature 8 is the
# trailing-zero-padded fraction (the old constant 4096 length feature was
# removed). Exact order/semantics mirrored in build/ContentCnn.cs and hashed.
FEATURE_KIND = "handcrafted-content-v3"
FEATURE_KIND_STRUCTURED = "handcrafted-content-v3-structured"
KEYWORD_START = 9 + 28
KEYWORD_END = KEYWORD_START + 63
STRUCTURED_DIM = 9 + 28 + 16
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

DATASET_SCHEMA = {
    "schemaVersion": 3,
    "description": "Synthetic content-safety dataset (v3) for the experimental CacheSluice KB model. No real user data is included.",
    "sampling": {
        "sampleBytes": SAMPLE_BYTES,
        "segments": SEGMENTS,
        "segmentBytes": SEGMENT_BYTES,
        "layout": "files <= 4096 bytes are read whole and zero padded; larger files contribute 4 blocks of 1024 bytes at offsets 0, (size-1024)//3, (2*(size-1024))//3, size-1024",
        "notReadFullFile": True,
    },
    "input": "4096 bytes -> byte embedding(256->12) + segment embedding(4->4); 1D depthwise-separable CNN, no safety head",
    "labels": {
        "contentClass": CLASS_LABELS,
        "safetyDerived": SAFETY_LABELS,
        "fine": FINE_LABELS,
        "fineToClass": FINE_TO_CLASS,
        "definition": "coarse: cache_artifact=0, unknown=1, user_data=2; safety is derived from calibrated coarse probabilities and thresholds (block if p_user>=block; clean if p_cache>=clean and conf>=conf and entropy<=entropy; else review); no independent safety head/training label",
    },
    "fields": ["inputs(uint8 N,4096)", "class_idx(int8)", "fine_idx(int8)", "family", "source", "template", "split", "style", "orig_len"],
    "splits": "train/val/calib/test are disjoint by ORIGINAL template (raw format type) and by app family; each split uses multiple value styles; test is locked and evaluated once by the final run",
    "license_note": "synthetic fixtures only; generated deterministically from config/app-rules.json + built-in templates",
}


def sample_bytes(data: bytes) -> bytes:
    """Return the fixed 4096-byte model input for a file's bytes."""
    n = len(data)
    if n <= SAMPLE_BYTES:
        return data + b"\x00" * (SAMPLE_BYTES - n)
    parts = [data[0:SEGMENT_BYTES]]
    span = n - SEGMENT_BYTES
    offs = [span // 3, (2 * span) // 3, n - SEGMENT_BYTES]
    for off in offs:
        parts.append(data[off:off + SEGMENT_BYTES])
    return b"".join(parts)


def sample_file(path):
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
        parts.append(f.read(SEGMENT_BYTES))
        span = size - SEGMENT_BYTES
        for off in (span // 3, (2 * span) // 3, size - SEGMENT_BYTES):
            f.seek(off)
            parts.append(f.read(SEGMENT_BYTES))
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


def trailing_zero_fraction(sample: bytes) -> float:
    n = len(sample)
    if n == 0:
        return 0.0
    i = n
    while i > 0 and sample[i - 1] == 0:
        i -= 1
    return (n - i) / float(n)


def structured_features(sample: bytes):
    """Content-only structure/entropy/magic/byte-histogram features (53 dims).

    Ablation variant: removes all 63 keyword indicators so cached JS/HTTP text
    containing password/user/login/CREATE TABLE cannot be shortcut-classified
    as user data from vocabulary alone. C# mirrors this when this feature
    contract is selected.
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
        trailing_zero_fraction(s),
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
    # Only the 9 scalars + 28 magics + 16 histogram (no keyword block)
    feats = feats[:9]
    feats.extend(1.0 if magics[k] else 0.0 for k in MAGIC_NAMES)
    hist = [0] * 16
    for b in s:
        hist[b >> 4] += 1
    feats.extend(v / n for v in hist)
    assert len(feats) == STRUCTURED_DIM
    return feats


def baseline_features(sample: bytes):
    """Hand-crafted format/entropy/rule features (content-only, 116 dims).

    Uses only the 4096-byte sample. Returns a fixed-length float list.
    Feature 8 is the trailing zero-padding fraction (replaces the old constant
    sample-length feature, which was always 4096). C# mirrors this exactly.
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
        trailing_zero_fraction(s),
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
# v3 decision rule (shared by export, evaluation and the C# implementation)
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
    return np.clip(ent / math.log(len(CLASS_LABELS)), 0.0, 1.0)


def decide_from_probs(p_fine, thresholds):
    """Vectorised v3 decision rule (no safety head). Mirrors build/ContentCnn.cs.

    p_fine: (N, len(FINE_LABELS)) calibrated fine-content probabilities.
    Safety is derived from the coarse probabilities:
      block if p_coarse[user_data] >= thresholds.block
      clean if not block and p_coarse[cache_artifact] >= thresholds.clean
              and max(p_coarse) >= thresholds.conf and entropy(p_coarse) <= thresholds.entropy
      else review
    Returns cls, safety, coarse_probs, p_cache, p_unknown, p_user,
    clean_score (p_cache), decision conf, entropy, safety_probs
    ([p_cache, p_unknown, p_user], i.e. clean/review/block).
    """
    import numpy as np
    th_clean = float(thresholds["clean"])
    th_block = float(thresholds["block"])
    th_conf = float(thresholds["conf"])
    th_ent = float(thresholds["entropy"])
    pc = aggregate_fine_np(p_fine)
    pcache = pc[:, CLASS_INDEX["cache_artifact"]]
    puser = pc[:, CLASS_INDEX["user_data"]]
    punknown = pc[:, CLASS_INDEX["unknown"]]
    conf = pc.max(axis=1)
    ent = normalized_entropy_np(pc)
    is_block = puser >= th_block
    can_clean = (~is_block) & (pcache >= th_clean) & (conf >= th_conf) & (ent <= th_ent)
    safety = np.where(is_block, SAFETY_INDEX["block"],
                      np.where(can_clean, SAFETY_INDEX["clean"], SAFETY_INDEX["review"])).astype(np.int64)
    cls = pc.argmax(axis=1).astype(np.int64)
    safety_probs = np.stack([pcache, punknown, puser], axis=1)
    return {
        "cls": cls, "safety": safety, "pclean": pcache, "pblock": puser,
        "pcache": pcache, "puser": puser, "punknown": punknown,
        "clean_score": pcache, "conf": conf, "entropy": ent,
        "coarse_probs": pc, "safety_probs": safety_probs,
    }
