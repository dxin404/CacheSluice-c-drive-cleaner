# Experimental KB content model (Beta) — quick reference (v3)

This is the **experimental (Beta), opt-in** content-recognition model. It adds
content evidence only; it is not a deletion authority. Full design, risks,
rollback and limitations: [EXPERIMENTAL_AI_COMPRESS.md](EXPERIMENTAL_AI_COMPRESS.md).
Measured synthetic results, three-group comparison, CIs/McNemar and ablations:
[CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md). Pipeline/repro:
[../ml/README.md](../ml/README.md).

## At a glance

| Item | Value |
|---|---|
| Model file | `config/cache-content-cnn.json` (56,565 bytes / 55.24 KB, stripped deploy file: weights/config/thresholds/hash only) |
| Model version / hash | `cache-cnn-2026.12.24-v3` / `f80f7f3447025ff92636ee78ac33206778a47f951b1eb1f927a031b56ca40391` |
| Architecture | `byte-seg-conv1d-v3` (schema 3): 1D byte embedding 256→12 + 4-segment embedding 4→4; Conv1d k=8 s=8 16→32; 3× depthwise-separable blocks (DW k=5 s=2 + SE + PW): 32→48, 48→64, 64→96; GAP+GMP → fine head 22 (27,178 CNN params; implemented in C# for the hybrid increment); fixed linear branch over 116 content-only features (2,574 params) |
| Deployed configuration | **feature-only default**: `featureMode=base`, `cnnWeight=0.0`, cascade disabled. The 1D CNN remains an **experimental increment** (pure/hybrid were trained and evaluated in the same pipeline but did not show a robust validation/calibration gain; see below) |
| Input sample | ≤ 4 KB = 4 × 1 KB segments (header, mid1, mid2, tail); files ≤ 4 KB read whole + zero-padded; content only (no path/filename/metadata); feature 8 is trailing-zero fraction (old constant length feature removed) |
| Outputs | coarse content class (`cache_artifact`/`unknown`/`user_data`) + derived safety (`clean`/`review`/`block`); **no safety head**; `contentScore` = p_coarse(cache_artifact) |
| Decision rule | `block` if `p_coarse[user_data] ≥ block`; else `clean` if `p_coarse[cache_artifact] ≥ clean` AND `max(p_coarse) ≥ conf` AND normalized entropy ≤ `entropy`; else `review`. Deployed thresholds (calib only): clean 0.55, block 0.20, conf 0.55, entropy 0.70; temperature fine/feat 1.96 |
| Inference | pure C# in-process (`build/ContentCnn.cs`), no network; per-channel int8; feature-first cascade supported in C# (enabled for a hybrid spec; disabled for the feature-only default); content-hash prediction cache (512); SHA-256 model hash checked on load |
| Backend fields | `ContentClass, ContentSafety, ContentHint, ContentScore, ContentReason, ContentFilesAnalyzed, ContentModelVersion, ContentVeto` on every scan candidate (neutral unless `-EnableContentAnalysis`) |
| Default | **OFF** in backend and GUI; GUI requires opt-in confirmation + read-only rescan |
| Effect | advisory only; a `block` aggregate can only downgrade (`ContentVeto=true`, `Deletable=false`, `high`→`medium`); never upgrades or bypasses PathGuard/never/running guards |
| Degradation | missing/corrupt/schema/architecture/type/shape/temperature/hash mismatch → neutral; **read/inference failure on any sampled file → neutral advice (fail-closed, never clean)** |
| Dataset | synthetic only (`ml/gen_content_dataset.py` v3), seed 20261222, **6,034 samples** = train 2,346 / val 1,170 / calib 1,182 / locked test 1,336; 49 families split 29/10/10/10; **raw original-template holdout** (`rawTemplateOverlap` = 0 for every split pair; templates/split 62/22/23/25; core/common formats are kept in train, rarer formats + one variant of every adversarial template are held out); 2 styles per split (train 0–1, val 2–3, calib 4–5, test 6–7 unseen in training); logical hash `a0b6ff54…`, artifact hash `1f7e560c…`; the frozen evaluation dataset was generated before the cross-process determinism fix and is not retained in the repo or on disk — regenerating from the same seed yields the same protocol/counts but may differ in family/order, so the frozen hashes identify that evaluation run only |
| Trainer | pure numpy CPU (`ml/train_content_cnn.py`), 3 seeds × 3 groups; CE + coarse aux (user_data 2× cost), lr 0.002, batch 32, max 16 epochs, patience 4, augmentation; early stop **val**, temperature/thresholds/cascade **calib**, test once; robust safety-first selection in `run_v3_experiments.py` |
| Tests | `tests/Run-ContentCnnTests.ps1` (real inference, parity, neutral, scan integration, locked-test acceptance, raw-template/short-file/CJK/keyword-adversarial, fail-closed, generator logical-hash) |

## Three-group comparison (locked test, 1,336 samples; 3 seeds; synthetic only)

v3 holds out **raw original templates and app families**; every locked-test
sample comes from a raw template never seen in training (core formats stay in
train, rarer/edge formats are held out). Absolute numbers are much lower than
v2's style-only split and are reported as measured.

| Group | class acc | safety acc | user→clean (severe) | user→non-block | cache→clean | unknown→review | review precision |
|---|---:|---:|---:|---:|---:|---:|---:|
| **feature-only (deployed)** | **0.641** | **0.605** | **0** | **0** | **0.472** | **0.303** | **0.368** |
| pure 1D CNN | 0.582 | 0.545 | 2.33 | 80.0 | 0.424 | 0.481 | 0.468 |
| hybrid (feature + CNN residual) | 0.641 | 0.542 | 0 | 0 | 0.367 | 0.269 | 0.423 |

Deployed feature-only model (seed 1): class acc **64.07%** (macro F1 0.6048),
safety acc **60.48%** (macro F1 0.5421), NLL 0.6828, Brier 0.4191, ECE 0.1206;
user_data **400/400 `block` (100%), 0 `review`, 0 `clean`** (exact one-sided 95%
upper bound for user→clean 0.746%); cache_artifact → clean 348/738 = **47.15%**;
unknown → review 60/198 = **30.30%**; review precision 0.3681.

- **Bootstrap 95% CIs (feature-only, pooled over seeds):** class acc
  [0.6138, 0.6669]; safety acc [0.5793, 0.6317]; cache→clean [0.4350, 0.5081];
  unknown→review [0.2374, 0.3687]; user→block [1.0, 1.0]. Pure CNN safety CI
  [0.5274, 0.5615]; hybrid safety CI [0.5171, 0.5666].
- **Paired exact McNemar (pooled 3×1,336):** hybrid vs feature-only safety
  b=0 / c=252, p=2.8e-76 (**feature-only better**); class b=3 / c=3, p=1.0
  (tie). Pure CNN vs feature-only safety b=509 / c=749, p=1.4e-11 (feature
  better); class b=346 / c=582, p=8.8e-15 (feature better).
- **CNN value conclusion:** the 1D CNN did **not** show a robust gain over the
  feature branch: pure CNN has a lower mean safety accuracy and 2.33 average
  severe misses on the locked test; hybrid ties feature-only on class but is
  worse on safety accuracy (0.542 vs 0.605, McNemar significant). One hybrid
  seed and one pure seed looked stronger on the calibration split but another
  seed collapsed on validation/calibration; the robust selection rule therefore
  **retains the feature branch as the default** and treats the 1D CNN as an
  experimental increment (not claimed as a win).
- **Float32 vs per-channel int8 (deployed, locked test):** class acc
  0.6415/0.6407 (Δ +0.0007), safety acc 0.6048/0.6048 (Δ 0.0000), safety macro
  F1 0.5421/0.5421; NLL 0.6818/0.6828; severe/non-block 0/0 both.
- **Worst groups (deployed):** family min class 0.491 / safety 0.537
  (`mozilla-firefox`); raw template min 0.000 (25 raw templates; entirely
  unseen formats such as `gl_cache`, `tar_plain`, `unknown_text`, `unknown_tiny`
  are failures; `log` 0.007); source min 0.000; size bucket min class 0.613 /
  safety 0.552 (short vs long). **Do not deploy thresholds against real caches
  without read-only fixture checks.**
- **Known shortcut limitation (honest):** the deployed feature-only fallback
  still relies on keyword/format features and **blocks** cached JS/HTTP text
  that contains `password`/`user`/`login`/`CREATE TABLE` (a false veto, not a
  false clean — safety-first). The hybrid seeds handled keyword-adversarial
  cache better in calibration, but hybrid was not robust overall and is not
  deployed. Plain user notes without keywords, CJK user text, short (<4KB) user
  files and encrypted user backups are not clean; user fixtures (Cookies, Login
  Data, Local Storage, IndexedDB, saves, notes, source, PDF/DOCX/PNG) are
  blocked.
- C# parity max abs difference vs Python-exported quantized class/fine
  probabilities, derived safety rule, cascade decision and class: **5.0e-7**
  (tolerance 1e-5); C# cold `ClassifySample` avg/p95 within the ≤25 ms budget
  (measured in the test run; see test output). `ClassifyFile` samples at most
  4,096 bytes.
- Legacy v2 (style-only split, 961 samples) numbers: hybrid class 98.54% /
  safety 98.23% — **not comparable** to v3 raw-template holdout; v2 model files
  are rejected as incompatible (neutral) by the v3 runtime.

These numbers are **synthetic holdout metrics only** — not real-world
precision/recall. See the generated [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md)
for per-seed tables, full CIs, McNemar, worst-group lists, selective risk,
float-vs-int8 and parity probes.
