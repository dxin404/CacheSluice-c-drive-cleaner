# Experimental KB content CNN (Beta) — quick reference

This is the **experimental (Beta), opt-in** content-recognition model. It adds
content evidence only; it is not a deletion authority. Full design, risks,
rollback and limitations: [EXPERIMENTAL_AI_COMPRESS.md](EXPERIMENTAL_AI_COMPRESS.md).
Measured synthetic holdout results: [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md).
Pipeline/repro instructions: [../ml/README.md](../ml/README.md).

## At a glance

| Item | Value |
|---|---|
| Model file | `config/cache-content-cnn.json` (35,398 bytes / 34.57 KB, int8-quantized JSON) |
| Model version | `cache-cnn-2026.12.22-v1` |
| Architecture | `ds-conv-v1` depthwise-separable CNN, 6,774 parameters, 64×64 byte image input |
| Input sample | ≤ 4 KB per file: header 1 KB + three evenly spaced 1 KB blocks (0, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`); files ≤ 4 KB read whole + zero-padded |
| Outputs | content class (`cache_artifact`/`unknown`/`user_data`) + safety (`clean`/`review`/`block`); `contentScore` = p_avg(clean) |
| Inference | pure C# in-process (`build/ContentCnn.cs`), no network, no external runtime; cached model load |
| Backend fields | `ContentClass, ContentSafety, ContentHint, ContentScore, ContentReason, ContentFilesAnalyzed, ContentModelVersion, ContentVeto` on every scan candidate (neutral unless `-EnableContentAnalysis`) |
| Default | **OFF** in backend and GUI; GUI requires opt-in confirmation + read-only rescan |
| Effect | advisory only; a `block` aggregate can only downgrade (`ContentVeto=true`, `Deletable=false`, `high`→`medium`); never upgrades or bypasses PathGuard/never/running guards |
| Degradation | missing/corrupt/schema-or-arch mismatch → neutral, no throw, no veto |
| Dataset | synthetic only (`ml/gen_content_dataset.py`), seed 20261222, 2,190 samples, 49 families / 165 rules, family-grouped split (13 test families); kept outside repo in `D:\CacheSluiceDataset` |
| Trainer | pure numpy CPU (`ml/train_content_cnn.py`), 36 epochs, ~4.1 min; baseline = format/entropy/keyword features + logistic regression |
| Tests | `tests/Run-ContentCnnTests.ps1` (real inference, parity, neutral, scan integration, sampling parity, deterministic generator) |

## Measured synthetic results (int8 deployed model, family-grouped test split)

- Test split: 583 samples (352 cache_artifact, 188 user_data, 43 unknown).
- Content class accuracy **96.05%** (macro F1 0.9139); safety accuracy **95.37%**
  (macro F1 0.9015). Baseline (format/entropy/keyword + LR): class 90.05% /
  safety 88.51%.
- user_data (188): 183 `block`, 3 `review`, 2 `clean` (severe misses; both
  `user_local_storage`, LevelDB-like content confused with cache LevelDB; one
  `user_chat_text` was `review`).
- cache_artifact: 336/352 predicted `clean`; unknown: 37/43 predicted `review`.
- Calibration: ECE 0.0239 (safety, 10 bins); at confidence ≥0.70 coverage
  95.71%, selective accuracy 98.21%.
- C# parity max abs difference vs Python-exported quantized probabilities:
  5.0e-7 (tolerance 1e-3). C# warmed inference (200 calls, `ClassifySample`
  measured through PowerShell): **5.404 ms/call** avg on this test machine;
  `ClassifyFile` on an 11 KB file **4.43 ms**, sampling 4,096 bytes (recorded
  from the final `tests/Run-ContentCnnTests.ps1` run).

These numbers are **synthetic holdout metrics only** — not real-world
precision/recall; real cache content contains many formats not in the synthetic
set. Zero padding is reserved for tiny/truncated unknown files so it cannot act
as a spurious user-data cue. See the generated [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md)
for full per-class tables, confusion matrices, per-source breakdown and
calibration bins.
