#!/usr/bin/env python3
"""Train / evaluate one v3 content model run (pure numpy, CPU, offline, synthetic).

v3 design (addressing the v2 review):
  - 1D byte model: byte embedding (256->12) + 4-segment embedding (4->4) ->
    Conv1d(k=8, s=8, 16->32) -> 3 depthwise-separable blocks (DW k=5 s=2 + SE +
    PW) -> concat(global avg pool, global max pool) -> fine content head (22).
    No separate safety head; safety is derived from calibrated coarse
    probabilities + confidence/entropy + thresholds.
  - Three comparable groups, same data/decision/calibration pipeline:
      feature : fixed linear fine head over 116 content-only handcrafted features
      pure    : pure 1D CNN (feature branch disabled)
      hybrid  : feature logits + zero-initialised CNN residual (cnnWeight=1)
  - Splits: train (training), val (early stopping/model selection ONLY),
    calib (temperature + thresholds + cascade threshold ONLY), locked test
    (evaluated once by this run). Raw templates and families are disjoint.
  - Cost-sensitive coarse loss: user_data samples weighted 2x; class-weighted
    CE; multi-view augmentation (zero-tail truncation, byte perturbation,
    segment drop); focal option available.
  - Per-channel int8 quantization; float32 vs int8 test metrics reported;
    cascade (feature-first, CNN only if uncertain); SHA-256 model hash.
  - Writes stripped deployment spec (weights/config/hash only) + run metrics.

Usage:
  python ml/train_content_cnn.py --data D:\\CacheSluiceCNNWork\\v3\\dataset --group hybrid --seed 1 --epochs 16 --out-dir D:\\CacheSluiceCNNWork\\v3\\runs
"""
import argparse
import base64
import copy
import hashlib
import json
import math
import struct
import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from content_common import (  # noqa: E402
    ROOT, SAMPLE_BYTES, SEGMENTS, SEGMENT_BYTES, CLASS_LABELS, SAFETY_LABELS, FINE_LABELS,
    FINE_TO_CLASS, CLASS_INDEX, SAFETY_INDEX, FINE_INDEX, THRESHOLDS, MODEL_SCHEMA_VERSION,
    MODEL_ARCH, MODEL_TYPE, MODEL_VERSION, MAGIC_NAMES, FEATURE_KEYWORDS, FEATURE_DIM,
    FEATURE_KIND, FEATURE_KIND_STRUCTURED, STRUCTURED_DIM, KEYWORD_START, KEYWORD_END,
    baseline_features, structured_features, softmax_np, aggregate_fine_np, normalized_entropy_np,
    decide_from_probs,
)

DEFAULT_DATA = r"D:\CacheSluiceCNNWork\v3\dataset"
DEFAULT_OUT = r"D:\CacheSluiceCNNWork\v3\runs"
HASH_DOMAIN = b"cache-content-cnn/model-hash/v3"
EMB_DIM = 12
SEG_EMB_DIM = 4
STEM_OUT = 32
STEM_K = 8
BLOCKS = [(32, 48, 2, 8), (48, 64, 2, 12), (64, 96, 2, 16)]  # in, out, stride, se_hidden
DW_K = 5
SEG_IDX = np.repeat(np.arange(SEGMENTS, dtype=np.int64), SEGMENT_BYTES)


def _he(rng, shape, fan_in):
    return rng.normal(0.0, math.sqrt(2.0 / max(1, fan_in)), shape).astype(np.float32)


def _sigmoid(x):
    return 1.0 / (1.0 + np.exp(-x))


def class_weights(labels, k):
    counts = np.bincount(labels, minlength=k).astype(np.float64)
    counts = np.maximum(counts, 1.0)
    w = np.sqrt(len(labels) / (k * counts))
    return (w / w.mean()).astype(np.float32)


def ce_loss(logits, targets, weights, smoothing=0.01, sample_weight=None, focal=0.0):
    N, K = logits.shape
    z = logits.astype(np.float64)
    z = z - z.max(axis=1, keepdims=True)
    p = np.exp(z); p /= p.sum(axis=1, keepdims=True)
    tgt = np.full((N, K), smoothing / K, dtype=np.float64)
    tgt[np.arange(N), targets] += 1.0 - smoothing
    logp = np.log(np.clip(p, 1e-12, 1.0))
    ce = -(tgt * logp).sum(axis=1)
    w = weights[targets].astype(np.float64)
    if sample_weight is not None:
        w = w * sample_weight
    if focal > 0:
        pt = p[np.arange(N), targets]
        mod = np.power(np.clip(1.0 - pt, 1e-6, 1.0), focal)
        onehot = np.zeros((N, K)); onehot[np.arange(N), targets] = 1.0
        dpt = pt[:, None] * (onehot - p)
        dmod = -focal * np.power(np.clip(1.0 - pt, 1e-6, 1.0), focal - 1.0)[:, None] * dpt
        loss = float((mod * ce * w).mean())
        dl = (mod[:, None] * (p - tgt) + ce[:, None] * dmod) * (w / N)[:, None]
        return loss, dl.astype(np.float32)
    loss = float((ce * w).mean())
    dl = ((p - tgt) * w[:, None]) / float(N)
    return loss, dl.astype(np.float32)


def coarse_loss(fine_logits, fine_targets, coarse_targets, fine_weights, coarse_weights, coarse_weight=1.0,
                user_weight=2.0, smoothing=0.01, focal=0.0):
    fl, dfl = ce_loss(fine_logits, fine_targets, fine_weights, smoothing=smoothing, focal=focal)
    groups = []
    for gidx in range(len(CLASS_LABELS)):
        idx = np.array([j for j, c in enumerate(FINE_TO_CLASS) if c == gidx], dtype=np.int64)
        z = fine_logits[:, idx].astype(np.float64)
        m = z.max(axis=1, keepdims=True)
        lse = m[:, 0] + np.log(np.exp(z - m).sum(axis=1))
        groups.append((idx, lse, z - lse[:, None]))
    clog = np.stack([g[1] for g in groups], axis=1)
    sw = np.where(coarse_targets == CLASS_INDEX["user_data"], user_weight, 1.0)
    cl, dcl = ce_loss(clog, coarse_targets, coarse_weights, smoothing=smoothing, sample_weight=sw, focal=focal)
    dcl = dcl.astype(np.float64)
    dcf = np.zeros_like(fine_logits, dtype=np.float64)
    for gidx, (idx, lse, logp_group) in enumerate(groups):
        dcf[:, idx] = dcl[:, gidx:gidx + 1] * np.exp(logp_group)
    total = dfl.astype(np.float64) + coarse_weight * dcf
    return fl + coarse_weight * cl, total.astype(np.float32)


class Adam:
    def __init__(self, params, lr=0.002, wd=1e-4):
        self.params = params; self.lr = lr; self.wd = wd
        self.m = [np.zeros_like(p[1]) for p in params]; self.v = [np.zeros_like(p[1]) for p in params]; self.t = 0
        self._grads = {}

    def step(self, lr):
        self.t += 1
        for i, (name, val, decay) in enumerate(self.params):
            grad = self._grads[name]
            if decay:
                grad = grad + self.wd * val
            self.m[i] = 0.9 * self.m[i] + 0.1 * grad
            self.v[i] = 0.999 * self.v[i] + 0.001 * (grad * grad)
            mh = self.m[i] / (1 - 0.9 ** self.t); vh = self.v[i] / (1 - 0.999 ** self.t)
            val -= (lr * mh / (np.sqrt(vh) + 1e-8)).astype(np.float32)


class ByteSegCnn:
    """Pure-numpy 1D byte+segment CNN (no safety head)."""

    def __init__(self, seed=1, zero_head=False):
        rng = np.random.default_rng(seed)
        self.emb = rng.normal(0.0, 0.02, (256, EMB_DIM)).astype(np.float32)
        self.seg = rng.normal(0.0, 0.02, (SEGMENTS, SEG_EMB_DIM)).astype(np.float32)
        self.stem_w = _he(rng, (STEM_OUT, EMB_DIM + SEG_EMB_DIM, STEM_K), (EMB_DIM + SEG_EMB_DIM) * STEM_K)
        self.stem_b = np.zeros(STEM_OUT, dtype=np.float32)
        self.blocks = []
        cin = STEM_OUT
        for bi, (bin_, cout, stride, se_h) in enumerate(BLOCKS):
            assert bin_ == cin
            b = {
                "in": bin_, "out": cout, "stride": stride, "se_hidden": se_h,
                "dw_w": _he(rng, (bin_, DW_K), DW_K), "dw_b": np.zeros(bin_, dtype=np.float32),
                "se1_w": _he(rng, (se_h, bin_), bin_), "se1_b": np.zeros(se_h, dtype=np.float32),
                "se2_w": _he(rng, (bin_, se_h), se_h), "se2_b": np.zeros(bin_, dtype=np.float32),
                "pw_w": _he(rng, (cout, bin_), bin_), "pw_b": np.zeros(cout, dtype=np.float32),
            }
            self.blocks.append(b)
            cin = cout
        self.last_c = cin
        self.feat_dim = 2 * cin
        self.head_w = _he(rng, (len(FINE_LABELS), self.feat_dim), self.feat_dim).astype(np.float32)
        self.head_b = np.zeros(len(FINE_LABELS), dtype=np.float32)
        if zero_head:
            self.head_w.fill(0.0)
        self._c = None
        self._grads = None

    def _embed_forward(self, X):
        N = X.shape[0]
        x = self.emb[X]
        seg = self.seg[SEG_IDX]
        h = np.empty((N, SEGMENT_BYTES * SEGMENTS, EMB_DIM + SEG_EMB_DIM), dtype=np.float32)
        h[:, :, :EMB_DIM] = x
        h[:, :, EMB_DIM:] = seg[None, :, :]
        return np.ascontiguousarray(h.transpose(0, 2, 1))

    def _stem_forward(self, h):
        N = h.shape[0]
        Lout = SAMPLE_BYTES // STEM_K
        cols = np.ascontiguousarray(h.reshape(N, EMB_DIM + SEG_EMB_DIM, Lout, STEM_K).transpose(0, 2, 1, 3)).reshape(N * Lout, -1)
        wm = self.stem_w.reshape(STEM_OUT, -1)
        pre = cols @ wm.T + self.stem_b
        a = np.maximum(pre, 0.0)
        out = np.ascontiguousarray(a.reshape(N, Lout, STEM_OUT).transpose(0, 2, 1))
        return out, {"cols": cols, "pre": pre, "Lout": Lout, "h": h, "N": N}

    def _dw_forward(self, x, b):
        N, C, L = x.shape
        k, s, p = DW_K, b["stride"], 2
        Lout = (L + 2 * p - k) // s + 1
        xp = np.pad(x, ((0, 0), (0, 0), (p, p)))
        out = np.zeros((N, C, Lout), dtype=np.float32)
        w = b["dw_w"].astype(np.float32)
        for t in range(k):
            out += xp[:, :, t:t + Lout * s:s] * w[:, t][None, :, None]
        pre = out + b["dw_b"][None, :, None]
        return np.maximum(pre, 0.0), {"xp": xp, "pre": pre, "Lout": Lout, "L": L}

    def _se_forward(self, x, b):
        N, C, L = x.shape
        s = x.mean(axis=2)
        h1 = np.maximum(s @ b["se1_w"].T + b["se1_b"], 0.0)
        g = _sigmoid(h1 @ b["se2_w"].T + b["se2_b"])
        return x * g[:, :, None], {"x": x, "s": s, "h1": h1, "g": g, "L": L}

    def _pw_forward(self, x, b):
        N, C, L = x.shape
        O = b["pw_w"].shape[0]
        xr = np.ascontiguousarray(x.transpose(0, 2, 1)).reshape(N * L, C)
        pre = xr @ b["pw_w"].T + b["pw_b"]
        a = np.maximum(pre, 0.0)
        return np.ascontiguousarray(a.reshape(N, L, O).transpose(0, 2, 1)), {"xr": xr, "pre": pre, "N": N, "L": L, "O": O}

    def forward(self, X, need_grad=True):
        c = {"X": X}
        h = self._embed_forward(X)
        h, c["stem"] = self._stem_forward(h)
        blocks = []
        for b in self.blocks:
            a, cd = self._dw_forward(h, b)
            s, cs = self._se_forward(a, b)
            p, cp = self._pw_forward(s, b)
            blocks.append({"dw": cd, "se": cs, "pw": cp})
            h = p
        c["blocks"] = blocks
        N, C, L = h.shape
        flat = h.reshape(N, C, L)
        idx = flat.argmax(axis=2)
        gap = flat.mean(axis=2)
        gmp = np.take_along_axis(flat, idx[:, :, None], axis=2)[:, :, 0]
        feat = np.concatenate([gap, gmp], axis=1).astype(np.float32)
        logits = feat @ self.head_w.T + self.head_b
        if need_grad:
            c["head_in"] = feat; c["idx"] = idx; c["h_shape"] = h.shape; c["pre_relu"] = None
        self._c = c
        return logits

    def backward(self, dlogits):
        c = self._c
        g = {}
        g["head_w"] = (dlogits.T @ c["head_in"]).astype(np.float32)
        g["head_b"] = dlogits.sum(axis=0).astype(np.float32)
        dfeat = dlogits @ self.head_w
        N, C, L = c["h_shape"]
        d = dfeat[:, :C] / float(L)
        dm = dfeat[:, C:]
        dh = np.empty((N, C, L), dtype=np.float32)
        dh[:] = d[:, :, None]
        idx = c["idx"][:, :, None]
        cur = np.take_along_axis(dh, idx, axis=2)
        np.put_along_axis(dh, idx, cur + dm[:, :, None], axis=2)
        for bi in range(len(self.blocks) - 1, -1, -1):
            b = self.blocks[bi]
            cb = c["blocks"][bi]
            cp = cb["pw"]
            dpre = dh.transpose(0, 2, 1).reshape(cp["N"] * cp["L"], cp["O"])
            dpre = dpre * (cp["pre"] > 0)
            g["block%d.pw_w" % (bi + 1)] = (dpre.T @ cp["xr"]).astype(np.float32)
            g["block%d.pw_b" % (bi + 1)] = dpre.sum(axis=0).astype(np.float32)
            dxr = dpre @ b["pw_w"]
            s = np.ascontiguousarray(dxr.reshape(cp["N"], cp["L"], b["in"]).transpose(0, 2, 1))
            cs = cb["se"]
            x = cs["x"]; gs = cs["g"]; h1 = cs["h1"]; s_in = cs["s"]; Ls = cs["L"]
            dx = s * gs[:, :, None]
            dg = (s * x).sum(axis=2)
            dg2 = dg * gs * (1.0 - gs)
            g["block%d.se2_w" % (bi + 1)] = (dg2.T @ h1).astype(np.float32)
            g["block%d.se2_b" % (bi + 1)] = dg2.sum(axis=0).astype(np.float32)
            dh1 = (dg2 @ b["se2_w"]) * (h1 > 0)
            g["block%d.se1_w" % (bi + 1)] = (dh1.T @ s_in).astype(np.float32)
            g["block%d.se1_b" % (bi + 1)] = dh1.sum(axis=0).astype(np.float32)
            ds = dh1 @ b["se1_w"]
            dx = dx + ds[:, :, None] / float(Ls)
            cd = cb["dw"]
            dy = dx * (cd["pre"] > 0)
            dw = np.zeros((b["in"], DW_K), dtype=np.float32)
            dxp = np.zeros_like(cd["xp"])
            for t in range(DW_K):
                xs = cd["xp"][:, :, t:t + cd["Lout"] * b["stride"]:b["stride"]]
                dw[:, t] = (dy * xs).sum(axis=(0, 2))
                dxp[:, :, t:t + cd["Lout"] * b["stride"]:b["stride"]] += dy * b["dw_w"][:, t][None, :, None]
            g["block%d.dw_w" % (bi + 1)] = dw
            g["block%d.dw_b" % (bi + 1)] = dy.sum(axis=(0, 2)).astype(np.float32)
            dh = dxp[:, :, 2:2 + cd["L"]]
        cs = c["stem"]
        dpre = dh.transpose(0, 2, 1).reshape(cs["N"] * cs["Lout"], STEM_OUT)
        dpre = dpre * (cs["pre"] > 0)
        g["stem_w"] = (dpre.T @ cs["cols"]).reshape(self.stem_w.shape).astype(np.float32)
        g["stem_b"] = dpre.sum(axis=0).astype(np.float32)
        dcols = dpre @ self.stem_w.reshape(STEM_OUT, -1)
        dx = dcols.reshape(cs["N"], cs["Lout"], EMB_DIM + SEG_EMB_DIM, STEM_K).transpose(0, 2, 1, 3).reshape(cs["N"], EMB_DIM + SEG_EMB_DIM, SAMPLE_BYTES)
        X = c["X"]
        dx_emb = dx[:, :EMB_DIM, :].transpose(0, 2, 1).reshape(-1, EMB_DIM)
        g_emb = np.zeros_like(self.emb)
        np.add.at(g_emb, X.ravel(), dx_emb)
        g["emb"] = g_emb
        dx_seg = dx[:, EMB_DIM:, :].sum(axis=0)
        g["seg"] = dx_seg.reshape(SEG_EMB_DIM, SEGMENTS, SEGMENT_BYTES).sum(axis=2).T.astype(np.float32)
        self._grads = g
        return g

    def params(self):
        out = [("emb", self.emb, True), ("seg", self.seg, True), ("stem_w", self.stem_w, True), ("stem_b", self.stem_b, False)]
        for i, b in enumerate(self.blocks):
            for k in ("dw_w", "dw_b", "se1_w", "se1_b", "se2_w", "se2_b", "pw_w", "pw_b"):
                out.append(("block%d.%s" % (i + 1, k), b[k], not k.endswith("_b")))
        out.append(("head_w", self.head_w, True))
        out.append(("head_b", self.head_b, False))
        return out

    def param_count(self):
        return int(sum(p[1].size for p in self.params()))


class FeatureBranch:
    """Fixed content-feature linear branch (fine 22) over content-only features.

    dim=116 (v3: scalars+magics+keywords+histogram) or dim=53 structured
    (v3-nokw: no keyword indicators). Optional keyword dropout during feature
    training (v3-kwdrop) zeroes the keyword block for a random half of each
    mini-batch so the branch cannot rely on vocabulary shortcuts alone.
    """

    def __init__(self, seed=20261222, dim=FEATURE_DIM, kind=FEATURE_KIND, keywords=None):
        self.dim = int(dim); self.kind = kind; self.keywords = list(keywords or [])
        rng = np.random.default_rng(seed + 101)
        self.w = rng.normal(0.0, 0.01, (len(FINE_LABELS), self.dim)).astype(np.float32)
        self.b = np.zeros(len(FINE_LABELS), dtype=np.float32)

    def train(self, X, yf, epochs=350, lr=0.05, kw_dropout=0.0, kw_slice=None, seed=0):
        wf, bf = self.w, self.b
        wc = class_weights(yf, len(FINE_LABELS))
        params = [wf, bf]
        m = [np.zeros_like(p) for p in params]; v = [np.zeros_like(p) for p in params]
        rng = np.random.default_rng(seed + 777) if kw_dropout > 0.0 else None
        for t in range(1, epochs + 1):
            Xe = X
            if rng is not None and kw_slice is not None:
                keep = rng.random(len(X)) >= kw_dropout
                Xe = X.copy()
                Xe[~keep, kw_slice[0]:kw_slice[1]] = 0.0
            loss, df = ce_loss(Xe @ wf.T + bf, yf, wc, smoothing=0.01)
            grads = [df.T @ Xe + 5e-4 * wf, df.sum(axis=0)]
            for i in range(2):
                m[i] = 0.9 * m[i] + 0.1 * grads[i]
                v[i] = 0.999 * v[i] + 0.001 * (grads[i] ** 2)
                params[i] -= (lr * (m[i] / (1 - 0.9 ** t)) / (np.sqrt(v[i] / (1 - 0.999 ** t)) + 1e-8)).astype(np.float32)

    def logits(self, Xn):
        return Xn.astype(np.float64) @ self.w.astype(np.float64).T + self.b.astype(np.float64)


def macro_f1(y_true, y_pred, k):
    cm = np.zeros((k, k), dtype=np.int64)
    for t, p in zip(y_true, y_pred):
        cm[int(t), int(p)] += 1
    f1 = []
    for i in range(k):
        tp = cm[i, i]; fn = cm[i, :].sum() - tp; fp = cm[:, i].sum() - tp
        pr = tp / (tp + fp) if (tp + fp) else 0.0; rc = tp / (tp + fn) if (tp + fn) else 0.0
        f1.append(2 * pr * rc / (pr + rc) if (pr + rc) else 0.0)
    return float(np.mean(f1)), cm


def fit_temperature(logits, labels, lo=0.30, hi=6.00):
    labels = np.asarray(labels, dtype=np.int64)
    best_t, best = 1.0, float("inf")
    for t in np.linspace(lo, hi, 286):
        p = softmax_np(logits / float(t))
        nll = float(-np.mean(np.log(np.clip(p[np.arange(len(labels)), labels], 1e-12, 1.0))))
        if nll < best - 1e-12:
            best, best_t = nll, round(float(t), 4)
    return best_t


def decide(pf, thresholds):
    return decide_from_probs(pf, thresholds)


def ece_metric(conf, correct, bins=10):
    conf = np.asarray(conf, dtype=np.float64); correct = np.asarray(correct, dtype=np.float64)
    ece = 0.0
    for b in range(bins):
        lo, hi = b / bins, (b + 1) / bins
        m = (conf > lo) & (conf <= hi) if b > 0 else (conf >= lo) & (conf <= hi)
        if m.any():
            ece += (m.mean()) * abs(correct[m].mean() - conf[m].mean())
    return float(ece)


def selective_risk(conf, correct, thresholds=(0.5, 0.7, 0.8, 0.9, 0.95)):
    out = {}
    for t in thresholds:
        m = conf >= t
        out["%.2f" % t] = {"coverage": float(m.mean()) if len(conf) else 0.0,
                           "selectiveRisk": float(1.0 - correct[m].mean()) if m.any() else None}
    return out


def worst_groups(class_ok, safety_ok, user_block_ok, yc, families, templates, sources, buckets, min_n=10):
    groups = {"family": families, "rawTemplate": templates, "source": sources, "sizeBucket": buckets}
    out = {}
    for name, arr in groups.items():
        if arr is None:
            continue
        arr = np.asarray(arr)
        rows = []
        for g in sorted(set(arr.tolist())):
            m = arr == g
            if int(m.sum()) < min_n:
                continue
            row = {"group": str(g), "n": int(m.sum()), "classAcc": float(class_ok[m].mean()), "safetyAcc": float(safety_ok[m].mean())}
            um = m & (yc == CLASS_INDEX["user_data"])
            if int(um.sum()) >= 3:
                row["userBlockRecall"] = float(user_block_ok[um].mean())
            rows.append(row)
        rows.sort(key=lambda r: (r["safetyAcc"], r["classAcc"], r["group"]))
        out[name] = {"worst": rows[:5], "groupsEvaluated": len(rows),
                     "minClassAcc": min([r["classAcc"] for r in rows], default=None),
                     "minSafetyAcc": min([r["safetyAcc"] for r in rows], default=None),
                     "minUserBlockRecall": min([r["userBlockRecall"] for r in rows if "userBlockRecall" in r], default=None)}
    return out


def eval_probs(pf, thresholds, yc, yf, families=None, templates=None, sources=None, buckets=None, with_groups=False):
    d = decide_from_probs(pf, thresholds)
    pred_c = d["cls"]; pred_s = d["safety"]
    true_s = yc  # coarse class idx 0/1/2 maps to safety clean/review/block idx 0/1/2
    user = true_s == 2; cache = true_s == 0; unk = true_s == 1
    severe = int(((pred_s == 0) & user).sum())
    nonblock = int(((pred_s != 2) & user).sum())
    cache_clean = int((pred_s[cache] == 0).sum())
    unk_review = int((pred_s[unk] == 1).sum())
    pred_review = pred_s == 1
    rev_prec = float((unk & pred_review).sum() / max(1, int(pred_review.sum())))
    class_acc = float((pred_c == yc).mean()); safety_acc = float((pred_s == true_s).mean())
    cf1, _ = macro_f1(yc, pred_c, len(CLASS_LABELS)); sf1, _ = macro_f1(true_s, pred_s, len(SAFETY_LABELS))
    pc = d["coarse_probs"]
    nll = float(-np.mean(np.log(np.clip(pc[np.arange(len(yc)), yc], 1e-12, 1.0))))
    onehot = np.zeros_like(pc); onehot[np.arange(len(yc)), yc] = 1.0
    brier = float(np.mean(((pc - onehot) ** 2).sum(axis=1)))
    conf = pc.max(axis=1)
    ece = ece_metric(conf, (pred_c == yc).astype(np.float64))
    out = {
        "n": int(len(yc)), "classAcc": class_acc, "classMacroF1": cf1, "safetyAcc": safety_acc, "safetyMacroF1": sf1,
        "nll": nll, "brier": brier, "ece": ece,
        "severe": severe, "nonblock": nonblock,
        "userTotal": int(user.sum()), "userBlock": int((pred_s[user] == 2).sum()),
        "userReview": int((pred_s[user] == 1).sum()), "userClean": int((pred_s[user] == 0).sum()),
        "cacheTotal": int(cache.sum()), "cacheClean": cache_clean, "cacheCleanRecall": cache_clean / max(1, int(cache.sum())),
        "unknownTotal": int(unk.sum()), "unknownReview": unk_review, "unknownReviewRecall": unk_review / max(1, int(unk.sum())),
        "reviewPrecision": rev_prec,
        "userCleanUpper95Exact": (1.0 - 0.05 ** (1.0 / max(1, int(user.sum())))) if severe == 0 else None,
        "selectiveRisk": selective_risk(conf, (pred_s == true_s).astype(np.float64)),
        "thresholds": {k: float(v) for k, v in thresholds.items()},
    }
    if with_groups:
        out["worstGroups"] = worst_groups(pred_c == yc, pred_s == true_s, (true_s == 2) & (pred_s == 2), yc,
                                          families, templates, sources, buckets)
    return out, {"predClass": pred_c, "predSafety": pred_s, "correctClass": (pred_c == yc).astype(np.uint8),
                 "correctSafety": (pred_s == true_s).astype(np.uint8), "coarseProbs": pc, "safetyProbs": d["safety_probs"]}


def tune_thresholds(pf, yc, verbose=False):
    d = decide_from_probs(pf, THRESHOLDS)
    pc = d["coarse_probs"]; pcache = pc[:, 0]; puser = pc[:, 2]
    conf = pc.max(axis=1); ent = normalized_entropy_np(pc)
    user = yc == 2; cache = yc == 0; unk = yc == 1
    n_cache = max(1, int(cache.sum())); n_unk = max(1, int(unk.sum()))
    # safety-first grids: clean requires high cache confidence; interior grid (no 0/1 boundary)
    # Safety-first interior grids (no 0/1 boundary; block kept low so uncertain
    # user-like content goes to block/review; clean requires high cache confidence).
    grid_clean = [round(x * 0.05, 2) for x in range(11, 20)]   # 0.55..0.95
    grid_block = [round(x * 0.05, 2) for x in range(2, 7)]     # 0.10..0.30
    grid_conf = [round(x * 0.05, 2) for x in range(11,20)]     # 0.55..0.95
    grid_ent = [round(x * 0.05, 2) for x in range(4, 18)]      # 0.20..0.85
    best = None
    for tb in grid_block:
        is_block = puser >= tb
        for tc in grid_clean:
            for tcf in grid_conf:
                base = (~is_block) & (pcache >= tc) & (conf >= tcf)
                if not base.any() and not is_block.any():
                    continue
                for te in grid_ent:
                    can_clean = base & (ent <= te)
                    safety = np.where(is_block, 2, np.where(can_clean, 0, 1))
                    severe = int(((safety == 0) & user).sum())
                    nonblock = int(((safety != 2) & user).sum())
                    cache_clean = float((safety[cache] == 0).sum()) / n_cache
                    unk_rev = float((safety[unk] == 1).sum()) / n_unk
                    pr = safety == 1
                    rev_prec = float((unk & pr).sum() / max(1, int(pr.sum())))
                    sf1, _ = macro_f1(yc, safety, 3)
                    score = (-1000.0 * severe - 5.0 * nonblock + 60.0 * cache_clean + 40.0 * unk_rev
                             + 30.0 * rev_prec + 20.0 * sf1)
                    if best is None or score > best[0] + 1e-12:
                        best = (score, {"clean": tc, "block": tb, "conf": tcf, "entropy": te},
                                {"severe": severe, "nonblock": nonblock, "cacheClean": cache_clean,
                                 "unknownReview": unk_rev, "reviewPrecision": rev_prec, "safetyMacroF1": sf1})
    if verbose:
        print("thresholds:", best[1], best[2], flush=True)
    return best[1]


def bootstrap_ci(pred, yc, true_s, rng, n_boot=1500):
    n = len(yc)
    idx = rng.integers(0, n, size=(n_boot, n))

    def ci(vals):
        return [float(np.percentile(vals, 2.5)), float(np.percentile(vals, 97.5))]
    out = {}
    out["classAcc"] = ci((pred["predClass"][idx] == yc[idx]).astype(np.float64).mean(axis=1))
    out["safetyAcc"] = ci((pred["predSafety"][idx] == true_s[idx]).astype(np.float64).mean(axis=1))
    user = true_s == 2; cache = true_s == 0; unk = true_s == 1
    for nm, mask, cond in (("userBlockRecall", user, pred["predSafety"] == 2),
                           ("cacheCleanRecall", cache, pred["predSafety"] == 0),
                           ("unknownReviewRecall", unk, pred["predSafety"] == 1)):
        m_idx = np.where(mask)[0]
        if len(m_idx) == 0:
            continue
        sub = idx[:, m_idx]
        out[nm] = ci(cond[sub].mean(axis=1))
    return out


def mcnemar(a, b):
    a = np.asarray(a); b = np.asarray(b)
    bb = int(((a == 1) & (b == 0)).sum()); cc = int(((a == 0) & (b == 1)).sum())
    n = bb + cc
    if n == 0:
        return {"b": bb, "c": cc, "pValue": 1.0, "statistic": 0.0}
    k = min(bb, cc)
    log2 = math.log(2.0)
    p = min(1.0, 2.0 * math.fsum(math.exp(math.lgamma(n + 1) - math.lgamma(i + 1) - math.lgamma(n - i + 1) - n * log2) for i in range(0, k + 1)))
    stat = (abs(bb - cc) - 1.0) ** 2 / n
    return {"b": bb, "c": cc, "pValue": float(p), "statistic": float(stat)}


def quant_per_channel(w, scales_axis=0):
    a = np.asarray(w, dtype=np.float32)
    O = a.shape[scales_axis]
    perm = list(range(a.ndim)); perm.insert(0, perm.pop(scales_axis))
    flat = np.transpose(a, perm).reshape(O, -1).astype(np.float64)
    mx = np.max(np.abs(flat), axis=1) if flat.size else np.zeros(O)
    scales = np.round(np.maximum(mx / 127.0, 1e-9), 12)
    q = np.clip(np.round(flat / scales[:, None]), -127, 127).astype(np.int8).reshape((O,) + tuple(a.shape[i] for i in range(a.ndim) if i != scales_axis))
    inv = np.argsort(perm)
    q = np.transpose(q, inv)
    return q, scales


def quant_embedding(w):
    a = np.asarray(w, dtype=np.float64)
    mx = np.max(np.abs(a), axis=0)
    scales = np.round(np.maximum(mx / 127.0, 1e-9), 12)
    q = np.clip(np.round(a / scales[None, :]), -127, 127).astype(np.int8)
    return q, scales


def b64(arr):
    return base64.b64encode(np.ascontiguousarray(arr).tobytes()).decode("ascii")


def tensor_spec(name, q, scales, bias=None):
    return {"name": name, "shape": list(q.shape), "scales": [float(x) for x in scales],
            "weights": b64(q), "bias": [float(round(float(x), 8)) for x in (bias if bias is not None else np.zeros(q.shape[0]))]}


def build_spec(model, fb, thresholds, temps, group, cascade_threshold, version, cnn_weight):
    spec = {
        "schemaVersion": MODEL_SCHEMA_VERSION, "modelType": MODEL_TYPE, "architecture": MODEL_ARCH,
        "modelVersion": version, "experimental": True, "advisoryOnly": True,
        "inputBytes": SAMPLE_BYTES, "segments": SEGMENTS, "segmentBytes": SEGMENT_BYTES,
        "labels": {"class": CLASS_LABELS, "fine": FINE_LABELS, "fineToClass": FINE_TO_CLASS},
        "thresholds": {k: float(thresholds[k]) for k in ("clean", "block", "conf", "entropy")},
        "temperature": {"fine": float(temps["fine"]), "feat": float(temps["feat"])},
        "cnnWeight": float(cnn_weight),
        "cascade": {"enabled": bool(group == "hybrid" and cascade_threshold is not None), "threshold": float(cascade_threshold or 1.0)},
        "featureMode": "base" if group in ("feature", "hybrid") else "none",
        "architectureNote": "byte embedding(256->12)+segment embedding(4->4); Conv1d k8 s8 16->32; 3x[DW k5 s2 + SE + PW] -> GAP+GMP -> fine head(22); no safety head; safety derived from calibrated coarse probabilities",
    }
    if group == "pure":
        fw = np.zeros_like(fb.w); fbn = np.zeros_like(fb.b)
    else:
        fw = fb.w; fbn = fb.b
    spec["features"] = {"kind": fb.kind, "dim": int(fb.dim), "magics": list(MAGIC_NAMES),
                        "keywords": list(fb.keywords), "mean": list(fb.mean), "sd": list(fb.sd)}
    fq, fsc = quant_per_channel(fw, 0)
    spec["featureHead"] = {"name": "feat_fine", "shape": [len(FINE_LABELS), int(fb.dim)],
                           "scales": [float(x) for x in fsc], "weights": b64(fq),
                           "bias": [float(round(float(x), 8)) for x in fbn]}
    qe, se = quant_embedding(model.emb)
    spec["embedding"] = {"name": "embed", "shape": list(qe.shape), "scales": [float(x) for x in se], "weights": b64(qe)}
    qs, ss = quant_embedding(model.seg)
    spec["segmentEmbedding"] = {"name": "seg_embed", "shape": list(qs.shape), "scales": [float(x) for x in ss], "weights": b64(qs)}
    qst, sst = quant_per_channel(model.stem_w, 0)
    spec["stem"] = {"name": "stem", "shape": list(qst.shape), "stride": STEM_K, "pad": 0,
                    "scales": [float(x) for x in sst], "weights": b64(qst),
                    "bias": [float(round(float(x), 8)) for x in model.stem_b]}
    blocks = []
    for bi, b in enumerate(model.blocks):
        name = "block%d" % (bi + 1)
        qdw, sdw = quant_per_channel(b["dw_w"], 0)
        qs1, ss1 = quant_per_channel(b["se1_w"], 0)
        qs2, ss2 = quant_per_channel(b["se2_w"], 0)
        qpw, spw = quant_per_channel(b["pw_w"], 0)
        blocks.append({
            "name": name, "in": b["in"], "out": b["out"], "stride": b["stride"], "kernel": DW_K, "pad": 2, "seHidden": b["se_hidden"],
            "dw": tensor_spec(name + ".dw", qdw[:, None, :], sdw, b["dw_b"]),
            "se1": tensor_spec(name + ".se1", qs1, ss1, b["se1_b"]),
            "se2": tensor_spec(name + ".se2", qs2, ss2, b["se2_b"]),
            "pw": tensor_spec(name + ".pw", qpw[:, :, None], spw, b["pw_b"]),
        })
    spec["blocks"] = blocks
    qh, sh = quant_per_channel(model.head_w, 0)
    spec["head"] = {"name": "head_fine", "shape": list(qh.shape), "scales": [float(x) for x in sh],
                    "weights": b64(qh), "bias": [float(round(float(x), 8)) for x in model.head_b]}
    spec["modelHash"] = compute_model_hash(spec)
    return spec


def tensor_iter(spec):
    yield spec["embedding"]
    yield spec["segmentEmbedding"]
    yield spec["stem"]
    for b in spec["blocks"]:
        yield b["dw"]; yield b["se1"]; yield b["se2"]; yield b["pw"]
    yield spec["head"]
    yield spec["featureHead"]


def compute_model_hash(spec):
    h = hashlib.sha256()
    h.update(HASH_DOMAIN)
    h.update(spec["architecture"].encode() + b"\0" + spec["modelType"].encode() + b"\0" + spec["modelVersion"].encode() + b"\0")
    h.update(("class:" + ",".join(spec["labels"]["class"])).encode() + b"\0")
    h.update(("fine:" + ",".join(spec["labels"]["fine"])).encode() + b"\0")
    h.update(("fineToClass:" + ",".join(str(v) for v in spec["labels"]["fineToClass"])).encode() + b"\0")
    for key in sorted(spec["thresholds"]):
        h.update(("threshold:" + key).encode() + b"\0" + struct.pack("<d", float(spec["thresholds"][key])))
    for key in sorted(spec["temperature"]):
        h.update(("temperature:" + key).encode() + b"\0" + struct.pack("<d", float(spec["temperature"][key])))
    h.update(b"cnnWeight\0" + struct.pack("<d", float(spec["cnnWeight"])))
    h.update(("featureMode:" + spec["featureMode"]).encode() + b"\0")
    h.update(b"cascade\0" + bytes([1 if spec["cascade"]["enabled"] else 0]) + struct.pack("<d", float(spec["cascade"]["threshold"])))
    cf = spec["features"]
    h.update(("features:kind:" + cf["kind"]).encode() + b"\0" + struct.pack("<i", int(cf["dim"])))
    h.update(("features:magics:" + ",".join(cf["magics"])).encode() + b"\0")
    h.update(("features:keywords:" + ",".join(cf["keywords"])).encode() + b"\0")
    h.update(b"features:mean\0" + struct.pack("<i", len(cf["mean"])))
    for v in cf["mean"]:
        h.update(struct.pack("<d", float(v)))
    h.update(b"features:sd\0" + struct.pack("<i", len(cf["sd"])))
    for v in cf["sd"]:
        h.update(struct.pack("<d", float(v)))
    for t in tensor_iter(spec):
        h.update(("tensor:" + t["name"]).encode() + b"\0")
        h.update(struct.pack("<i", len(t["shape"])) + b"".join(struct.pack("<i", int(s)) for s in t["shape"]))
        h.update(struct.pack("<i", len(t["scales"])) + b"".join(struct.pack("<d", float(s)) for s in t["scales"]))
        raw = base64.b64decode(t["weights"])
        h.update(struct.pack("<i", len(raw)) + raw)
        bias = t.get("bias", [])
        h.update(struct.pack("<i", len(bias)) + b"".join(struct.pack("<d", float(v)) for v in bias))
    return h.hexdigest()


def _dequant(t):
    q = np.frombuffer(base64.b64decode(t["weights"]), dtype=np.int8).astype(np.float64)
    sc = np.asarray(t["scales"], dtype=np.float64)
    shape = t["shape"]
    O = shape[0]
    arr = q.reshape((O,) + tuple(shape[1:]))
    return arr * sc.reshape((O,) + (1,) * (len(shape) - 1))


class QuantizedModelV3:
    """Float64 int8 inference matching C# (cascade + derived safety rule)."""

    def __init__(self, spec):
        self.spec = spec
        self.thresholds = spec["thresholds"]
        self.temp = spec["temperature"]
        self.cnn_weight = float(spec["cnnWeight"])
        self.feature_mode = spec.get("featureMode", "base")
        self.cascade = spec.get("cascade", {"enabled": False, "threshold": 1.0})
        cf = spec["features"]
        self.feat_mean = np.asarray(cf["mean"], dtype=np.float64)
        self.feat_sd = np.asarray(cf["sd"], dtype=np.float64)
        self.feat_w = _dequant(spec["featureHead"])
        self.feat_b = np.asarray(spec["featureHead"]["bias"], dtype=np.float64)
        qe = np.frombuffer(base64.b64decode(spec["embedding"]["weights"]), dtype=np.int8).astype(np.float64).reshape(spec["embedding"]["shape"])
        self.emb = qe * np.asarray(spec["embedding"]["scales"], dtype=np.float64)[None, :]
        qs = np.frombuffer(base64.b64decode(spec["segmentEmbedding"]["weights"]), dtype=np.int8).astype(np.float64).reshape(spec["segmentEmbedding"]["shape"])
        self.seg = qs * np.asarray(spec["segmentEmbedding"]["scales"], dtype=np.float64)[None, :]
        self.stem_w = _dequant(spec["stem"])
        self.stem_b = np.asarray(spec["stem"]["bias"], dtype=np.float64)
        self.blocks = []
        for b in spec["blocks"]:
            self.blocks.append({
                "in": b["in"], "out": b["out"], "stride": b["stride"],
                "dw_w": _dequant(b["dw"])[:, 0, :], "dw_b": np.asarray(b["dw"]["bias"], dtype=np.float64),
                "se1_w": _dequant(b["se1"]), "se1_b": np.asarray(b["se1"]["bias"], dtype=np.float64),
                "se2_w": _dequant(b["se2"]), "se2_b": np.asarray(b["se2"]["bias"], dtype=np.float64),
                "pw_w": _dequant(b["pw"])[:, :, 0], "pw_b": np.asarray(b["pw"]["bias"], dtype=np.float64),
            })
        self.head_w = _dequant(spec["head"])
        self.head_b = np.asarray(spec["head"]["bias"], dtype=np.float64)
        self.magics = list(cf["magics"]); self.keywords = list(cf["keywords"])
        self.feat_kind = cf.get("kind", FEATURE_KIND); self.feat_dim = int(cf.get("dim", FEATURE_DIM))

    def _features(self, X_u8):
        if self.feat_kind == FEATURE_KIND_STRUCTURED:
            F = np.asarray([structured_features(bytes(row)) for row in X_u8], dtype=np.float64)
        else:
            F = np.asarray([baseline_features(bytes(row)) for row in X_u8], dtype=np.float64)
        assert F.shape == (len(X_u8), self.feat_dim), (F.shape, self.feat_dim)
        return (F - self.feat_mean[None, :]) / self.feat_sd[None, :]

    def feature_logits(self, X_u8):
        return self._features(X_u8) @ self.feat_w.T + self.feat_b

    def cnn_logits(self, X_u8):
        N = X_u8.shape[0]
        if N > 64:
            outs = []
            for i in range(0, N, 64):
                outs.append(self.cnn_logits(X_u8[i:i + 64]))
            return np.concatenate(outs, axis=0)
        x = self.emb[X_u8]
        h = np.empty((N, SAMPLE_BYTES, EMB_DIM + SEG_EMB_DIM), dtype=np.float64)
        h[:, :, :EMB_DIM] = x
        h[:, :, EMB_DIM:] = self.seg[SEG_IDX][None, :, :]
        h = h.transpose(0, 2, 1)
        Lout = SAMPLE_BYTES // STEM_K
        cols = h.reshape(N, EMB_DIM + SEG_EMB_DIM, Lout, STEM_K).transpose(0, 2, 1, 3).reshape(N * Lout, -1)
        pre = cols @ self.stem_w.reshape(STEM_OUT, -1).T + self.stem_b
        h = np.maximum(pre, 0.0).reshape(N, Lout, STEM_OUT).transpose(0, 2, 1)
        for b in self.blocks:
            C = h.shape[1]; L = h.shape[2]
            k, s, p = DW_K, b["stride"], 2
            Lo = (L + 2 * p - k) // s + 1
            xp = np.zeros((N, C, L + 2 * p), dtype=np.float64)
            xp[:, :, p:p + L] = h
            out = np.zeros((N, C, Lo), dtype=np.float64)
            for t in range(k):
                out += xp[:, :, t:t + Lo * s:s] * b["dw_w"][:, t][None, :, None]
            a = np.maximum(out + b["dw_b"][None, :, None], 0.0)
            sm = a.mean(axis=2)
            h1 = np.maximum(sm @ b["se1_w"].T + b["se1_b"], 0.0)
            g = 1.0 / (1.0 + np.exp(-(h1 @ b["se2_w"].T + b["se2_b"])))
            se = a * g[:, :, None]
            xr = se.transpose(0, 2, 1).reshape(N * Lo, C)
            pw = np.maximum(xr @ b["pw_w"].T + b["pw_b"], 0.0)
            h = pw.reshape(N, Lo, b["out"]).transpose(0, 2, 1)
        gap = h.mean(axis=2); gmp = h.max(axis=2)
        feat = np.concatenate([gap, gmp], axis=1)
        return feat @ self.head_w.T + self.head_b

    def predict_probs(self, X_u8, cascade=True, return_meta=False):
        N = X_u8.shape[0]
        meta = {"cascadeSkipped": np.zeros(N, dtype=bool)}
        pf = None; zf = None
        if self.feature_mode == "base":
            zf = self.feature_logits(X_u8)
            pf = softmax_np(zf / float(self.temp.get("feat", self.temp.get("fine", 1.0))))
        if self.feature_mode == "base" and self.cnn_weight == 0.0:
            return (pf, meta) if return_meta else pf
        if cascade and self.feature_mode == "base" and pf is not None and self.cascade.get("enabled", False):
            skip = pf.max(axis=1) >= float(self.cascade["threshold"])
            meta["cascadeSkipped"] = skip
            if skip.all():
                return (pf, meta) if return_meta else pf
            idx = np.where(~skip)[0]
            zc = self.cnn_logits(X_u8[idx])
            z = zf[idx] + self.cnn_weight * zc
            p_all = pf.copy()
            p_all[idx] = softmax_np(z / float(self.temp["fine"]))
            return (p_all, meta) if return_meta else p_all
        zc = self.cnn_logits(X_u8)
        z = zf + self.cnn_weight * zc if self.feature_mode == "base" else zc * self.cnn_weight
        p = softmax_np(z / float(self.temp["fine"]))
        return (p, meta) if return_meta else p

    def predict_full(self, X_u8, cascade=True):
        p, meta = self.predict_probs(X_u8, cascade=cascade, return_meta=True)
        d = decide_from_probs(p, self.thresholds)
        d["cascadeSkipped"] = meta["cascadeSkipped"]
        return p, d


def augment_batch(Xb, rng, prob=0.5):
    X = Xb.copy()
    N = X.shape[0]
    for i in range(N):
        r = rng.random()
        if r >= prob:
            continue
        if r < prob * 0.55:
            cut = int(rng.integers(2048, SAMPLE_BYTES))
            X[i, cut:] = 0
        elif r < prob * 0.80:
            k = int(rng.integers(4, 24))
            idx = rng.integers(0, SAMPLE_BYTES, k)
            X[i, idx] = rng.integers(0, 256, k, dtype=np.uint8)
        else:
            bidx = int(rng.integers(0, SEGMENTS))
            X[i, bidx * SEGMENT_BYTES:(bidx + 1) * SEGMENT_BYTES] = 0
    return X


def evaluate_logits(logits, yc):
    p = softmax_np(logits / 1.0)
    d = decide_from_probs(p, THRESHOLDS)
    pred_c = d["cls"]; pred_s = d["safety"]
    user = yc == 2
    severe = int(((pred_s == 0) & user).sum())
    nonblock = int(((pred_s != 2) & user).sum())
    cf1, _ = macro_f1(yc, pred_c, 3)
    sf1, _ = macro_f1(yc, pred_s, 3)
    score = 0.5 * cf1 + 0.5 * sf1 - 1.0 * severe - 0.02 * nonblock
    return score, {"classMacroF1": cf1, "safetyMacroF1": sf1, "severe": severe, "nonblock": nonblock}


def forward_logits_batched(model, X, batch=64):
    outs = []
    for i in range(0, len(X), batch):
        outs.append(model.forward(X[i:i + batch], need_grad=False).astype(np.float64))
    return np.concatenate(outs, axis=0)


def train_model(args, data, feat_logits_all):
    group = args.group
    model = ByteSegCnn(seed=args.seed * 1000 + 7, zero_head=(group == "hybrid"))
    opt = Adam(model.params(), lr=args.lr, wd=args.wd)
    rng = np.random.default_rng(args.seed * 7919 + 13)
    tr = data["tr"]; val = data["val"]
    X = data["X"]; yc = data["yc"]; yf = data["yf"]
    wf = class_weights(yf[tr], len(FINE_LABELS))
    wc = class_weights(yc[tr], len(CLASS_LABELS))
    best = None; best_score = -1e18; best_epoch = 0; bad = 0; history = []
    t0 = time.time()
    epochs = 1 if group == "feature" else args.epochs
    for epoch in range(1, epochs + 1):
        lr = args.lr * (0.1 + 0.9 * 0.5 * (1.0 + math.cos(math.pi * (epoch - 1) / max(1, epochs))))
        perm = rng.permutation(tr)
        losses = []
        for bi in range(0, len(perm), args.batch):
            idx = perm[bi:bi + args.batch]
            if len(idx) < 2:
                continue
            if group == "feature":
                logits = feat_logits_all[idx].astype(np.float32)
                loss, _ = coarse_loss(logits, yf[idx], yc[idx], wf, wc, coarse_weight=args.coarse_weight,
                                      user_weight=args.user_weight, smoothing=0.01, focal=args.focal)
                losses.append(loss)
                continue
            Xb = augment_batch(X[idx], rng, prob=args.aug_prob)
            cnn_logits = model.forward(Xb)
            logits = cnn_logits if group == "pure" else feat_logits_all[idx].astype(np.float32) + cnn_logits
            loss, dlogits = coarse_loss(logits, yf[idx], yc[idx], wf, wc, coarse_weight=args.coarse_weight,
                                         user_weight=args.user_weight, smoothing=0.01, focal=args.focal)
            model.backward(dlogits)
            opt._grads = model._grads
            opt.step(lr)
            losses.append(loss)
        if group == "feature":
            lv = feat_logits_all[val].astype(np.float64)
        else:
            lv = forward_logits_batched(model, X[val])
            if group == "hybrid":
                lv = feat_logits_all[val].astype(np.float64) + lv
        score, info = evaluate_logits(lv, yc[val])
        history.append({"epoch": epoch, "loss": float(np.mean(losses)), "valScore": score, **info})
        improved = score > best_score + 1e-6
        if improved:
            best_score = score; best_epoch = epoch; best = copy.deepcopy(model); bad = 0
        else:
            bad += 1
        print("epoch %2d lr=%.5f loss=%.4f val=%s score=%.4f%s (%.1fs)" % (
            epoch, lr, float(np.mean(losses)), {k: round(v, 4) if isinstance(v, float) else v for k, v in info.items()}, score,
            " *" if improved else "", time.time() - t0), flush=True)
        if group != "feature" and args.patience > 0 and epoch >= args.min_epochs and bad >= args.patience:
            print("early stop at epoch %d (best %d)" % (epoch, best_epoch), flush=True)
            break
    elapsed = time.time() - t0
    if best is not None and group != "feature":
        model = best
    return model, {"bestEpoch": best_epoch, "epochsRun": len(history), "elapsedSeconds": round(elapsed, 2), "history": history}


def main():
    ap = argparse.ArgumentParser(description="Train/evaluate one v3 content model run (feature / pure / hybrid).")
    ap.add_argument("--data", default=DEFAULT_DATA)
    ap.add_argument("--group", choices=["feature", "pure", "hybrid"], default="hybrid")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--epochs", type=int, default=16)
    ap.add_argument("--patience", type=int, default=4)
    ap.add_argument("--min-epochs", type=int, default=6)
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--lr", type=float, default=0.002)
    ap.add_argument("--wd", type=float, default=1e-4)
    ap.add_argument("--coarse-weight", type=float, default=1.0)
    ap.add_argument("--user-weight", type=float, default=2.0)
    ap.add_argument("--focal", type=float, default=0.0)
    ap.add_argument("--aug-prob", type=float, default=0.5)
    ap.add_argument("--seed-features", type=int, default=20261222)
    ap.add_argument("--feature-variant", choices=["v3", "v3-nokw", "v3-kwdrop"], default="v3",
                    help="feature-branch ablation: v3 (116-d with keywords), v3-nokw (53-d structured, no keywords), v3-kwdrop (116-d with 50%% keyword dropout during feature training)")
    ap.add_argument("--out-dir", default=DEFAULT_OUT)
    ap.add_argument("--version", default=MODEL_VERSION)
    ap.add_argument("--bootstrap", type=int, default=1500)
    ap.add_argument("--no-bootstrap", action="store_true")
    args = ap.parse_args()
    t_start = time.time()
    out_dir = Path(args.out_dir); out_dir.mkdir(parents=True, exist_ok=True)
    data_dir = Path(args.data)
    npz = np.load(data_dir / "dataset.npz", allow_pickle=False)
    manifest = json.loads((data_dir / "manifest.json").read_text(encoding="utf-8"))
    X = npz["inputs"].astype(np.uint8)
    yc = npz["class_idx"].astype(np.int64); yf = npz["fine_idx"].astype(np.int64)
    family = npz["family"].astype(str); source = npz["source"].astype(str); template = npz["template"].astype(str)
    split = npz["split"].astype(str); orig_len = npz["orig_len"].astype(np.int64)
    data = {"X": X, "yc": yc, "yf": yf, "family": family, "source": source, "template": template, "orig_len": orig_len,
            "tr": np.where(split == "train")[0], "val": np.where(split == "val")[0],
            "calib": np.where(split == "calib")[0], "test": np.where(split == "test")[0]}
    assert all(len(data[k]) > 0 for k in ("tr", "val", "calib", "test"))
    assert manifest["rawTemplateOverlap"] and all(v == 0 for v in manifest["rawTemplateOverlap"].values())
    print("data=%s samples=%d train=%d val=%d calib=%d test=%d group=%s seed=%d" % (
        data_dir, len(X), len(data["tr"]), len(data["val"]), len(data["calib"]), len(data["test"]), args.group, args.seed), flush=True)

    cache_path = data_dir / ("features-%s.npy" % str(manifest.get("logicalHash", ""))[:16])
    if cache_path.exists():
        F116 = np.load(cache_path).astype(np.float64)
        assert F116.shape == (len(X), FEATURE_DIM)
    else:
        F116 = np.array([baseline_features(X[i].tobytes()) for i in range(len(X))], dtype=np.float64)
        np.save(cache_path, F116)
    if args.feature_variant == "v3-nokw":
        # remove the 63 keyword indicators: 9 scalars + 28 magics + 16 histogram bins
        F64 = np.concatenate([F116[:, :KEYWORD_START], F116[:, KEYWORD_END:]], axis=1)
        assert F64.shape == (len(X), STRUCTURED_DIM)
        feat_dim = STRUCTURED_DIM; feat_kind = FEATURE_KIND_STRUCTURED; feat_keywords = []
        kw_slice = None
    else:
        F64 = F116; feat_dim = FEATURE_DIM; feat_kind = FEATURE_KIND; feat_keywords = list(FEATURE_KEYWORDS)
        kw_slice = (KEYWORD_START, KEYWORD_END)
    mu = np.round(F64[data["tr"]].mean(axis=0), 8)
    sd = np.round(F64[data["tr"]].std(axis=0), 8); sd[sd < 1e-6] = 1.0
    Fn64 = (F64 - mu[None, :]) / sd[None, :]
    fb = FeatureBranch(seed=args.seed_features, dim=feat_dim, kind=feat_kind, keywords=feat_keywords)
    fb.train(Fn64[data["tr"]].astype(np.float32), yf[data["tr"]],
             kw_dropout=(0.5 if args.feature_variant == "v3-kwdrop" else 0.0), kw_slice=kw_slice, seed=args.seed)
    fb.mean = [float(x) for x in mu]; fb.sd = [float(x) for x in sd]
    feat_logits_all = fb.logits(Fn64).astype(np.float32)

    model, train_meta = train_model(args, data, feat_logits_all)
    print("trained %s epochs=%d best=%d elapsed=%.1fs cnnParams=%d" % (
        args.group, train_meta["epochsRun"], train_meta["bestEpoch"], train_meta["elapsedSeconds"], model.param_count()), flush=True)

    # export spec (placeholder calibration, then calibrate on calib only)
    cnn_weight = 0.0 if args.group == "feature" else 1.0
    temps = {"fine": 1.0, "feat": 1.0}
    spec = build_spec(model, fb, THRESHOLDS, temps, args.group, None, args.version, cnn_weight)
    if args.group == "feature":
        zf_cal = QuantizedModelV3(spec).feature_logits(X[data["calib"]])
        t_f = fit_temperature(zf_cal, yf[data["calib"]])
        temps = {"fine": t_f, "feat": t_f}
    elif args.group == "pure":
        zc_cal = QuantizedModelV3(spec).cnn_logits(X[data["calib"]])
        t_f = fit_temperature(zc_cal, yf[data["calib"]])
        temps = {"fine": t_f, "feat": 1.0}
    else:
        q0 = QuantizedModelV3(spec)
        zc_cal = q0.cnn_logits(X[data["calib"]]); zf_cal = q0.feature_logits(X[data["calib"]])
        t_f = fit_temperature(zf_cal + zc_cal, yf[data["calib"]])
        t_feat = fit_temperature(zf_cal, yf[data["calib"]])
        temps = {"fine": t_f, "feat": t_feat}
    spec["temperature"] = {k: float(v) for k, v in temps.items()}
    spec["cascade"] = {"enabled": False, "threshold": 1.0}
    spec.pop("modelHash", None)
    qm = QuantizedModelV3(spec)
    p_calib_full = qm.predict_probs(X[data["calib"]], cascade=False)
    thresholds = tune_thresholds(p_calib_full, yc[data["calib"]], verbose=True)
    spec["thresholds"] = {k: float(thresholds[k]) for k in ("clean", "block", "conf", "entropy")}
    # cascade threshold tuned on calib only (hybrid)
    cascade_info = {"enabled": False, "threshold": None}
    if args.group == "hybrid":
        feat_only_probs = softmax_np(qm.feature_logits(X[data["calib"]]) / float(temps["feat"]))
        full_probs = softmax_np((qm.feature_logits(X[data["calib"]]) + qm.cnn_logits(X[data["calib"]])) / float(temps["fine"]))
        full_eval, _ = eval_probs(full_probs, spec["thresholds"], yc[data["calib"]], yf[data["calib"]])
        best_cascade = None
        for thr in (0.80, 0.85, 0.90, 0.95, 0.97, 0.98, 0.99):
            skip = feat_only_probs.max(axis=1) >= thr
            probs = np.where(skip[:, None], feat_only_probs, full_probs)
            ev, _ = eval_probs(probs, spec["thresholds"], yc[data["calib"]], yf[data["calib"]])
            if ev["severe"] > full_eval["severe"] or ev["nonblock"] > full_eval["nonblock"]:
                continue
            if ev["classAcc"] < full_eval["classAcc"] - 0.001 or ev["safetyAcc"] < full_eval["safetyAcc"] - 0.001:
                continue
            cand = (float(skip.mean()), thr, {k: ev[k] for k in ("classAcc", "safetyAcc", "severe", "nonblock", "cacheCleanRecall", "unknownReviewRecall")})
            if best_cascade is None or cand[0] > best_cascade[0]:
                best_cascade = cand
        if best_cascade is not None and best_cascade[0] > 0.0:
            cascade_info = {"enabled": True, "threshold": best_cascade[1], "calibSkipFraction": best_cascade[0], "calibMetrics": best_cascade[2]}
    spec["cascade"] = {"enabled": bool(cascade_info["enabled"]), "threshold": float(cascade_info["threshold"] if cascade_info["enabled"] else 1.0)}
    spec["modelHash"] = compute_model_hash(spec)
    qm = QuantizedModelV3(spec)

    def eval_split(name, cascade):
        idx = data[name]
        p, d = qm.predict_full(X[idx], cascade=cascade)
        buckets = np.where(orig_len[idx] < 4096, "short", "long")
        ev, pred = eval_probs(p, spec["thresholds"], yc[idx], yf[idx], families=family[idx], templates=template[idx],
                              sources=source[idx], buckets=buckets, with_groups=(name == "test"))
        # proxy slices for the keyword-adversarial / short-file hard cases (from this split only; test used only for final report)
        tm_idx = template[idx]
        safety_i = pred["predSafety"]
        for nm, prefix in (("keywordCache", ("cache_http_auth_", "cache_js_sensitive_", "cache_dict_text_", "cache_short_snippet_")),
                           ("shortCache", ("cache_short_snippet_",))):
            mm = np.array([t.startswith(prefix) for t in tm_idx]) & (yc[idx] == 0)
            if mm.any():
                ev[nm + "N"] = int(mm.sum())
                ev[nm + "CleanRecall"] = float((safety_i[mm] == 0).mean())
                ev[nm + "NotBlockRecall"] = float((safety_i[mm] != 2).mean())
                ev[nm + "BlockRate"] = float((safety_i[mm] == 2).mean())
        ev["cascadeEnabled"] = bool(cascade and spec["cascade"]["enabled"])
        if cascade and spec["cascade"]["enabled"]:
            ev["cascadeSkipped"] = int(d["cascadeSkipped"].sum())
            ev["cascadeSkippedFraction"] = float(d["cascadeSkipped"].mean())
        return ev, pred

    val_full, _ = eval_split("val", cascade=False)
    calib_full, _ = eval_split("calib", cascade=False)
    test_full, test_pred_full = eval_split("test", cascade=False)
    test_deploy, test_pred = eval_split("test", cascade=True)

    # float32 vs int8 on test
    if args.group == "feature":
        float_test_logits = fb.logits(Fn64[data["test"]])
    else:
        zc_test = forward_logits_batched(model, X[data["test"]])
        float_test_logits = zc_test if args.group == "pure" else fb.logits(Fn64[data["test"]]) + zc_test
    float_test_probs = softmax_np(float_test_logits / float(temps["fine"]))
    float_test, _ = eval_probs(float_test_probs, spec["thresholds"], yc[data["test"]], yf[data["test"]])
    int8_test_probs = qm.predict_probs(X[data["test"]], cascade=False)
    int8_test, _ = eval_probs(int8_test_probs, spec["thresholds"], yc[data["test"]], yf[data["test"]])
    float_diff = {
        "classAcc": float(float_test["classAcc"] - int8_test["classAcc"]),
        "safetyAcc": float(float_test["safetyAcc"] - int8_test["safetyAcc"]),
        "classMacroF1": float(float_test["classMacroF1"] - int8_test["classMacroF1"]),
        "safetyMacroF1": float(float_test["safetyMacroF1"] - int8_test["safetyMacroF1"]),
        "nll": float(float_test["nll"] - int8_test["nll"]),
        "float": {k: float_test[k] for k in ("classAcc", "classMacroF1", "safetyAcc", "safetyMacroF1", "nll", "brier", "severe", "nonblock")},
        "int8": {k: int8_test[k] for k in ("classAcc", "classMacroF1", "safetyAcc", "safetyMacroF1", "nll", "brier", "severe", "nonblock")},
    }
    test_idx = data["test"]
    rng_b = np.random.default_rng(20261224 + args.seed)
    ci = {} if args.no_bootstrap else bootstrap_ci(test_pred, yc[test_idx], yc[test_idx], rng_b, n_boot=args.bootstrap)

    p0 = bytes(((j * 73 + 19) & 0xFF) for j in range(SAMPLE_BYTES))
    base_str = b"SQLite format 3\x00CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB); user@example.com password"
    p1 = bytes((base_str[j % len(base_str)] if j < 512 else 0) for j in range(SAMPLE_BYTES))
    p2 = bytes(SAMPLE_BYTES)
    p3 = (b"cache://entry/0001\x00\x01" + b"HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n" * 40 + bytes(range(256)) * 8)[:SAMPLE_BYTES].ljust(SAMPLE_BYTES, b"\x00")
    p4 = (b"personal journal entry without any special tokens, written on a quiet evening by the river. " * 60)[:SAMPLE_BYTES].ljust(SAMPLE_BYTES, b"\x00")
    p5 = (b"HTTP/1.1 200 OK\r\nContent-Type: application/javascript\r\n\r\nfunction login(user, password) { return fetch('/api/login'); }\nCREATE TABLE session(user TEXT, password TEXT);\n" * 40)[:SAMPLE_BYTES].ljust(SAMPLE_BYTES, b"\x00")
    probes = []
    for nm, raw in (("probe_pattern", p0), ("probe_sqlite_cookie_prefix", p1), ("probe_zero", p2),
                    ("probe_cache_prefix", p3), ("probe_plain_user_text", p4), ("probe_script_http_with_keywords", p5)):
        arr = np.frombuffer(raw, dtype=np.uint8).reshape(1, SAMPLE_BYTES)
        pf1, dd = qm.predict_full(arr, cascade=True)
        probes.append({"name": nm, "classProbs": [float(round(float(v), 7)) for v in dd["coarse_probs"][0]],
                       "fineProbs": [float(round(float(v), 7)) for v in pf1[0]], "safety": int(dd["safety"][0]),
                       "cascadeSkipped": bool(dd["cascadeSkipped"][0])})

    run_name = args.group if args.group != "feature" else ("feature" if args.feature_variant == "v3" else "feature-" + args.feature_variant.split("-", 1)[1])
    spec_path = out_dir / ("spec-%s-seed%d.json" % (run_name, args.seed))
    spec_path.write_text(json.dumps(spec, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    model_bytes = spec_path.stat().st_size
    np.savez(out_dir / ("pred-%s-seed%d.npz" % (run_name, args.seed)),
             test_idx=test_idx, predClass=test_pred["predClass"], predSafety=test_pred["predSafety"],
             correctClass=test_pred["correctClass"], correctSafety=test_pred["correctSafety"],
             coarseProbs=test_pred["coarseProbs"])
    float_safety = decide_from_probs(float_test_probs, spec["thresholds"])["safety"]
    np.savez(out_dir / ("floatpred-%s-seed%d.npz" % (run_name, args.seed)),
             correctSafety=(float_safety == yc[test_idx]).astype(np.uint8))
    run = {
        "group": args.group, "runName": run_name, "seed": args.seed, "version": args.version, "modelHash": spec["modelHash"], "modelBytes": model_bytes,
        "specPath": str(spec_path), "modelArch": MODEL_ARCH, "schemaVersion": MODEL_SCHEMA_VERSION,
        "config": {"epochs": args.epochs, "patience": args.patience, "minEpochs": args.min_epochs, "batch": args.batch,
                   "lr": args.lr, "wd": args.wd, "coarseWeight": args.coarse_weight, "userWeight": args.user_weight,
                   "focal": args.focal, "augProb": args.aug_prob, "seed": args.seed, "seedFeatures": args.seed_features, "group": args.group, "featureVariant": args.feature_variant},
        "params": {"cnn": model.param_count(), "feature": len(FINE_LABELS) * feat_dim + len(FINE_LABELS)},
        "featureVariant": args.feature_variant, "featureKind": feat_kind, "featureDim": feat_dim,
        "training": train_meta, "temperature": spec["temperature"], "thresholds": spec["thresholds"], "cnnWeight": spec["cnnWeight"],
        "cascade": spec["cascade"], "cascadeTuning": cascade_info,
        "val": val_full, "calib": calib_full, "test": test_full, "testDeploy": test_deploy,
        "floatVsInt8": float_diff, "bootstrapCI": ci, "worstGroups": test_full.get("worstGroups"),
        "probes": probes, "elapsedTotalSeconds": round(time.time() - t_start, 1),
        "dataset": {"logicalHash": manifest.get("logicalHash"), "artifactHash": manifest.get("artifactHash"),
                    "rawTemplateOverlap": manifest.get("rawTemplateOverlap")},
    }
    (out_dir / ("run-%s-seed%d.json" % (run_name, args.seed))).write_text(json.dumps(run, ensure_ascii=False, indent=1), encoding="utf-8")
    print("RESULT group=%s seed=%d test: classAcc=%.4f safetyAcc=%.4f severe=%d nonblock=%d cache=%d/%d unk=%d/%d deploySev=%d deployNonblock=%d skipped=%.3f" % (
        args.group, args.seed, test_full["classAcc"], test_full["safetyAcc"], test_full["severe"], test_full["nonblock"],
        test_full["cacheClean"], test_full["cacheTotal"], test_full["unknownReview"], test_full["unknownTotal"],
        test_deploy["severe"], test_deploy["nonblock"], test_deploy.get("cascadeSkippedFraction", 0.0)), flush=True)
    print("model=%s size=%d bytes hash=%s elapsed=%.1fs" % (spec_path, model_bytes, spec["modelHash"], time.time() - t_start), flush=True)


if __name__ == "__main__":
    main()
