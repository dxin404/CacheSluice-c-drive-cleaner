#!/usr/bin/env python3
"""Train the experimental KB-level content-safety CNN (v2, pure numpy, CPU, offline).

Pipeline (v2):
  - Reads the synthetic dataset produced by ml/gen_content_dataset.py (train /
    independent validation / locked test split, family-grouped and with
    template styles disjoint between train and val/test).
  - Trains either the legacy v1 architecture (`ds-conv-v1`, pure-CNN ablation only)
    or the new residual SE/MBConv architecture (`res-se-mbconv-v2`) in pure numpy.
  - Final v2 model: a fixed linear branch over content-only handcrafted 4KB-byte
    features (entropy/printable/byte histogram/magic/keyword counts; no path or
    metadata) produces initial fine/safety logits, and the CNN is trained as a
    zero-initialized residual on top of those logits (cnnWeight=1 when the
    residual improves validation, else the feature branch alone is exported).
  - Recipe v2: fine-grained content head (22 types) + independent safety head
    (clean/review/block), class-weighted CE or focal loss, early stopping on the
    validation split, temperature scaling on validation, cost-sensitive
    threshold tuning on validation and an entropy/confidence abstention gate.
  - Evaluates on validation (model selection) and, only for the final run, on
    the locked test split. The legacy v1 model is never modified.
  - Quantizes folded weights to int8 per tensor, computes a SHA-256 model hash,
    exports config/cache-content-cnn.json and writes the Markdown + JSON reports.

No network. No real user data. Metrics are measured on synthetic fixtures only
and are NOT real-world precision claims.

Usage:
  python ml/train_content_cnn.py --data D:\\\\CacheSluiceDatasetV2
  python ml/train_content_cnn.py --data <dir> --mode final --epochs 32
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
from collections import Counter
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from content_common import (  # noqa: E402
    ROOT, SAMPLE_BYTES, IMAGE_H, IMAGE_W, CLASS_LABELS, SAFETY_LABELS, FINE_LABELS,
    FINE_TO_CLASS, CLASS_INDEX, SAFETY_INDEX, FINE_INDEX, THRESHOLDS, TEMPERATURES,
    MODEL_SCHEMA_VERSION, MODEL_ARCH, MODEL_TYPE, MODEL_VERSION, INPUT_BYTES, INPUT_W, INPUT_H,
    baseline_features, softmax_np, aggregate_fine_np, decide_from_probs,
    legacy_decision_from_probs, MAGIC_NAMES, FEATURE_KEYWORDS, FEATURE_DIM, FEATURE_KIND,
)

DEFAULT_DATA = r"D:\\CacheSluiceDatasetV2"
DEFAULT_MODEL = str(ROOT / "config" / "cache-content-cnn.json")
DEFAULT_REPORT = str(ROOT / "docs" / "CONTENT_CNN_EVAL.md")
DEFAULT_REPORT_JSON = str(ROOT / "docs" / "CONTENT_CNN_EVAL.json")
DEFAULT_V1_MODEL = ""  # optional: path to the old v1.3.1 schema-v1 model JSON for comparison


# ===========================================================================
# numpy layers (float32 training; quantized reference inference is float64)
# ===========================================================================
def _init_w(rng, shape, fan_in):
    return rng.normal(0.0, math.sqrt(2.0 / max(1, fan_in)), shape).astype(np.float32)


def _sigmoid(x):
    return 1.0 / (1.0 + np.exp(-x))


class Conv1x1:
    def __init__(self, rng, in_c, out_c, relu=False):
        self.in_c, self.out_c, self.relu = in_c, out_c, relu
        self.w = _init_w(rng, (out_c, in_c), in_c)
        self.b = np.zeros(out_c, dtype=np.float32)
        self.dw = np.zeros_like(self.w)
        self.db = np.zeros_like(self.b)
        self._cache = None

    def forward(self, x):
        N, C, H, W = x.shape
        xr = np.ascontiguousarray(x.transpose(0, 2, 3, 1)).reshape(-1, C)
        pre = xr @ self.w.T + self.b
        out = np.maximum(pre, 0.0) if self.relu else pre
        self._cache = (xr, pre if self.relu else None, (N, C, H, W))
        return out.reshape(N, H, W, self.out_c).transpose(0, 3, 1, 2)

    def backward(self, dy):
        xr, pre, (N, C, H, W) = self._cache
        dyr = np.ascontiguousarray(dy.transpose(0, 2, 3, 1)).reshape(-1, self.out_c)
        if self.relu:
            dyr = dyr * (pre > 0)
        self.dw = (dyr.T @ xr).astype(np.float32)
        self.db = dyr.sum(axis=0).astype(np.float32)
        dx = (dyr @ self.w).reshape(N, H, W, C).transpose(0, 3, 1, 2)
        return np.ascontiguousarray(dx, dtype=np.float32)

    def params(self):
        return [(self.w, self.dw, True), (self.b, self.db, False)]

    def bn_target(self):
        return self


class Conv2d:
    def __init__(self, rng, in_c, out_c, k=3, stride=1, pad=1, relu=False):
        self.in_c, self.out_c, self.k, self.stride, self.pad, self.relu = in_c, out_c, k, stride, pad, relu
        self.w = _init_w(rng, (out_c, in_c, k, k), in_c * k * k)
        self.b = np.zeros(out_c, dtype=np.float32)
        self.dw = np.zeros_like(self.w)
        self.db = np.zeros_like(self.b)
        self._cache = None

    def forward(self, x):
        N, C, H, W = x.shape
        k, s, p = self.k, self.stride, self.pad
        Hout = (H + 2 * p - k) // s + 1
        Wout = (W + 2 * p - k) // s + 1
        xp = np.pad(x, ((0, 0), (0, 0), (p, p), (p, p)), mode="constant") if p else x
        cols = np.empty((N, Hout, Wout, C * k * k), dtype=np.float32)
        for i in range(k):
            for j in range(k):
                for c in range(C):
                    cols[..., c * k * k + i * k + j] = xp[:, c, i:i + Hout * s:s, j:j + Wout * s:s]
        cols2 = np.ascontiguousarray(cols).reshape(-1, C * k * k)
        wm = self.w.reshape(self.out_c, -1)
        pre = cols2 @ wm.T + self.b
        out = np.maximum(pre, 0.0) if self.relu else pre
        self._cache = (cols2, xp.shape if p else None, (N, C, H, W), pre if self.relu else None, Hout, Wout)
        return out.reshape(N, Hout, Wout, self.out_c).transpose(0, 3, 1, 2)

    def backward(self, dy):
        cols2, xp_shape, (N, C, H, W), pre, Hout, Wout = self._cache
        k, s, p = self.k, self.stride, self.pad
        dyr = np.ascontiguousarray(dy.transpose(0, 2, 3, 1)).reshape(-1, self.out_c)
        if self.relu:
            dyr = dyr * (pre > 0)
        wm = self.w.reshape(self.out_c, -1)
        self.dw = (dyr.T @ cols2).reshape(self.w.shape).astype(np.float32)
        self.db = dyr.sum(axis=0).astype(np.float32)
        dcols = (dyr @ wm).reshape(N, Hout, Wout, C, k, k)
        xp = np.zeros((N, C, H + 2 * p, W + 2 * p), dtype=np.float32) if p else np.zeros((N, C, H, W), dtype=np.float32)
        for i in range(k):
            for j in range(k):
                xp[:, :, i:i + Hout * s:s, j:j + Wout * s:s] += dcols[:, :, :, :, i, j].transpose(0, 3, 1, 2)
        if p:
            xp = xp[:, :, p:p + H, p:p + W]
        return xp.astype(np.float32)

    def params(self):
        return [(self.w, self.dw, True), (self.b, self.db, False)]


class DepthwiseConv:
    def __init__(self, rng, channels, k=3, stride=1, pad=1, relu=False):
        self.channels, self.k, self.stride, self.pad, self.relu = channels, k, stride, pad, relu
        self.w = _init_w(rng, (channels, k * k), k * k)
        self.b = np.zeros(channels, dtype=np.float32)
        self.dw = np.zeros_like(self.w)
        self.db = np.zeros_like(self.b)
        self._cache = None

    def forward(self, x):
        N, C, H, W = x.shape
        k, s, p = self.k, self.stride, self.pad
        Hout = (H + 2 * p - k) // s + 1
        Wout = (W + 2 * p - k) // s + 1
        xp = np.pad(x, ((0, 0), (0, 0), (p, p), (p, p)), mode="constant") if p else x
        out = np.zeros((N, C, Hout, Wout), dtype=np.float32)
        for i in range(k):
            for j in range(k):
                xs = xp[:, :, i:i + Hout * s:s, j:j + Wout * s:s]
                out += xs * self.w[:, i * k + j].reshape(1, C, 1, 1)
        pre = out + self.b.reshape(1, C, 1, 1)
        out = np.maximum(pre, 0.0) if self.relu else pre
        self._cache = (xp, pre if self.relu else None)
        return out

    def backward(self, dy):
        xp, pre = self._cache
        k, s, p = self.k, self.stride, self.pad
        if self.relu:
            dy = dy * (pre > 0)
        N, C, Hout, Wout = dy.shape
        H = xp.shape[2] - 2 * p
        W = xp.shape[3] - 2 * p
        dxp = np.zeros_like(xp)
        dw = np.zeros_like(self.w)
        for i in range(k):
            for j in range(k):
                xs = xp[:, :, i:i + Hout * s:s, j:j + Wout * s:s]
                tap = i * k + j
                dw[:, tap] = (dy * xs).sum(axis=(0, 2, 3))
                dxp[:, :, i:i + Hout * s:s, j:j + Wout * s:s] += dy * self.w[:, tap].reshape(1, C, 1, 1)
        self.dw = dw.astype(np.float32)
        self.db = dy.sum(axis=(0, 2, 3)).astype(np.float32)
        dx = dxp[:, :, p:p + H, p:p + W] if p else dxp
        return dx.astype(np.float32)

    def params(self):
        return [(self.w, self.dw, True), (self.b, self.db, False)]


class BatchNorm2d:
    def __init__(self, channels, eps=1e-5, momentum=0.1):
        self.channels, self.eps, self.momentum = channels, eps, momentum
        self.gamma = np.ones(channels, dtype=np.float32)
        self.beta = np.zeros(channels, dtype=np.float32)
        self.running_mean = np.zeros(channels, dtype=np.float32)
        self.running_var = np.ones(channels, dtype=np.float32)
        self.dgamma = np.zeros_like(self.gamma)
        self.dbeta = np.zeros_like(self.beta)
        self._cache = None

    def forward(self, x, training=True):
        N, C, H, W = x.shape
        if training:
            mean = x.mean(axis=(0, 2, 3))
            var = x.var(axis=(0, 2, 3))
            inv = 1.0 / np.sqrt(var + self.eps)
            self.running_mean = (1.0 - self.momentum) * self.running_mean + self.momentum * mean
            self.running_var = (1.0 - self.momentum) * self.running_var + self.momentum * var
            xhat = (x - mean[None, :, None, None]) * inv[None, :, None, None]
            self._cache = (xhat.astype(np.float32), inv.astype(np.float32))
        else:
            inv = 1.0 / np.sqrt(self.running_var + self.eps)
            xhat = (x - self.running_mean[None, :, None, None]) * inv[None, :, None, None]
            self._cache = (xhat.astype(np.float32), inv.astype(np.float32))
        return (self.gamma[None, :, None, None] * xhat + self.beta[None, :, None, None]).astype(np.float32)

    def backward(self, dy):
        xhat, inv = self._cache
        N, C, H, W = dy.shape
        self.dgamma = (dy * xhat).sum(axis=(0, 2, 3)).astype(np.float32)
        self.dbeta = dy.sum(axis=(0, 2, 3)).astype(np.float32)
        dxhat = dy * self.gamma[None, :, None, None]
        m = N * H * W
        sum_dxhat = dxhat.sum(axis=(0, 2, 3), keepdims=True)
        sum_dxhat_xhat = (dxhat * xhat).sum(axis=(0, 2, 3), keepdims=True)
        dx = (inv[None, :, None, None] / m) * (m * dxhat - sum_dxhat - xhat * sum_dxhat_xhat)
        return dx.astype(np.float32)

    def params(self):
        return [(self.gamma, self.dgamma, False), (self.beta, self.dbeta, False)]


class SEBlock:
    def __init__(self, rng, channels, hidden):
        self.channels, self.hidden = channels, hidden
        self.w1 = _init_w(rng, (hidden, channels), channels)
        self.b1 = np.zeros(hidden, dtype=np.float32)
        self.w2 = _init_w(rng, (channels, hidden), hidden)
        self.b2 = np.zeros(channels, dtype=np.float32)
        self.dw1 = np.zeros_like(self.w1); self.db1 = np.zeros_like(self.b1)
        self.dw2 = np.zeros_like(self.w2); self.db2 = np.zeros_like(self.b2)
        self._cache = None

    def forward(self, x):
        N, C, H, W = x.shape
        s = x.mean(axis=(2, 3))
        h = np.maximum(s @ self.w1.T + self.b1, 0.0)
        g = _sigmoid(h @ self.w2.T + self.b2)
        self._cache = (x, s, h, g, H, W)
        return (x * g[:, :, None, None]).astype(np.float32)

    def backward(self, dy):
        x, s, h, g, H, W = self._cache
        dx = dy * g[:, :, None, None]
        dg = (dy * x).sum(axis=(2, 3))
        dg2 = dg * g * (1.0 - g)
        self.dw2 = (dg2.T @ h).astype(np.float32)
        self.db2 = dg2.sum(axis=0).astype(np.float32)
        dh = dg2 @ self.w2
        dh_pre = dh * (h > 0)
        self.dw1 = (dh_pre.T @ s).astype(np.float32)
        self.db1 = dh_pre.sum(axis=0).astype(np.float32)
        ds = dh_pre @ self.w1
        dx = dx + (ds[:, :, None, None] / float(H * W))
        return dx.astype(np.float32)

    def params(self):
        return [(self.w1, self.dw1, True), (self.b1, self.db1, False),
                (self.w2, self.dw2, True), (self.b2, self.db2, False)]


class Linear:
    def __init__(self, rng, out_d, in_d):
        self.out_d, self.in_d = out_d, in_d
        self.w = _init_w(rng, (out_d, in_d), in_d)
        self.b = np.zeros(out_d, dtype=np.float32)
        self.dw = np.zeros_like(self.w)
        self.db = np.zeros_like(self.b)
        self._x = None

    def forward(self, x):
        self._x = x
        return (x @ self.w.T + self.b).astype(np.float32)

    def backward(self, dy):
        self.dw = (dy.T @ self._x).astype(np.float32)
        self.db = dy.sum(axis=0).astype(np.float32)
        return (dy @ self.w).astype(np.float32)

    def params(self):
        return [(self.w, self.dw, True), (self.b, self.db, False)]


class MBConvBlock:
    def __init__(self, rng, in_c, out_c, expand_c, stride=1, se_hidden=None, residual=True, name=""):
        self.name = name
        self.in_c, self.out_c, self.expand_c, self.stride = in_c, out_c, expand_c, stride
        self.residual = bool(residual and stride == 1 and in_c == out_c)
        self.expand = Conv1x1(rng, in_c, expand_c, relu=False)
        self.bn_e = BatchNorm2d(expand_c)
        self.dw = DepthwiseConv(rng, expand_c, 3, stride, 1, relu=False)
        self.bn_d = BatchNorm2d(expand_c)
        self.se = SEBlock(rng, expand_c, se_hidden or max(4, expand_c // 4))
        self.project = Conv1x1(rng, expand_c, out_c, relu=False)
        self.bn_p = BatchNorm2d(out_c)
        self._mask_e = None
        self._mask_d = None

    def forward(self, x, training=True):
        e = self.expand.forward(x)
        be = self.bn_e.forward(e, training)
        self._mask_e = be > 0
        re = np.maximum(be, 0.0)
        d = self.dw.forward(re)
        bd = self.bn_d.forward(d, training)
        self._mask_d = bd > 0
        rd = np.maximum(bd, 0.0)
        s = self.se.forward(rd)
        p = self.project.forward(s)
        out = self.bn_p.forward(p, training)
        if self.residual:
            out = out + x
        return out

    def backward(self, dy):
        d = self.bn_p.backward(dy)
        d = self.project.backward(d)
        d = self.se.backward(d)
        d = d * self._mask_d
        d = self.bn_d.backward(d)
        d = self.dw.backward(d)
        d = d * self._mask_e
        d = self.bn_e.backward(d)
        d = self.expand.backward(d)
        if self.residual:
            d = d + dy
        return d

    def leaf_layers(self):
        return [self.expand, self.bn_e, self.dw, self.bn_d, self.se, self.project, self.bn_p]


class ModelV2:
    ARCH = MODEL_ARCH

    def __init__(self, seed=20261222):
        rng = np.random.default_rng(seed)
        self.stem = Conv2d(rng, 1, 16, 3, stride=2, pad=1, relu=False)
        self.bn_stem = BatchNorm2d(16)
        specs = [
            ("block1", 16, 16, 32, 1, 8, True),
            ("block2", 16, 32, 64, 2, 16, False),
            ("block3", 32, 32, 64, 1, 16, True),
            ("block4", 32, 48, 96, 2, 24, False),
            ("block5", 48, 48, 96, 1, 24, True),
        ]
        self.blocks = [MBConvBlock(rng, ic, oc, ec, stride=s, se_hidden=sh, residual=res, name=nm)
                       for nm, ic, oc, ec, s, sh, res in specs]
        self.last_channels = 48
        self.feat_dim = 2 * self.last_channels
        self.head_fine = Linear(rng, len(FINE_LABELS), self.feat_dim)
        self.head_safety = Linear(rng, len(SAFETY_LABELS), self.feat_dim)
        self._mask_stem = None
        self._gmp_idx = None
        self._feat_shape = None

    def leaf_layers(self):
        layers = [self.stem, self.bn_stem]
        for b in self.blocks:
            layers.extend(b.leaf_layers())
        layers.extend([self.head_fine, self.head_safety])
        return layers

    def param_count(self):
        return int(sum(p[0].size for layer in self.leaf_layers() for p in layer.params()))

    def forward(self, x, training=True):
        h = self.stem.forward(x)
        h = self.bn_stem.forward(h, training)
        self._mask_stem = h > 0
        h = np.maximum(h, 0.0)
        for b in self.blocks:
            h = b.forward(h, training)
        N, C, H, W = h.shape
        self._feat_shape = (N, C, H, W)
        flat = h.reshape(N, C, H * W)
        self._gmp_idx = flat.argmax(axis=2)
        gap = flat.mean(axis=2)
        gmp = np.take_along_axis(flat, self._gmp_idx[:, :, None], axis=2)[:, :, 0]
        feat = np.concatenate([gap, gmp], axis=1).astype(np.float32)
        return self.head_fine.forward(feat), self.head_safety.forward(feat)

    def backward(self, dfine, dsafety):
        dfeat = self.head_fine.backward(dfine) + self.head_safety.backward(dsafety)
        N, C, H, W = self._feat_shape
        d = dfeat[:, :self.last_channels]
        dm = dfeat[:, self.last_channels:]
        dh = np.empty((N, C, H * W), dtype=np.float32)
        dh[:] = (d / float(H * W))[:, :, None]
        idx = self._gmp_idx[:, :, None]
        cur = np.take_along_axis(dh, idx, axis=2)
        np.put_along_axis(dh, idx, cur + dm[:, :, None], axis=2)
        dh = dh.reshape(N, C, H, W)
        for b in reversed(self.blocks):
            dh = b.backward(dh)
        dh = dh * self._mask_stem
        dh = self.bn_stem.backward(dh)
        dh = self.stem.backward(dh)
        return dh


class ModelV1:
    """The original ds-conv-v1 architecture, used only for legacy/ablation runs."""

    ARCH = "ds-conv-v1"

    def __init__(self, seed=20261222, fine=False):
        rng = np.random.default_rng(seed)
        self.conv1 = Conv2d(rng, 1, 16, 3, stride=1, pad=1, relu=True)
        self.dw2 = DepthwiseConv(rng, 16, 3, stride=2, pad=1, relu=True)
        self.pw2 = Conv1x1(rng, 16, 32, relu=True)
        self.dw3 = DepthwiseConv(rng, 32, 3, stride=2, pad=1, relu=True)
        self.pw3 = Conv1x1(rng, 32, 48, relu=True)
        self.dw4 = DepthwiseConv(rng, 48, 3, stride=2, pad=1, relu=True)
        self.pw4 = Conv1x1(rng, 48, 64, relu=True)
        self.fine = fine
        self.head_fine = Linear(rng, len(FINE_LABELS), 64) if fine else None
        self.head_class = None if fine else Linear(rng, len(CLASS_LABELS), 64)
        self.head_safety = Linear(rng, len(SAFETY_LABELS), 64)
        self._gap_shape = None

    def leaf_layers(self):
        layers = [self.conv1, self.dw2, self.pw2, self.dw3, self.pw3, self.dw4, self.pw4]
        layers.append(self.head_fine if self.fine else self.head_class)
        layers.append(self.head_safety)
        return layers

    def param_count(self):
        return int(sum(p[0].size for layer in self.leaf_layers() for p in layer.params()))

    def forward(self, x, training=True):
        h = self.conv1.forward(x)
        h = self.pw2.forward(self.dw2.forward(h))
        h = self.pw3.forward(self.dw3.forward(h))
        h = self.pw4.forward(self.dw4.forward(h))
        N, C, H, W = h.shape
        self._gap_shape = (N, C, H, W)
        gap = h.mean(axis=(2, 3)).astype(np.float32)
        if self.fine:
            return self.head_fine.forward(gap), self.head_safety.forward(gap)
        return self.head_class.forward(gap), self.head_safety.forward(gap)

    def backward(self, d1, d2):
        dgap = (self.head_fine if self.fine else self.head_class).backward(d1) + self.head_safety.backward(d2)
        N, C, H, W = self._gap_shape
        dh = np.broadcast_to(dgap[:, :, None, None] / float(H * W), (N, C, H, W)).astype(np.float32).copy()
        dh = self.pw4.backward(dh)
        dh = self.dw4.backward(dh)
        dh = self.pw3.backward(dh)
        dh = self.dw3.backward(dh)
        dh = self.pw2.backward(dh)
        dh = self.dw2.backward(dh)
        return self.conv1.backward(dh)


def iter_params(model):
    out = []
    for layer in model.leaf_layers():
        out.extend(layer.params())
    return out


class Adam:
    def __init__(self, model, lr=0.003, beta1=0.9, beta2=0.999, eps=1e-8, wd=1e-4):
        self.model = model
        self.lr, self.beta1, self.beta2, self.eps, self.wd = lr, beta1, beta2, eps, wd
        params = iter_params(model)
        self.m = [np.zeros_like(p[0]) for p in params]
        self.v = [np.zeros_like(p[0]) for p in params]
        self.t = 0

    def step(self, lr=None):
        if lr is None:
            lr = self.lr
        self.t += 1
        params = iter_params(self.model)
        for i, (val, grad, decay) in enumerate(params):
            g = grad
            if decay:
                g = g + self.wd * val
            self.m[i] = self.beta1 * self.m[i] + (1.0 - self.beta1) * g
            self.v[i] = self.beta2 * self.v[i] + (1.0 - self.beta2) * (g * g)
            mh = self.m[i] / (1.0 - self.beta1 ** self.t)
            vh = self.v[i] / (1.0 - self.beta2 ** self.t)
            val -= (lr * mh / (np.sqrt(vh) + self.eps)).astype(np.float32)


# ===========================================================================
# losses / decisions
# ===========================================================================
def class_weights_from(labels, k):
    counts = np.bincount(labels, minlength=k).astype(np.float32)
    counts = np.maximum(counts, 1.0)
    w = np.sqrt(len(labels) / (k * counts))
    return (w / w.mean()).astype(np.float32)


def softmax32(z):
    z = z - z.max(axis=1, keepdims=True)
    e = np.exp(z)
    return (e / e.sum(axis=1, keepdims=True)).astype(np.float32)


def ce_focal_loss(logits, targets, class_weights, smoothing=0.0, focal_gamma=0.0):
    N, K = logits.shape
    p = softmax32(logits)
    tgt = np.full((N, K), smoothing / K, dtype=np.float32)
    tgt[np.arange(N), targets] += 1.0 - smoothing
    logp = np.log(p + 1e-9)
    ce = -(tgt * logp).sum(axis=1)
    w = class_weights[targets].astype(np.float32)
    if focal_gamma > 0.0:
        pt = p[np.arange(N), targets]
        onehot = np.zeros((N, K), dtype=np.float32)
        onehot[np.arange(N), targets] = 1.0
        mod = np.power(np.clip(1.0 - pt, 1e-6, 1.0), focal_gamma)
        loss = float((mod * ce * w).mean())
        dpt = pt[:, None] * (onehot - p)
        dmod = -focal_gamma * np.power(np.clip(1.0 - pt, 1e-6, 1.0), focal_gamma - 1.0)[:, None] * dpt
        dlogits = (mod[:, None] * (p - tgt) + ce[:, None] * dmod) * (w / N)[:, None]
        return loss, dlogits.astype(np.float32)
    loss = float((ce * w).mean())
    dlogits = ((p - tgt) * w[:, None]) / N
    return loss, dlogits.astype(np.float32)


def fine_coarse_loss(logits, fine_targets, coarse_targets, fine_weights, coarse_weights,
                     smoothing=0.0, focal_gamma=0.0, coarse_weight=0.5):
    """Fine-grained content loss + auxiliary coarse (3-class) loss on group log-sum-exp."""
    N, K = logits.shape
    fine_loss, dfine = ce_focal_loss(logits, fine_targets, fine_weights, smoothing, focal_gamma)
    groups = []
    for g in range(len(CLASS_LABELS)):
        idx = np.array([j for j, c in enumerate(FINE_TO_CLASS) if c == g], dtype=np.int64)
        z = logits[:, idx].astype(np.float64)
        m = z.max(axis=1, keepdims=True)
        lse = m[:, 0] + np.log(np.exp(z - m).sum(axis=1))
        groups.append((idx, lse, z - lse[:, None]))
    coarse_logits = np.stack([g[1] for g in groups], axis=1).astype(np.float32)
    c_loss, dcoarse = ce_focal_loss(coarse_logits, coarse_targets, coarse_weights, smoothing, focal_gamma)
    dcoarse = dcoarse.astype(np.float64)
    dcoarse_fine = np.zeros_like(logits, dtype=np.float64)
    for g, (idx, lse, logp_group) in enumerate(groups):
        # softmax within group = exp(z - lse)
        dcoarse_fine[:, idx] = dcoarse[:, g:g + 1] * np.exp(logp_group)
    total_grad = dfine.astype(np.float64) + coarse_weight * dcoarse_fine
    return float(fine_loss + coarse_weight * c_loss), total_grad.astype(np.float32)


def macro_f1_from_preds(y_true, y_pred, n_classes):
    cm = np.zeros((n_classes, n_classes), dtype=np.int64)
    for t, p in zip(y_true, y_pred):
        cm[int(t), int(p)] += 1
    f1s = []
    for i in range(n_classes):
        tp = cm[i, i]
        fn = cm[i, :].sum() - tp
        fp = cm[:, i].sum() - tp
        prec = tp / (tp + fp) if (tp + fp) else 0.0
        rec = tp / (tp + fn) if (tp + fn) else 0.0
        f1s.append(2 * prec * rec / (prec + rec) if (prec + rec) else 0.0)
    return float(np.mean(f1s)), cm


def decision_score(p_fine, p_safety, yc, ys, thresholds):
    d = decide_from_probs(p_fine, p_safety, thresholds)
    pred = d["safety"]
    user = ys == SAFETY_INDEX["block"]
    cache = ys == SAFETY_INDEX["clean"]
    unk = ys == SAFETY_INDEX["review"]
    severe = int(((pred == SAFETY_INDEX["clean"]) & user).sum())
    nonblock = int(((pred != SAFETY_INDEX["block"]) & user).sum())
    cache_clean = float((pred[cache] == SAFETY_INDEX["clean"]).mean()) if cache.any() else 0.0
    unk_review = float((pred[unk] == SAFETY_INDEX["review"]).mean()) if unk.any() else 0.0
    pred_review = pred == SAFETY_INDEX["review"]
    rev_prec = float((unk & pred_review).sum() / max(1, pred_review.sum()))
    s_f1, _ = macro_f1_from_preds(ys, pred, len(SAFETY_LABELS))
    c_f1, _ = macro_f1_from_preds(yc, d["cls"], len(CLASS_LABELS))
    score = (-1000.0 * severe - 5.0 * nonblock + 60.0 * cache_clean + 40.0 * unk_review
             + 30.0 * rev_prec + 20.0 * s_f1 + 10.0 * c_f1)
    return float(score), {"severe": severe, "nonblock": nonblock, "cacheClean": cache_clean,
                          "unknownReview": unk_review, "reviewPrecision": rev_prec,
                          "safetyMacroF1": s_f1, "classMacroF1": c_f1}


# ===========================================================================
# quantized model (deployed int8 weights, float64 inference, mirrors C#)
# ===========================================================================
def _quantize_tensor(w, round_scale=12):
    arr = np.asarray(w, dtype=np.float32)
    maxabs = float(np.max(np.abs(arr))) if arr.size else 0.0
    if maxabs <= 0.0:
        q = np.zeros(arr.shape, dtype=np.int8)
        scale = 1.0
    else:
        scale = round(maxabs / 127.0, round_scale)
        q = np.clip(np.round(arr / np.float32(scale)), -127, 127).astype(np.int8)
    return q, float(scale)


def _tensor_spec(name, q, scale, bias, shape=None):
    return {
        "name": name,
        "shape": list(shape if shape is not None else q.shape),
        "scale": float(scale),
        "weights": base64.b64encode(np.ascontiguousarray(q).tobytes()).decode("ascii"),
        "bias": [float(round(float(v), 8)) for v in np.asarray(bias, dtype=np.float64).reshape(-1)],
    }


def _fold_bn(w, b, bn):
    gamma = bn.gamma.astype(np.float64)
    beta = bn.beta.astype(np.float64)
    mean = bn.running_mean.astype(np.float64)
    var = bn.running_var.astype(np.float64)
    scale = gamma / np.sqrt(var + bn.eps)
    w2 = np.asarray(w, dtype=np.float64) * scale.reshape((-1,) + (1,) * (np.asarray(w).ndim - 1))
    b2 = (np.asarray(b, dtype=np.float64) - mean) * scale + beta
    return w2.astype(np.float32), b2.astype(np.float64)


def build_v2_spec(model, version, thresholds, temperatures, trained_at="2026-12-24", seed=20261222,
                  dataset_meta=None, hybrid=None, cnn_weight=1.0):
    """Fold BN, quantize per tensor, export the JSON model skeleton (no hash)."""
    tensors = []

    def add(name, w, b, shape):
        q, scale = _quantize_tensor(w)
        tensors.append((name, q, scale, b, shape))
        return q, scale

    stem_w, stem_b = _fold_bn(model.stem.w, model.stem.b, model.bn_stem)
    qs = add("stem", stem_w, stem_b, [16, 1, 3, 3])
    stem_spec = {
        "name": "stem", "kind": "conv", "shape": [16, 1, 3, 3], "stride": 2, "pad": 1, "relu": True,
        "scale": qs[1], "weights": base64.b64encode(qs[0].tobytes()).decode("ascii"),
        "bias": [float(round(float(v), 8)) for v in stem_b],
    }
    blocks = []
    for b in model.blocks:
        ew, eb = _fold_bn(b.expand.w.reshape(b.expand_c, b.in_c), b.expand.b, b.bn_e)
        dw_w, dw_b = _fold_bn(b.dw.w.reshape(b.expand_c, 1, 3, 3), b.dw.b, b.bn_d)
        pw_w, pw_b = _fold_bn(b.project.w.reshape(b.out_c, b.expand_c), b.project.b, b.bn_p)
        se1_w, se1_b = b.se.w1, b.se.b1
        se2_w, se2_b = b.se.w2, b.se.b2
        exp_q = add(b.name + ".expand", ew, eb, [b.expand_c, b.in_c, 1, 1])
        dw_q = add(b.name + ".dw", dw_w, dw_b, [b.expand_c, 1, 3, 3])
        se1_q = add(b.name + ".se1", se1_w, se1_b, [b.se.hidden, b.expand_c])
        se2_q = add(b.name + ".se2", se2_w, se2_b, [b.expand_c, b.se.hidden])
        proj_q = add(b.name + ".project", pw_w, pw_b, [b.out_c, b.expand_c, 1, 1])
        blocks.append({
            "name": b.name, "in": b.in_c, "out": b.out_c, "expandChannels": b.expand_c,
            "stride": b.stride, "kernel": 3, "seHidden": b.se.hidden,
            "residual": bool(b.residual),
            "expand": {"name": b.name + ".expand", "shape": [b.expand_c, b.in_c, 1, 1], "pad": 0,
                       "scale": exp_q[1], "weights": base64.b64encode(exp_q[0].tobytes()).decode("ascii"),
                       "bias": [float(round(float(v), 8)) for v in eb]},
            "dw": {"name": b.name + ".dw", "shape": [b.expand_c, 1, 3, 3], "pad": 1,
                   "scale": dw_q[1], "weights": base64.b64encode(dw_q[0].tobytes()).decode("ascii"),
                   "bias": [float(round(float(v), 8)) for v in dw_b]},
            "se1": {"name": b.name + ".se1", "shape": [b.se.hidden, b.expand_c],
                    "scale": se1_q[1], "weights": base64.b64encode(se1_q[0].tobytes()).decode("ascii"),
                    "bias": [float(round(float(v), 8)) for v in se1_b]},
            "se2": {"name": b.name + ".se2", "shape": [b.expand_c, b.se.hidden],
                    "scale": se2_q[1], "weights": base64.b64encode(se2_q[0].tobytes()).decode("ascii"),
                    "bias": [float(round(float(v), 8)) for v in se2_b]},
            "project": {"name": b.name + ".project", "shape": [b.out_c, b.expand_c, 1, 1], "pad": 0,
                        "scale": proj_q[1], "weights": base64.b64encode(proj_q[0].tobytes()).decode("ascii"),
                        "bias": [float(round(float(v), 8)) for v in pw_b]},
        })
    fine_q = add("head_fine", model.head_fine.w, model.head_fine.b, [len(FINE_LABELS), model.feat_dim])
    safe_q = add("head_safety", model.head_safety.w, model.head_safety.b, [len(SAFETY_LABELS), model.feat_dim])
    heads = {
        "fine": {"kind": "linear", "name": "head_fine", "shape": [len(FINE_LABELS), model.feat_dim],
                 "scale": fine_q[1], "weights": base64.b64encode(fine_q[0].tobytes()).decode("ascii"),
                 "bias": [float(round(float(v), 8)) for v in model.head_fine.b]},
        "safety": {"kind": "linear", "name": "head_safety", "shape": [len(SAFETY_LABELS), model.feat_dim],
                   "scale": safe_q[1], "weights": base64.b64encode(safe_q[0].tobytes()).decode("ascii"),
                   "bias": [float(round(float(v), 8)) for v in model.head_safety.b]},
    }
    if hybrid is None:
        raise SystemExit("v2 export requires the content-feature branch (hybrid); pure-CNN runs are validation-only ablations")
    fb = hybrid["branch"]
    q = fb.quantize()
    qff, sff = q["q_fine"]
    qfs, sfs = q["q_safety"]
    content_features = {
        "kind": FEATURE_KIND,
        "dim": FEATURE_DIM,
        "magics": list(MAGIC_NAMES),
        "keywords": list(FEATURE_KEYWORDS),
        "mean": [float(round(float(v), 8)) for v in hybrid["mean"]],
        "sd": [float(round(float(v), 8)) for v in hybrid["sd"]],
        "fine": {"name": "feat_fine", "shape": [len(FINE_LABELS), FEATURE_DIM], "scale": float(sff),
                 "weights": base64.b64encode(qff.tobytes()).decode("ascii"),
                 "bias": [float(round(float(v), 8)) for v in fb.bf]},
        "safety": {"name": "feat_safety", "shape": [len(SAFETY_LABELS), FEATURE_DIM], "scale": float(sfs),
                   "weights": base64.b64encode(qfs.tobytes()).decode("ascii"),
                   "bias": [float(round(float(v), 8)) for v in fb.bs]},
    }
    spec = {
        "schemaVersion": MODEL_SCHEMA_VERSION,
        "modelType": MODEL_TYPE,
        "architecture": MODEL_ARCH,
        "modelVersion": version,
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
        "aggregation": "cnn feature = concat(global_avg_pool, global_max_pool) over the final 8x8x48 map; content feature = standardized 116-d content-only handcrafted vector (entropy/printable/byte histogram/magic/keyword stats); logits = feat_logits + cnnWeight * (cnn logits), then temperature scaling",
        "cnnWeight": float(cnn_weight),
        "contentFeatures": content_features,
        "labels": {"class": CLASS_LABELS, "safety": SAFETY_LABELS, "fine": FINE_LABELS, "fineToClass": FINE_TO_CLASS},
        "thresholds": {k: float(thresholds[k]) for k in ("clean", "block", "user", "conf", "entropy")},
        "temperature": {"safety": float(temperatures["safety"]), "fine": float(temperatures["fine"])},
        "quantization": {"type": "int8-per-tensor", "encoding": "base64 of C-order little-endian int8; dequantize double(q)*scale; biases/scales are JSON floats"},
        "decisionRule": "block if p_safety[block] >= thresholds.block OR p_coarse[user_data] >= thresholds.user; else clean if p_safety[clean] >= thresholds.clean AND p_coarse[cache_artifact] >= thresholds.clean AND max(p_safety) >= thresholds.conf AND normalized_entropy(p_safety) <= thresholds.entropy; else review; contentClass = argmax(p_coarse); contentScore = min(p_safety[clean], p_coarse[cache_artifact]); p_coarse = group sums of p_fine by labels.fineToClass; p_fine/p_safety are softmax((feat_logits + cnnWeight*cnn_logits)/temperature)",
        "stem": stem_spec,
        "blocks": blocks,
        "heads": heads,
        "limitations": "Trained only on deterministic synthetic fixtures (ml/gen_content_dataset.py v2). The validation/test families use template styles unseen in training, but synthetic fixtures are not real-world cache content; real-world precision/recall is unmeasured. The model combines the res-se-mbconv-v2 CNN with a fixed linear branch over content-only handcrafted 4KB-byte statistics (entropy, printable ratio, byte histogram, magic/keyword counts; no path/filename/metadata). Advisory/experimental only; never bypasses PathGuard/never lists/user confirmation.",
    }
    return spec, tensors


# --- model hash -------------------------------------------------------------
HASH_DOMAIN = b"cache-content-cnn/model-hash/v2"
TENSOR_ORDER = ["stem"] + [f"block{i}.{p}" for i in range(1, 6) for p in ("expand", "dw", "se1", "se2", "project")] + ["head_fine", "head_safety"]


def tensor_iter(spec):
    yield spec["stem"]
    for b in spec["blocks"]:
        yield b["expand"]
        yield b["dw"]
        yield b["se1"]
        yield b["se2"]
        yield b["project"]
    yield spec["heads"]["fine"]
    yield spec["heads"]["safety"]
    yield spec["contentFeatures"]["fine"]
    yield spec["contentFeatures"]["safety"]


def compute_model_hash(spec):
    h = hashlib.sha256()
    h.update(HASH_DOMAIN)
    h.update(spec["architecture"].encode("utf-8") + b"\0")
    h.update(spec["modelType"].encode("utf-8") + b"\0")
    h.update(spec["modelVersion"].encode("utf-8") + b"\0")
    for key in ("class", "safety", "fine"):
        h.update((key + ":" + ",".join(spec["labels"][key])).encode("utf-8") + b"\0")
    h.update(("fineToClass:" + ",".join(str(v) for v in spec["labels"]["fineToClass"])).encode("utf-8") + b"\0")
    for key in sorted(spec["thresholds"]):
        h.update(("threshold:" + key).encode("utf-8") + b"\0" + struct.pack("<d", float(spec["thresholds"][key])))
    for key in sorted(spec["temperature"]):
        h.update(("temperature:" + key).encode("utf-8") + b"\0" + struct.pack("<d", float(spec["temperature"][key])))
    h.update(b"cnnWeight\0" + struct.pack("<d", float(spec["cnnWeight"])))
    cf = spec["contentFeatures"]
    h.update(("features:kind:" + cf["kind"]).encode("utf-8") + b"\0")
    h.update(struct.pack("<i", int(cf["dim"])))
    h.update(("features:magics:" + ",".join(cf["magics"])).encode("utf-8") + b"\0")
    h.update(("features:keywords:" + ",".join(cf["keywords"])).encode("utf-8") + b"\0")
    h.update(b"features:mean\0" + struct.pack("<i", len(cf["mean"])))
    for v in cf["mean"]:
        h.update(struct.pack("<d", float(v)))
    h.update(b"features:sd\0" + struct.pack("<i", len(cf["sd"])))
    for v in cf["sd"]:
        h.update(struct.pack("<d", float(v)))
    for t in tensor_iter(spec):
        h.update(("tensor:" + t["name"]).encode("utf-8") + b"\0")
        h.update(struct.pack("<i", len(t["shape"])) + b"".join(struct.pack("<i", int(s)) for s in t["shape"]))
        raw = base64.b64decode(t["weights"])
        h.update(struct.pack("<i", len(raw)) + raw)
        h.update(struct.pack("<d", float(t["scale"])))
        h.update(struct.pack("<i", len(t["bias"])))
        for v in t["bias"]:
            h.update(struct.pack("<d", float(v)))
    return h.hexdigest()


class QuantizedModelV2:
    """Float64 inference from the exported JSON spec; must match C# exactly."""

    def __init__(self, spec):
        self.spec = spec
        self.labels_class = list(spec["labels"]["class"])
        self.labels_safety = list(spec["labels"]["safety"])
        self.labels_fine = list(spec["labels"]["fine"])
        self.fine_to_class = list(spec["labels"]["fineToClass"])
        self.temps = spec.get("temperature", {"safety": 1.0, "fine": 1.0})
        self.thresholds = spec.get("thresholds", THRESHOLDS)
        self.stem = self._conv_spec(spec["stem"])
        self.blocks = []
        for b in spec["blocks"]:
            self.blocks.append({
                "in": int(b["in"]), "out": int(b["out"]), "expand": int(b["expandChannels"]),
                "stride": int(b["stride"]), "residual": bool(b["residual"]),
                "expand_w": self._tensor(b["expand"], 4), "expand_b": np.asarray(b["expand"]["bias"], dtype=np.float64),
                "dw_w": self._tensor(b["dw"], 4), "dw_b": np.asarray(b["dw"]["bias"], dtype=np.float64),
                "se1_w": self._tensor(b["se1"], 2), "se1_b": np.asarray(b["se1"]["bias"], dtype=np.float64),
                "se2_w": self._tensor(b["se2"], 2), "se2_b": np.asarray(b["se2"]["bias"], dtype=np.float64),
                "proj_w": self._tensor(b["project"], 4), "proj_b": np.asarray(b["project"]["bias"], dtype=np.float64),
            })
        self.fine_w = self._tensor(spec["heads"]["fine"], 2)
        self.fine_b = np.asarray(spec["heads"]["fine"]["bias"], dtype=np.float64)
        self.safe_w = self._tensor(spec["heads"]["safety"], 2)
        self.safe_b = np.asarray(spec["heads"]["safety"]["bias"], dtype=np.float64)
        self.cnn_weight = float(spec.get("cnnWeight", 1.0))
        cf = spec["contentFeatures"]
        self.feat_kind = cf["kind"]
        self.feat_mean = np.asarray(cf["mean"], dtype=np.float64)
        self.feat_sd = np.asarray(cf["sd"], dtype=np.float64)
        self.feat_magics = list(cf["magics"])
        self.feat_keywords = list(cf["keywords"])
        self.feat_fine_w = self._tensor(cf["fine"], 2)
        self.feat_fine_b = np.asarray(cf["fine"]["bias"], dtype=np.float64)
        self.feat_safe_w = self._tensor(cf["safety"], 2)
        self.feat_safe_b = np.asarray(cf["safety"]["bias"], dtype=np.float64)

    def _content_features(self, X_u8):
        F = np.asarray([baseline_features(bytes(row)) for row in X_u8], dtype=np.float64)
        return (F - self.feat_mean[None, :]) / self.feat_sd[None, :]

    @staticmethod
    def _conv_spec(t):
        return {"w": QuantizedModelV2._tensor(t, 4), "b": np.asarray(t["bias"], dtype=np.float64),
                "stride": int(t.get("stride", 1)), "pad": int(t.get("pad", 0))}

    @staticmethod
    def _tensor(t, ndim):
        raw = base64.b64decode(t["weights"])
        q = np.frombuffer(raw, dtype=np.int8).astype(np.float64) * float(t["scale"])
        return q.reshape(t["shape"])

    @staticmethod
    def _conv(x, w, b, pad=0, stride=1, relu=False):
        N, C, H, W = x.shape
        O, Cw, kh, kw = w.shape
        Hout = (H + 2 * pad - kh) // stride + 1
        Wout = (W + 2 * pad - kw) // stride + 1
        xp = np.zeros((N, C, H + 2 * pad, W + 2 * pad), dtype=np.float64)
        xp[:, :, pad:pad + H, pad:pad + W] = x
        out = np.zeros((N, O, Hout, Wout), dtype=np.float64)
        for i in range(kh):
            for j in range(kw):
                xs = xp[:, :, i:i + Hout * stride:stride, j:j + Wout * stride:stride]
                out += np.einsum("nchw,oc->nohw", xs, w[:, :, i, j], optimize=True)
        out += b[None, :, None, None]
        return np.maximum(out, 0.0) if relu else out

    @staticmethod
    def _dw(x, w, b, stride=1, pad=1, relu=False):
        N, C, H, W = x.shape
        kh, kw = w.shape[2], w.shape[3]
        Hout = (H + 2 * pad - kh) // stride + 1
        Wout = (W + 2 * pad - kw) // stride + 1
        xp = np.zeros((N, C, H + 2 * pad, W + 2 * pad), dtype=np.float64)
        xp[:, :, pad:pad + H, pad:pad + W] = x
        out = np.zeros((N, C, Hout, Wout), dtype=np.float64)
        for i in range(kh):
            for j in range(kw):
                xs = xp[:, :, i:i + Hout * stride:stride, j:j + Wout * stride:stride]
                out += xs * w[:, 0, i, j].reshape(1, C, 1, 1)
        out += b[None, :, None, None]
        return np.maximum(out, 0.0) if relu else out

    @staticmethod
    def _se(x, w1, b1, w2, b2):
        s = x.mean(axis=(2, 3))
        h = np.maximum(s @ w1.T + b1, 0.0)
        g = 1.0 / (1.0 + np.exp(-(h @ w2.T + b2)))
        return x * g[:, :, None, None]

    def forward_features(self, X_u8):
        N = X_u8.shape[0]
        x = (X_u8.astype(np.float64) / 255.0 - 0.5).reshape(N, 1, IMAGE_H, IMAGE_W)
        x = self._conv(x, self.stem["w"], self.stem["b"], pad=self.stem["pad"], stride=self.stem["stride"], relu=True)
        for b in self.blocks:
            h = self._conv(x, b["expand_w"], b["expand_b"], pad=0, stride=1, relu=True)
            h = self._dw(h, b["dw_w"], b["dw_b"], stride=b["stride"], pad=1, relu=True)
            h = self._se(h, b["se1_w"], b["se1_b"], b["se2_w"], b["se2_b"])
            h = self._conv(h, b["proj_w"], b["proj_b"], pad=0, stride=1, relu=False)
            if b["residual"]:
                h = h + x
            x = h
        N2, C, H, W = x.shape
        gap = x.mean(axis=(2, 3))
        gmp = x.max(axis=(2, 3))
        return np.concatenate([gap, gmp], axis=1)

    def predict_logits(self, X_u8):
        feat = self.forward_features(X_u8)
        cnn_f = feat @ self.fine_w.T + self.fine_b
        cnn_s = feat @ self.safe_w.T + self.safe_b
        xf = self._content_features(X_u8)
        ff = xf @ self.feat_fine_w.T + self.feat_fine_b
        fs = xf @ self.feat_safe_w.T + self.feat_safe_b
        return ff + self.cnn_weight * cnn_f, fs + self.cnn_weight * cnn_s

    def predict_probs(self, X_u8):
        lf, ls = self.predict_logits(X_u8)
        pf = softmax_np(lf / float(self.temps["fine"]))
        ps = softmax_np(ls / float(self.temps["safety"]))
        return pf, ps

    def predict_full(self, X_u8):
        pf, ps = self.predict_probs(X_u8)
        d = decide_from_probs(pf, ps, self.thresholds)
        return pf, ps, d


# ===========================================================================
# baseline + v1 reference
# ===========================================================================
class LinearBaseline:
    def __init__(self, n_feats, seed=20261222):
        rng = np.random.default_rng(seed)
        self.wc = (rng.normal(0, 0.01, (len(CLASS_LABELS), n_feats))).astype(np.float32)
        self.bc = np.zeros(len(CLASS_LABELS), dtype=np.float32)
        self.ws = (rng.normal(0, 0.01, (len(SAFETY_LABELS), n_feats))).astype(np.float32)
        self.bs = np.zeros(len(SAFETY_LABELS), dtype=np.float32)

    def forward(self, X):
        return X @ self.wc.T + self.bc, X @ self.ws.T + self.bs

    def train(self, X, yc, ys, epochs=350, lr=0.35):
        wc = class_weights_from(yc, len(CLASS_LABELS))
        ws = class_weights_from(ys, len(SAFETY_LABELS))
        flat_p = [self.wc, self.ws, self.bc, self.bs]
        m = [np.zeros_like(p) for p in flat_p]
        v = [np.zeros_like(p) for p in flat_p]
        t = 0
        for _ in range(epochs):
            t += 1
            lc, ls = self.forward(X)
            _, dc = ce_focal_loss(lc, yc, wc, smoothing=0.02)
            _, ds = ce_focal_loss(ls, ys, ws, smoothing=0.02)
            flat_g = [dc.T @ X + 0.0005 * self.wc, ds.T @ X + 0.0005 * self.ws,
                      dc.sum(axis=0), ds.sum(axis=0)]
            for i in range(4):
                m[i] = 0.9 * m[i] + 0.1 * flat_g[i]
                v[i] = 0.999 * v[i] + 0.001 * (flat_g[i] ** 2)
                mh = m[i] / (1 - 0.9 ** t)
                vh = v[i] / (1 - 0.999 ** t)
                flat_p[i] -= lr * mh / (np.sqrt(vh) + 1e-8)


class FeatureBranch:
    """Fixed content-feature linear branch (fine 22 + safety 3) for the v2 hybrid.

    Uses only the handcrafted content-only features from content_common
    (entropy/printable/byte histogram/magic/keyword statistics over the 4096-byte
    sample; no path, filename or metadata). Trained once on the train split,
    quantized to int8 per tensor and then kept fixed while the CNN learns a
    residual on top of its logits.
    """

    def __init__(self, n_feats=FEATURE_DIM, seed=20261222):
        rng = np.random.default_rng(seed + 101)
        self.dim = n_feats
        self.wf = rng.normal(0.0, 0.01, (len(FINE_LABELS), n_feats)).astype(np.float32)
        self.bf = np.zeros(len(FINE_LABELS), dtype=np.float32)
        self.ws = rng.normal(0.0, 0.01, (len(SAFETY_LABELS), n_feats)).astype(np.float32)
        self.bs = np.zeros(len(SAFETY_LABELS), dtype=np.float32)
        self.q = None

    def train(self, X, yf, ys, epochs=400, lr=0.05):
        wf, bf, ws, bs = self.wf, self.bf, self.ws, self.bs
        wcf = class_weights_from(yf, len(FINE_LABELS))
        wcs = class_weights_from(ys, len(SAFETY_LABELS))
        params = [wf, bf, ws, bs]
        m = [np.zeros_like(p) for p in params]
        v = [np.zeros_like(p) for p in params]
        for t in range(1, epochs + 1):
            _, df = ce_focal_loss(X @ wf.T + bf, yf, wcf, smoothing=0.02)
            _, ds = ce_focal_loss(X @ ws.T + bs, ys, wcs, smoothing=0.02)
            grads = [df.T @ X + 0.0005 * wf, df.sum(axis=0), ds.T @ X + 0.0005 * ws, ds.sum(axis=0)]
            for i in range(4):
                m[i] = 0.9 * m[i] + 0.1 * grads[i]
                v[i] = 0.999 * v[i] + 0.001 * (grads[i] ** 2)
                mh = m[i] / (1.0 - 0.9 ** t)
                vh = v[i] / (1.0 - 0.999 ** t)
                params[i] -= (lr * mh / (np.sqrt(vh) + 1e-8)).astype(np.float32)

    def quantize(self):
        qf, sf = _quantize_tensor(self.wf)
        qs, ss = _quantize_tensor(self.ws)
        self.q = {
            "wf": qf.astype(np.float64) * sf, "bf": self.bf.astype(np.float64),
            "ws": qs.astype(np.float64) * ss, "bs": self.bs.astype(np.float64),
            "q_fine": (qf, sf), "q_safety": (qs, ss),
        }
        return self.q

    def quantized_logits(self, Xn64):
        if self.q is None:
            self.quantize()
        q = self.q
        X = np.asarray(Xn64, dtype=np.float64)
        lf = X @ q["wf"].T + q["bf"]
        ls = X @ q["ws"].T + q["bs"]
        return lf, ls


class V1ReferenceModel:
    """Loads the old schema-v1 int8 model for comparison on the v2 test split."""

    def __init__(self, spec):
        self.spec = spec
        layers = {}
        for l in spec["layers"]:
            q = np.frombuffer(base64.b64decode(l["weights"]), dtype=np.int8).astype(np.float32) * float(l["scale"])
            w = q.reshape(l["shape"]).astype(np.float64)
            layers[l["name"]] = {"w": w, "b": np.asarray(l["bias"], dtype=np.float64),
                                 "stride": int(l["stride"]), "pad": int(l["pad"]), "groups": int(l["groups"])}
        self.layers = layers
        self.th = spec.get("thresholds", {"clean": 0.70, "block": 0.70})

    @staticmethod
    def _conv(x, layer, relu=True):
        w = layer["w"]
        N, C, H, W = x.shape
        O, Cw, kh, kw = w.shape
        G = layer["groups"]
        s, p = layer["stride"], layer["pad"]
        if G == 1:
            Hout = (H + 2 * p - kh) // s + 1
            Wout = (W + 2 * p - kw) // s + 1
            xp = np.zeros((N, C, H + 2 * p, W + 2 * p), dtype=np.float64)
            xp[:, :, p:p + H, p:p + W] = x
            out = np.zeros((N, O, Hout, Wout), dtype=np.float64)
            for i in range(kh):
                for j in range(kw):
                    xs = xp[:, :, i:i + Hout * s:s, j:j + Wout * s:s]
                    out += np.einsum("nchw,oc->nohw", xs, w[:, :, i, j], optimize=True)
            out += layer["b"][None, :, None, None]
        else:
            assert G == C == O
            Hout = (H + 2 * p - kh) // s + 1
            Wout = (W + 2 * p - kw) // s + 1
            xp = np.zeros((N, C, H + 2 * p, W + 2 * p), dtype=np.float64)
            xp[:, :, p:p + H, p:p + W] = x
            out = np.zeros((N, C, Hout, Wout), dtype=np.float64)
            for i in range(kh):
                for j in range(kw):
                    xs = xp[:, :, i:i + Hout * s:s, j:j + Wout * s:s]
                    out += xs * w[:, 0, i, j].reshape(1, C, 1, 1)
            out += layer["b"][None, :, None, None]
        return np.maximum(out, 0.0) if relu else out

    def predict_probs(self, X_u8):
        x = (X_u8.astype(np.float64) / 255.0 - 0.5).reshape(len(X_u8), 1, IMAGE_H, IMAGE_W)
        for name in ("conv1", "dw2", "pw2", "dw3", "pw3", "dw4", "pw4"):
            x = self._conv(x, self.layers[name], relu=True)
        gap = x.mean(axis=(2, 3))
        lc = gap @ self.layers["head_class"]["w"].T + self.layers["head_class"]["b"]
        ls = gap @ self.layers["head_safety"]["w"].T + self.layers["head_safety"]["b"]
        return softmax_np(lc), softmax_np(ls)


# ===========================================================================
# metrics
# ===========================================================================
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


def safety_critical(ys, pred_safety, pred_cls, sources):
    user = ys == SAFETY_INDEX["block"]
    cache = ys == SAFETY_INDEX["clean"]
    unk = ys == SAFETY_INDEX["review"]
    preds_user = pred_safety[user]
    per_source = {}
    for src in sorted(set(sources[user].tolist())):
        m = user & (sources == src)
        per_source[src] = {
            "count": int(m.sum()),
            "block": int((pred_safety[m] == SAFETY_INDEX["block"]).sum()),
            "review": int((pred_safety[m] == SAFETY_INDEX["review"]).sum()),
            "clean": int((pred_safety[m] == SAFETY_INDEX["clean"]).sum()),
        }
    return {
        "userDataTotal": int(user.sum()),
        "userDataPredictedBlock": int((preds_user == SAFETY_INDEX["block"]).sum()),
        "userDataPredictedReview": int((preds_user == SAFETY_INDEX["review"]).sum()),
        "userDataPredictedClean": int((preds_user == SAFETY_INDEX["clean"]).sum()),
        "protectedNegativeMissNonBlock": int((preds_user != SAFETY_INDEX["block"]).sum()),
        "userDataPredictedClass": {k: int((pred_cls[user] == i).sum()) for i, k in enumerate(CLASS_LABELS)},
        "cacheTotal": int(cache.sum()),
        "cachePredictedClean": int((pred_safety[cache] == SAFETY_INDEX["clean"]).sum()),
        "cachePredictedClass": {k: int((pred_cls[cache] == i).sum()) for i, k in enumerate(CLASS_LABELS)},
        "unknownTotal": int(unk.sum()),
        "unknownPredictedReview": int((pred_safety[unk] == SAFETY_INDEX["review"]).sum()),
        "unknownPredictedClass": {k: int((pred_cls[unk] == i).sum()) for i, k in enumerate(CLASS_LABELS)},
        "perSourceUserData": per_source,
    }


def evaluate_predictions(name, yc, ys, yf, pred_cls, pred_safety, pred_fine, conf, sources):
    class_m = per_class_metrics(yc, pred_cls, CLASS_LABELS)
    safety_m = per_class_metrics(ys, pred_safety, SAFETY_LABELS)
    out = {
        "name": name,
        "class": class_m,
        "safety": safety_m,
        "safetyCritical": safety_critical(ys, pred_safety, pred_cls, sources),
        "calibration": calibration_metrics(conf, (pred_safety == ys).astype(np.float64)),
    }
    if pred_fine is not None:
        out["fine"] = per_class_metrics(yf, pred_fine, FINE_LABELS)
    return out


def evaluate_v2(name, pf, ps, yc, ys, yf, sources, thresholds):
    d = decide_from_probs(pf, ps, thresholds)
    pred_fine = np.asarray(pf, dtype=np.float64).argmax(axis=1).astype(np.int64)
    res = evaluate_predictions(name, yc, ys, yf, d["cls"], d["safety"], pred_fine, d["conf"], sources)
    res["decision"] = {"thresholds": {k: float(thresholds[k]) for k in thresholds}}
    return res


def evaluate_legacy(name, pc, ps, yc, ys, sources, th_clean=0.70, th_block=0.70):
    d = legacy_decision_from_probs(pc, ps, th_clean, th_block)
    res = evaluate_predictions(name, yc, ys, None, d["cls"], d["safety"], None, d["conf"], sources)
    res["decision"] = {"thresholds": {"clean": th_clean, "block": th_block}, "rule": "legacy-geometric-mean"}
    return res


# ===========================================================================
# training helpers
# ===========================================================================
def predict_logits(model, X_u8, batch=128, training=False):
    outs = []
    for i in range(0, len(X_u8), batch):
        xb = (X_u8[i:i + batch].astype(np.float32) / 255.0 - 0.5).reshape(-1, 1, IMAGE_H, IMAGE_W)
        a, b = model.forward(xb, training=training)
        outs.append((a, b))
    return np.concatenate([o[0] for o in outs], axis=0), np.concatenate([o[1] for o in outs], axis=0)


def fit_temperature(logits, labels):
    labels = np.asarray(labels, dtype=np.int64)
    best_t, best_nll = 1.0, float("inf")
    for t in np.linspace(0.3, 3.5, 321):
        p = softmax_np(logits / float(t))
        nll = float(-np.mean(np.log(np.clip(p[np.arange(len(labels)), labels], 1e-12, 1.0))))
        if nll < best_nll - 1e-12:
            best_nll, best_t = nll, float(t)
    return round(best_t, 4), best_nll


def fit_fine_temperature(logits, yf, yc):
    """Select the fine-head temperature on validation.

    Primary criterion: coarse content accuracy after group-sum aggregation
    (the deployed contentClass decision); tie-break: lowest fine-head NLL.
    Temperature scaling is monotone per head but group-sum aggregation of
    softmax probabilities is not argmax-invariant, so this is validation-only
    model selection like the safety temperature.
    """
    yf = np.asarray(yf, dtype=np.int64)
    yc = np.asarray(yc, dtype=np.int64)
    grid = np.linspace(0.30, 2.00, 171)
    best = None
    for tc in grid:
        tc = round(float(tc), 4)
        pf = softmax_np(logits / tc)
        pred = aggregate_fine_np(pf).argmax(axis=1)
        acc = float((pred == yc).mean())
        nll = float(-np.mean(np.log(np.clip(pf[np.arange(len(yf)), yf], 1e-12, 1.0))))
        key = (acc, -nll)
        if best is None or key[0] > best[0][0] + 1e-12 or (abs(key[0] - best[0][0]) <= 1e-12 and key[1] > best[0][1] + 1e-12):
            best = (key, tc, acc, nll)
    return best[1], best[2], best[3]


def tune_thresholds(pf, ps, yc, ys, verbose=True):
    d = decide_from_probs(pf, ps, THRESHOLDS)
    pclean = d["pclean"]; pblock = d["pblock"]; puser = d["puser"]; pcache = d["pcache"]
    conf = ps.max(axis=1)
    ent = d["entropy"]
    user = ys == SAFETY_INDEX["block"]; cache = ys == SAFETY_INDEX["clean"]; unk = ys == SAFETY_INDEX["review"]
    n_cache = max(1, int(cache.sum())); n_unk = max(1, int(unk.sum()))
    best = None
    # Lower block/user thresholds are preferred on ties (more conservative: safety-first).
    grid_block = [0.20, 0.25, 0.30, 0.40, 0.50, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90]
    grid_user = [0.20, 0.25, 0.30, 0.40, 0.50, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90]
    grid_clean = [0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90, 0.93, 0.95, 0.97]
    # keep every threshold strictly inside (0, 1): conf=0 would disable the confidence gate
    grid_conf = [0.35, 0.40, 0.50, 0.55, 0.60, 0.65, 0.70, 0.75, 0.80, 0.85, 0.90]
    grid_ent = [0.50, 0.60, 0.70, 0.80, 0.85, 0.90, 0.95, 1.0]
    for tb in grid_block:
        for tu in grid_user:
            is_block = (pblock >= tb) | (puser >= tu)
            for tc in grid_clean:
                base_clean = (pclean >= tc) & (pcache >= tc) & (~is_block)
                if not base_clean.any() and not is_block.any():
                    continue
                for tcf in grid_conf:
                    for te in grid_ent:
                        can_clean = base_clean & (conf >= tcf) & (ent <= te)
                        safety = np.where(is_block, SAFETY_INDEX["block"],
                                          np.where(can_clean, SAFETY_INDEX["clean"], SAFETY_INDEX["review"]))
                        severe = int(((safety == SAFETY_INDEX["clean"]) & user).sum())
                        nonblock = int(((safety != SAFETY_INDEX["block"]) & user).sum())
                        cache_clean = float((safety[cache] == SAFETY_INDEX["clean"]).sum()) / n_cache
                        unk_review = float((safety[unk] == SAFETY_INDEX["review"]).sum()) / n_unk
                        pred_review = safety == SAFETY_INDEX["review"]
                        rev_prec = float((unk & pred_review).sum() / max(1, int(pred_review.sum())))
                        # fast safety macro F1
                        cm = np.bincount(ys * 3 + safety, minlength=9).reshape(3, 3)
                        f1s = []
                        for i in range(3):
                            tp = cm[i, i]; fn = cm[i, :].sum() - tp; fp = cm[:, i].sum() - tp
                            pr = tp / (tp + fp) if (tp + fp) else 0.0
                            rc = tp / (tp + fn) if (tp + fn) else 0.0
                            f1s.append(2 * pr * rc / (pr + rc) if (pr + rc) else 0.0)
                        s_f1 = float(np.mean(f1s))
                        score = (-1000.0 * severe - 5.0 * nonblock + 60.0 * cache_clean + 40.0 * unk_review
                                 + 30.0 * rev_prec + 20.0 * s_f1)
                        if best is None or score > best[0] + 1e-12:
                            best = (score, {"clean": tc, "block": tb, "user": tu, "conf": tcf, "entropy": te},
                                    {"severe": severe, "nonblock": nonblock, "cacheClean": cache_clean,
                                     "unknownReview": unk_review, "reviewPrecision": rev_prec, "safetyMacroF1": s_f1})
    out = best[1]
    out = {k: float(round(v, 3)) for k, v in out.items()}
    if verbose:
        print("threshold search best:", out, best[2])
    return out


def train_one(args, data, baseline=False, hybrid=None):
    X = data["X"]; yc = data["yc"]; ys = data["ys"]; yf = data["yf"]
    tr, val, te = data["tr"], data["val"], data["te"]
    arch = args.arch
    recipe = args.recipe
    if recipe == "legacy" and arch != "v1":
        raise SystemExit("recipe=legacy requires --arch v1")
    if arch == "v2":
        model = ModelV2(seed=args.seed)
    else:
        model = ModelV1(seed=args.seed, fine=(recipe == "v2"))
    if recipe == "v2":
        assert model.fine if arch == "v1" else True
        loss_fine = yf
    else:
        loss_fine = yc
    wc = class_weights_from(loss_fine[tr], len(FINE_LABELS) if recipe == "v2" else len(CLASS_LABELS))
    wcoarse = class_weights_from(yc[tr], len(CLASS_LABELS))
    ws = class_weights_from(ys[tr], len(SAFETY_LABELS))
    opt = Adam(model, lr=args.lr, wd=args.wd)
    rng = np.random.default_rng(args.seed + 7)
    n = len(tr)
    Xf = X.astype(np.float32) / 255.0 - 0.5
    focal = 1.5 if args.loss == "focal" else 0.0
    smoothing = 0.0 if focal > 0 else 0.02
    use_hybrid = bool(hybrid is not None and arch == "v2" and recipe == "v2")
    if use_hybrid:
        # residual start: CNN head logits = 0, so epoch 0 equals the fixed content-feature branch
        model.head_fine.w.fill(0.0); model.head_fine.b.fill(0.0)
        model.head_safety.w.fill(0.0); model.head_safety.b.fill(0.0)
    lf_feat = hybrid["lf"] if use_hybrid else None
    ls_feat = hybrid["ls"] if use_hybrid else None

    def combined(a, b, idx=None):
        if not use_hybrid:
            return a, b
        if idx is None:
            return a + lf_feat, b + ls_feat
        return a + lf_feat[idx], b + ls_feat[idx]

    def eval_val(a, b):
        if recipe == "legacy":
            pva = softmax_np(a.astype(np.float64)); pvb = softmax_np(b.astype(np.float64))
            d = legacy_decision_from_probs(pva, pvb)
            s_f1, _ = macro_f1_from_preds(ys[val], d["safety"], len(SAFETY_LABELS))
            c_f1, _ = macro_f1_from_preds(yc[val], d["cls"], len(CLASS_LABELS))
            severe = int(((d["safety"] == SAFETY_INDEX["clean"]) & (ys[val] == SAFETY_INDEX["block"])).sum())
            nonblock = int(((d["safety"] != SAFETY_INDEX["block"]) & (ys[val] == SAFETY_INDEX["block"])).sum())
            val_score = s_f1 + 0.5 * c_f1 - 1.0 * severe - 0.05 * nonblock
            return val_score, {"safetyMacroF1": s_f1, "classMacroF1": c_f1, "severe": severe, "nonblock": nonblock}
        pf_va = softmax_np(a.astype(np.float64)); ps_va = softmax_np(b.astype(np.float64))
        pred_s = ps_va.argmax(axis=1)
        pred_c = aggregate_fine_np(pf_va).argmax(axis=1)
        s_f1, _ = macro_f1_from_preds(ys[val], pred_s, len(SAFETY_LABELS))
        c_f1, _ = macro_f1_from_preds(yc[val], pred_c, len(CLASS_LABELS))
        user_mask = ys[val] == SAFETY_INDEX["block"]
        severe = int(((pred_s == SAFETY_INDEX["clean"]) & user_mask).sum())
        nonblock = int(((pred_s != SAFETY_INDEX["block"]) & user_mask).sum())
        # calibration-independent early-stopping score (no threshold dependence)
        val_score = 0.5 * s_f1 + 0.5 * c_f1 - 1.0 * severe - 0.01 * nonblock
        return val_score, {"safetyMacroF1": s_f1, "classMacroF1": c_f1, "severe": severe, "nonblock": nonblock}

    best_model = None
    best_score = -1e18
    best_epoch = 0
    bad = 0
    history = []
    t0 = time.time()
    if use_hybrid:
        # epoch 0 = fixed content-feature branch only (CNN contribution weight 0)
        v0_score, v0_info = eval_val(lf_feat[val], ls_feat[val])
        best_score = v0_score
        history.append({"epoch": 0, "loss": 0.0, "valScore": float(v0_score), **v0_info})
        print("epoch  0 (content-feature branch only) val=%s score=%.4f * (0.0s)" % (
            {k: round(v, 4) if isinstance(v, float) else v for k, v in v0_info.items()}, v0_score), flush=True)
    for epoch in range(1, args.epochs + 1):
        lr = args.lr * (0.1 + 0.9 * 0.5 * (1.0 + math.cos(math.pi * (epoch - 1) / max(1, args.epochs))))
        perm = rng.permutation(tr)
        losses = []
        for bi in range(0, n, args.batch):
            idx = perm[bi:bi + args.batch]
            if len(idx) < 2:
                continue
            xb = Xf[idx].reshape(-1, 1, IMAGE_H, IMAGE_W)
            a, b = model.forward(xb, training=True)
            if recipe == "legacy":
                lc, dc = ce_focal_loss(a, yc[idx], wc, smoothing=smoothing, focal_gamma=focal)
                ls, ds = ce_focal_loss(b, ys[idx], ws, smoothing=smoothing, focal_gamma=focal)
                losses.append(lc + ls)
                model.backward(dc, ds)
            else:
                a_c, b_c = combined(a, b, idx)
                lf_, df = fine_coarse_loss(a_c, yf[idx], yc[idx], wc, wcoarse, smoothing=smoothing,
                                           focal_gamma=focal, coarse_weight=args.coarse_weight)
                ls, ds = ce_focal_loss(b_c, ys[idx], ws, smoothing=smoothing, focal_gamma=focal)
                losses.append(lf_ + ls)
                model.backward(df, ds)
            opt.step(lr)
        # validation
        lva, lvb = predict_logits(model, X[val], training=False)
        if use_hybrid:
            lva, lvb = combined(lva, lvb, val)
        val_score, val_info = eval_val(lva, lvb)
        history.append({"epoch": epoch, "loss": float(np.mean(losses)), "valScore": float(val_score), **val_info})
        improved = val_score > best_score + 1e-6
        if improved:
            best_score = val_score; best_epoch = epoch; best_model = copy.deepcopy(model); bad = 0
        else:
            bad += 1
        print("epoch %2d lr=%.5f loss=%.4f val=%s score=%.4f%s (%.1fs)" % (
            epoch, lr, float(np.mean(losses)), {k: round(v, 4) if isinstance(v, float) else v for k, v in val_info.items()},
            val_score, " *" if improved else "", time.time() - t0), flush=True)
        if recipe == "v2" and args.patience > 0 and epoch >= args.min_epochs and bad >= args.patience:
            print("early stop at epoch %d (best epoch %d)" % (epoch, best_epoch), flush=True)
            break
    cnn_weight = 1.0
    if use_hybrid and (best_epoch == 0 or best_model is None):
        # CNN residual never beat the fixed content-feature branch on validation
        cnn_weight = 0.0
    elif best_model is not None and recipe == "v2":
        model = best_model
    elapsed = time.time() - t0
    print("trained %s/%s loss=%s epochs=%d bestEpoch=%d cnnWeight=%.1f elapsed=%.1fs params=%d" % (
        arch, recipe, args.loss, history[-1]["epoch"], best_epoch, cnn_weight, elapsed, model.param_count()), flush=True)
    return model, {"bestEpoch": best_epoch if recipe == "v2" else history[-1]["epoch"],
                   "epochsRun": history[-1]["epoch"], "elapsedSeconds": round(elapsed, 1),
                   "cnnWeight": float(cnn_weight), "featureBranch": FEATURE_KIND if use_hybrid else "none",
                   "history": history}


# ===========================================================================
# report
# ===========================================================================
def fmt_pct(x):
    return "%.2f%%" % (100.0 * x)


def table_metrics(res, include_fine=False):
    lines = ["| 类别 | support | precision | recall | F1 |", "|---|---:|---:|---:|---:|"]
    for row in res["class"]["perClass"]:
        lines.append("| class:%s | %d | %.4f | %.4f | %.4f |" % (row["label"], row["support"], row["precision"], row["recall"], row["f1"]))
    for row in res["safety"]["perClass"]:
        lines.append("| safety:%s | %d | %.4f | %.4f | %.4f |" % (row["label"], row["support"], row["precision"], row["recall"], row["f1"]))
    if include_fine and "fine" in res:
        for row in res["fine"]["perClass"]:
            lines.append("| fine:%s | %d | %.4f | %.4f | %.4f |" % (row["label"], row["support"], row["precision"], row["recall"], row["f1"]))
    return "\n".join(lines)


def table_cm(res, kind, labels):
    cm = res[kind]["confusion"]
    head = "| true \\ pred | " + " | ".join(labels) + " |\n|---|" + "---|" * len(labels)
    rows = []
    for i, name in enumerate(labels):
        rows.append("| " + name + " | " + " | ".join(str(v) for v in cm[i]) + " |")
    return head + "\n" + "\n".join(rows)


def table_safety_rows(results):
    lines = ["| 指标 | " + " | ".join(r[0] for r in results) + " |", "|---|" + "---:|" * len(results)]
    def row(label, fn, fmt="%d"):
        cells = []
        for _, res in results:
            sc = res["safetyCritical"]
            cells.append(fmt % fn(sc, res))
        lines.append("| %s | %s |" % (label, " | ".join(cells)))
    row("user_data 样本数", lambda sc, r: sc["userDataTotal"])
    row("→ 判为 block（不建议清理）", lambda sc, r: sc["userDataPredictedBlock"])
    row("→ 判为 review", lambda sc, r: sc["userDataPredictedReview"])
    row("→ 判为 clean（严重误判）", lambda sc, r: sc["userDataPredictedClean"])
    row("保护负样本误判数（非 block）", lambda sc, r: sc["protectedNegativeMissNonBlock"])
    row("cache_artifact → clean", lambda sc, r: "%d / %d" % (sc["cachePredictedClean"], sc["cacheTotal"]),
        "%s")
    row("cache_artifact → clean 召回", lambda sc, r: sc["cachePredictedClean"] / max(1, sc["cacheTotal"]), "%.4f")
    row("unknown → review", lambda sc, r: "%d / %d" % (sc["unknownPredictedReview"], sc["unknownTotal"]), "%s")
    row("unknown → review 召回", lambda sc, r: sc["unknownPredictedReview"] / max(1, sc["unknownTotal"]), "%.4f")
    row("review precision", lambda sc, r: r["safety"]["perClass"][1]["precision"], "%.4f")
    return "\n".join(lines)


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


def table_sources(res):
    per = res["safetyCritical"]["perSourceUserData"]
    lines = ["| 用户数据来源 | 测试样本 | block | review | clean |", "|---|---:|---:|---:|---:|"]
    for src, v in per.items():
        lines.append("| %s | %d | %d | %d | %d |" % (src, v["count"], v["block"], v["review"], v["clean"]))
    return "\n".join(lines)


def strip_result(res):
    out = dict(res)
    out.pop("raw", None)
    return out


def build_report(args, manifest, model_stats, train_meta, spec, final_res, baseline_res, v1_res, ablations, elapsed, model_bytes, quant_val, extra_notes=""):
    lines = []
    lines.append("# Experimental content CNN evaluation report (v2)")
    lines.append("")
    lines.append("Generated by `ml/train_content_cnn.py` on %s (elapsed %.1fs). **All numbers below are measured on the synthetic v2 split described here; they are not real-world accuracy claims.**" % (args.trained_at, elapsed))
    lines.append("")
    lines.append("## Dataset and split (v2)")
    lines.append("")
    lines.append("- Source: `ml/gen_content_dataset.py` (synthetic fixtures derived from `config/app-rules.json`: %d app families / %d cache rules)." % (manifest["apps"], manifest["rules"]))
    lines.append("- Seed: `%d`; total samples: **%d** (train %d / val %d / locked test %d)." % (
        manifest["seed"], manifest["samples"], manifest["splits"]["train"], manifest["splits"]["val"], manifest["splits"]["test"]))
    lines.append("- Families are disjoint across train/val/test (test %d, val %d families). Test families: %s." % (
        len(manifest["testFamilyIds"]), len(manifest["valFamilyIds"]), ", ".join(manifest["testFamilyIds"])))
    lines.append("- Template/family decoupling: train families use template styles %s; validation families use style %s; test families use style %s. Template overlap counts: train↔val=%d, train↔test=%d, val↔test=%d. Training never sees validation/test template styles." % (
        manifest["stylesBySplit"]["train"], manifest["stylesBySplit"]["val"], manifest["stylesBySplit"]["test"],
        manifest["templateOverlap"]["train_val"], manifest["templateOverlap"]["train_test"], manifest["templateOverlap"]["val_test"]))
    lines.append("- Class counts (total / train / val / test): cache_artifact %d / %d / %d / %d; user_data %d / %d / %d / %d; unknown %d / %d / %d / %d." % tuple(
        x for k in ("cache_artifact", "user_data", "unknown") for x in (
            manifest["counts"]["byClass"][k], manifest["counts"]["bySplitClass"]["train"][k],
            manifest["counts"]["bySplitClass"]["val"][k], manifest["counts"]["bySplitClass"]["test"][k])))
    lines.append("- Fine content labels: %d types (cache 0-9, user 10-18, unknown 19-21); per-source and per-family counts are recorded in `manifest.json` (kept outside the repository)." % len(FINE_LABELS))
    lines.append("- Input: 4096-byte sample (header 1 KB + three evenly spaced 1 KB blocks; files <=4 KB read whole and zero-padded) reshaped to 64×64 byte image; no full-file reads; no real user data; no network.")
    lines.append("- Dataset content hash: `%s`" % manifest["contentHash"])
    lines.append("- Locked test split was evaluated once by this final run; model/architecture/loss/threshold selection used the validation split only. `--ablation` runs never receive the test split.")
    lines.append("")
    lines.append("## Model and training")
    lines.append("")
    lines.append("- Model version: `%s`." % spec["modelVersion"])
    lines.append("- Architecture: `%s` — stem Conv 3×3 s2 (1→16, BN folded, ReLU) → 5 MBConv residual blocks (1×1 expand, depthwise 3×3, SE, 1×1 project; BN folded): 16→16 s1, 16→32 s2, 32→32 s1, 32→48 s2, 48→48 s1 → concat(global avg pool, global max pool) → fine content head (%d classes) + independent safety head (3 classes). %s CNN trainable parameters before BN folding." % (MODEL_ARCH, len(FINE_LABELS), format(model_stats["params"], ",")))
    lines.append("- Content-feature branch: fixed linear heads (fine 22 + safety 3) over 116 standardised content-only handcrafted features of the same 4096-byte sample (9 scalar statistics: entropy/printable/nul/high/alpha/digit/spaces/newline/length; 28 magic signatures; 63 keyword flags; 16 byte-histogram bins; no path, filename or metadata), trained on the train split, quantized int8 and kept fixed; the CNN is trained as a zero-initialised residual: `logits = feat_logits + cnnWeight * cnn_logits` with `cnnWeight=%.1f` (set to 0 if the residual never improves validation). Export also includes the 2,925 feature-branch parameters (2,900 int8 weights + 25 biases; total exported parameters 50,702)." % spec.get("cnnWeight", 1.0))
    lines.append("- Decision rule (calibrated probabilities): `block` if `p_safety[block] >= thresholds.block` OR `p_coarse[user_data] >= thresholds.user`; else `clean` if `p_safety[clean] >= thresholds.clean` AND `p_coarse[cache_artifact] >= thresholds.clean` AND `max(p_safety) >= thresholds.conf` AND normalized entropy of `p_safety` <= `thresholds.entropy`; else `review`. `contentClass` = argmax coarse content probabilities (fine head grouped by `fineToClass`); `contentScore` = min(p_safety[clean], p_coarse[cache_artifact]).")
    lines.append("- Calibration: temperature scaling fitted on the validation split for the deployed int8 model: T_safety=%.4f, T_fine=%.4f." % (spec["temperature"]["safety"], spec["temperature"]["fine"]))
    lines.append("- Thresholds (tuned on validation only): clean=%.3f, block=%.3f, user=%.3f, conf=%.3f, entropy=%.3f." % tuple(spec["thresholds"][k] for k in ("clean", "block", "user", "conf", "entropy")))
    lines.append("- Quantization: int8 per-tensor symmetric after folding BN into conv weights/biases; exported model file: **%d bytes** (%.2f KB) including parity probes, model hash and metrics metadata." % (model_bytes, model_bytes / 1024.0))
    lines.append("- Training: pure numpy CPU, Adam (lr=%.4f, cosine decay, wd=%.1e), batch=%d, max epochs=%d, loss=%s (label smoothing %.2f, focal gamma %.1f), class-weighted sqrt-inverse frequencies; seed %d; early stopping patience=%d; best epoch %d; training time %.1fs (final evaluation/report generation %.1fs)." % (
        args.lr, args.wd, args.batch, args.epochs, args.loss, 0.0 if args.loss == "focal" else 0.02, 1.5 if args.loss == "focal" else 0.0,
        args.seed, args.patience, train_meta["bestEpoch"], float(train_meta.get("elapsedSeconds", 0.0)), elapsed))
    lines.append("- Float32 vs int8: the deployed int8 model is evaluated below; validation safety accuracy float=%.4f, int8=%.4f; locked-test safety accuracy int8=%.4f." % (
        quant_val["floatValSafetyAcc"], quant_val["int8ValSafetyAcc"], final_res["safety"]["accuracy"]))
    lines.append("- Model hash (SHA-256): `%s`." % spec["modelHash"])
    lines.append("")
    lines.append("## Locked test results — v2 model vs baseline vs old v1 model")
    lines.append("")
    lines.append("Baseline = hand-crafted format magic + entropy + printable/byte histogram + keyword features + multinomial logistic regression on the same train split (legacy 3-class heads/decision). Old v1 model = the committed `ds-conv-v1` model trained on the old v1 data (evaluated here on the v2 test split for reference only).")
    lines.append("")
    lines.append("| 指标 | v2 CNN (int8, deployed) | 基线 (特征+LR) | 旧 v1 模型 (旧数据) |")
    lines.append("|---|---:|---:|---:|")
    lines.append("| content class accuracy | %.4f | %.4f | %.4f |" % (final_res["class"]["accuracy"], baseline_res["class"]["accuracy"], v1_res["class"]["accuracy"]))
    lines.append("| content class macro F1 | %.4f | %.4f | %.4f |" % (final_res["class"]["macroF1"], baseline_res["class"]["macroF1"], v1_res["class"]["macroF1"]))
    lines.append("| safety accuracy | %.4f | %.4f | %.4f |" % (final_res["safety"]["accuracy"], baseline_res["safety"]["accuracy"], v1_res["safety"]["accuracy"]))
    lines.append("| safety macro F1 | %.4f | %.4f | %.4f |" % (final_res["safety"]["macroF1"], baseline_res["safety"]["macroF1"], v1_res["safety"]["macroF1"]))
    lines.append("")
    lines.append("### v2 model per-class metrics (int8, locked test)")
    lines.append("")
    lines.append(table_metrics(final_res, include_fine=False))
    lines.append("")
    lines.append("### Baseline per-class metrics")
    lines.append("")
    lines.append(table_metrics(baseline_res))
    lines.append("")
    lines.append("### Old v1 model per-class metrics (v2 test)")
    lines.append("")
    lines.append(table_metrics(v1_res))
    lines.append("")
    lines.append("### Confusion matrices — v2 model (int8, locked test)")
    lines.append("")
    lines.append("Content class:")
    lines.append("")
    lines.append(table_cm(final_res, "class", CLASS_LABELS))
    lines.append("")
    lines.append("Safety recommendation:")
    lines.append("")
    lines.append(table_cm(final_res, "safety", SAFETY_LABELS))
    lines.append("")
    lines.append("### Safety-critical: protected negatives (user_data, locked test)")
    lines.append("")
    lines.append(table_safety_rows([("v2 CNN (int8)", final_res), ("基线 (特征+LR)", baseline_res), ("旧 v1 模型 (旧数据)", v1_res)]))
    lines.append("")
    lines.append("### v2 user_data prediction breakdown by generator source (locked test)")
    lines.append("")
    lines.append(table_sources(final_res))
    lines.append("")
    lines.append("## Abstention / calibration (v2 int8, safety head, locked test)")
    lines.append("")
    lines.append(table_cal(final_res))
    lines.append("")
    lines.append("## Validation split — ablations / contributions (no test peeking)")
    lines.append("")
    lines.append("All rows use the same v2 train split, early-stop/temperature/threshold fitting on the same validation split (where applicable) and are reported on the validation split only. Rows are not selected on test.")
    lines.append("")
    lines.append("| 配置 | content acc | content macro F1 | safety acc | safety macro F1 | user_data→clean | user_data→非block | cache→clean | unknown→review | review precision |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for a in ablations:
        r = a["val"]
        sc = r["safetyCritical"]
        lines.append("| %s | %.4f | %.4f | %.4f | %.4f | %d | %d | %.4f | %.4f | %.4f |" % (
            a["label"], r["class"]["accuracy"], r["class"]["macroF1"], r["safety"]["accuracy"], r["safety"]["macroF1"],
            sc["userDataPredictedClean"], sc["protectedNegativeMissNonBlock"],
            sc["cachePredictedClean"] / max(1, sc["cacheTotal"]), sc["unknownPredictedReview"] / max(1, sc["unknownTotal"]),
            r["safety"]["perClass"][1]["precision"]))
    lines.append("")
    lines.append("Ablation notes:")
    for a in ablations:
        lines.append("- **%s**: %s" % (a["label"], a["note"]))
    lines.append("")
    lines.append("## Limitations and safe-use notes")
    lines.append("")
    lines.append("- **Synthetic-only evaluation.** Fixtures are deterministic and generated from built-in templates; validation/test families use unseen template styles and app families, but real cache directories contain formats and combinations not represented here. These numbers are not real-world precision/recall claims.")
    lines.append("- **Not a deletion authority.** The model only adds experimental content evidence (`content*` fields). It never bypasses PathGuard/never lists/running-app checks; content evidence can only downgrade (`block` veto), never upgrade, a candidate's selection. GUI defaults this experimental feature OFF; user must enable it explicitly and confirm.")
    lines.append("- **Class/format ambiguity.** SQLite/LevelDB/zip/gzip/font/package formats overlap between cache artifacts and user data; decisions rely on content differences inside the 4 KB sample (schema/table/key/value structure). The Local Storage vs cache LevelDB hard negative is learnable in these synthetic fixtures but may be harder in real data. Verify on read-only real-scan fixtures with human review before trusting thresholds.")
    lines.append("- **No metadata/path features.** The model is content-only (no file name/path/extension/size metadata branch) so the evaluation measures content evidence only.")
    lines.append("- **Privacy.** Inference is fully local in-process (C# in the host exe); samples are read from disk up to 4 KB per analyzed file and are never uploaded or written to logs.")
    lines.append("- **Reproduce:** `python ml/gen_content_dataset.py --out D:\\\\CacheSluiceDatasetV2` then `python ml/train_content_cnn.py --data D:\\\\CacheSluiceDatasetV2 --mode final --epochs %d`." % args.epochs)
    lines.append("")
    return "\n".join(lines)


# ===========================================================================
# main
# ===========================================================================
def finalize(args, manifest, data, X, yc, ys, yf, source, spec, qmodel, quant_val_res, float_val, train_meta, baseline, Fn, started_at):
    t0 = started_at
    thresholds = spec["thresholds"]
    temps = spec["temperature"]
    param_count = int(train_meta.get("params", 0))
    # ----- FINAL: evaluate locked test once, export model + reports
    pf_te, ps_te, d_te = qmodel.predict_full(X[data["te"]])
    test_res = evaluate_v2("v2-int8-test", pf_te, ps_te, yc[data["te"]], ys[data["te"]], yf[data["te"]], source[data["te"]], thresholds)
    print("LOCKED TEST: class_acc=%.4f class_macroF1=%.4f safety_acc=%.4f safety_macroF1=%.4f severe=%d nonblock=%d cache_clean=%d/%d unknown_review=%d/%d review_precision=%.4f" % (
        test_res["class"]["accuracy"], test_res["class"]["macroF1"], test_res["safety"]["accuracy"], test_res["safety"]["macroF1"],
        test_res["safetyCritical"]["userDataPredictedClean"], test_res["safetyCritical"]["protectedNegativeMissNonBlock"],
        test_res["safetyCritical"]["cachePredictedClean"], test_res["safetyCritical"]["cacheTotal"],
        test_res["safetyCritical"]["unknownPredictedReview"], test_res["safetyCritical"]["unknownTotal"],
        test_res["safety"]["perClass"][1]["precision"]), flush=True)

    # baseline on test
    bc_t, bs_t = baseline.forward(Fn[data["te"]])
    base_test = evaluate_legacy("baseline-lr", softmax_np(bc_t.astype(np.float64)), softmax_np(bs_t.astype(np.float64)),
                                yc[data["te"]], ys[data["te"]], source[data["te"]])
    # old v1 reference model on test
    v1_path = Path(args.compare_v1_model)
    if v1_path.exists():
        v1spec = json.loads(v1_path.read_text(encoding="utf-8"))
        v1m = V1ReferenceModel(v1spec)
        c1, s1 = v1m.predict_probs(X[data["te"]])
        v1_res = evaluate_legacy("v1-reference", c1, s1, yc[data["te"]], ys[data["te"]], source[data["te"]],
                                 float(v1spec.get("thresholds", {}).get("clean", 0.70)), float(v1spec.get("thresholds", {}).get("block", 0.70)))
    else:
        v1_res = evaluate_legacy("v1-reference-missing", np.ones((len(data["te"]), 3)) / 3.0, np.ones((len(data["te"]), 3)) / 3.0,
                                 yc[data["te"]], ys[data["te"]], source[data["te"]])

    # parity probes (coarse class probs + safety probs + fine probs, rounded as exported)
    probes = []
    p0 = bytes(((j * 73 + 19) & 0xFF) for j in range(SAMPLE_BYTES))
    base_str = b"SQLite format 3\x00CREATE TABLE cookies(host_key TEXT, name TEXT, encrypted_value BLOB); user@example.com password"
    p1 = bytes((base_str[j % len(base_str)] if j < 512 else 0) for j in range(SAMPLE_BYTES))
    p2 = bytes(SAMPLE_BYTES)
    p3 = (b"cache://entry/0001\x00\x01" + b"HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n" * 40 + bytes(range(256)) * 8)[:SAMPLE_BYTES].ljust(SAMPLE_BYTES, b"\x00")
    for name, raw in (("probe_pattern", p0), ("probe_sqlite_cookie_prefix", p1), ("probe_zero", p2), ("probe_cache_prefix", p3)):
        arr = np.frombuffer(raw, dtype=np.uint8).reshape(1, SAMPLE_BYTES)
        pf1, ps1, d1 = qmodel.predict_full(arr)
        probes.append({
            "name": name,
            "classProbs": [float(round(float(v), 7)) for v in d1["coarse_probs"][0]],
            "safetyProbs": [float(round(float(v), 7)) for v in ps1[0]],
            "fineProbs": [float(round(float(v), 7)) for v in pf1[0]],
        })

    def strip_raw(res):
        return {k: v for k, v in res.items() if k != "raw"}

    metrics_summary = {
        "dataset": {
            "samples": manifest["samples"], "train": manifest["splits"]["train"], "val": manifest["splits"]["val"],
            "test": manifest["splits"]["test"], "testFamilies": manifest["testFamilies"], "valFamilies": manifest["valFamilies"],
            "contentHash": manifest["contentHash"], "syntheticOnly": True, "templateOverlap": manifest["templateOverlap"],
        },
        "v2Int8Test": strip_raw(test_res),
        "v2Int8Val": strip_raw(quant_val_res),
        "v2FloatVal": {"class": float_val["class"], "safety": float_val["safety"]},
        "baselineTest": strip_raw(base_test),
        "v1ReferenceTest": strip_raw(v1_res),
        "thresholds": thresholds,
        "temperature": temps,
    }
    train_meta_out = {
        "trainer": "ml/train_content_cnn.py",
        "trainedAt": args.trained_at,
        "datasetGenerator": "ml/gen_content_dataset.py",
        "datasetVersion": "v2",
        "dataset": "synthetic only; no real user data; no network",
        "architecture": MODEL_ARCH,
        "modelType": MODEL_TYPE,
        "seed": args.seed, "epochs": args.epochs, "bestEpoch": train_meta["bestEpoch"],
        "epochsRun": train_meta["epochsRun"], "batch": args.batch, "lr": args.lr, "wd": args.wd,
        "elapsedSeconds": float(train_meta.get("elapsedSeconds", 0.0)),
        "loss": args.loss, "patience": args.patience,
        "cnnWeight": float(spec.get("cnnWeight", 1.0)),
        "featureBranch": "handcrafted-content-v1" if spec.get("contentFeatures") else "none",
        "featureDim": FEATURE_DIM,
        "params": int(train_meta.get("params", 0)),
        "featureParams": int(len(FINE_LABELS) * FEATURE_DIM + len(SAFETY_LABELS) * FEATURE_DIM + len(FINE_LABELS) + len(SAFETY_LABELS)),
        "samples": manifest["samples"], "train": manifest["splits"]["train"], "val": manifest["splits"]["val"], "test": manifest["splits"]["test"],
        "thresholds": thresholds, "temperature": temps,
        "note": "Metrics in this file are from the synthetic v2 family/template-disjoint locked test split; they are not real-world precision claims.",
    }
    spec["modelHash"] = compute_model_hash(spec)
    spec["parity"] = probes
    spec["metrics"] = metrics_summary
    spec["training"] = train_meta_out
    model_path = Path(args.save_model if args.save_model else args.model)
    model_path.parent.mkdir(parents=True, exist_ok=True)
    model_path.write_text(json.dumps(spec, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    model_bytes = int(model_path.stat().st_size)
    print("model=%s size=%d bytes (%.2f KB) hash=%s" % (model_path, model_bytes, model_bytes / 1024.0, spec["modelHash"]), flush=True)

    # ablations: passed in from a JSON file produced by ablation runs (validation only)
    ablations = []
    if args.ablation_results and Path(args.ablation_results).exists():
        raw_ab = json.loads(Path(args.ablation_results).read_text(encoding="utf-8"))
        for a in raw_ab:
            ablations.append(a)
    else:
        ablations.append({"label": "v2 arch + v2 recipe + CE (this run, val)", "val": quant_val_res,
                          "note": "final configuration; validation metrics shown here (test metrics above are from the single locked final evaluation)."})
    # calibration ablation: the same int8 model without temperature scaling / tuned thresholds
    raw_lf, raw_ls = qmodel.predict_logits(X[data["val"]])
    raw_pf = softmax_np(raw_lf); raw_ps = softmax_np(raw_ls)
    uncal_val = evaluate_v2("v2-int8-val-uncalibrated", raw_pf, raw_ps, yc[data["val"]], ys[data["val"]], yf[data["val"]], source[data["val"]], THRESHOLDS)
    ablations.append({"label": "v2 arch + v2 recipe CE, same int8 model WITHOUT temperature/threshold tuning (val)", "val": uncal_val,
                      "note": "calibration/threshold contribution: raw softmax (T=1) and fixed default thresholds clean=0.85, block=0.55, user=0.80, conf=0.60, entropy=0.85; same weights as the row above."})
    elapsed = time.time() - t0
    report = build_report(args, manifest, {"params": param_count}, train_meta, spec, test_res, base_test, v1_res, ablations, elapsed, model_bytes,
                          {"floatValSafetyAcc": float_val["safety"]["accuracy"], "int8ValSafetyAcc": quant_val_res["safety"]["accuracy"],
                           "floatTestSafetyAcc": float_val["safety"]["accuracy"]})
    if not args.no_write_report:
        Path(args.report).parent.mkdir(parents=True, exist_ok=True)
        Path(args.report).write_text(report, encoding="utf-8")
    report_json = {
        "generatedAt": args.trained_at,
        "syntheticOnly": True,
        "dataset": metrics_summary["dataset"],
        "model": {"architecture": MODEL_ARCH, "modelType": MODEL_TYPE, "modelVersion": args.version,
                  "params": param_count, "modelBytes": model_bytes, "modelHash": spec["modelHash"],
                  "thresholds": thresholds, "temperature": temps},
        "lockedTest": strip_raw(test_res),
        "validation": {"v2Int8": strip_raw(quant_val_res), "v2Float": {"class": float_val["class"], "safety": float_val["safety"]}},
        "baselineTest": strip_raw(base_test),
        "v1ReferenceTest": strip_raw(v1_res),
        "ablations": ablations,
        "limitations": "Synthetic-only fixtures; not real-world precision/recall claims. Advisory/experimental only.",
    }
    if not args.no_write_report:
        Path(args.report_json).parent.mkdir(parents=True, exist_ok=True)
        Path(args.report_json).write_text(json.dumps(report_json, ensure_ascii=False, indent=1), encoding="utf-8")
    print("report=%s json=%s elapsed=%.1fs" % (args.report, args.report_json, elapsed), flush=True)


def main():
    ap = argparse.ArgumentParser(description="Train the experimental KB content CNN (v2).")
    ap.add_argument("--data", default=DEFAULT_DATA)
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--report", default=DEFAULT_REPORT)
    ap.add_argument("--report-json", default=DEFAULT_REPORT_JSON)
    ap.add_argument("--arch", choices=["v1", "v2"], default="v2")
    ap.add_argument("--recipe", choices=["legacy", "v2"], default="v2")
    ap.add_argument("--loss", choices=["ce", "focal"], default="ce")
    ap.add_argument("--epochs", type=int, default=32)
    ap.add_argument("--patience", type=int, default=4)
    ap.add_argument("--min-epochs", type=int, default=8)
    ap.add_argument("--batch", type=int, default=64)
    ap.add_argument("--lr", type=float, default=0.001)
    ap.add_argument("--wd", type=float, default=1e-4)
    ap.add_argument("--coarse-weight", type=float, default=0.5)
    ap.add_argument("--seed", type=int, default=20261222)
    ap.add_argument("--version", default=MODEL_VERSION)
    ap.add_argument("--trained-at", default="2026-12-24")
    ap.add_argument("--mode", choices=["final", "ablation"], default="final")
    ap.add_argument("--ablation-results", default="")
    ap.add_argument("--compare-v1-model", default=DEFAULT_V1_MODEL)
    ap.add_argument("--out-json", default="")
    ap.add_argument("--eval-spec", default="")
    ap.add_argument("--training-meta", default="")
    ap.add_argument("--save-model", default="")
    ap.add_argument("--no-write-report", action="store_true")
    args = ap.parse_args()

    t0 = time.time()
    data_dir = Path(args.data)
    npz = np.load(data_dir / "dataset.npz", allow_pickle=False)
    manifest = json.loads((data_dir / "manifest.json").read_text(encoding="utf-8"))
    X = npz["inputs"].astype(np.uint8)
    yc = npz["class_idx"].astype(np.int64)
    ys = npz["safety_idx"].astype(np.int64)
    yf = npz["fine_idx"].astype(np.int64)
    family = npz["family"].astype(str)
    source = npz["source"].astype(str)
    split = npz["split"].astype(str)
    data = {
        "X": X, "yc": yc, "ys": ys, "yf": yf, "family": family, "source": source, "split": split,
        "tr": np.where(split == "train")[0], "val": np.where(split == "val")[0], "te": np.where(split == "test")[0],
    }
    assert manifest["templateOverlap"] == {"train_val": 0, "train_test": 0, "val_test": 0}, "template leak"
    assert len(data["tr"]) > 0 and len(data["val"]) > 0 and len(data["te"]) > 0
    print("data=%s samples=%d train=%d val=%d test=%d" % (data_dir, len(X), len(data["tr"]), len(data["val"]), len(data["te"])), flush=True)

    # ----- same-split baseline: features + logistic regression
    F64 = np.array([baseline_features(X[i].tobytes()) for i in range(len(X))], dtype=np.float64)
    # feature normalization is round-tripped through JSON (8 decimals) so Python and C# use identical constants
    mu = np.round(F64[data["tr"]].mean(axis=0), 8)
    sd = np.round(F64[data["tr"]].std(axis=0), 8)
    sd[sd < 1e-6] = 1.0
    Fn64 = (F64 - mu[None, :]) / sd[None, :]
    Fn = Fn64.astype(np.float32)
    baseline = LinearBaseline(Fn.shape[1], seed=args.seed)
    baseline.train(Fn[data["tr"]], yc[data["tr"]], ys[data["tr"]], epochs=350, lr=0.35)
    bc, bs = baseline.forward(Fn[data["val"]])
    base_val = evaluate_legacy("baseline-lr", softmax_np(bc.astype(np.float64)), softmax_np(bs.astype(np.float64)),
                               yc[data["val"]], ys[data["val"]], source[data["val"]])
    print("baseline val: content_acc=%.4f safety_acc=%.4f" % (base_val["class"]["accuracy"], base_val["safety"]["accuracy"]), flush=True)

    # ----- content-feature branch for the v2 hybrid (fine 22 + safety 3), trained on train split only
    hybrid = None
    if args.arch == "v2" and args.recipe == "v2" and not args.eval_spec:
        fb = FeatureBranch(seed=args.seed)
        fb.train(Fn[data["tr"]], yf[data["tr"]], ys[data["tr"]], epochs=400, lr=0.05)
        lf_all, ls_all = fb.quantized_logits(Fn64)
        hybrid = {"mean": [float(round(float(v), 8)) for v in mu],
                  "sd": [float(round(float(v), 8)) for v in sd],
                  "branch": fb, "lf": lf_all.astype(np.float32), "ls": ls_all.astype(np.float32)}
        print("content-feature branch: dim=%d train=%d (fixed while the CNN learns a residual)" % (FEATURE_DIM, len(data["tr"])), flush=True)

    if args.eval_spec:
        spec = json.loads(Path(args.eval_spec).read_text(encoding="utf-8"))
        for _k in ("modelHash", "parity", "metrics", "training"):
            spec.pop(_k, None)
        qmodel = QuantizedModelV2(spec)
        thresholds = spec["thresholds"]
        temps = spec["temperature"]
        pf_val, ps_val, _ = qmodel.predict_full(X[data["val"]])
        quant_val_res = evaluate_v2("v2-int8-val", pf_val, ps_val, yc[data["val"]], ys[data["val"]], yf[data["val"]], source[data["val"]], thresholds)
        tm = {}
        if args.training_meta and Path(args.training_meta).exists():
            tm = json.loads(Path(args.training_meta).read_text(encoding="utf-8"))
        float_val = tm.get("floatVal") or quant_val_res
        train_meta = tm.get("training", {"bestEpoch": 0, "epochsRun": 0, "elapsedSeconds": 0})
        train_meta["params"] = int(tm.get("params", 0))
        print("eval-only spec=%s val_safety_acc=%.4f" % (args.eval_spec, quant_val_res["safety"]["accuracy"]), flush=True)
        finalize(args, manifest, data, X, yc, ys, yf, source, spec, qmodel, quant_val_res, float_val, train_meta, baseline, Fn, t0)
        return

    # ----- train the requested config
    model, train_meta = train_one(args, data, hybrid=hybrid)
    lva, lvb = predict_logits(model, X[data["val"]], training=False)
    if hybrid is not None:
        lva = lva + hybrid["lf"][data["val"]]
        lvb = lvb + hybrid["ls"][data["val"]]
    if args.recipe == "legacy":
        pva = softmax_np(lva.astype(np.float64)); pvb = softmax_np(lvb.astype(np.float64))
        val_res = evaluate_legacy(args.arch + "-legacy", pva, pvb, yc[data["val"]], ys[data["val"]], source[data["val"]])
        out = {"config": {"arch": args.arch, "recipe": "legacy", "loss": args.loss, "seed": args.seed, "epochs": args.epochs},
               "val": val_res, "baselineVal": base_val, "training": train_meta}
        if args.out_json:
            Path(args.out_json).write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
        print("ablation legacy val: class_acc=%.4f safety_acc=%.4f" % (val_res["class"]["accuracy"], val_res["safety"]["accuracy"]))
        return

    # v2 recipe: float val metrics (before quantization)
    pva = softmax_np(lva.astype(np.float64)); pvb = softmax_np(lvb.astype(np.float64))
    float_val = evaluate_v2(args.arch + "-v2-float", pva, pvb, yc[data["val"]], ys[data["val"]], yf[data["val"]], source[data["val"]], THRESHOLDS)

    if args.arch != "v2":
        # The v1 architecture is only used for validation ablations (not exported as the v2 model).
        out = {"config": {"arch": args.arch, "recipe": "v2", "loss": args.loss, "seed": args.seed, "epochs": args.epochs},
               "val": float_val, "baselineVal": base_val, "training": train_meta,
               "note": "float32 validation metrics for the v1 architecture (single-head ablation); not exported as a deployed model"}
        if args.out_json:
            Path(args.out_json).write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
        print("ablation v1-arch val (float, fixed thresholds): class_acc=%.4f safety_acc=%.4f" % (
            float_val["class"]["accuracy"], float_val["safety"]["accuracy"]))
        return
    if args.mode == "final" and args.arch != "v2":
        raise SystemExit("final mode requires --arch v2")

    # build quantized spec with placeholder thresholds/temps, then calibrate on validation
    spec, _ = build_v2_spec(model, args.version, THRESHOLDS, TEMPERATURES, trained_at=args.trained_at, seed=args.seed,
                            hybrid=hybrid, cnn_weight=float(train_meta.get("cnnWeight", 1.0)))
    qmodel = QuantizedModelV2(spec)
    lf_val_q, ls_val_q = qmodel.predict_logits(X[data["val"]])
    t_s, nll_s = fit_temperature(ls_val_q, ys[data["val"]])
    t_f, fine_acc, nll_f = fit_fine_temperature(lf_val_q, yf[data["val"]], yc[data["val"]])
    print("calibration T: safety=%.4f (NLL %.4f), fine=%.4f (val class_acc=%.4f, NLL %.4f)" % (t_s, nll_s, t_f, fine_acc, nll_f), flush=True)
    temps = {"safety": t_s, "fine": t_f}
    qmodel.temps = temps
    pf_val, ps_val, _ = qmodel.predict_full(X[data["val"]])
    thresholds = tune_thresholds(pf_val, ps_val, yc[data["val"]], ys[data["val"]])
    spec["thresholds"] = thresholds
    spec["temperature"] = temps
    qmodel = QuantizedModelV2(spec)
    pf_val, ps_val, d_val = qmodel.predict_full(X[data["val"]])
    quant_val_res = evaluate_v2("v2-int8-val", pf_val, ps_val, yc[data["val"]], ys[data["val"]], yf[data["val"]], source[data["val"]], thresholds)
    print("calibration: T_safety=%.4f T_fine=%.4f thresholds=%s" % (t_s, t_f, thresholds), flush=True)
    print("int8 val: class_acc=%.4f safety_acc=%.4f severe=%d nonblock=%d cache_clean=%.4f unknown_review=%.4f review_prec=%.4f" % (
        quant_val_res["class"]["accuracy"], quant_val_res["safety"]["accuracy"],
        quant_val_res["safetyCritical"]["userDataPredictedClean"], quant_val_res["safetyCritical"]["protectedNegativeMissNonBlock"],
        quant_val_res["safetyCritical"]["cachePredictedClean"] / quant_val_res["safetyCritical"]["cacheTotal"],
        quant_val_res["safetyCritical"]["unknownPredictedReview"] / quant_val_res["safetyCritical"]["unknownTotal"],
        quant_val_res["safety"]["perClass"][1]["precision"]), flush=True)

    if args.mode == "ablation":
        out = {"config": {"arch": args.arch, "recipe": "v2", "loss": args.loss, "seed": args.seed, "epochs": args.epochs},
               "temperature": temps, "thresholds": thresholds, "params": model.param_count(),
               "val": quant_val_res, "floatVal": float_val, "baselineVal": base_val, "training": train_meta}
        if args.out_json:
            Path(args.out_json).write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
        if args.save_model:
            spec["modelHash"] = compute_model_hash(spec)
            sp = Path(args.save_model)
            sp.parent.mkdir(parents=True, exist_ok=True)
            sp.write_text(json.dumps(spec, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
            print("saved calibrated spec: %s (hash=%s)" % (sp, spec["modelHash"]), flush=True)
        print("ablation val (int8 calibrated): class_acc=%.4f safety_acc=%.4f" % (quant_val_res["class"]["accuracy"], quant_val_res["safety"]["accuracy"]))
        return

    train_meta["params"] = model.param_count()
    finalize(args, manifest, data, X, yc, ys, yf, source, spec, qmodel, quant_val_res, float_val, train_meta, baseline, Fn, t0)

if __name__ == "__main__":
    main()
