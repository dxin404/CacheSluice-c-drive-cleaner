# Lightweight offline cache-safety classifier

Status: **advisory baseline** (2026-12-18). It is not a deletion authority.

## What it is

- A tiny logistic-regression model: `config/cache-classifier.json` (~1 KB), 14 hand-auditable features, trained by `ml/train_classifier.py` using only numpy on CPU.
- Inputs: path/cache segment tokens, label/app category terms, running/expired/high-tier/weak-reason flags. No file content, no network, no personal data upload.
- Output: `AiScore` (0–1), `AiHint` (`建议可清理` / `建议确认` / `建议保留` / `不建议清理` / `应用运行中`), `AiReason`. Shown in GUI row tooltips and in scan JSON.

## Safety contract

- `Tier`, `Deletable`, `Never`, `PathGuard`, running-process checks and user confirmation are unchanged by the classifier.
- Paths matching protected areas or never-like user-data tokens are always labelled `不建议清理` before the model score is considered.
- Running applications are labelled `应用运行中`; they still cannot be deleted by the engine.
- Rule catalogue remains the source of truth. The model may only add advice; removing the model file leaves the app fully functional.

## Training / metrics

```powershell
python .\ml\train_classifier.py
```

The current baseline is trained on synthetic positives from the reviewed rule catalogue and curated negatives (cookies/logins/saves/documents/game files). The generated metrics in the JSON (currently 389 samples, 0 test false positives on the synthetic split) are **not** evidence of real-world precision. Before raising thresholds or using the score to unlock more selection, build a labelled set from real read-only scans and re-evaluate; keep false-deletion risk as the primary metric.

## Experimental KB content CNN (Beta, opt-in)

Separate from this path/label classifier, the build also ships an **experimental (Beta)** KB-level content CNN (`config/cache-content-cnn.json`, ~35 KB) with pure C# in-process inference (`build/ContentCnn.cs`) and a PowerShell wrapper (`lib/ContentClassifier.ps1`). It only runs when `Get-CacheSluiceCacheScan -EnableContentAnalysis` is passed (the GUI has a default-off experimental toggle + confirmation). It adds `content*` fields, is advisory only, and can only veto/downgrade a candidate (`Deletable=false`, `high`→`medium`) when it has high-confidence user-data evidence. Missing/corrupt/incompatible models degrade to neutral. See [CONTENT_CNN.md](CONTENT_CNN.md), [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md) and [EXPERIMENTAL_AI_COMPRESS.md](EXPERIMENTAL_AI_COMPRESS.md).

## Roadmap to a larger distilled model

1. Collect a labelled, privacy-reviewed dataset (path structure, directory markers, file kinds; no file contents).
2. Benchmark lightweight baselines (this model, GBDT, small text classifier) before committing to a ~100 MB distilled model.
3. If a larger model is justified, ship it as an optional local model pack with a version/hash check; keep the base exe and offline mode intact; INT8 CPU inference must meet latency/package budgets.
4. Any model integration must keep the advisory-only contract and pass the negative-fixture suite.
