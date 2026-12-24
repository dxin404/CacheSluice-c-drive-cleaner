# Experimental KB content CNN (Beta) — quick reference

This is the **experimental (Beta), opt-in** content-recognition model. It adds
content evidence only; it is not a deletion authority. Full design, risks,
rollback and limitations: [EXPERIMENTAL_AI_COMPRESS.md](EXPERIMENTAL_AI_COMPRESS.md).
Measured synthetic holdout results: [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md).
Pipeline/repro instructions: [../ml/README.md](../ml/README.md).

## At a glance

| Item | Value |
|---|---|
| Model file | `config/cache-content-cnn.json` (120,763 bytes / 117.93 KB, int8-quantized JSON) |
| Model version / hash | `cache-cnn-2026.12.24-v2` / `32c7ecfe64b0bdd4989ae7b7012937d1ba1fa482851f1fc2d50907931d146777` |
| Architecture | `res-se-mbconv-v2` CNN (5 residual SE/MBConv blocks, 47,777 parameters) + fixed linear branch over 116 content-only handcrafted 4 KB-byte features (fine 22 + safety 3; 2,925 parameters); CNN residual weight `cnnWeight=1.0`; 50,702 exported parameters total |
| Input sample | ≤ 4 KB per file: header 1 KB + three evenly spaced 1 KB blocks (0, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`); files ≤ 4 KB read whole + zero-padded; content only (no path/filename/metadata) |
| Outputs | content class (`cache_artifact`/`unknown`/`user_data`) + safety (`clean`/`review`/`block`); `contentScore` = min(p_safety(clean), p_coarse(cache_artifact)); fine head (22) grouped by `fineToClass` |
| Decision rule | `block` if `p_safety[block] ≥ block` OR `p_coarse[user_data] ≥ user`; else `clean` if `p_safety[clean] ≥ clean` AND `p_coarse[cache_artifact] ≥ clean` AND `max(p_safety) ≥ conf` AND normalized entropy ≤ `entropy`; else `review`. Thresholds (validation-tuned): clean 0.500, block 0.200, user 0.200, conf 0.350, entropy 0.500; temperatures safety 0.6000, fine 0.6600 |
| Inference | pure C# in-process (`build/ContentCnn.cs`), no network, no external runtime; cached model load; SHA-256 hash checked on load (neutral on mismatch) |
| Backend fields | `ContentClass, ContentSafety, ContentHint, ContentScore, ContentReason, ContentFilesAnalyzed, ContentModelVersion, ContentVeto` on every scan candidate (neutral unless `-EnableContentAnalysis`) |
| Default | **OFF** in backend and GUI; GUI requires opt-in confirmation + read-only rescan |
| Effect | advisory only; a `block` aggregate can only downgrade (`ContentVeto=true`, `Deletable=false`, `high`→`medium`); never upgrades or bypasses PathGuard/never/running guards |
| Degradation | missing/corrupt/schema/architecture/type/shape/hash mismatch → neutral, no throw, no veto |
| Dataset | synthetic only (`ml/gen_content_dataset.py` v2), seed 20261222, 4,684 samples (train 2,751 / val 972 / locked test 961), 49 families / 165 rules, family-disjoint 29/10/10 with template styles 0–3 / 4 / 5; kept outside repo in `D:\CacheSluiceDatasetV2` |
| Trainer | pure numpy CPU (`ml/train_content_cnn.py`), hybrid v2 recipe: CE, lr 0.001, batch 64, cosine decay, max 32 epochs, early stop patience 4, best epoch 4 (8 run, ~827 s); baseline = 116 content-only handcrafted features + logistic regression |
| Tests | `tests/Run-ContentCnnTests.ps1` (real inference, parity, neutral, scan integration, locked-test acceptance, sampling parity, deterministic generator) |

## Measured synthetic results (int8 deployed model, locked test split)

Split: 961 samples (554 cache_artifact, 276 user_data, 131 unknown), 10 held-out
app families, template style 5 unseen in training. **Synthetic only — not
real-world accuracy.**

| Metric | v2 hybrid (int8) | Baseline (features + LR) | Old v1 model (old data, on v2 test) |
|---|---:|---:|---:|
| content class accuracy | **98.54%** | 98.65% | 84.29% |
| content class macro F1 | 0.9786 | 0.9801 | 0.7527 |
| safety accuracy | **98.23%** | 98.13% | 84.39% |
| safety macro F1 | **0.9742** | 0.9731 | 0.7745 |
| safety ECE (10 bins) | **0.0088** | 0.0213 | 0.0745 |

- **Safety-critical (276 user_data): 276 `block` (100%), 0 `review`, 0 `clean`
  — zero severe misses, zero non-block misses** (old v1: 5 `clean`, 14
  `review`, 19 non-block misses).
- cache_artifact → clean: **539/554 = 97.29%** (baseline 536/554 = 96.75%).
- unknown → review: **129/131 = 98.47%** (baseline 131/131 = 100%).
- review precision 0.8958 (baseline 0.8792, old v1 0.6111).
- Per-class safety: clean P 0.9963 / R 0.9729 / F1 0.9845; review P 0.8958 / R
  0.9847 / F1 0.9382; block P 1.0000 / R 1.0000 / F1 1.0000.
- **Known gap / honest note:** on this synthetic locked test the v2 hybrid's
  content-class accuracy/macro F1 is one sample below the strong feature-only
  baseline (0.9854 / 0.9786 vs 0.9865 / 0.9801), while it is above the baseline
  on validation (class accuracy 0.9907 vs 0.9897, class macro F1 0.9860 vs
  0.9845) and above it on locked-test safety accuracy, safety macro F1 and
  calibration. Real-world precision/recall is unmeasured.

Validation split (972 samples, used for model/threshold selection only):
hybrid class accuracy 0.9907 / macro F1 0.9860, safety accuracy 0.9907 / macro
F1 0.9862, user_data→clean 0, non-block 0, cache→clean 554/562 (0.9858),
unknown→review 130/131 (0.9924), review precision 0.9420.
Validation ablations (all on the same v2 val split): baseline 0.9897/0.9846
class/safety accuracy; content-feature branch only 0.9887/0.9897; pure-CNN v1
architecture + legacy recipe retrained 0.9352/0.8642. See
[CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md) for the full tables.

- C# parity max abs difference vs Python-exported quantized probabilities:
  5.0e-7 (tolerance 1e-5); the v2 decision rule and class/safety/fine
  probabilities match.
- C# warmed inference (`ClassifySample`, 200 calls after warm-up, measured
  through PowerShell in `tests/Run-ContentCnnTests.ps1`): avg 6.82 ms, p95 8.78 ms
  (max 11.0 ms; budget avg/p95 ≤ 25 ms), after precomputing feature patterns/keywords
  to avoid per-call allocations. `ClassifyFile` reads at most 4,096 bytes.

These numbers are **synthetic holdout metrics only** — not real-world
precision/recall; real cache content contains many formats not in the synthetic
set. Zero padding is reserved for tiny/truncated unknown files so it cannot act
as a spurious user-data cue. Local Storage vs cache LevelDB is learnable in
these synthetic fixtures (the Local Storage fixture is blocked as user_data),
but may be harder in real data. See the generated
[CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md) for confusion matrices, per-source
breakdown, calibration bins and ablations.
