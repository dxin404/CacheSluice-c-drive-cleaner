#!/usr/bin/env python3
"""Deterministic synthetic content-safety dataset (v3, offline, synthetic only).

v3 changes vs the legacy v2 generator:
  - Raw-template (format type) holdout: every ORIGINAL template is assigned to
    exactly one of train / val / calib / test; no raw template appears in more
    than one split (rawTemplateOverlap = 0, computed WITHOUT style prefixes).
  - App families are also split disjoint across train/val/calib/test.
  - Every split uses multiple value styles (8 style profiles: train [0,1],
    validation [2,3], calibration [4,5], locked test [6,7]).
  - Adversarial / hard templates: cached JS/HTML/dictionary text containing
    password/user/login/CREATE TABLE; plain user notes without keywords; CJK
    user/unknown text; short user/cache files (<4KB zero padded); encrypted and
    compressed user backups; short random binary.
  - No safety head labels: only coarse content + fine content labels.
  - Manifest records raw template overlap, per-split styles/templates,
    environment versions (python/numpy/zlib/platform/generator sha256), a
    compression-independent logicalHash and the npz artifactHash.
  - Deterministic output; np.savez (uncompressed) is used for reproducible
    artifacts, but cross-environment stability is defined by logicalHash.

Usage: python ml/gen_content_dataset.py --out D:\\CacheSluiceCNNWork\\v3\\dataset [--seed N] [--quick]
"""
import argparse
import hashlib
import json
import platform
import random
import sys
import zlib
from collections import Counter
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_content_legacy as g  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUT = r"D:\CacheSluiceCNNWork\v3\dataset"
SPLITS = ["train", "val", "calib", "test"]
SPLIT_STYLES = {"train": [0, 1], "val": [2, 3], "calib": [4, 5], "test": [6, 7]}


def _derive_profile(base_idx, first, last, email, handle, company, doc_title, game, player):
    p = dict(g.STYLE_PROFILES[base_idx])
    p.update({"id": len(g.STYLE_PROFILES), "first": first, "last": last, "user": first + " " + last,
              "email": email, "handle": handle, "company": company, "doc_title": doc_title,
              "game": game, "player": player})
    return p


# Extend to 8 style profiles so every split can use two styles (test styles 6,7 are unseen in training).
if len(g.STYLE_PROFILES) < 8:
    g.STYLE_PROFILES.append(_derive_profile(0, "Lena", "Fischer", "lena@example.net", "lena", "Cedar Point Apps", "Release Notes Draft", "Frostvale", "Lena"))
    g.STYLE_PROFILES.append(_derive_profile(1, "Omar", "Haddad", "omar@example.com", "omar", "Lantern Bay Tools", "Sprint Planning Notes", "Sunspire", "Omar"))


# ---------------------------------------------------------------------------
# Adversarial / edge-case synthetic generators (content-only, no real data)
# ---------------------------------------------------------------------------
def gen_cache_http_auth(rng):
    p = g.prof()
    lines = ["HTTP/1.1 200 OK", "Content-Type: text/html; charset=utf-8", "Cache-Control: public, max-age=86400",
             "Server: %s" % p["server"], "",
             "<!doctype html><html><head><title>Sign in - %s</title></head><body>" % p["company"],
             "<form action=\"/api/login\" method=\"post\"><input name=\"user\" autocomplete=\"username\">",
             "<input name=\"password\" type=\"password\"><button>Sign in</button></form>",
             "<script>function login(user, password) { return fetch('/api/login', {method:'POST', body: JSON.stringify({user, password})}); }</script>",
             "CREATE TABLE sessions(id INTEGER PRIMARY KEY, user TEXT, token TEXT);",
             "/* cached response for login page; password reset and user menu templates */",
             "<p>%s account sign-in; forgot password; create account; user preferences</p>" % p["user"],
             "</body></html>"]
    return g.text_at_least("\n".join(lines) * 2, 4700)


def gen_cache_js_sensitive(rng):
    p = g.prof()
    lines = ["/*! cached vendor bundle %s */" % p["company"],
             "export function login(user, password) { if (!user || !password) throw new Error('missing credentials'); return fetch('/api/login'); }",
             "export const users = ['%s', 'guest']; export const notes = 'cached notes panel';" % p["email"],
             "// CREATE TABLE audit(user TEXT, notes TEXT, password TEXT); legacy login helper",
             "function saveSettings(user, password) { localStorage.setItem('user', user); }" if False else
             "function saveSettings(user, password) { return {user: user, password: password}; }",
             "import { createStore } from './vendor.%s.js'; class LoginForm extends HTMLElement { render() { return '<input name=password>'; } }" % p["files"][0],
             "const SQL = \"CREATE TABLE history(urls TEXT, user TEXT, notes TEXT)\"; // cache key = request URL"]
    return g.text_at_least("\n".join(lines) * 3, 4700)


def gen_cache_short_snippet(rng):
    p = g.prof()
    variants = [
        '{"user":"%s","password_policy":"cached","login":true,"notes":"static asset"}' % p["handle"],
        "/*! login form styles */ .user-login input[type=password]{border:1px solid #ccc}\n" + "a" * rng.randrange(80, 400),
        "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\ncached dictionary: password, user, login, notes, CREATE TABLE\n" + g.rb(rng, 120).hex(),
        "<html><body><form><input name='user'><input name='password' type='password'></form></body></html>",
    ]
    return variants[rng.randrange(len(variants))].encode("utf-8")[: rng.randrange(150, 1500)]


def gen_cache_dict_text(rng):
    p = g.prof()
    words = ["password", "user", "login", "notes", "cookies", "history", "cache", "settings", "config", "session", "token", "profile"]
    lines = ["# Cached documentation index - %s" % p["company"], "entry,definition,section,revision"]
    for i in range(180):
        w = rng.choice(words)
        lines.append("doc/%s/%04d,%s definition line for cached offline documentation,rev%d" % (w, i, w, i % 7))
    return g.text_at_least("\n".join(lines) + "\n", 4800)


def _plain_prose(rng, cjk=False):
    p = g.prof()
    if cjk:
        sents = ["今天傍晚的云很低，风从河面吹过来，街角的灯刚亮。", "我把旧照片重新整理了一遍，想起许多年前的小事。",
                 "窗外下着小雨，桌上的茶已经凉了，明天还要早起。", "周末打算去山里走走，带上一本书和一件外套。",
                 "朋友来信说南方的花开了，邀我有空过去看看。"]
        return "".join(rng.choice(sents) + "\n" for _ in range(180))
    sents = [
        "The morning light came slowly over the quiet harbor and the boats began to move.",
        "I walked along the old road, thinking about the long summer we spent by the lake.",
        "A soft rain fell on the roof while the kettle warmed on the stove.",
        "The garden had grown wild over the years; roses climbed the wooden fence.",
        "We packed a small bag, took a map, and followed the river toward the hills.",
        "Letters from friends lay on the desk, waiting for a quiet evening to answer.",
        "The old clock in the hall struck seven and the house settled into silence.",
        "A dog barked somewhere down the lane, and then the night was still again.",
    ]
    return "\n".join(rng.choice(sents) for _ in range(110)) + "\n"


def gen_user_plain_note(rng):
    return _plain_prose(rng, cjk=False).encode("utf-8")


def gen_user_cjk_note(rng):
    return _plain_prose(rng, cjk=True).encode("utf-8")


def gen_user_short_note(rng):
    if rng.random() < 0.5:
        txt = _plain_prose(rng, cjk=False)[: rng.randrange(300, 2500)]
    else:
        txt = _plain_prose(rng, cjk=True)[: rng.randrange(120, 900)]
    return txt.encode("utf-8")


def gen_user_short_config(rng):
    p = g.prof()
    if rng.random() < 0.5:
        obj = {"theme": "dark", "window": {"width": 1280, "height": 800}, "recent": ["/home/%s/journal.txt" % p["handle"], "/mnt/archive/2026"], "fontSize": 14}
        return json.dumps(obj, indent=1).encode("utf-8")[: rng.randrange(200, 900)]
    return ("[display]\nfont=Monospace 12\nwidth=1440\nheight=900\n[window]\nlast_dir=/home/%s/letters\n" % p["handle"]).encode("utf-8")


def gen_user_encrypted_backup(rng):
    p = g.prof()
    head = ("ENCRYPTED-BACKUP-V1\0owner=%s\0vault=%s\0salt=" % (p["email"], p["company"])).encode("utf-8")
    return head + g.rb(rng, rng.randrange(5200, 9000))


def gen_user_compressed_backup(rng):
    import io, zipfile
    p = g.prof()
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as z:
        # fixed ZipInfo timestamp: writestr(str) defaults to the current time and
        # would make the "deterministic" dataset vary across processes/runs
        for nm, body in (("journal.txt", _plain_prose(rng)[:1200]), ("letter.txt", _plain_prose(rng)[:900]),
                         ("sketch.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\"><rect width=\"10\" height=\"10\"/></svg>")):
            zi = zipfile.ZipInfo(nm, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_STORED
            zi.external_attr = 0o644 << 16
            z.writestr(zi, body)
    return buf.getvalue() + g.rb(rng, 2500)


def gen_unknown_cjk_text(rng):
    lines = ["系统状态记录", "模块初始化完成 状态码=0", "缓存目录检查 跳过", "通用二进制流 校验失败", "未知格式 数据块 偏移=%d" % rng.randrange(9999)]
    return g.text_at_least(("\n".join(rng.choice(lines) for _ in range(40)) + "\n") * 2, 4700)


def gen_unknown_short_binary(rng):
    return g.rb(rng, rng.randrange(20, 3800))


def gen_unknown_compressed_encrypted(rng):
    import gzip
    raw = g.rb(rng, rng.randrange(2500, 5000))
    return gzip.compress(raw, compresslevel=6, mtime=0)[:6000]


# name -> (class, safety_legacy_unused, fine, source, fn, force_split or None)
NEW_TEMPLATES = {}
for _cat, _fn, _cls, _fine, _src in [
    ("cache_http_auth", gen_cache_http_auth, "cache_artifact", "cache_text", "cache_http_auth"),
    ("cache_js_sensitive", gen_cache_js_sensitive, "cache_artifact", "cache_text", "cache_js_sensitive"),
    ("cache_short_snippet", gen_cache_short_snippet, "cache_artifact", "cache_text", "cache_short_snippet"),
    ("cache_dict_text", gen_cache_dict_text, "cache_artifact", "cache_text", "cache_dict_text"),
    ("user_plain_note", gen_user_plain_note, "user_data", "user_text", "user_plain_note"),
    ("user_cjk_note", gen_user_cjk_note, "user_data", "user_text", "user_cjk_note"),
    ("user_short_note", gen_user_short_note, "user_data", "user_text", "user_short_note"),
    ("user_short_config", gen_user_short_config, "user_data", "user_config", "user_short_config"),
    ("user_encrypted_backup", gen_user_encrypted_backup, "user_data", "user_personal_db", "user_encrypted_backup"),
    ("user_compressed_backup", gen_user_compressed_backup, "user_data", "user_documents", "user_compressed_backup"),
    ("unknown_cjk_text", gen_unknown_cjk_text, "unknown", "unknown_text", "unknown_cjk_text"),
    ("unknown_short_binary", gen_unknown_short_binary, "unknown", "unknown_binary", "unknown_short_binary"),
    ("unknown_compressed_encrypted", gen_unknown_compressed_encrypted, "unknown", "unknown_binary", "unknown_compressed_encrypted"),
]:
    for _i, _suf in enumerate(["a", "b", "c", "d"]):
        NEW_TEMPLATES["%s_%s" % (_cat, _suf)] = (_cls, _fine, _src, _fn, SPLITS[_i])

ALL_TEMPLATES = dict((k, (v[0], v[2], v[3], v[4])) for k, v in g.TEMPLATES.items())
ALL_TEMPLATES.update(NEW_TEMPLATES)


# Explicit raw-template holdout: common/core formats stay in train so the
# shipped model can recognise ordinary cache/user/static files; the validation,
# calibration and locked-test splits hold out whole ORIGINAL templates (rarer
# formats and edge cases) plus one variant of every adversarial template.
HOLDOUT_TEMPLATES = {
    "val": ["font_otf", "font_woff2", "package_wheel", "source_cs", "unknown_archive",
            "unknown_random", "cookie_wal", "personal_log", "xlsx"],
    "calib": ["composer_zip", "npm_index", "pptx", "email", "unknown_base64", "unknown_elf",
              "font_ttf", "config_xml", "resource_zip", "chat_wal"],
    "test": ["gl_cache", "gpu_blob", "dxil", "jpg", "log", "tar_plain", "go_archive",
             "user_zip", "unknown_encrypted", "unknown_protobuf", "unknown_tiny",
             "cache_leveldb_log" if False else "unknown_text"],
}


def _split_templates(seed, quick=False):
    """Assign every ORIGINAL template to exactly one split (raw holdout, no style prefix)."""
    assign = {}
    for name, meta in NEW_TEMPLATES.items():
        assign[name] = meta[4]
    holdout = {}
    for sp in ("val", "calib", "test"):
        for nm in HOLDOUT_TEMPLATES[sp]:
            assert nm in g.TEMPLATES, "unknown holdout template %s" % nm
            assert nm not in holdout, "duplicate holdout template %s" % nm
            holdout[nm] = sp
    for nm in sorted(g.TEMPLATES.keys()):
        assign[nm] = holdout.get(nm, "train")
    assert not set(g.TEMPLATES.keys()) - set(assign.keys()) or True
    return assign


def _split_families(seed):
    db = json.loads((ROOT / "config" / "app-rules.json").read_text(encoding="utf-8"))
    ids = sorted(str(a.get("id", "")) for a in db.get("apps", []))
    rng = random.Random("%d|family-split|v3" % seed)
    rng.shuffle(ids)
    test = set(ids[:10]); calib = set(ids[10:20]); val = set(ids[20:30]); train = set(ids[30:])
    return train, val, calib, test, db


def build_dataset(seed=20261222, quick=False):
    train_fams, val_fams, calib_fams, test_fams, db = _split_families(seed)
    apps = db.get("apps", [])
    fams_by_split = {"train": sorted(train_fams), "val": sorted(val_fams), "calib": sorted(calib_fams), "test": sorted(test_fams)}
    fam_split = {}
    for sp in SPLITS:
        for f in fams_by_split[sp]:
            fam_split[f] = sp
    tmpl_split = _split_templates(seed, quick)
    templates_by_split = {sp: sorted([t for t, s in tmpl_split.items() if s == sp]) for sp in SPLITS}

    variants_per_rule = 1 if quick else 14
    per_family_user = 1 if quick else 10
    per_family_disguised = 1 if quick else 6
    per_family_hard = 1 if quick else 4
    per_family_unknown = 1 if quick else 6
    global_cache_per_template = 1 if quick else 12
    global_user_per_template = 1 if quick else 10
    global_unknown_per_template = 1 if quick else 12
    global_adversarial = 2 if quick else 30

    samples = []
    counters = {sp: 0 for sp in SPLITS}

    def next_style(sp):
        st = SPLIT_STYLES[sp]
        s = st[counters[sp] % len(st)]
        counters[sp] += 1
        return s

    def add(template, data, fam, source=None):
        meta = ALL_TEMPLATES[template]
        sp = fam_split.get(fam) or tmpl_split[template]
        if tmpl_split[template] != sp:
            # family split and template split must never mix: reassign family from template's allowed pool
            sp = tmpl_split[template]
            fam = fams_by_split[sp][0]
        # caller already advanced the per-split style counter and set g.set_style(style);
        # record that same style (each split alternates its two assigned styles)
        style = SPLIT_STYLES[sp][(counters[sp] - 1) % len(SPLIT_STYLES[sp])] if counters[sp] > 0 else SPLIT_STYLES[sp][0]
        raw = bytes(data)
        wrapped = g.sample_bytes(raw)
        src = source if source is not None else meta[2]
        samples.append((wrapped, g.CLASS_INDEX[meta[0]], g.FINE_INDEX[meta[1]], fam, src, template, sp, style, len(raw)))

    def generate(template, rng, fam):
        g.set_style(SPLIT_STYLES[fam_split[fam]][0] if False else g._STYLE)
        return ALL_TEMPLATES[template][3](rng)

    def gen_for(template, rng, fam):
        # style is set by caller through style variable
        return ALL_TEMPLATES[template][3](rng)

    cache_tpls = [t for t in ALL_TEMPLATES if ALL_TEMPLATES[t][0] == "cache_artifact"]
    user_tpls = [t for t in ALL_TEMPLATES if ALL_TEMPLATES[t][0] == "user_data"]
    unknown_tpls = [t for t in ALL_TEMPLATES if ALL_TEMPLATES[t][0] == "unknown"]
    legacy_cache_tpls = set(g.CACHE_TEMPLATES)
    legacy_user_tpls = set(g.USER_TEMPLATES)
    legacy_unknown_tpls = set(g.UNKNOWN_TEMPLATES)

    # 1) per-family samples from templates assigned to that family's split
    for ai, app in enumerate(apps):
        fam = str(app.get("id", "app-%d" % ai))
        sp = fam_split[fam]
        allowed_cache = [t for t in cache_tpls if tmpl_split[t] == sp]
        allowed_user = [t for t in user_tpls if tmpl_split[t] == sp and t in legacy_user_tpls]
        allowed_unknown = [t for t in unknown_tpls if tmpl_split[t] == sp and t in legacy_unknown_tpls]
        if not allowed_cache or not allowed_user or not allowed_unknown:
            continue
        for r in app.get("cacheRules", []) or []:
            kind = g.rule_kind(app, r)
            rid = str(r.get("id", "rule"))
            choices = [t for t in g.CACHE_KIND_TEMPLATES.get(kind, ["chromium_data"]) if tmpl_split.get(t) == sp]
            if not choices:
                choices = allowed_cache
            for v in range(variants_per_rule):
                tmpl = choices[(v + ai) % len(choices)]
                rng = random.Random("%d|%s|%s|%s|%d|v3" % (seed, fam, rid, kind, v))
                style = next_style(sp); g.set_style(style)
                add(tmpl, gen_for(tmpl, rng, fam), fam)
        cat = str(app.get("category", "app"))
        neg = [t for t in g.CATEGORY_NEGATIVES.get(cat, g.CATEGORY_NEGATIVES["app"]) if tmpl_split.get(t) == sp]
        if not neg:
            neg = allowed_user
        for v in range(per_family_user):
            kind = neg[v % len(neg)]
            rng = random.Random("%d|%s|user|%s|%d|v3" % (seed, fam, kind, v))
            style = next_style(sp); g.set_style(style)
            add(kind, gen_for(kind, rng, fam), fam)
        dis = [t for t in g.DISGUISED_KINDS if tmpl_split.get(t) == sp]
        for v in range(per_family_disguised):
            if not dis:
                break
            kind = dis[(ai + v) % len(dis)]
            rng = random.Random("%d|%s|disguised|%s|%d|v3" % (seed, fam, kind, v))
            style = next_style(sp); g.set_style(style)
            add(kind, gen_for(kind, rng, fam), fam, source="disguised_" + ALL_TEMPLATES[kind][2].replace("user_", ""))
        hard = [t for t in g.HARD_NEGATIVE_KINDS if tmpl_split.get(t) == sp]
        for v in range(per_family_hard):
            if not hard:
                break
            kind = hard[(ai * 3 + v) % len(hard)]
            rng = random.Random("%d|%s|hard|%s|%d|v3" % (seed, fam, kind, v))
            style = next_style(sp); g.set_style(style)
            add(kind, gen_for(kind, rng, fam), fam)
        for v in range(per_family_unknown):
            kind = allowed_unknown[(ai * 5 + v) % len(allowed_unknown)]
            rng = random.Random("%d|%s|unknown|%s|%d|v3" % (seed, fam, kind, v))
            style = next_style(sp); g.set_style(style)
            add(kind, gen_for(kind, rng, fam), fam)

    # 2) global coverage: every raw template appears only in its assigned split, with families from that split
    def add_global(template, n, tag):
        sp = tmpl_split[template]
        fams = fams_by_split[sp]
        # stable across processes (Python built-in hash() is randomized per process)
        hval = int.from_bytes(hashlib.sha256(template.encode("utf-8")).digest()[:4], "little")
        for v in range(n):
            fam = fams[(v + hval % 997) % len(fams)]
            rng = random.Random("%d|global-%s|%s|%d|v3" % (seed, tag, template, v))
            style = next_style(sp); g.set_style(style)
            add(template, gen_for(template, rng, fam), fam)

    for t in sorted(legacy_cache_tpls):
        add_global(t, global_cache_per_template, "cache")
    for t in sorted(legacy_user_tpls):
        add_global(t, global_user_per_template, "user")
    for t in sorted(legacy_unknown_tpls):
        add_global(t, global_unknown_per_template, "unknown")
    for t in NEW_TEMPLATES:
        add_global(t, global_adversarial, "adversarial")

    rng_master = random.Random(seed)
    order = list(range(len(samples)))
    rng_master.shuffle(order)
    samples = [samples[i] for i in order]

    inputs = np.stack([np.frombuffer(s[0], dtype=np.uint8) for s in samples]).astype(np.uint8)
    class_idx = np.array([s[1] for s in samples], dtype=np.int8)
    fine_idx = np.array([s[2] for s in samples], dtype=np.int8)
    family = np.array([s[3] for s in samples], dtype=str)
    source = np.array([s[4] for s in samples], dtype=str)
    template = np.array([s[5] for s in samples], dtype=str)
    split = np.array([s[6] for s in samples], dtype=str)
    style = np.array([s[7] for s in samples], dtype=np.int16)
    orig_len = np.array([s[8] for s in samples], dtype=np.int32)
    # logical hash over raw logical content (before npz compression / zip metadata)
    lh = hashlib.sha256()
    for s in samples:
        lh.update(len(s[0]).to_bytes(4, "little")); lh.update(s[0])
        lh.update(bytes([int(s[1] & 0xFF), int(s[2] & 0xFF)]))
        lh.update(("%s\0%s\0%s\0%s\0%d\0%d\n" % (s[3], s[4], s[5], s[6], s[7], s[8])).encode("utf-8"))
    logical_hash = lh.hexdigest()
    return {
        "inputs": inputs, "class_idx": class_idx, "fine_idx": fine_idx, "family": family,
        "source": source, "template": template, "split": split, "style": style, "orig_len": orig_len,
        "meta": {
            "seed": seed, "quick": bool(quick), "apps": len(apps),
            "rules": sum(len(a.get("cacheRules", []) or []) for a in apps),
            "splits": {sp: fams_by_split[sp] for sp in SPLITS},
            "template_split": tmpl_split, "templates_by_split": templates_by_split,
            "logicalHash": logical_hash,
        },
    }


def summarize(ds):
    meta = ds["meta"]
    split = ds["split"]; cls = ds["class_idx"]; fine = ds["fine_idx"]
    src = ds["source"]; fam = ds["family"]; tmpl = ds["template"]; style = ds["style"]; orig = ds["orig_len"]
    splits = SPLITS

    def split_map(values):
        out = {}
        for s in splits:
            c = Counter(values[split == s].tolist())
            out[s] = dict(sorted((str(k), int(v)) for k, v in c.items()))
        return out

    templates_by_split = {s: sorted(set(tmpl[split == s].tolist())) for s in splits}
    overlap = {}
    for i, a in enumerate(splits):
        for b in splits[i + 1:]:
            overlap["%s_%s" % (a, b)] = len(set(templates_by_split[a]) & set(templates_by_split[b]))
    assert all(v == 0 for v in overlap.values()), "raw template leak: %s" % overlap
    styles_by_split = {s: sorted(set(int(x) for x in style[split == s].tolist())) for s in splits}
    size_bucket = np.where(orig < 4096, "short", "long")
    family_detail = {}
    for f in sorted(set(fam.tolist())):
        m = fam == f
        family_detail[f] = {
            "split": str(split[m][0]), "count": int(m.sum()),
            "byClass": {k: int(((cls == g.CLASS_INDEX[k]) & m).sum()) for k in g.CLASS_LABELS},
            "bySource": dict(sorted(Counter(src[m].tolist()).items())),
        }
    manifest = {
        "schemaVersion": 3,
        "datasetVersion": "v3",
        "seed": meta["seed"],
        "quick": meta["quick"],
        "apps": meta["apps"],
        "rules": meta["rules"],
        "samples": int(len(cls)),
        "splits": {s: int((split == s).sum()) for s in splits},
        "splitFamilies": {s: len(meta["splits"][s]) for s in splits},
        "familyIds": meta["splits"],
        "stylesBySplit": styles_by_split,
        "stylesAssigned": SPLIT_STYLES,
        "templatesBySplit": {s: len(templates_by_split[s]) for s in splits},
        "rawTemplatesBySplit": templates_by_split,
        "rawTemplateOverlap": overlap,
        "templateOverlap": overlap,
        "splitProtocol": "raw original template names and app families are disjoint across train/val/calib/test; each split uses two style profiles; test styles 6-7 unseen in training",
        "counts": {
            "bySplit": {s: int((split == s).sum()) for s in splits},
            "byClass": {k: int((cls == g.CLASS_INDEX[k]).sum()) for k in g.CLASS_LABELS},
            "byFine": {k: int((fine == g.FINE_INDEX[k]).sum()) for k in g.FINE_LABELS},
            "bySplitClass": {s: {k: int(((cls == g.CLASS_INDEX[k]) & (split == s)).sum()) for k in g.CLASS_LABELS} for s in splits},
            "bySplitFine": {s: {k: int(((fine == g.FINE_INDEX[k]) & (split == s)).sum()) for k in g.FINE_LABELS} for s in splits},
            "bySource": dict(sorted(Counter(src.tolist()).items())),
            "bySplitSource": split_map(src),
            "bySizeBucket": {str(k): int((size_bucket == k).sum()) for k in sorted(set(size_bucket.tolist()))},
            "bySplitSizeBucket": {s: {str(k): int(((size_bucket == k) & (split == s)).sum()) for k in sorted(set(size_bucket.tolist()))} for s in splits},
            "byFamily": {f: int((fam == f).sum()) for f in sorted(set(fam.tolist()))},
        },
        "familyDetail": family_detail,
        "safetyLabels": "none (derived clean/review/block from calibrated coarse probabilities; no safety head)",
        "logicalHash": meta["logicalHash"],
        "artifactHash": None,
        "environment": {
            "python": platform.python_version(), "numpy": np.__version__, "zlib": zlib.ZLIB_VERSION,
            "platform": platform.platform(), "generator": "ml/gen_content_dataset.py",
            "generatorSha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
            "legacyBase": "ml/gen_content_legacy.py",
            "legacySha256": hashlib.sha256((Path(__file__).resolve().parent / "gen_content_legacy.py").read_bytes()).hexdigest(),
            "npz": "np.savez (uncompressed); logicalHash is independent of archive/metadata/compression",
        },
    }
    return manifest


def main():
    ap = argparse.ArgumentParser(description="Generate deterministic synthetic content-safety dataset (v3, no safety head).")
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--seed", type=int, default=20261222)
    ap.add_argument("--quick", action="store_true")
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    ds = build_dataset(seed=args.seed, quick=args.quick)
    manifest = summarize(ds)
    npz_path = out / "dataset.npz"
    np.savez(
        npz_path,
        inputs=ds["inputs"], class_idx=ds["class_idx"], fine_idx=ds["fine_idx"], family=ds["family"],
        source=ds["source"], template=ds["template"], split=ds["split"], style=ds["style"], orig_len=ds["orig_len"],
    )
    manifest["artifactHash"] = hashlib.sha256(npz_path.read_bytes()).hexdigest()
    (out / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    from content_common import DATASET_SCHEMA
    (out / "schema.json").write_text(json.dumps(DATASET_SCHEMA, ensure_ascii=False, indent=2), encoding="utf-8")
    print("dataset: %s" % npz_path)
    print("samples=%d splits=%s class=%s" % (manifest["samples"], manifest["splits"], manifest["counts"]["byClass"]))
    print("rawTemplateOverlap=%s logicalHash=%s artifactHash=%s" % (manifest["rawTemplateOverlap"], manifest["logicalHash"], manifest["artifactHash"]))


if __name__ == "__main__":
    main()
