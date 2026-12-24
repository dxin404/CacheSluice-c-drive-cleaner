# Experimental content-safety ML pipeline (v3, synthetic, offline)

This directory contains the reproducible pipeline for the **experimental (Beta)**
KB-level content classifier used by CacheSluice's opt-in content recognition.
It is **advisory only** and never grants deletion permission. Model card:
[../docs/CONTENT_CNN.md](../docs/CONTENT_CNN.md); measured results:
[../docs/CONTENT_CNN_EVAL.md](../docs/CONTENT_CNN_EVAL.md).

Everything here is synthetic and offline: no real user files, no network.
Datasets and training artifacts are written **outside the repository**
(default `D:\CacheSluiceCNNWork\v3\`); only scripts, the dataset schema, the
stripped deployment model `config/cache-content-cnn.json`, and the evaluation
reports (`docs/CONTENT_CNN_EVAL.md`, `docs/CONTENT_CNN_EVAL.json`) are committed.

## Files

| File | Purpose |
|---|---|
| `content_common.py` | Shared 4 KB sampling layout (4 x 1 KB segments), label orders (coarse 3 / fine 22 + `fineToClass`; no safety head), v3 derived-safety decision rule (`decide_from_probs`), content-only 116-d feature contract (v3: feature 8 = trailing-zero-padded fraction, replacing the old constant length), schema v3 |
| `gen_content_dataset.py` | Deterministic synthetic v3 generator: **raw original-template holdout** (every template assigned to exactly one of train/val/calib/test; overlap computed on raw names), family holdout (29/10/10/10 of 49 families), 2 style profiles per split (styles 0-1 train, 2-3 val, 4-5 calib, 6-7 test; test styles unseen in training); 6,034 samples (train 2,346 / val 1,170 / calib 1,182 / locked test 1,336; common/core formats stay in train, rarer formats and one variant of every adversarial template are held out; templates/split 62/22/23/25); legacy cache/user/unknown format generators come from `gen_content_legacy.py`; adversarial/edge templates in every split (cached JS/HTML/dictionary with password/user/login/CREATE TABLE; plain notes without keywords; CJK user/unknown text; short <4KB cache/user files; encrypted and compressed user backups; short random binary); manifest records `rawTemplateOverlap`, environment versions, `logicalHash` (compression independent) and `artifactHash` |
| `gen_content_legacy.py` | Legacy v2 synthetic format generators (templates, styles, helpers) reused by the v3 generator |
| `train_content_cnn.py` | Pure-numpy CPU trainer/evaluator for one `--group {feature,pure,hybrid}` and `--seed`: 1D byte+segment CNN (embedding 256->12 + 4-segment embedding 4->4; Conv1d k=8 s=8 16->32; 3x depthwise-separable blocks DW k=5 s=2 + SE + PW; GAP+GMP; fine head 22) with NO safety head; fixed content-feature linear branch; cost-sensitive coarse loss (user_data weighted 2x), class-weighted CE, multi-view augmentation; early stopping on `val`; temperature + thresholds + cascade threshold fitted **only on `calib`**; locked `test` evaluated once; per-channel int8; float32-vs-int8 comparison; cascade; stripped deploy spec + SHA-256 model hash; bootstrap CIs, worst groups, selective risk, parity probes |
| `run_v3_experiments.py` | Driver: runs 3 seeds x 3 groups (feature / pure / hybrid: `feature` = feature branch only, `pure` = pure 1D CNN, `hybrid` = feature logits + CNN residual) on the same data/decision/calibration pipeline; aggregates mean/std, pooled bootstrap 95% CIs, paired exact McNemar tests, worst groups, float-vs-int8; selects the deployed group on validation/calibration only; writes `config/cache-content-cnn.json` (stripped) and the evaluation report |
| `content-dataset-schema.json` | Committed copy of the synthetic dataset/sampling/label schema (v3) |
| `../config/cache-content-cnn.json` | Stripped deployment model (weights/config/thresholds/temperatures/cascade/hash only; no parity/metrics/training metadata) |
| `../docs/CONTENT_CNN_EVAL.md` / `.json` | Measured synthetic locked-test metrics, three-group comparison, CIs/McNemar, worst groups, float vs int8, parity probes, limitations |

## Reproduce

Requires Python 3 with `numpy` only (no torch/onnx/network). Tests honor
`CACHESLUICE_PYTHON`.

```powershell
$py = "python"   # or a full path to a Python 3 interpreter with numpy
& $py .\ml\gen_content_dataset.py --seed 20261222 --out D:\CacheSluiceCNNWork\v3\dataset
& $py .\ml\run_v3_experiments.py --data D:\CacheSluiceCNNWork\v3\dataset --work D:\CacheSluiceCNNWork\v3\runs --seeds 1,2,3 --epochs 16 --batch 32 --lr 0.002 --jobs 6
# single run:
& $py .\ml\train_content_cnn.py --data D:\CacheSluiceCNNWork\v3\dataset --group hybrid --seed 3 --epochs 16
```

`gen_content_dataset.py --quick --seed 20261222 --out <temp dir>` produces a tiny
deterministic 4-split dataset used by `tests/Run-ContentCnnTests.ps1`. The
`logicalHash` is stable across environments/archives (it hashes logical sample
bytes + labels + template/split/style/orig_len); the npz `artifactHash` is
reported separately. The manifest records Python/numpy/zlib/platform versions
and generator/legacy source hashes.

## Dataset v3 / evaluation protocol

- **Four independent splits by raw template AND app family**: train 2,346 /
  val 1,170 / calib 1,182 / locked test 1,336 samples (6,034 total; 49 families
  29/10/10/10; templates/split 62/22/23/25). Common/core formats stay in
  train; rarer formats and one variant of every adversarial template are held
  out. Logical hash `a0b6ff54…`, artifact hash `1f7e560c…`. Every **raw original template** (name without style prefix) is
  assigned to exactly one split; `rawTemplateOverlap` is 0 for all split pairs
  and is computed on raw template names (the v2 style-prefixed overlap metric
  could never detect template leakage). Each split uses two value styles; test
  styles 6-7 are unseen in training.
- **Independent calibration split**: early stopping/model selection use `val`
  only; temperature scaling, thresholds (and the cascade threshold) are fitted
  on `calib` only; `test` is evaluated once by the final run. Selection between
  feature/pure/hybrid uses validation/calibration only.
- **No safety head**: labels are coarse content (`cache_artifact` / `unknown` /
  `user_data`) and fine content (22 types). Safety (`clean`/`review`/`block`) is
  derived deterministically from the calibrated coarse probabilities,
  confidence/entropy and cost-sensitive thresholds:
  `block` if `p_user >= block`; `clean` if `p_cache >= clean` AND
  `max(p) >= conf` AND normalized entropy <= `entropy`; else `review`.
  `contentScore` = `p_coarse(cache_artifact)`.
- **Hard negatives / adversarial templates** (one raw variant per split):
  cached HTTP/JS/dictionary text containing `password`/`user`/`login`/
  `CREATE TABLE` (cache label); plain user notes and CJK user text without
  keyword shortcuts; short (<4KB, zero-padded) user and cache files; encrypted
  and compressed user backups; CJK unknown text and short random binary.
- **Metrics**: class/safety accuracy and macro F1, per-group recall, severe
  (`user_data -> clean`), non-block (`user_data -> review/clean`), NLL, Brier,
  ECE, selective risk/coverage, worst groups by family/raw template/source/size
  bucket, bootstrap 95% CIs (pooled across seeds), exact paired McNemar tests,
  float32 vs per-channel int8 deltas.

## Model / input contract

- Input: 4096 sampled bytes = 4 segments of 1024 bytes (header, mid1, mid2,
  tail); files <= 4096 bytes are read whole and zero-padded; larger files use
  blocks at offsets 0, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`.
- Architecture `byte-seg-conv1d-v3` (schemaVersion 3): byte embedding (256->12)
  + segment embedding (4->4) -> Conv1d k=8 stride=8 (16->32) -> 3 blocks of
  depthwise 1D conv (k=5, stride 2, pad 2, ReLU) + Squeeze-Excite + pointwise
  1x1 + ReLU (32->48, 48->64, 64->96) -> concat(GAP, GMP) (192) -> fine head
  (22). No safety head. CNN parameters: 27,178. A fixed linear branch (fine 22)
  over 116 content-only handcrafted features (2,574 parameters; no path/
  filename/metadata; feature 8 is trailing-zero fraction) is trained on the
  train split and quantized per-channel int8. Logits: `feat + cnnWeight * cnn`
  (hybrid), `cnn` (pure, featureMode none), `feat` (feature-only, cnnWeight 0).
- **Cascade**: for the hybrid, feature-only probabilities (temperature `feat`)
  are evaluated first; if their max probability >= `cascade.threshold`, the CNN
  is skipped and the feature-only decision is used; otherwise the CNN runs and
  `softmax((feat + cnnWeight*cnn)/temperature.fine)` is used. The threshold is
  selected on `calib` requiring no severe/non-block worsening and <=0.1pp
  class/safety loss. Content-hash prediction cache (512 entries) returns
  identical probabilities for repeated samples.
- **Per-channel int8**: weights are int8 with one scale per output channel
  (embedding/segment scales per embedding channel); biases/scales are JSON
  floats. Float32 vs int8 test deltas are reported in the evaluation report.
- **Model hash**: SHA-256 over a canonical little-endian encoding of
  architecture/type/version, labels, thresholds, temperatures, `cnnWeight`,
  `featureMode`, cascade (flag+threshold), feature contract (kind/dim/magics/
  keywords/mean/sd) and all tensors (name, shape, per-channel scales, raw int8
  weights, biases). C# recomputes it and returns neutral on mismatch; JSON
  numbers are parsed via `decimal` -> nearest double so Windows PowerShell 5.1
  (.NET Framework) and Python hash identical bit patterns.
- **Deployment file is stripped**: only weights/config/thresholds/temperatures/
  cascade/hash; parity probes, metrics and training metadata live in
  `docs/CONTENT_CNN_EVAL.json` (not in the model). Old v2 schema/architecture
  models and models containing safety-head labels are rejected as incompatible
  (neutral).
- **Fail-closed**: a missing/corrupt/incompatible/hash-mismatch model returns
  neutral; a read/inference failure on any sampled file makes the wrapper return
  neutral advice (never `clean`).

## Selection outcome (this run)

The robust safety-first selection on validation/calibration retained the
**feature branch** as the deployed default (`featureMode=base`, `cnnWeight=0`,
cascade disabled); pure 1D CNN and hybrid were evaluated with the same data/
decision/calibration pipeline and did not show a robust gain (pure CNN: 2.33
average severe user→clean misses on the locked test; hybrid: safety accuracy
0.542 vs feature-only 0.605, McNemar p=2.8e-76). The 1D CNN, cascade and
content-hash cache remain implemented in the C# runtime as an experimental
increment. The deployed feature-only fallback still blocks keyword-adversarial
cached JS/HTTP (false veto, not a false clean) and has low utility on entirely
unseen raw templates; see the evaluation report for worst groups.

## Reproducibility note

The frozen evaluation dataset (`logicalHash a0b6ff54…`, artifact `1f7e560c…`)
was generated in one process before the generator was made process-hash-seed
independent; its global-coverage family assignment used Python's built-in
`hash()` and set iteration order. The generator in this repository now uses a
stable SHA-256-derived index and `sorted()` iteration, so fresh runs are
deterministic across processes/environments (verified by
`tests/Run-ContentCnnTests.ps1`), but regenerating from seed 20261222 produces
different family metadata/sample order than the frozen evaluation dataset. The
frozen dataset is identified by the hashes recorded in the evaluation JSON; the
model/eval results refer to that frozen dataset. Re-running the full pipeline
from the deterministic generator gives an equivalent-protocol dataset with
slightly different family labels/order.

## Limitations

- Metrics are synthetic-only; real-world precision/recall is unmeasured.
  Raw-template holdout (v3) is much harder than the v2 style-only split: some
  formats (e.g. a raw template held out entirely from training) are genuinely
  unseen, so per-template worst groups can be very low and must be checked on
  real read-only fixtures before trusting thresholds. Absolute accuracies are
  lower than v2 and are reported as measured.
- The deployed model is a hybrid: a fixed content-only feature branch plus a 1D
  CNN residual, with cascade. Pure 1D CNN and feature-only are reported as
  comparable ablations; the selection rule retains the feature branch by default
  and treats the CNN as an experimental increment unless validation/calibration
  show a gain.
- Single dataset split with 3 training seeds; bootstrap CIs quantify test-sample
  variability only. McNemar compares paired correctness on the locked test.
- No metadata/path/extension features are used; the 4 KB sample can miss
  content outside the sampled segments; short files are zero-padded (trailing
  zero fraction is an explicit feature and short cache/user templates exist in
  every split).
