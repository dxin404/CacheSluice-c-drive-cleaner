# Experimental content-safety ML pipeline (synthetic, offline)

This directory contains the reproducible pipeline for the **experimental (Beta)**
KB-level content CNN used by CacheSluice's opt-in content recognition. It is
**advisory only** and never grants deletion permission.

Everything here is synthetic and offline:

- no real user files are read or included;
- no network access is used;
- datasets and training artifacts are written **outside the repository**
  (default `D:\CacheSluiceDataset`); only scripts, the dataset schema, the final
  small model `config/cache-content-cnn.json`, and the evaluation report
  `docs/CONTENT_CNN_EVAL.md` are committed.

## Files

| File | Purpose |
|---|---|
| `content_common.py` | Shared sampling layout (4 KB: header 1 KB + three evenly spaced 1 KB blocks), label order, baseline features, dataset schema |
| `gen_content_dataset.py` | Deterministic synthetic fixture generator (cache positives from `config/app-rules.json` 49 families / 165 rules + hard negatives + unknown noise) |
| `train_content_cnn.py` | Trains the tiny depthwise-separable CNN in pure numpy (CPU), trains the hand-crafted-format/entropy/keyword logistic-regression baseline, quantizes to int8, exports the model JSON and writes the evaluation report |
| `content-dataset-schema.json` | Committed copy of the synthetic dataset/sampling/label schema |
| `../config/cache-content-cnn.json` | Final quantized KB model (pure C# in-process inference reads it) |
| `../docs/CONTENT_CNN_EVAL.md` | Measured synthetic holdout metrics, calibration and limitations |

## Reproduce

Requires Python 3 with `numpy` only (no torch/onnx/network). Set `$py` to your
Python 3 executable (for CI, `actions/setup-python` provides it; tests honor
`CACHESLUICE_PYTHON`):

```powershell
$py = "python"   # or the full path to a Python 3 interpreter with numpy
& $py .\ml\gen_content_dataset.py --out D:\CacheSluiceDataset
& $py .\ml\train_content_cnn.py --data D:\CacheSluiceDataset --epochs 36
```

`gen_content_dataset.py --quick --seed 20261222 --out <temp dir>` produces a tiny
deterministic subset used by `tests/Run-ContentCnnTests.ps1` (the manifest
`contentHash` is stable across runs).

## Model / input contract

- Input: 4096 sampled bytes reshaped to a 64×64 byte image, normalized
  `byte/255.0 - 0.5`; files ≤ 4096 bytes are read whole and zero-padded, larger
  files contribute four 1 KB blocks at offsets `0`, `(size-1024)//3`,
  `(2*(size-1024))//3`, `size-1024`. The sampler never reads a whole large file.
- Architecture `ds-conv-v1`: Conv 3×3 (1→16) → DW 3×3 s2 (16) + PW 1×1 (16→32)
  → DW 3×3 s2 (32) + PW 1×1 (32→48) → DW 3×3 s2 (48) + PW 1×1 (48→64) → GAP →
  two 3-class heads (content class and safety recommendation); ReLU; 6,774
  float parameters, exported as per-tensor symmetric int8.
- Labels aligned: `0 = cache_artifact/clean`, `1 = unknown/review`,
  `2 = user_data/block`.
- Decision: `p_avg = normalize(sqrt(P_class * P_safety))`; `block` if
  `p_avg[2] >= 0.70`; else `clean` if `p_avg[0] >= 0.70`; else `review`.
  `contentScore` = `p_avg[0]` (higher = more cache-like / safer to clean).
- C# inference (`build/ContentCnn.cs`) must match the Python-exported parity
  probes within 1e-3; `tests/Run-ContentCnnTests.ps1` checks this.

## Limitations

- Metrics are measured only on the synthetic family-grouped holdout split
  (13 of 49 families held out; templates shared across families). They are
  **not** real-world precision/recall claims.
- Zero padding is reserved for tiny/truncated unknown files; user-data and
  cache fixtures are generated naturally ≥ 4 KB to avoid spurious padding cues.
- Some formats overlap (SQLite/LevelDB/zip/gzip/PNG-like images). The model can
  misclassify; in CacheSluice it is opt-in, advisory, and can only veto/downgrade
  a candidate (never upgrade or bypass PathGuard/never/running guards).
- If the model file is missing, corrupt, or schema/architecture-incompatible,
  the C#/PowerShell layers return a neutral result without throwing.
