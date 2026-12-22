#!/usr/bin/env python3
"""Train the experimental KB-level content-safety CNN (pure numpy, CPU, offline).

- Reads the synthetic dataset produced by ml/gen_content_dataset.py.
- Trains a tiny depthwise-separable CNN (2.1k params, 64x64 byte image input)
  with two heads: content class (cache_artifact/user_data/unknown) and
  deletion-safety recommendation (clean/review/block).
- Trains a hand-crafted format/entropy/keyword + logistic-regression baseline
  (the "teacher"/baseline) on the same split for comparison.
- Quantizes weights to int8 per tensor, exports config/cache-content-cnn.json
  (small JSON, pure C# inference reads it) and writes the evaluation report.

No network. No real user data. Metrics are measured on a family-grouped
synthetic holdout split; they are NOT real-world precision claims.

Usage:
  python ml/train_content_cnn.py --data D:\\CacheSluiceDataset
  python ml/train_content_cnn.py --data <dir> --epochs 24 --report docs/CONTENT_CNN_EVAL.md
"""
import argparse
import base64
import json
import math
import sys
import time
from collections import Counter
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from content_common import (  # noqa: E402
    ROOT, SAMPLE_BYTES, IMAGE_H, IMAGE_W, CLASS_LABELS, SAFETY_LABELS,
    CLASS_INDEX, SAFETY_INDEX, THRESHOLDS, MODEL_SCHEMA_VERSION, MODEL_ARCH,
    INPUT_BYTES, INPUT_W, INPUT_H, baseline_features,
)

DEFAULT_DATA = r"D:\CacheSluiceDataset"
DEFAULT_MODEL = str(ROOT / "config" / "cache-content-cnn.json")
DEFAULT_REPORT = str(ROOT / "docs" / "CONTENT_CNN_EVAL.md")
MODEL_VERSION = "cache-cnn-2026.12.22-v1"


# ---------------------------------------------------------------------------
# tiny numpy autodiff-free CNN (manual forward/backward)
# ---------------------------------------------------------------------------
def _init_param(rng, shape, fan_in):
    scale = math.sqrt(2.0 / max(1, fan_in))
    return rng.normal(0.0, scale, shape).astype(np.float32)


class ConvLayer:
    def __init__(self, rng, out_c, in_c, k, stride=1, pad=0, groups=1, relu=True):
        assert in_c % groups == 0 and out_c % groups == 0
        self.out_c, self.in_c, self.k = out_c, in_c, k
        self.stride, self.pad, self.groups, self.relu = stride, pad, groups, relu
        self.cg = in_c // groups
        self.og = out_c // groups
        self.w = _init_param(rng, (out_c, self.cg, k, k), self.cg * k * k)
        self.b = np.zeros(out_c, dtype=np.float32)
        self.mw = np.zeros_like(self.w); self.vw = np.zeros_like(self.w)
        self.mb = np.zeros_like(self.b); self.vb = np.zeros_like(self.b)
        self.dw = np.zeros_like(self.w); self.db = np.zeros_like(self.b)
        self._cache = None

    def _cols(self, xp, Hout, Wout):
        N = xp.shape[0]
        k, s = self.k, self.stride
        cols = np.empty((xp.shape[1], k, k, N, Hout, Wout), dtype=np.float32)
        # layout (Cg, k, k, N, Hout, Wout) then transpose -> (N, Cg*k*k, Hout*Wout)
        for i in range(k):
            for j in range(k):
                cols[:, i, j] = np.transpose(xp[:, :, i:i + Hout * s:s, j:j + Wout * s:s], (1, 0, 2, 3))
        return cols.reshape(xp.shape[1] * k * k, N, Hout * Wout).transpose(1, 0, 2)

    def forward(self, x):
        N, C, H, W = x.shape
        k, s, p, G, Cg, Og, O = self.k, self.stride, self.pad, self.groups, self.cg, self.og, self.out_c
        Hout = (H + 2 * p - k) // s + 1
        Wout = (W + 2 * p - k) // s + 1
        xp = np.pad(x, ((0, 0), (0, 0), (p, p), (p, p)), mode="constant") if p else x
        out = np.empty((N, O, Hout, Wout), dtype=np.float32)
        for g in range(G):
            xs = xp[:, g * Cg:(g + 1) * Cg]
            cols = self._cols(xs, Hout, Wout)
            wg = self.w[g * Og:(g + 1) * Og].reshape(Og, Cg * k * k)
            y = np.matmul(wg[None, :, :], cols)
            y += self.b[g * Og:(g + 1) * Og][None, :, None]
            out[:, g * Og:(g + 1) * Og] = y.reshape(N, Og, Hout, Wout)
        pre = out
        if self.relu:
            out = np.maximum(pre, 0.0)
        self._cache = (x, xp, pre, Hout, Wout)
        return out

    def backward(self, dy):
        x, xp, pre, Hout, Wout = self._cache
        N, C, H, W = x.shape
        k, s, p, G, Cg, Og, O = self.k, self.stride, self.pad, self.groups, self.cg, self.og, self.out_c
        if self.relu:
            dy = dy * (pre > 0)
        dxp = np.zeros_like(xp)
        dw = np.zeros_like(self.w)
        db = np.zeros_like(self.b)
        for g in range(G):
            xs = xp[:, g * Cg:(g + 1) * Cg]
            cols = self._cols(xs, Hout, Wout)
            dy_g = dy[:, g * Og:(g + 1) * Og].reshape(N, Og, Hout * Wout)
            wg = self.w[g * Og:(g + 1) * Og].reshape(Og, Cg * k * k)
            dw_g = np.einsum("nop,nkp->ok", dy_g, cols, optimize=True).reshape(Og, Cg, k, k).astype(np.float32)
            dw[g * Og:(g + 1) * Og] = dw_g
            db[g * Og:(g + 1) * Og] = dy_g.sum(axis=(0, 2))
            dcols = np.einsum("ok,nop->nkp", wg, dy_g, optimize=True).astype(np.float32)
            dcols = dcols.reshape(N, Cg, k, k, Hout, Wout)
            for i in range(k):
                for j in range(k):
                    dxp[:, g * Cg:(g + 1) * Cg, i:i + Hout * s:s, j:j + Wout * s:s] += dcols[:, :, i, j]
        dx = dxp[:, :, p:p + H, p:p + W] if p else dxp
        self.dw, self.db = dw, db
        return dx


class LinearLayer:
    def __init__(self, rng, out_d, in_d):
        self.out_d, self.in_d = out_d, in_d
        self.w = _init_param(rng, (out_d, in_d), in_d)
        self.b = np.zeros(out_d, dtype=np.float32)
        self.mw = np.zeros_like(self.w); self.vw = np.zeros_like(self.w)
        self.mb = np.zeros_like(self.b); self.vb = np.zeros_like(self.b)
        self.dw = np.zeros_like(self.w); self.db = np.zeros_like(self.b)
        self._x = None

    def forward(self, x):
        self._x = x
        return (x @ self.w.T + self.b).astype(np.float32)

    def backward(self, dy):
        self.dw = (dy.T @ self._x).astype(np.float32)
        self.db = dy.sum(axis=0).astype(np.float32)
        return (dy @ self.w).astype(np.float32)


class ContentCnn:
    CONV_SPECS = [
        ("conv1", 16, 1, 3, 1, 1, 1),
        ("dw2", 16, 16, 3, 2, 1, 16),
        ("pw2", 32, 16, 1, 1, 0, 1),
        ("dw3", 32, 32, 3, 2, 1, 32),
        ("pw3", 48, 32, 1, 1, 0, 1),
        ("dw4", 48, 48, 3, 2, 1, 48),
        ("pw4", 64, 48, 1, 1, 0, 1),
    ]
    FEAT_DIM = 64

    def __init__(self, seed=20261222):
        rng = np.random.default_rng(seed)
        self.convs = []
        self.names = []
        for name, out_c, in_c, k, s, p, g in self.CONV_SPECS:
            self.convs.append(ConvLayer(rng, out_c, in_c, k, stride=s, pad=p, groups=g, relu=True))
            self.names.append(name)
        self.head_class = LinearLayer(rng, len(CLASS_LABELS), self.FEAT_DIM)
        self.head_safety = LinearLayer(rng, len(SAFETY_LABELS), self.FEAT_DIM)
        self._gap_shape = None

    def layers(self):
        return self.convs + [self.head_class, self.head_safety]

    def param_count(self):
        return int(sum(p.w.size + p.b.size for p in self.layers()))

    def forward(self, x):
        h = x
        for conv in self.convs:
            h = conv.forward(h)
        N, C, H, W = h.shape
        self._gap_shape = (N, C, H, W)
        gap = h.mean(axis=(2, 3))
        return self.head_class.forward(gap), self.head_safety.forward(gap)

    def backward(self, dlogits_c, dlogits_s):
        dgap = self.head_class.backward(dlogits_c) + self.head_safety.backward(dlogits_s)
        N, C, H, W = self._gap_shape
        dh = np.broadcast_to(dgap[:, :, None, None] / (H * W), (N, C, H, W)).astype(np.float32).copy()
        for conv in reversed(self.convs):
            dh = conv.backward(dh)


def softmax(z):
    z = z - z.max(axis=1, keepdims=True)
    e = np.exp(z)
    return (e / e.sum(axis=1, keepdims=True)).astype(np.float32)


def ce_loss_grad(logits, targets, class_weights, smoothing=0.03):
    N, K = logits.shape
    p = softmax(logits)
    tgt = np.full((N, K), smoothing / K, dtype=np.float32)
    tgt[np.arange(N), targets] += 1.0 - smoothing
    w = class_weights[targets].astype(np.float32)
    logp = np.log(p + 1e-9)
    loss = float((-(tgt * logp).sum(axis=1) * w).sum() / N)
    dlogits = ((p - tgt) * w[:, None]).astype(np.float32) / N
    return loss, dlogits


def class_weights_from(labels, k):
    counts = np.bincount(labels, minlength=k).astype(np.float32)
    counts = np.maximum(counts, 1.0)
    w = np.sqrt(len(labels) / (k * counts))
    return (w / w.mean()).astype(np.float32)


def decision_from_probs(pc, ps, th_clean, th_block):
    """Mirror of build/ContentCnn.cs decision logic.

    Both heads predict the same aligned 3-class ordering
    (0=cache_artifact/clean, 1=unknown/review, 2=user_data/block).
    The safety decision uses the geometric mean of the two heads' probability
    distributions (== softmax of averaged logits):
      block if p_avg(block) >= th_block;
      else clean if p_avg(clean) >= th_clean;
      else review.
    contentScore = p_avg(clean) (higher = more cache-like / safer to clean).
    contentClass = argmax of the class head.
    """
    g = np.sqrt(np.clip(pc, 1e-9, 1.0) * np.clip(ps, 1e-9, 1.0)).astype(np.float32)
    p_avg = (g / g.sum(axis=1, keepdims=True)).astype(np.float32)
    pclean = p_avg[:, CLASS_INDEX["cache_artifact"]]
    pblock = p_avg[:, CLASS_INDEX["user_data"]]
    safety = np.where(pblock >= th_block, SAFETY_INDEX["block"],
                      np.where(pclean >= th_clean, SAFETY_INDEX["clean"], SAFETY_INDEX["review"])).astype(np.int32)
    conf = np.where(safety == SAFETY_INDEX["block"], pblock,
                    np.where(safety == SAFETY_INDEX["clean"], pclean,
                             np.clip(1.0 - np.maximum(pblock, pclean), 0.0, 1.0))).astype(np.float32)
    cls = pc.argmax(axis=1).astype(np.int32)
    return cls, safety, pclean.astype(np.float32), pblock.astype(np.float32), conf


def predict_raw(model, X_u8):
    """Return raw class probs and safety probs for uint8 inputs (N,4096)."""
    out_c, out_s = [], []
    for i in range(0, len(X_u8), 64):
        xb = X_u8[i:i + 64].astype(np.float32) / 255.0 - 0.5
        xb = xb.reshape(-1, 1, IMAGE_H, IMAGE_W)
        lc, ls = model.forward(xb)
        out_c.append(softmax(lc)); out_s.append(softmax(ls))
    return np.concatenate(out_c, axis=0), np.concatenate(out_s, axis=0)


# ---------------------------------------------------------------------------
# baseline: hand-crafted format/entropy/keyword features + logistic regression
# ---------------------------------------------------------------------------
class LinearBaseline:
    def __init__(self, n_feats, seed=20261222):
        rng = np.random.default_rng(seed)
        self.wc = (rng.normal(0, 0.01, (len(CLASS_LABELS), n_feats))).astype(np.float32)
        self.bc = np.zeros(len(CLASS_LABELS), dtype=np.float32)
        self.ws = (rng.normal(0, 0.01, (len(SAFETY_LABELS), n_feats))).astype(np.float32)
        self.bs = np.zeros(len(SAFETY_LABELS), dtype=np.float32)

    def forward(self, X):
        return X @ self.wc.T + self.bc, X @ self.ws.T + self.bs

    def train(self, X, yc, ys, epochs=400, lr=0.35):
        wc = class_weights_from(yc, len(CLASS_LABELS))
        ws = class_weights_from(ys, len(SAFETY_LABELS))
        params = [(self.wc, self.bc), (self.ws, self.bs)]
        m = [np.zeros_like(p[0]) for p in params] + [np.zeros_like(p[1]) for p in params]
        v = [np.zeros_like(p[0]) for p in params] + [np.zeros_like(p[1]) for p in params]
        t = 0
        N = len(X)
        for _ in range(epochs):
            t += 1
            lc, ls = self.forward(X)
            _, dc = ce_loss_grad(lc, yc, wc, smoothing=0.02)
            _, ds = ce_loss_grad(ls, ys, ws, smoothing=0.02)
            grads = [(dc.T @ X + 0.0005 * self.wc, dc.sum(axis=0)),
                     (ds.T @ X + 0.0005 * self.ws, ds.sum(axis=0))]
            flat_p = [self.wc, self.ws, self.bc, self.bs]
            flat_g = [grads[0][0], grads[1][0], grads[0][1], grads[1][1]]
            for i in range(4):
                m[i] = 0.9 * m[i] + 0.1 * flat_g[i]
                v[i] = 0.999 * v[i] + 0.001 * (flat_g[i] ** 2)
                mh = m[i] / (1 - 0.9 ** t)
                vh = v[i] / (1 - 0.999 ** t)
                flat_p[i] -= lr * mh / (np.sqrt(vh) + 1e-8)


# ---------------------------------------------------------------------------
# metrics
# ---------------------------------------------------------------------------
def per_class_metrics(y_true, y_pred, labels):
    n = len(labels)
    cm = np.zeros((n, n), dtype=int)
    for t, p in zip(y_true, y_pred):
        cm[int(t), int(p)] += 1
    out = []
    for i, name in enumerate(labels):
        tp = int(cm[i, i])
        fn = int(cm[i, :].sum() - tp)
        fp = int(cm[:, i].sum() - tp)
        support = int(cm[i, :].sum())
        precision = tp / (tp + fp) if (tp + fp) else 0.0
        recall = tp / (tp + fn) if (tp + fn) else 0.0
        f1 = 2 * precision * recall / (precision + recall) if (precision + recall) else 0.0
        out.append({"label": name, "support": support, "precision": precision, "recall": recall, "f1": f1})
    acc = float(np.trace(cm) / max(1, cm.sum()))
    macro_f1 = float(np.mean([m["f1"] for m in out]))
    return {"perClass": out, "confusion": cm.tolist(), "accuracy": acc, "macroF1": macro_f1}


def calibration_metrics(conf, correct, thresholds=(0.5, 0.7, 0.8, 0.9), bins=10):
    conf = np.asarray(conf, dtype=np.float64)
    correct = np.asarray(correct, dtype=np.float64)
    abst = []
    for th in thresholds:
        mask = conf >= th
        cov = float(mask.mean()) if len(conf) else 0.0
        acc = float(correct[mask].mean()) if mask.any() else 0.0
        abst.append({"threshold": th, "coverage": cov, "selectiveAccuracy": acc})
    ece = 0.0
    table = []
    for b in range(bins):
        lo, hi = b / bins, (b + 1) / bins
        mask = (conf > lo) & (conf <= hi) if b > 0 else (conf >= lo) & (conf <= hi)
        n = int(mask.sum())
        if n == 0:
            table.append({"bin": "%0.1f-%0.1f" % (lo, hi), "count": 0, "accuracy": None, "confidence": None})
            continue
        acc = float(correct[mask].mean())
        cnf = float(conf[mask].mean())
        ece += (n / len(conf)) * abs(acc - cnf)
        table.append({"bin": "%0.1f-%0.1f" % (lo, hi), "count": n, "accuracy": acc, "confidence": cnf})
    return {"ece": float(ece), "abstention": abst, "reliability": table}


def evaluate(name, pc, ps, yc, ys, sources, split_mask):
    """Evaluate one predictor on test split (already filtered to test)."""
    th_clean, th_block = THRESHOLDS["clean"], THRESHOLDS["block"]
    pred_cls, pred_safety, pclean, pblock, conf = decision_from_probs(pc, ps, th_clean, th_block)
    class_m = per_class_metrics(yc, pred_cls, CLASS_LABELS)
    safety_m = per_class_metrics(ys, pred_safety, SAFETY_LABELS)
    # safety-critical analysis on true user_data (safety == block)
    user_mask = ys == SAFETY_INDEX["block"]
    n_user = int(user_mask.sum())
    preds_user = pred_safety[user_mask]
    miss_clean = int((preds_user == SAFETY_INDEX["clean"]).sum())
    miss_review = int((preds_user == SAFETY_INDEX["review"]).sum())
    miss_nonblock = int((preds_user != SAFETY_INDEX["block"]).sum())
    cls_user = pred_cls[user_mask]
    per_source = {}
    for src in sorted(set(sources[user_mask].tolist())):
        m = user_mask & (sources == src)
        per_source[src] = {
            "count": int(m.sum()),
            "block": int((pred_safety[m] == SAFETY_INDEX["block"]).sum()),
            "review": int((pred_safety[m] == SAFETY_INDEX["review"]).sum()),
            "clean": int((pred_safety[m] == SAFETY_INDEX["clean"]).sum()),
        }
    cache_mask = ys == SAFETY_INDEX["clean"]
    unknown_mask = ys == SAFETY_INDEX["review"]
    correct = (pred_safety == ys).astype(np.float64)
    cal = calibration_metrics(conf, correct)
    result = {
        "name": name,
        "class": class_m,
        "safety": safety_m,
        "safetyCritical": {
            "userDataTotal": n_user,
            "userDataPredictedBlock": int((preds_user == SAFETY_INDEX["block"]).sum()),
            "userDataPredictedReview": miss_review,
            "userDataPredictedClean": miss_clean,
            "protectedNegativeMissNonBlock": miss_nonblock,
            "protectedNegativeSevereMissClean": miss_clean,
            "userDataPredictedClass": {k: int((cls_user == i).sum()) for i, k in enumerate(CLASS_LABELS)},
            "cacheTotal": int(cache_mask.sum()),
            "cachePredictedClean": int((pred_safety[cache_mask] == SAFETY_INDEX["clean"]).sum()),
            "unknownTotal": int(unknown_mask.sum()),
            "unknownPredictedReview": int((pred_safety[unknown_mask] == SAFETY_INDEX["review"]).sum()),
            "perSourceUserData": per_source,
        },
        "calibration": cal,
        "raw": {"predCls": pred_cls, "predSafety": pred_safety, "pclean": pclean, "pblock": pblock, "conf": conf},
    }
    return result


# ---------------------------------------------------------------------------
# quantization / export
# ---------------------------------------------------------------------------
def quantize_tensor(w):
    arr = np.asarray(w, dtype=np.float32)
    maxabs = float(np.max(np.abs(arr))) if arr.size else 0.0
    if maxabs <= 0:
        scale = 1.0
        q = np.zeros(arr.shape, dtype=np.int8)
    else:
        scale = maxabs / 127.0
        q = np.clip(np.round(arr / scale), -127, 127).astype(np.int8)
    deq = (q.astype(np.float32) * np.float32(scale)).astype(np.float32)
    return q, float(scale), deq


def export_model(model, out_path, model_version, parity, metrics_summary, train_meta):
    layers = []
    for conv, name in zip(model.convs, model.names):
        q, scale, _ = quantize_tensor(conv.w)
        layers.append({
            "name": name, "kind": "conv", "shape": list(conv.w.shape),
            "stride": int(conv.stride), "pad": int(conv.pad), "groups": int(conv.groups), "relu": True,
            "scale": scale,
            "weights": base64.b64encode(q.tobytes()).decode("ascii"),
            "bias": [float(round(float(v), 8)) for v in conv.b.reshape(-1)],
        })
    for head, name in ((model.head_class, "head_class"), (model.head_safety, "head_safety")):
        q, scale, _ = quantize_tensor(head.w)
        layers.append({
            "name": name, "kind": "linear", "shape": list(head.w.shape),
            "stride": 1, "pad": 0, "groups": 1, "relu": False,
            "scale": scale,
            "weights": base64.b64encode(q.tobytes()).decode("ascii"),
            "bias": [float(round(float(v), 8)) for v in head.b.reshape(-1)],
        })
    doc = {
        "schemaVersion": MODEL_SCHEMA_VERSION,
        "modelType": "kb-depthwise-cnn",
        "architecture": MODEL_ARCH,
        "modelVersion": model_version,
        "experimental": True,
        "advisoryOnly": True,
        "inputBytes": INPUT_BYTES,
        "inputHeight": INPUT_H,
        "inputWidth": INPUT_W,
        "sampleLayout": {
            "headerBytes": 1024, "blockBytes": 1024, "blocks": 4,
            "note": "files <=4096B are read whole then zero padded; larger files contribute 4x1024B blocks at offsets 0, (size-1024)//3, (2*(size-1024))//3, size-1024",
        },
        "normalization": "byte/255.0-0.5",
        "labels": {"class": CLASS_LABELS, "safety": SAFETY_LABELS},
        "thresholds": {"clean": THRESHOLDS["clean"], "block": THRESHOLDS["block"]},
        "quantization": {"type": "int8-per-tensor", "encoding": "base64 of C-order int8 little-endian; dequantize float(q)*scale"},
        "decisionRule": "aligned labels cache_artifact=clean=0, unknown=review=1, user_data=block=2; p_avg=normalize(sqrt(P_class*P_safety)); block if p_avg[2]>=thresholds.block; else clean if p_avg[0]>=thresholds.clean; else review; contentClass=argmax(P_class); contentScore=p_avg[0]",
        "layers": layers,
        "parity": parity,
        "metrics": metrics_summary,
        "training": train_meta,
        "limitations": "Trained only on deterministic synthetic fixtures (ml/gen_content_dataset.py). Synthetic templates are shared across app families; real-world precision/recall is unmeasured. Advisory/experimental only; never bypasses PathGuard/never lists/user confirmation.",
    }
    Path(out_path).write_text(json.dumps(doc, ensure_ascii=False, indent=1), encoding="utf-8")
    return doc


def quantized_copy(model):
    """Return a model whose weights are the dequantized int8 weights."""
    import copy
    qm = copy.deepcopy(model)
    for layer in qm.convs + [qm.head_class, qm.head_safety]:
        _, _, deq = quantize_tensor(layer.w)
        layer.w = deq
    return qm


# ---------------------------------------------------------------------------
# eval report
# ---------------------------------------------------------------------------
def fmt_pct(x):
    return "%.2f%%" % (100.0 * x)


def build_report(ds_meta, manifest, cnn, cnn_float, base, quant_model_bytes, args, elapsed, param_count):
    def table_metrics(res):
        lines = ["| 类别 | support | precision | recall | F1 |", "|---|---:|---:|---:|---:|"]
        for row in res["class"]["perClass"]:
            lines.append("| class:%s | %d | %.4f | %.4f | %.4f |" % (row["label"], row["support"], row["precision"], row["recall"], row["f1"]))
        for row in res["safety"]["perClass"]:
            lines.append("| safety:%s | %d | %.4f | %.4f | %.4f |" % (row["label"], row["support"], row["precision"], row["recall"], row["f1"]))
        return "\n".join(lines)

    def table_cm(res, kind, labels):
        cm = res[kind]["confusion"]
        head = "| true \\ pred | " + " | ".join(labels) + " |\n|---|" + "---|" * len(labels)
        rows = []
        for i, name in enumerate(labels):
            rows.append("| " + name + " | " + " | ".join(str(v) for v in cm[i]) + " |")
        return head + "\n" + "\n".join(rows)

    def table_safety(res):
        sc = res["safetyCritical"]
        return "\n".join([
            "| 指标 | CNN(int8) | 基线(规则特征+LR) |",
            "|---|---:|---:|",
            "| user_data 样本数 | %d | %d |" % (sc["userDataTotal"], base["safetyCritical"]["userDataTotal"]),
            "| → 判为 block（不建议清理） | %d | %d |" % (sc["userDataPredictedBlock"], base["safetyCritical"]["userDataPredictedBlock"]),
            "| → 判为 review | %d | %d |" % (sc["userDataPredictedReview"], base["safetyCritical"]["userDataPredictedReview"]),
            "| → 判为 clean（严重误判） | %d | %d |" % (sc["userDataPredictedClean"], base["safetyCritical"]["userDataPredictedClean"]),
            "| 保护负样本误判数（非 block） | %d | %d |" % (sc["protectedNegativeMissNonBlock"], base["safetyCritical"]["protectedNegativeMissNonBlock"]),
            "| cache_artifact → clean | %d / %d | %d / %d |" % (sc["cachePredictedClean"], sc["cacheTotal"], base["safetyCritical"]["cachePredictedClean"], base["safetyCritical"]["cacheTotal"]),
            "| unknown → review | %d / %d | %d / %d |" % (sc["unknownPredictedReview"], sc["unknownTotal"], base["safetyCritical"]["unknownPredictedReview"], base["safetyCritical"]["unknownTotal"]),
        ])

    def table_cal(res):
        cal = res["calibration"]
        lines = ["| 置信度阈值 | 覆盖率 | 选择后准确率 |", "|---:|---:|---:|"]
        for row in cal["abstention"]:
            lines.append("| >= %.2f | %s | %s |" % (row["threshold"], fmt_pct(row["coverage"]), fmt_pct(row["selectiveAccuracy"])))
        lines += ["", "ECE (safety, 10 bins): **%.4f**" % cal["ece"], ""]
        lines += ["| 置信度区间 | n | accuracy | mean confidence |", "|---|---:|---:|---:|"]
        for row in cal["reliability"]:
            if row["count"] == 0:
                lines.append("| %s | 0 | - | - |" % row["bin"])
            else:
                lines.append("| %s | %d | %.4f | %.4f |" % (row["bin"], row["count"], row["accuracy"], row["confidence"]))
        return "\n".join(lines)

    def table_sources():
        per = cnn["safetyCritical"]["perSourceUserData"]
        lines = ["| 用户数据来源 | 测试样本 | block | review | clean |", "|---|---:|---:|---:|---:|"]
        for src, v in per.items():
            lines.append("| %s | %d | %d | %d | %d |" % (src, v["count"], v["block"], v["review"], v["clean"]))
        return "\n".join(lines)

    c = cnn["raw"]
    lines = []
    lines.append("# Experimental content CNN evaluation report")
    lines.append("")
    lines.append("Generated by `ml/train_content_cnn.py` on %s (elapsed %.1fs). **All numbers below are measured on the synthetic holdout split described here; they are not real-world accuracy claims.**" % (args.trained_at, elapsed))
    lines.append("")
    lines.append("## Dataset and split")
    lines.append("")
    lines.append("- Source: `ml/gen_content_dataset.py` (synthetic fixtures derived from `config/app-rules.json`: %d app families / %d cache rules)." % (manifest["apps"], manifest["rules"]))
    lines.append("- Seed: `%d`; total samples: **%d** (train %d / test %d); test families: %d of %d (family-grouped split; every 4th app id held out)." % (manifest["seed"], manifest["samples"], manifest["counts"]["bySplit"].get("train", 0), manifest["counts"]["bySplit"].get("test", 0), manifest["testFamilies"], manifest["apps"]))
    lines.append("- Class counts: cache_artifact=%d, user_data=%d, unknown=%d; test split: cache_artifact=%d, user_data=%d, unknown=%d." % (
        manifest["counts"]["byClass"]["cache_artifact"], manifest["counts"]["byClass"]["user_data"], manifest["counts"]["byClass"]["unknown"],
        manifest["counts"]["testByClass"]["cache_artifact"], manifest["counts"]["testByClass"]["user_data"], manifest["counts"]["testByClass"]["unknown"]))
    lines.append("- Input: 4096-byte sample (header 1 KB + three evenly spaced 1 KB blocks; files <=4 KB read whole and zero-padded) reshaped to 64×64 byte image; no full-file reads; no real user data; no network.")
    lines.append("- Dataset content hash: `%s`" % manifest["contentHash"])
    lines.append("- Test families (%d): %s" % (len(ds_meta["testFamilyIds"]), ", ".join(ds_meta["testFamilyIds"])))
    lines.append("")
    lines.append("## Model and training")
    lines.append("")
    lines.append("- Architecture: `%s` — Conv 3×3 (1→16) → DW 3×3 s2 (16) + PW 1×1 (16→32) → DW 3×3 s2 (32) + PW 1×1 (32→48) → DW 3×3 s2 (48) + PW 1×1 (48→64) → GAP → two heads (class 3 / safety 3); ReLU; %s float parameters." % (MODEL_ARCH, format(param_count, ",")))
    lines.append("- Decision rule: labels aligned as cache_artifact=clean=0, unknown=review=1, user_data=block=2; safety uses the geometric mean of both heads' distributions (`p_avg`): block if p_avg(block) ≥ 0.70, else clean if p_avg(clean) ≥ 0.70, else review; `contentScore` = p_avg(clean).")
    lines.append("- Quantization: int8 per-tensor symmetric; exported model file: **%d bytes** (%.2f KB) including parity probes and metrics metadata." % (quant_model_bytes, quant_model_bytes / 1024.0))
    lines.append("- Training: pure numpy CPU, Adam (lr=%.4f, cosine decay), batch=%d, epochs=%d, label smoothing 0.03, class-weighted CE; seed %d; time %.1fs." % (args.lr, args.batch, args.epochs, args.seed, elapsed))
    lines.append("- Float32 test safety accuracy: %s; int8-quantized (deployed) test safety accuracy: %s." % (fmt_pct(cnn_float["safety"]["accuracy"]), fmt_pct(cnn["safety"]["accuracy"])))
    lines.append("")
    lines.append("## CNN (int8, deployed) vs baseline")
    lines.append("")
    lines.append("Baseline = hand-crafted format magic + entropy + printable/byte histogram + keyword features + multinomial logistic regression trained on the same split.")
    lines.append("")
    lines.append("| 指标 | CNN(int8) | 基线 |")
    lines.append("|---|---:|---:|")
    lines.append("| content class accuracy | %.4f | %.4f |" % (cnn["class"]["accuracy"], base["class"]["accuracy"]))
    lines.append("| content class macro F1 | %.4f | %.4f |" % (cnn["class"]["macroF1"], base["class"]["macroF1"]))
    lines.append("| safety accuracy | %.4f | %.4f |" % (cnn["safety"]["accuracy"], base["safety"]["accuracy"]))
    lines.append("| safety macro F1 | %.4f | %.4f |" % (cnn["safety"]["macroF1"], base["safety"]["macroF1"]))
    lines.append("")
    lines.append("### CNN per-class metrics")
    lines.append("")
    lines.append(table_metrics(cnn))
    lines.append("")
    lines.append("### Baseline per-class metrics")
    lines.append("")
    lines.append(table_metrics(base))
    lines.append("")
    lines.append("### Confusion matrices (CNN int8)")
    lines.append("")
    lines.append("Content class:")
    lines.append("")
    lines.append(table_cm(cnn, "class", CLASS_LABELS))
    lines.append("")
    lines.append("Safety recommendation:")
    lines.append("")
    lines.append(table_cm(cnn, "safety", SAFETY_LABELS))
    lines.append("")
    lines.append("## Safety-critical: protected negatives (user_data)")
    lines.append("")
    lines.append(table_safety(cnn))
    lines.append("")
    lines.append("### CNN user_data prediction breakdown by generator source")
    lines.append("")
    lines.append(table_sources())
    lines.append("")
    lines.append("## Abstention / calibration (CNN int8, safety head)")
    lines.append("")
    lines.append(table_cal(cnn))
    lines.append("")
    lines.append("## Baseline safety-critical")
    lines.append("")
    lines.append(table_safety(base))
    lines.append("")
    lines.append("## Limitations and safe-use notes")
    lines.append("")
    lines.append("- **Synthetic-only evaluation.** Templates are deterministic and shared across app families; the family-grouped split measures unseen-family combinations of similar templates, not real-world generalization. Real cache directories contain many formats not represented here.")
    lines.append("- **Not a deletion authority.** The model only adds experimental content evidence (`content*` fields). It never bypasses PathGuard/never lists/running-app checks; content evidence can only downgrade (`block` veto), never upgrade, a candidate's selection. GUI defaults this experimental feature OFF; user must enable it explicitly and confirm.")
    lines.append("- **Class/format ambiguity.** Some cache formats (e.g. SQLite/LevelDB/gzip/zip) overlap with user data; correctness relies on schema/keyword differences inside the 4 KB sample. Verify on read-only real-scan fixtures with human review before trusting thresholds.")
    lines.append("- **Privacy.** Inference is fully local in-process (C# in the host exe); samples are read from disk up to 4 KB per analyzed file and are never uploaded or written to logs.")
    lines.append("- **Reproduce:** `python ml/gen_content_dataset.py --out D:\\CacheSluiceDataset` then `python ml/train_content_cnn.py --data D:\\CacheSluiceDataset`.")
    lines.append("")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description="Train the experimental KB content CNN.")
    ap.add_argument("--data", default=DEFAULT_DATA)
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--report", default=DEFAULT_REPORT)
    ap.add_argument("--epochs", type=int, default=22)
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--lr", type=float, default=0.004)
    ap.add_argument("--seed", type=int, default=20261222)
    ap.add_argument("--version", default=MODEL_VERSION)
    ap.add_argument("--trained-at", default="2026-12-22")
    ap.add_argument("--no-write-report", action="store_true")
    args = ap.parse_args()

    t0 = time.time()
    data_dir = Path(args.data)
    npz = np.load(data_dir / "dataset.npz", allow_pickle=False)
    manifest = json.loads((data_dir / "manifest.json").read_text(encoding="utf-8"))
    X = npz["inputs"].astype(np.uint8)
    yc = npz["class_idx"].astype(np.int64)
    ys = npz["safety_idx"].astype(np.int64)
    family = npz["family"].astype(str)
    source = npz["source"].astype(str)
    split = npz["split"].astype(str)
    tr = np.where(split == "train")[0]
    te = np.where(split == "test")[0]
    assert len(tr) > 0 and len(te) > 0, "empty split"
    print("data=%s samples=%d train=%d test=%d" % (data_dir, len(X), len(tr), len(te)))

    # ----- baseline (teacher): format/entropy/keyword features + logistic regression
    F = np.array([baseline_features(X[i].tobytes()) for i in range(len(X))], dtype=np.float32)
    mu = F[tr].mean(axis=0); sd = F[tr].std(axis=0); sd[sd < 1e-6] = 1.0
    Fn = ((F - mu) / sd).astype(np.float32)
    baseline = LinearBaseline(Fn.shape[1], seed=args.seed)
    baseline.train(Fn[tr], yc[tr], ys[tr], epochs=350, lr=0.35)
    bc, bs = baseline.forward(Fn[te])
    base_res = evaluate("baseline", softmax(bc), softmax(bs), yc[te], ys[te], source[te], te)

    # ----- CNN
    model = ContentCnn(seed=args.seed)
    rng = np.random.default_rng(args.seed + 1)
    wc = class_weights_from(yc[tr], len(CLASS_LABELS))
    ws = class_weights_from(ys[tr], len(SAFETY_LABELS))
    params = model.layers()
    ms = [np.zeros_like(p.w) for p in params] + [np.zeros_like(p.b) for p in params]
    vs = [np.zeros_like(p.w) for p in params] + [np.zeros_like(p.b) for p in params]
    step = 0
    Xf = X.astype(np.float32) / 255.0 - 0.5
    for epoch in range(1, args.epochs + 1):
        perm = rng.permutation(tr)
        lr = args.lr * (0.1 + 0.9 * 0.5 * (1.0 + math.cos(math.pi * (epoch - 1) / args.epochs)))
        losses = []
        for bi in range(0, len(perm), args.batch):
            idx = perm[bi:bi + args.batch]
            xb = Xf[idx].reshape(-1, 1, IMAGE_H, IMAGE_W)
            lc, ls = model.forward(xb)
            loss_c, dc = ce_loss_grad(lc, yc[idx], wc)
            loss_s, ds = ce_loss_grad(ls, ys[idx], ws)
            losses.append(loss_c + loss_s)
            model.backward(dc, ds)
            step += 1
            flat_p = [p.w for p in params] + [p.b for p in params]
            flat_g = [p.dw for p in params] + [p.db for p in params]
            for i in range(len(flat_p)):
                g = flat_g[i]
                ms[i] = 0.9 * ms[i] + 0.1 * g
                vs[i] = 0.999 * vs[i] + 0.001 * (g * g)
                mh = ms[i] / (1 - 0.9 ** step)
                vh = vs[i] / (1 - 0.999 ** step)
                if i < len(params):  # weight decay on weights only
                    flat_p[i] -= lr * (mh / (np.sqrt(vh) + 1e-8) + 1e-4 * flat_p[i])
                else:
                    flat_p[i] -= lr * mh / (np.sqrt(vh) + 1e-8)
        if epoch == 1 or epoch % 4 == 0 or epoch == args.epochs:
            pc, ps = predict_raw(model, X[te])
            pcls, psaf, _, _, _ = decision_from_probs(pc, ps, THRESHOLDS["clean"], THRESHOLDS["block"])
            acc_c = float((pcls == yc[te]).mean()); acc_s = float((psaf == ys[te]).mean())
            print("epoch %2d lr=%.5f loss=%.4f test_class_acc=%.4f test_safety_acc=%.4f (%.1fs)" % (
                epoch, lr, float(np.mean(losses)), acc_c, acc_s, time.time() - t0), flush=True)

    # ----- train-set fit check + float evaluation
    pc_tr, ps_tr = predict_raw(model, X[tr])
    tr_cls, tr_saf, _, _, _ = decision_from_probs(pc_tr, ps_tr, THRESHOLDS["clean"], THRESHOLDS["block"])
    print("train fit: class_acc=%.4f safety_acc=%.4f" % (float((tr_cls == yc[tr]).mean()), float((tr_saf == ys[tr]).mean())))
    pc_f, ps_f = predict_raw(model, X[te])
    cnn_float = evaluate("cnn-float", pc_f, ps_f, yc[te], ys[te], source[te], te)

    # ----- quantized evaluation (dequantized weights == what C# executes)
    qmodel = quantized_copy(model)
    pc_q, ps_q = predict_raw(qmodel, X[te])
    cnn_q = evaluate("cnn-int8", pc_q, ps_q, yc[te], ys[te], source[te], te)
    print("CNN float class_acc=%.4f safety_acc=%.4f | int8 class_acc=%.4f safety_acc=%.4f | baseline class_acc=%.4f safety_acc=%.4f" % (
        cnn_float["class"]["accuracy"], cnn_float["safety"]["accuracy"],
        cnn_q["class"]["accuracy"], cnn_q["safety"]["accuracy"],
        base_res["class"]["accuracy"], base_res["safety"]["accuracy"]))
    print("user_data test=%d: int8 block=%d review=%d clean=%d | miss(non-block)=%d | baseline block=%d clean=%d" % (
        cnn_q["safetyCritical"]["userDataTotal"], cnn_q["safetyCritical"]["userDataPredictedBlock"],
        cnn_q["safetyCritical"]["userDataPredictedReview"], cnn_q["safetyCritical"]["userDataPredictedClean"],
        cnn_q["safetyCritical"]["protectedNegativeMissNonBlock"],
        base_res["safetyCritical"]["userDataPredictedBlock"], base_res["safetyCritical"]["userDataPredictedClean"]))

    # ----- parity probes (raw quantized softmax probabilities; C# must match)
    probes = []
    p0 = bytes(((j * 73 + 19) & 0xFF) for j in range(SAMPLE_BYTES))
    base_str = b"SQLite format 3\x00CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB); user@example.com password"
    p1 = bytes((base_str[j % len(base_str)] if j < 512 else 0) for j in range(SAMPLE_BYTES))
    p2 = bytes(SAMPLE_BYTES)
    for name, raw in (("probe_pattern", p0), ("probe_sqlite_cookie_prefix", p1), ("probe_zero", p2)):
        arr = np.frombuffer(raw, dtype=np.uint8).reshape(1, SAMPLE_BYTES)
        cprobs, sprobs = predict_raw(qmodel, arr)
        probes.append({
            "name": name,
            "classProbs": [float(round(float(v), 7)) for v in cprobs[0]],
            "safetyProbs": [float(round(float(v), 7)) for v in sprobs[0]],
        })

    def strip_raw(res):
        return {k: v for k, v in res.items() if k != "raw"}

    metrics_summary = {
        "dataset": {
            "samples": manifest["samples"], "train": int(len(tr)), "test": int(len(te)),
            "testFamilies": manifest["testFamilies"], "contentHash": manifest["contentHash"],
            "syntheticOnly": True,
        },
        "cnnInt8": strip_raw(cnn_q),
        "cnnFloat": {"class": cnn_float["class"], "safety": cnn_float["safety"]},
        "baseline": strip_raw(base_res),
    }
    train_meta = {
        "trainer": "ml/train_content_cnn.py",
        "trainedAt": args.trained_at,
        "datasetGenerator": "ml/gen_content_dataset.py",
        "dataset": "synthetic only; no real user data; no network",
        "seed": args.seed, "epochs": args.epochs, "batch": args.batch, "lr": args.lr,
        "samples": manifest["samples"], "train": int(len(tr)), "test": int(len(te)),
        "note": "Metrics in this file are from the synthetic family-grouped test split; they are not real-world precision claims.",
    }
    model_bytes = export_model(model, args.model, args.version, probes, metrics_summary, train_meta)
    quant_model_bytes = int(Path(args.model).stat().st_size)
    elapsed = time.time() - t0

    report = build_report(manifest, manifest, cnn_q, cnn_float, base_res, quant_model_bytes, args, elapsed, model.param_count())
    if not args.no_write_report:
        Path(args.report).write_text(report, encoding="utf-8")
    print("model=%s size=%d bytes (%.2f KB)" % (args.model, quant_model_bytes, quant_model_bytes / 1024.0))
    if not args.no_write_report:
        print("report=%s" % args.report)
    print("elapsed=%.1fs" % elapsed)


if __name__ == "__main__":
    main()
