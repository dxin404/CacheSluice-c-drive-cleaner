# KB content model (standard, always-on advisory in GUI) — quick reference (v3.1)

This is the **standard, always-on (read-only, advisory-only)** content-recognition model used by the GUI. It adds
hint evidence only and is never a deletion authority; it never vetoes or downgrades candidates. Full design, risks,
rollback and limitations: [EXPERIMENTAL_AI_COMPRESS.md](EXPERIMENTAL_AI_COMPRESS.md).
Measured synthetic results, three-group comparison, feature-branch ablations,
CIs/McNemar and limitations: [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md).
Frozen dataset hash memo: [CONTENT_CNN_FREEZE.json](CONTENT_CNN_FREEZE.json).
Pipeline/repro: [../ml/README.md](../ml/README.md).

## At a glance

| Item | Value |
|---|---|
| Model file | `config/cache-content-cnn.json` (56,569 bytes / 55.24 KB, stripped deploy file: weights/config/thresholds/hash only) |
| Model version / hash | `cache-cnn-2026.12.24-v3.1` / `a7141a344c2606f159953192e6f0e1b24b66a669adfe192b72d8e0bd252fbda9` |
| Architecture | `byte-seg-conv1d-v3` (schema 3): 1D byte embedding 256→12 + 4-segment embedding 4→4; Conv1d k=8 s=8 16→32; 3× depthwise-separable blocks (DW k=5 s=2 + SE + PW): 32→48, 48→64, 64→96; GAP+GMP → fine head 22 (27,178 CNN params, implemented in C# for the hybrid increment); fixed linear branch over 116 content-only features (2,556 params: 9 scalars + 28 magics + 63 keywords + 16 histogram bins; no path/filename/metadata) |
| Deployed configuration | **feature-only default**: `featureMode=base`, `cnnWeight=0.0`, cascade disabled, feature contract `handcrafted-content-v3` 116-d. **Unchanged from v1.3.3**; the 1D CNN and keyword-ablation variants did not pass the safety-first validation/calibration gate (see below) |
| Input sample | ≤ 4 KB = 4 × 1 KB segments (header, mid1, mid2, tail); files ≤ 4 KB read whole + zero-padded; content only; feature 8 is trailing-zero fraction |
| Outputs | coarse content class (`cache_artifact`/`unknown`/`user_data`) + derived safety (`clean`/`review`/`block`); **no safety head**; `contentScore` = p_coarse(cache_artifact) |
| Decision rule | `block` if `p_coarse[user_data] ≥ block`; else `clean` if `p_coarse[cache_artifact] ≥ clean` AND `max(p_coarse) ≥ conf` AND normalized entropy ≤ `entropy`; else `review`. Deployed thresholds (calib only): clean 0.55, block 0.20, conf 0.55, entropy 0.70; temperature fine/feat 1.96 |
| Inference | pure C# in-process (`build/ContentCnn.cs`), no network; per-channel int8; feature-first cascade supported in C# (disabled for the feature-only default); content-hash prediction cache (512); SHA-256 model hash checked on load |
| Backend fields | `ContentClass, ContentSafety, ContentHint, ContentScore, ContentReason, ContentFilesAnalyzed, ContentModelVersion, ContentVeto` on every scan candidate (neutral unless `-EnableContentAnalysis`) |
| Default | GUI scans/deletes/compresses always send `enableContent=true` (content recognition always on); backend `-EnableContentAnalysis` remains for tests/CLI. No GUI toggle or confirmation. |
| Effect | **advisory only** (v1.3.6): never changes `Tier`, `Deletable`, keys or `Reason`, and never blocks cleanup (`ContentVeto` always false). A `block` aggregate shows a “内容识别提示” warning only; never upgrades or bypasses PathGuard/never/running guards. Read/inference failure on any sampled file → neutral (never clean). The synthetic-only model misclassifies many real cache files as user_data, so hard veto is intentionally disabled. |
| Degradation | missing/corrupt/schema/architecture/type/shape/temperature/hash mismatch → neutral; **read/inference failure on any sampled file → neutral advice (fail-closed, never clean)** |
| Dataset | synthetic only (`ml/gen_content_dataset.py` v3), seed 20261222, **6,034 samples** = train 2,346 / val 1,170 / calib 1,182 / locked test 1,336; 49 families 29/10/10/10; **raw original-template holdout** (`rawTemplateOverlap` = 0 for all split pairs; templates/split 62/22/23/25; core/common formats in train; rarer formats + one variant of every adversarial template held out); 2 styles per split (train 0–1, val 2–3, calib 4–5, test 6–7 unseen in training); **reproducible**: two independent generator processes produced identical logicalHash `dd20b936…`, artifactHash/npz SHA-256 `7dac251a…`; frozen dataset retained outside repo at `D:\CacheSluiceCNNWork\v3\dataset` (do not delete) |
| Trainer | pure numpy CPU (`ml/train_content_cnn.py`), 3 seeds × 5 runs: feature-only / pure 1D CNN / hybrid + feature ablations `v3-nokw` (53-d structured, no keyword block) and `v3-kwdrop` (keyword dropout 0.5 during feature-branch training); CE + coarse aux (user_data 2× cost), lr 0.002, batch 32, max 16 epochs, patience 4, augmentation; early stop **val**, temperature/thresholds/cascade **calib**, test once; robust safety-first selection in `run_v3_experiments.py` |
| Tests | `tests/Run-ContentCnnTests.ps1` (real inference, parity, neutral, scan integration, locked-test acceptance, raw-template/short-file/CJK/keyword-adversarial, fail-closed, frozen-dataset hashes, cross-process determinism) |

## Reproducible frozen dataset

The v3 evaluation dataset is now fully reproducible. `ml/gen_content_dataset.py`
uses a stable SHA-256-derived index (not Python's process-randomized built-in
`hash()`) and `sorted()` set iteration for global-coverage family assignment.
Two independent processes (`python ml/gen_content_dataset.py --seed 20261222
--out <dir>`) produced **identical** `logicalHash`
`dd20b936d6da116e9fc2f5120771a97e2435581b94e8ba281085bee373ff09c1`,
`artifactHash`/npz SHA-256
`7dac251a9b02e64463a45778dea6d88e213d626b657f68ed93b16c6d14165d31`
and 6,034 samples (train 2,346 / val 1,170 / calib 1,182 / test 1,336;
`rawTemplateOverlap` all 0; styles `{[0,1],[2,3],[4,5],[6,7]}`; templates/split
62/22/23/25). Environment: Python 3.12.14, numpy 2.3.5, zlib 1.3.2,
Windows-11-10.0.26300-SP0; generator sha256
`1d04797f2d1b0721d84c355c6c798af1e71a279927a45f1a85abde77f1007f32` (CRLF freeze-time bytes; canonical LF-normalized `55cd036ae347a72afb6c0a1ac3dd6fbc6ea4f024f2eb73b17fc5fb9f43391cea`), legacy
generator sha256 `c4737fc14dea94156171e6490c1bfbab69b14ce55fa20df9d35e65b2786920ed`.
The frozen dataset lives **outside the repository** at
`D:\CacheSluiceCNNWork\v3\dataset` (dataset.npz + manifest.json + schema.json)
and is retained as the evaluation baseline / only recovery source; the repo
still contains only scripts, schema, stripped model and reports. See
[CONTENT_CNN_FREEZE.json](CONTENT_CNN_FREEZE.json).

## Three-group comparison + keyword-feature ablations (locked test, 1,336 samples; 3 seeds; synthetic only)

All candidates use the same frozen data, split, decision rule and calibration
pipeline; early stopping uses `val`, temperature/thresholds/cascade use
`calib`, the locked `test` is reported once; selection uses validation/
calibration only (locked test not used for selection).

| Run | feature contract | class acc | safety acc | user→clean (severe) | user→non-block | cache→clean | unknown→review | keyword-cache clean | short-cache clean | review precision |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **feature (deployed)** | v3 116-d (with keywords) | **0.6407** | **0.6048** | **0** | **0** | **0.4715** | **0.3030** | **0.8553** | **0.4324** | **0.3681** |
| feature-nokw (ablation a) | 53-d structured, no keywords | 0.4918 | 0.3361 | 0 | 0 | 0.0000 | 0.2475 | 0.0000 | 0.0000 | 0.2450 |
| feature-kwdrop (ablation b) | v3 116-d + keyword dropout 0.5 | 0.6265 | 0.5586 | 0 | 35.67 | 0.4146 | 0.3838 | 0.8114 | 0.2430 | 0.3214 |
| pure 1D CNN | none (CNN only) | 0.6325 | 0.5484 | 22.00 | 148.67 | 0.4756 | 0.6582 | 0.6974 | 0.9730 | 0.3768 |
| hybrid (ablation c) | v3 116-d + CNN residual/cascade | 0.6400 | 0.5734 | 0 | 0 | 0.4190 | 0.2862 | 0.7346 | 0.2877 | 0.3955 |

Deployed feature-only model (seed 1): class acc **64.07%** (macro F1 0.6048),
safety acc **60.48%** (macro F1 0.5421), NLL 0.6827, Brier 0.4190, ECE 0.1206;
user_data **400/400 `block` (100%), 0 `review`, 0 `clean`** (exact one-sided 95%
upper bound for user→clean 0.746%); cache_artifact → clean 348/738 = **47.15%**;
unknown → review 60/198 = **30.30%**; review precision 0.3681. Keyword-
adversarial cache slice: clean/not-block **85.53%** (14.47% false-veto block);
short cache slice: clean/not-block **43.24%** (56.76% block). Float32 vs
per-channel int8: class Δ +0.0007, safety Δ 0.0000, safety macro F1 Δ 0.0000,
NLL Δ −0.0009.

- **Bootstrap 95% CIs (feature-only, pooled over seeds):** class acc
  [0.6183, 0.6662]; safety acc [0.5801, 0.6310]; cache→clean [0.4350, 0.5075];
  unknown→review [0.2424, 0.3687]. Pure CNN safety [0.5277, 0.5700]; hybrid
  safety [0.5494, 0.5981]; feature-nokw safety [0.3106, 0.3612]; feature-kwdrop
  safety [0.5353, 0.5833].
- **Paired exact McNemar (pooled 3×1,336):** hybrid vs feature-only safety
  b=0 / c=126, p=2.4e-38 (feature better); class b=3 / c=6, p=0.508 (tie).
  Pure CNN vs feature-only safety b=554 / c=780, p=6.6e-10 (feature better);
  class b=365 / c=398, p=0.247 (tie). feature-kwdrop vs feature-only safety
  b=49 / c=234, p=4.4e-30 (feature better); class b=82 / c=139, p=1.5e-4
  (feature better). feature-nokw vs feature-only safety b=0 / c=1077 (feature
  better); class b=153 / c=750, p=3.6e-95.
- **Keyword false-veto investigation (controlled ablation, honest result):**
  the deployed feature-only model still has keyword/short-cache false vetoes:
  the keyword-heavy HTTP/JS probe (`probe_script_http_with_keywords`) is
  `block` even though its cache probability is 0.669; 14.47% of the locked-test
  keyword-adversarial cache slice and 56.76% of the short-cache slice are
  blocked. Three controlled attempts were evaluated with the same protocol:
  (a) **remove keyword features** (`v3-nokw`, 53-d structure/entropy/magic/
  histogram): cache→clean collapses to 0.0 on val/calib/test and safety drops
  to 0.336 — keyword/format features are essential for cache recognition;
  (b) **keyword dropout** (`v3-kwdrop`, 116-d, 50% keyword-block dropout during
  feature-branch training): improves val/calib class (0.761/0.765 vs
  0.706/0.596) and unknown→review, but reduces cache→clean (0.403/0.324 vs
  0.410/0.347), reduces keyword-cache clean (0.807/0.813 vs 0.819/0.872), adds
  user→non-block (val 0.67, calib 0.33; test 35.67) and lowers safety (0.559 vs
  0.605) — rejected by the safety-first gate; (c) **hybrid feature+CNN**:
  lower utility and keyword-cache clean (0.735) than feature-only; pure CNN has
  severe misses — both rejected. Threshold/rule analysis on val/calib also shows
  no safe fix: raising `block` from 0.20 to 0.30 unblocks keyword/short cache
  but creates 37 user_data→clean severe misses on calib because user-like
  samples reach p_cache up to 0.729 with p_user 0.225, overlapping blocked
  caches (p_cache 0.61–0.72, p_user 0.24–0.29). **Conclusion: no controlled
  variant or threshold change reduced the keyword/short-cache false veto while
  keeping severe=0 and non-block=0; the safety-first best compromise is the
  unchanged feature-only v3 configuration (newly trained/calibrated model
  v3.1).** This limitation is recorded in tests and docs rather than hidden.
- **Worst groups (deployed):** family min class 0.500 / safety 0.528 (10
  families); raw template min 0.000 (25 raw templates; entirely unseen formats
  `gl_cache`, `tar_plain`, `unknown_text`, `unknown_tiny` are failures); source
  min 0.000; size bucket min class 0.614 / safety 0.552. Do not deploy
  thresholds against real caches without read-only fixture checks.
- **Fixtures:** keyword-rich cached JS/http sample (`keyword_cache.js`) is
  classified clean (cache-like content wins); plain user notes without
  keywords, CJK user text, short (<4KB) user files and encrypted user backups
  are not clean; user fixtures (Cookies, Login Data, Local Storage, IndexedDB,
  saves, notes, source, PDF/DOCX/PNG) are blocked; short cache file and the
  keyword-heavy script/HTTP probe remain conservatively blocked (known
  false-veto limitations above).
- C# parity max abs difference vs Python-exported quantized class/fine
  probabilities, derived safety rule, cascade decision and class: **5.0e-7**
  (tolerance 1e-5); C# cold `ClassifySample` avg/p95 within the ≤25 ms budget
  (measured in the test run; see test output). `ClassifyFile` samples at most
  4,096 bytes.
- Legacy v2/v3 (pre-fix datasets) numbers are **not comparable**; old model
  versions are accepted only if they pass the current schema/hash validation.
  This v3.1 model is a re-evaluation on the reproducible frozen dataset with
  the same architecture and a new model hash.

These numbers are **synthetic holdout metrics only** — not real-world
precision/recall. See the generated [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md)
for per-seed tables, full CIs, McNemar, worst-group lists, selective risk,
float-vs-int8 and parity probes.
