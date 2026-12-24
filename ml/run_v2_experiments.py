#!/usr/bin/env python3
"""Reproduce the v2 content-CNN experiments (offline, synthetic only).

Runs the deterministic dataset generator, the validation-only pure-CNN
ablation (v1 architecture + legacy recipe retrained on the v2 train split),
the final v2 hybrid training (res-se-mbconv-v2 CNN + fixed linear branch over
content-only handcrafted features; validation early stopping, temperature
scaling and threshold tuning on validation) and the single locked-test
evaluation that exports config/cache-content-cnn.json,
docs/CONTENT_CNN_EVAL.md and docs/CONTENT_CNN_EVAL.json.

The test split is only used by the final evaluation step: ablation runs write
validation metrics only, and the saved calibrated int8 spec is reused by the
final evaluation (no retraining, no test peeking).

Usage:
  python ml/run_v2_experiments.py --data D:\\CacheSluiceDatasetV2 --work D:\\CacheSluiceCNNWork
  python ml/run_v2_experiments.py --skip-ablation --v1-model old-v1-model.json
"""
import argparse
import json
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ML = ROOT / "ml"
TRAIN = ML / "train_content_cnn.py"
GEN = ML / "gen_content_dataset.py"
# Final v2 recipe (also the trainer defaults for the hybrid path).
V2_ARGS = ["--arch", "v2", "--recipe", "v2", "--loss", "ce", "--epochs", "32", "--patience", "4",
           "--min-epochs", "8", "--batch", "64", "--lr", "0.001", "--wd", "0.0001",
           "--coarse-weight", "0.5", "--seed", "20261222", "--trained-at", "2026-12-24"]


def run(cmd):
    print("+ " + " ".join(str(c) for c in cmd), flush=True)
    r = subprocess.run([str(c) for c in cmd])
    if r.returncode != 0:
        raise SystemExit("command failed (%d)" % r.returncode)


def main():
    ap = argparse.ArgumentParser(description="Run the v2 content-CNN experiments.")
    ap.add_argument("--data", default=r"D:\\CacheSluiceDatasetV2")
    ap.add_argument("--work", default=r"D:\\CacheSluiceCNNWork")
    ap.add_argument("--python", default=sys.executable)
    ap.add_argument("--v1-model", default="")
    ap.add_argument("--skip-data", action="store_true")
    ap.add_argument("--skip-ablation", action="store_true")
    args = ap.parse_args()
    data = Path(args.data)
    work = Path(args.work)
    ev = work / "eval"
    models = work / "models"
    ev.mkdir(parents=True, exist_ok=True)
    models.mkdir(parents=True, exist_ok=True)
    py = args.python
    if not args.skip_data:
        run([py, GEN, "--out", data, "--seed", "20261222"])

    ablation_rows = []
    if not args.skip_ablation:
        # Pure-CNN ablation: old v1 architecture + legacy aligned 3-class recipe
        # retrained on the same v2 train split; validation only.
        p = ev / "ab-v1-legacy.json"
        run([py, TRAIN, "--data", data, "--arch", "v1", "--recipe", "legacy", "--loss", "ce",
             "--epochs", "16", "--batch", "64", "--lr", "0.004", "--seed", "20261222",
             "--mode", "ablation", "--out-json", p])
        d = json.loads(p.read_text(encoding="utf-8"))
        ablation_rows.append({
            "label": "pure CNN: v1 arch + legacy recipe (aligned 3-class heads, geometric-mean decision, 16 epochs, fixed 0.70), validation only",
            "val": d["val"],
            "note": "v1 ds-conv-v1 architecture + legacy recipe retrained on the v2 train split; no content-feature branch; validation only (not exported).",
        })

    # Final v2 hybrid: res-se-mbconv-v2 CNN residual on top of the fixed
    # content-feature linear branch, calibrated on validation, exported int8.
    p = ev / "final-v2.json"
    spec = models / "v2-spec-trained.json"
    run([py, TRAIN, "--data", data] + V2_ARGS + ["--mode", "ablation", "--out-json", p, "--save-model", spec])
    d = json.loads(p.read_text(encoding="utf-8"))
    ablation_rows.append({
        "label": "v2 hybrid (this run): res-se-mbconv-v2 CNN residual + content-only handcrafted feature branch (int8, calibrated)",
        "val": d["val"],
        "note": "final configuration; validation metrics shown here (test metrics in the locked-test evaluation are from the single final run).",
    })
    ablations_path = ev / "ablations.json"
    ablations_path.write_text(json.dumps(ablation_rows, ensure_ascii=False, indent=1), encoding="utf-8")

    # Final locked-test evaluation (no retraining; test touched only here).
    cmd = [py, TRAIN, "--data", data] + V2_ARGS + [
        "--mode", "final", "--eval-spec", spec, "--training-meta", p,
        "--ablation-results", ablations_path,
    ]
    if args.v1_model:
        cmd += ["--compare-v1-model", args.v1_model]
    run(cmd)
    print("done. work=%s" % work, flush=True)


if __name__ == "__main__":
    t0 = time.time()
    main()
    print("elapsed=%.1fs" % (time.time() - t0))
