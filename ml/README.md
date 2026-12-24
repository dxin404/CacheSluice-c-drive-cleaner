# Experimental content-safety ML pipeline (v2, synthetic, offline)

This directory contains the reproducible pipeline for the **experimental (Beta)**
KB-level content CNN used by CacheSluice's opt-in content recognition (v2,
`res-se-mbconv-v2` CNN with a fixed linear branch over content-only handcrafted
4 KB-byte features). It is **advisory only** and never grants deletion permission.
Model card and measured numbers: [../docs/CONTENT_CNN.md](../docs/CONTENT_CNN.md)
and [../docs/CONTENT_CNN_EVAL.md](../docs/CONTENT_CNN_EVAL.md).

Everything here is synthetic and offline:

- no real user files are read or included;
- no network access is used;
- datasets and training artifacts are written **outside the repository**
  (default `D:\CacheSluiceDatasetV2`; work products in `D:\CacheSluiceCNNWork`);
  only scripts, the dataset schema, the final small model
  `config/cache-content-cnn.json`, and the evaluation reports
  (`docs/CONTENT_CNN_EVAL.md`, `docs/CONTENT_CNN_EVAL.json`) are committed.

## Files

| File | Purpose |
|---|---|
| `content_common.py` | Shared sampling layout (4 KB: header 1 KB + three evenly spaced 1 KB blocks), label orders (coarse 3 / safety 3 / fine 22 + `fineToClass`), v2 decision rule, baseline features, dataset schema |
| `gen_content_dataset.py` | Deterministic synthetic v2 generator: 49 app families split into disjoint train/val/test groups (29/10/10), template styles 0–3 for train, style 4 for val, style 5 for test; cache formats (Chromium index/data/simple cache, realistic LevelDB .log & .ldb, SQLite DB/WAL, MDMP, DXBC/DXIL/GL/NVIDIA/AMD/Intel shaders, cache text/log, gzip+plaintext, package archives, fonts, V8/GPU blobs), hard negatives (cookies/logins/history/web data, chat DB/text, saves, configs, Office/PDF/images/source/notes/email, Local Storage + IndexedDB LevelDB, personal DB/log, personal archives, SQLite WAL, disguised copies) and diverse unknown data (random/encrypted/truncated/PE/ELF/Mach-O/WASM/protobuf/archive/system text/numeric/tiny/base64) |
| `train_content_cnn.py` | Pure-numpy CPU trainer. Final v2 path: fixed linear content-feature branch (fine 22 + safety 3) over 116 content-only handcrafted features + `res-se-mbconv-v2` CNN trained as a zero-initialised residual on top of its logits (`logits = feat_logits + cnnWeight * cnn_logits`; `cnnWeight=0` if the residual never beats feature-only on validation); class-weighted CE or focal loss, coarse auxiliary loss, early stopping on validation, temperature scaling + threshold tuning on validation, locked-test evaluation, int8 export, SHA-256 model hash, parity probes, report generation; `--eval-spec` re-evaluates a saved int8 spec without retraining. The old v1 `ds-conv-v1` architecture + legacy recipe remain only as a pure-CNN validation ablation (not exported) |
| `run_v2_experiments.py` | Reproducible driver for the dataset, the validation-only pure-CNN ablation (v1 architecture + legacy recipe retrained on the v2 train split), the final v2 hybrid run (int8 spec saved), ablation JSON assembly, and the single locked-test evaluation (no retraining, test only read there) |
| `content-dataset-schema.json` | Committed copy of the synthetic dataset/sampling/label schema (v2) |
| `../config/cache-content-cnn.json` | Final quantized v2 model (pure C# in-process inference reads it) |
| `../docs/CONTENT_CNN_EVAL.md` / `.json` | Measured synthetic locked-test metrics (Markdown + machine-readable JSON), ablation table, calibration and limitations |

## Reproduce

Requires Python 3 with `numpy` only (no torch/onnx/network). Set `$py` to your
Python 3 executable (for CI, `actions/setup-python` provides it; tests honor
`CACHESLUICE_PYTHON`):

```powershell
$py = "python"   # or the full path to a Python 3 interpreter with numpy
& $py .\ml\gen_content_dataset.py --out D:\CacheSluiceDatasetV2 --seed 20261222
& $py .\ml\train_content_cnn.py --data D:\CacheSluiceDatasetV2 --mode final --epochs 32
```

The full experiment flow (validation-only ablations + locked-test final
evaluation using the saved calibrated int8 spec, no retraining) is:

```powershell
& $py .\ml\run_v2_experiments.py --data D:\CacheSluiceDatasetV2 --work D:\CacheSluiceCNNWork --with-focal
```

The full experiment flow above runs the pure-CNN ablation (22 epochs) and the
final hybrid training (defaults: `--epochs 32 --patience 4 --min-epochs 8
--batch 64 --lr 0.001 --wd 0.0001 --coarse-weight 0.5`, cosine decay, seed
20261222), then re-evaluates the saved calibrated int8 spec on the locked test.

To reproduce the old-v1 comparison on the v2 test split, pass
`--compare-v1-model <path to the v1.3.1 model JSON>` to `train_content_cnn.py`;
the v1.3.1 model is the pre-upgrade `config/cache-content-cnn.json`
(recoverable from git history, e.g. commit `0880deb`), not the new file in this
branch.

`gen_content_dataset.py --quick --seed 20261222 --out <temp dir>` produces a tiny
deterministic subset used by `tests/Run-ContentCnnTests.ps1` (the manifest
`contentHash` is stable across runs).

## Dataset v2 / evaluation protocol

- **Locked splits:** app families are split into disjoint train/val/test sets
  (29/10/10 families). Validation and test families use **template styles**
  (value vocabularies and format sub-variants) that never appear in training:
  train families use styles 0–3, validation families style 4, test families
  style 5; template overlap counts are recorded as 0 in the manifest.
- **Validation** is used for early stopping, temperature scaling and threshold
  tuning. **Test** is evaluated once by the final run; ablation runs only see
  validation. The final evaluation reuses the selected int8 spec (no retraining).
- **Size:** 4,684 samples (train 2,751 / val 972 / test 961); class counts
  2,682 cache_artifact / 1,358 user_data / 644 unknown; 22 fine content labels;
  per-family and per-source counts are recorded in the external manifest.
- **Fine content head:** 22 classes mapped to coarse classes by `fineToClass`
  (cache 0–9, user 10–18, unknown 19–21); cache LevelDB and user Local Storage
  are distinct fine classes. The safety head (clean/review/block) is independent
  — the two heads no longer share mechanically aligned 3-class targets.
- **Baseline:** hand-crafted format magic + entropy + printable/byte histogram
  + keyword features + multinomial logistic regression on the same train split.

## Model / input contract

- Input: 4096 sampled bytes reshaped to a 64×64 byte image, normalized
  `byte/255.0 - 0.5`; files ≤ 4096 bytes are read whole and zero-padded, larger
  files contribute four 1 KB blocks at offsets `0`, `(size-1024)//3`,
  `(2*(size-1024))//3`, `size-1024`. The sampler never reads a whole large file.
- Architecture `res-se-mbconv-v2` (schemaVersion 2): stem Conv 3×3 s2 (1→16,
  BN folded, ReLU) → 5 MBConv blocks (1×1 expand, depthwise 3×3, Squeeze-Excite,
  1×1 project; BN folded): 16→16 s1 residual, 16→32 s2, 32→32 s1 residual,
  32→48 s2, 48→48 s1 residual → concat(global avg pool, global max pool) →
  fine content head (22) + independent safety head (3). 47,777 CNN trainable
  parameters before BN folding.
- Content-feature branch (`contentFeatures.kind = handcrafted-content-v1`): fixed
  linear heads (fine 22 + safety 3) over 116 standardised **content-only**
  handcrafted features of the same 4096-byte sample — 9 scalar statistics
  (entropy, printable ratio, nul/high/alpha/digit/space/newline ratios, sample
  length), 28 magic signatures, 63 keyword flags, 16 byte-histogram bins. No
  path, filename, extension or other metadata is used. Trained on the train
  split alone, quantized int8 per tensor (2,925 parameters: 2,900 int8 weights
  + 25 biases; total exported parameters 50,702). The CNN is trained as a zero-initialised residual:
  `logits = feat_logits + cnnWeight * cnn_logits`; `cnnWeight` is 1.0 when the
  residual improves validation over feature-only, else 0.0 (feature branch only).
- Exported tensors are int8 per-tensor symmetric (weights) with JSON float
  biases/scales; model file target ≤ 120 KB.
- Decision (calibrated probabilities; implemented in `content_common.py` and
  `build/ContentCnn.cs`): `block` if `p_safety[block] >= thresholds.block` OR
  `p_coarse[user_data] >= thresholds.user`; else `clean` if
  `p_safety[clean] >= thresholds.clean` AND `p_coarse[cache_artifact] >=
  thresholds.clean` AND `max(p_safety) >= thresholds.conf` AND normalized
  entropy of `p_safety <= thresholds.entropy`; else `review`.
  `contentClass` = argmax of coarse (grouped fine) probabilities;
  `contentScore` = min(`p_safety[clean]`, `p_coarse[cache_artifact]`).
  Temperature scaling (`temperature.safety`, `temperature.fine`) and all
  thresholds live in the model JSON; they are fitted on the validation split
  of the deployed int8 model.
- `modelHash` is SHA-256 over a canonical little-endian encoding of labels,
  thresholds, temperatures, `cnnWeight`, the feature-branch contract
  (kind/dim/magics/keywords/mean/sd) and all exported tensors (name, shape, raw
  int8 weights, scale, bias). C# recomputes it and returns neutral on mismatch.
  C# parses JSON numbers via `decimal` → nearest `double` so Windows PowerShell
  5.1 (.NET Framework, where `double.Parse` can be 1 ULP off) and Python's
  `float()` hash the same bit patterns.
- C# inference (`build/ContentCnn.cs`, `CacheSluice.ContentCnn`) must match the
  Python-exported quantized probabilities and decision rule within 1e-5
  (`tests/Run-ContentCnnTests.ps1` checks class/safety/fine probabilities and
  decisions). C# validates schemaVersion 2, architecture/modelType, input
  shape, labels/fineToClass, thresholds/temperatures, stem/block/head shapes,
  weight counts and the model hash; missing/corrupt/incompatible/mismatched
  models return a neutral prediction without throwing. Old v1 (`ds-conv-v1`)
  model files are rejected as incompatible (neutral) by this v2 runtime.

## Limitations

- The deployed v2 model is a **hybrid**: a fixed linear branch over content-only
  handcrafted 4 KB-byte statistics plus a `res-se-mbconv-v2` CNN residual. A
  pure-CNN retrain (v1 architecture + legacy recipe, validation only) is
  reported as an ablation; the v2 CNN alone did not reliably beat the strong
  feature baseline within the training budget, so the residual is gated by
  `cnnWeight` and never allowed to degrade validation.
- Metrics are measured only on synthetic fixtures; they are **not** real-world
  precision/recall claims. Validation/test families and template styles are
  unseen in training, but real cache directories contain formats and
  combinations not represented here.
- Some formats overlap (SQLite/LevelDB/zip/gzip/font/package). The Local
  Storage vs cache LevelDB hard negative is learnable in these synthetic
  fixtures (distinct key/value structure) but may be harder in real data.
- No metadata/path/extension/size features are used; the model is content-only.
- The 4 KB sample can miss differences outside the sampled blocks; zero padding
  is reserved for tiny/truncated unknown files.
- In CacheSluice the model is opt-in, advisory, and can only veto/downgrade a
  candidate (never upgrade or bypass PathGuard/never/running guards). Missing,
  corrupt, hash-mismatched or incompatible models return neutral.
