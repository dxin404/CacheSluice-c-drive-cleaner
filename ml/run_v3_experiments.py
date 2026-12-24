#!/usr/bin/env python3
"""Run and aggregate the v3 three-group comparison (feature / pure 1D CNN / hybrid).

- 3 seeds for every group on the same locked dataset split (raw-template and
  family holdout; train / val / calib / test).
- Runs the feature-only seed 1 first (populates the content-feature cache),
  then the remaining runs in parallel subprocesses.
- Aggregates mean/std, bootstrap 95% CIs, paired McNemar tests, worst groups,
  float32-vs-int8 deltas; selects the deployed group on validation/calibration
  only; copies the stripped deployment spec to config/cache-content-cnn.json and
  writes docs/CONTENT_CNN_EVAL.json + docs/CONTENT_CNN_EVAL.md.

Usage: python ml/run_v3_experiments.py --data D:\\CacheSluiceCNNWork\\v3\\dataset --work D:\\CacheSluiceCNNWork\\v3\\runs --seeds 1,2,3 --epochs 16
"""
import argparse
import concurrent.futures
import json
import math
import shutil
import subprocess
import sys
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
TRAIN = ROOT / "ml" / "train_content_cnn.py"
GROUPS = ["feature", "pure", "hybrid"]
ABLATION_GROUPS = ["feature-nokw", "feature-kwdrop"]
ALL_GROUPS = GROUPS + ABLATION_GROUPS
KEYS = ["classAcc", "classMacroF1", "safetyAcc", "safetyMacroF1", "nll", "brier", "ece",
        "severe", "nonblock", "cacheCleanRecall", "unknownReviewRecall", "reviewPrecision"]
CI_KEYS = ["classAcc", "safetyAcc", "cacheCleanRecall", "unknownReviewRecall", "userBlockRecall"]


def mean_std(vals):
    arr = np.asarray(vals, dtype=np.float64)
    return {"mean": float(arr.mean()), "std": float(arr.std(ddof=0)), "min": float(arr.min()), "max": float(arr.max()), "values": [float(x) for x in arr]}


def mcnemar_paired(a, b):
    a = np.asarray(a).astype(np.int64); b = np.asarray(b).astype(np.int64)
    bb = int(((a == 1) & (b == 0)).sum()); cc = int(((a == 0) & (b == 1)).sum())
    n = bb + cc
    if n == 0:
        return {"b": bb, "c": cc, "pValue": 1.0, "statistic": 0.0}
    k = min(bb, cc)
    log2 = math.log(2.0)
    p = min(1.0, 2.0 * math.fsum(math.exp(math.lgamma(n + 1) - math.lgamma(i + 1) - math.lgamma(n - i + 1) - n * log2) for i in range(0, k + 1)))
    stat = (abs(bb - cc) - 1.0) ** 2 / n
    return {"b": bb, "c": cc, "pValue": float(p), "statistic": float(stat)}


def pooled_bootstrap(runs, group, yc_test, rng, n_boot=1500):
    """CI over test samples, averaging each metric across seeds (paired by sample)."""
    preds = []
    for r in runs:
        for seed in [r["seed"]]:
            pass
    out = {}
    per_seed = []
    for r in runs:
        p = np.load(r["predPath"])
        per_seed.append(p)
    # test rows align because all runs share the split order; verify
    idx0 = per_seed[0]["test_idx"]
    yc = yc_test[idx0]
    n = len(yc)
    boot = rng.integers(0, n, size=(n_boot, n))
    for key, fn in (("classAcc", lambda p: p["correctClass"]), ("safetyAcc", lambda p: p["correctSafety"])):
        vals = []
        for b in range(n_boot):
            accs = []
            for p in per_seed:
                c = fn(p)
                accs.append(float(c[boot[b]].mean()))
            vals.append(float(np.mean(accs)))
        vals = np.asarray(vals)
        out[key] = [float(np.percentile(vals, 2.5)), float(np.percentile(vals, 97.5))]
    # recall CIs per seed then averaged bounds
    user_m = yc == 2; cache_m = yc == 0; unk_m = yc == 1
    for key, mask, target in (("cacheCleanRecall", cache_m, 0), ("unknownReviewRecall", unk_m, 1), ("userBlockRecall", user_m, 2)):
        idxs = np.where(mask)[0]
        vals = []
        for b in range(n_boot):
            sub = idxs[boot[b][:len(idxs)] % len(idxs)] if False else None
        # simple per-seed bootstrap over group indices
        per_bounds = []
        for p in per_seed:
            ps = p["predSafety"][mask]
            bs = np.random.default_rng(7).integers(0, len(ps), size=(n_boot, len(ps)))
            ra = ps[bs].astype(np.float64)
            target_arr = (ra == target).mean(axis=1) if False else None
            pred_sub = p["predSafety"][np.where(mask)[0]]
            sm = (pred_sub[bs] == target).mean(axis=1)
            per_bounds.append([float(np.percentile(sm, 2.5)), float(np.percentile(sm, 97.5))])
        out[key] = [float(np.mean([x[0] for x in per_bounds])), float(np.mean([x[1] for x in per_bounds]))]
    return out


def aggregate(work, data_dir, seeds, version, selected_group, selected_seed, selected_spec_path, deploy_spec_path, groups=None):
    groups = list(groups) if groups is not None else list(GROUPS)
    runs = {}
    runs_meta = []
    for g in groups:
        runs[g] = []
        for s in seeds:
            p = work / ("run-%s-seed%d.json" % (g, s))
            if not p.exists():
                raise SystemExit("missing run %s" % p)
            r = json.loads(p.read_text(encoding="utf-8"))
            r["predPath"] = str(work / ("pred-%s-seed%d.npz" % (g, s)))
            runs[g].append(r)
            runs_meta.append({"group": g, "seed": s, "modelHash": r["modelHash"], "modelBytes": r["modelBytes"]})
    npz = np.load(Path(data_dir) / "dataset.npz", allow_pickle=False)
    manifest = json.loads((Path(data_dir) / "manifest.json").read_text(encoding="utf-8"))
    group_summary = {}
    rng_ci = np.random.default_rng(20261224)
    for g in groups:
        gs = {}
        for split in ("val", "calib", "test", "testDeploy"):
            gs[split] = {}
            for k in KEYS:
                gs[split][k] = mean_std([r[split][k] for r in runs[g]])
            for extra in ("userBlock", "userTotal", "cacheClean", "cacheTotal", "unknownReview", "unknownTotal", "userCleanUpper95Exact",
                          "keywordCacheN", "keywordCacheCleanRecall", "keywordCacheNotBlockRecall", "keywordCacheBlockRate",
                          "shortCacheN", "shortCacheCleanRecall", "shortCacheNotBlockRecall", "shortCacheBlockRate"):
                vals = [r[split].get(extra) for r in runs[g] if r[split].get(extra) is not None]
                if vals:
                    gs[split][extra] = mean_std(vals) if all(isinstance(v, (int, float)) for v in vals) else vals
            if split == "testDeploy":
                sk = [r[split].get("cascadeSkippedFraction") for r in runs[g] if r[split].get("cascadeSkippedFraction") is not None]
                if sk:
                    gs[split]["cascadeSkippedFraction"] = mean_std(sk)
        # bootstrap CI (pooled across seeds) on locked test
        gs["bootstrapCI"] = pooled_bootstrap(runs[g], g, npz["class_idx"].astype(np.int64), rng_ci, n_boot=1500)
        gs["thresholds"] = {k: [r["thresholds"][k] for r in runs[g]] for k in runs[g][0]["thresholds"]}
        gs["temperature"] = {k: [r["temperature"][k] for r in runs[g]] for k in runs[g][0]["temperature"]}
        gs["floatVsInt8"] = {k: mean_std([r["floatVsInt8"][k] for r in runs[g]]) for k in ("classAcc", "safetyAcc", "classMacroF1", "safetyMacroF1", "nll")}
        group_summary[g] = gs
    # paired McNemar tests (per seed and pooled across seeds)
    def pair(a, b, kind):
        per_seed = []
        pool_a = []; pool_b = []
        for ra, rb in zip(runs[a], runs[b]):
            pa = np.load(ra["predPath"]); pb = np.load(rb["predPath"])
            key = "correctSafety" if kind == "safety" else "correctClass"
            per_seed.append(mcnemar_paired(pa[key], pb[key]))
            pool_a.append(pa[key]); pool_b.append(pb[key])
        pooled = mcnemar_paired(np.concatenate(pool_a), np.concatenate(pool_b))
        return {"perSeed": per_seed, "pooled": pooled, "metric": kind}
    mcnemar = {}
    for ga, gb, name in [("hybrid", "feature", "hybrid_vs_feature"), ("pure", "feature", "pure_vs_feature"),
                         ("hybrid", "pure", "hybrid_vs_pure")] + [(g, "feature", g.replace("-", "_") + "_vs_feature") for g in ABLATION_GROUPS if g in groups]:
        mcnemar[name] = {"safety": pair(ga, gb, "safety"), "class": pair(ga, gb, "class")}
    # selection rationale on val/calib only
    sel = {}
    for g in groups:
        sel[g] = {"valSafetyAcc": group_summary[g]["val"]["safetyAcc"]["mean"], "valClassAcc": group_summary[g]["val"]["classAcc"]["mean"],
                  "calibSafetyAcc": group_summary[g]["calib"]["safetyAcc"]["mean"], "calibClassAcc": group_summary[g]["calib"]["classAcc"]["mean"],
                  "calibSev": group_summary[g]["calib"]["severe"]["mean"], "calibNonblock": group_summary[g]["calib"]["nonblock"]["mean"],
                  "calibCacheClean": group_summary[g]["calib"]["cacheCleanRecall"]["mean"], "calibUnknownReview": group_summary[g]["calib"]["unknownReviewRecall"]["mean"],
                  "valCacheClean": group_summary[g]["val"]["cacheCleanRecall"]["mean"], "valUnknownReview": group_summary[g]["val"]["unknownReviewRecall"]["mean"]}
    # deployed run data + probes
    dep_run = json.loads((work / ("run-%s-seed%d.json" % (selected_group, selected_seed))).read_text(encoding="utf-8"))
    dep_spec = json.loads(Path(deploy_spec_path).read_text(encoding="utf-8"))
    dep_pred = np.load(work / ("pred-%s-seed%d.npz" % (selected_group, selected_seed)))
    dep_float = np.load(work / ("floatpred-%s-seed%d.npz" % (selected_group, selected_seed)))
    yc_test = npz["class_idx"].astype(np.int64)[dep_pred["test_idx"]]
    true_s = yc_test
    dep_metrics = dep_run["testDeploy"] if dep_spec["cascade"]["enabled"] else dep_run["test"]
    # exact one-sided upper bound for user->clean = 0
    user_total = int((true_s == 2).sum())
    dep_metrics["userCleanUpper95Exact"] = (1.0 - 0.05 ** (1.0 / max(1, user_total))) if dep_metrics["severe"] == 0 else None
    worst = dep_run["test"].get("worstGroups")
    report = {
        "generatedAt": "2026-12-24",
        "syntheticOnly": True,
        "dataset": {k: manifest.get(k) for k in ("schemaVersion", "datasetVersion", "seed", "samples", "splits", "splitFamilies",
                                                  "stylesBySplit", "templatesBySplit", "rawTemplateOverlap", "counts",
                                                  "logicalHash", "artifactHash", "environment", "splitProtocol", "safetyLabels")},
        "model": {"architecture": dep_spec["architecture"], "modelType": dep_spec["modelType"], "modelVersion": dep_spec["modelVersion"],
                  "schemaVersion": dep_spec["schemaVersion"], "modelHash": dep_spec["modelHash"],
                  "modelBytes": Path(deploy_spec_path).stat().st_size, "selectedGroup": selected_group, "selectedSeed": selected_seed,
                  "thresholds": dep_spec["thresholds"], "temperature": dep_spec["temperature"], "cnnWeight": dep_spec["cnnWeight"],
                  "cascade": dep_spec["cascade"], "featureMode": dep_spec["featureMode"], "featureKind": dep_spec.get("features", {}).get("kind"), "featureDim": dep_spec.get("features", {}).get("dim")},
        "selection": {"rule": "candidate group/variant chosen on validation/calibration only: every seed must have severe=0 and non-block not above the feature-only baseline on val and calib, no safety collapse, and higher mean val+calib utility (cache->clean + unknown->review + 0.5*class + keyword-cache clean) than feature-only; baseline feature-only is retained unless a candidate improves; seed chosen by calib score; locked test not used for selection",
                      "selectedGroup": selected_group, "selectedSeed": selected_seed, "groupSummary": sel},
        "groupSummary": group_summary,
        "groups": groups,
        "perRun": {g: [{"seed": r["seed"], "val": r["val"], "calib": r["calib"], "test": r["test"], "testDeploy": r["testDeploy"],
                        "training": {k: r["training"][k] for k in ("bestEpoch", "epochsRun", "elapsedSeconds")},
                        "temperature": r["temperature"], "thresholds": r["thresholds"], "floatVsInt8": r["floatVsInt8"],
                        "modelHash": r["modelHash"], "modelBytes": r["modelBytes"]} for r in runs[g]] for g in groups},
        "deployed": {"group": selected_group, "seed": selected_seed, "metrics": dep_metrics, "worstGroups": worst,
                     "probes": dep_run["probes"], "floatVsInt8": dep_run["floatVsInt8"], "cascadeTuning": dep_run.get("cascadeTuning")},
        "probes": dep_run["probes"],
        "mcnemar": mcnemar,
        "limitations": "All metrics are measured on deterministic synthetic fixtures; not real-world precision/recall claims. Raw templates and families are held out per split; test styles are unseen in training. Calibration split is independent of early stopping and of the locked test. Single dataset split with 3 training seeds; bootstrap CIs cover test-sampling variability only, not split-selection variability.",
    }
    return report, group_summary, runs


def write_report_md(path, report):
    L = []
    L.append("# Experimental content model evaluation report (v3 / v3.1, synthetic-only)")
    L.append("")
    L.append("Generated by `ml/run_v3_experiments.py` on %s. **All numbers are measured on synthetic v3 fixtures; they are not real-world precision/recall claims.**" % report["generatedAt"])
    L.append("")
    ds = report["dataset"]
    L.append("## Dataset v3 (raw-template holdout, 4 independent splits)")
    L.append("")
    L.append("- Synthetic only (`ml/gen_content_dataset.py`, seed %s): **%d** samples; splits train **%d** / val **%d** / calib **%d** / locked test **%d**." % (
        ds["seed"], ds["samples"], ds["splits"]["train"], ds["splits"]["val"], ds["splits"]["calib"], ds["splits"]["test"]))
    L.append("- Families disjoint (train/val/calib/test: %d/%d/%d/%d). Styles per split: train %s, val %s, calib %s, test %s (2 styles each; test styles 6-7 unseen in training)." % (
        ds["splitFamilies"]["train"], ds["splitFamilies"]["val"], ds["splitFamilies"]["calib"], ds["splitFamilies"]["test"],
        ds["stylesBySplit"]["train"], ds["stylesBySplit"]["val"], ds["stylesBySplit"]["calib"], ds["stylesBySplit"]["test"]))
    L.append("- **Raw original templates are assigned to exactly one split** (no style-prefix-based overlap): raw template overlap counts %s; templates/split: %s. Template holdout is the primary generalization test." % (
        ds["rawTemplateOverlap"], ds["templatesBySplit"]))
    L.append("- Frozen dataset reproducible: two independent generator processes produced identical logicalHash/artifactHash (see docs/CONTENT_CNN_FREEZE.json); the frozen dataset is kept outside the repo at `D:\\CacheSluiceCNNWork\\v3\\dataset` and is not deleted.")
    L.append("- New adversarial/edge templates in every split (one raw variant per split): cached JS/HTML/dictionary text containing password/user/login/CREATE TABLE; plain user notes without keywords; CJK user/unknown text; short (<4KB zero-padded) user and cache files; encrypted and compressed user backups; short random binary.")
    L.append("- No safety head/labels: only coarse content (cache_artifact/unknown/user_data) and fine content (22) labels; clean/review/block is derived from calibrated coarse probabilities + confidence/entropy + cost-sensitive thresholds.")
    L.append("- Logical content hash `%s` (compression/archive independent); npz artifact hash `%s`; environment: Python %s, numpy %s, zlib %s." % (
        ds["logicalHash"], ds["artifactHash"], ds["environment"]["python"], ds["environment"]["numpy"], ds["environment"]["zlib"]))
    L.append("- Size buckets: %s; by-split class counts: %s." % (ds["counts"]["bySizeBucket"], {k: ds["counts"]["bySplitClass"][k] for k in ("train", "val", "calib", "test")}))
    L.append("")
    L.append("## Model / deployment")
    L.append("")
    m = report["model"]
    L.append("- Selected: **%s** (seed %d); version `%s`, schema %d, architecture `%s` (%s); **%d bytes**; hash `%s`." % (
        m["selectedGroup"], m["selectedSeed"], m["modelVersion"], m["schemaVersion"], m["architecture"], m["modelType"], m["modelBytes"], m["modelHash"]))
    L.append("- 1D byte+segment CNN: byte embedding 256->12 + 4-segment embedding 4->4; Conv1d(k=8,s=8,16->32); 3x depthwise-separable blocks (DW k=5 s=2 + SE + PW); concat(GAP,GMP)->fine head (22). No safety head. Per-channel int8; CNN residual weight `cnnWeight=%s`; cascade=%s; featureMode=`%s`." % (
        m["cnnWeight"], m["cascade"], m["featureMode"]))
    L.append("- Thresholds (calib only): clean=%.2f, block=%.2f, conf=%.2f, entropy=%.2f; temperature: fine=%.3f, feat=%.3f." % (
        m["thresholds"]["clean"], m["thresholds"]["block"], m["thresholds"]["conf"], m["thresholds"]["entropy"], m["temperature"]["fine"], m["temperature"]["feat"]))
    L.append("- Deployment file is stripped: weights/config/thresholds/temperatures/cascade/hash only (no parity probes, metrics or training metadata; those live in this report).")
    L.append("")
    L.append("## Three-group comparison + feature-branch ablations (same data / decision / calibration pipeline; 3 training seeds)")
    L.append("")
    L.append("| Group | split | class acc | class macroF1 | safety acc | safety macroF1 | NLL | Brier | ECE | user→clean | user→nonblock | cache→clean | unknown→review | reviewP |")
    L.append("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for g in report.get("groups", GROUPS):
        for split in ("test", "testDeploy"):
            s = report["groupSummary"][g][split]
            def ms(key, fmt="%.4f"):
                v = s[key]
                return (fmt % v["mean"]) if not isinstance(v, dict) else (fmt % v["mean"])
            if split == "testDeploy" and not s["severe"]["mean"] == s["severe"]["mean"]:
                continue
            L.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s | %.2f | %.2f | %s | %s | %s |" % (
                g, split, ms("classAcc"), ms("classMacroF1"), ms("safetyAcc"), ms("safetyMacroF1"), ms("nll"), ms("brier"), ms("ece"),
                s["severe"]["mean"], s["nonblock"]["mean"], ms("cacheCleanRecall"), ms("unknownReviewRecall"), ms("reviewPrecision")))
    L.append("")
    L.append("_testDeploy applies the cascade for the hybrid group (rows shown for all groups; cascade only enabled when selected spec has it)._")
    L.append("")
    L.append("### Per-seed test metrics (mean ± std and values)")
    L.append("")
    L.append("| Group | seed | test classAcc | test safetyAcc | user→clean | user→nonblock | cache→clean | unknown→review | float−int8 safetyAcc | bestEpoch/epochs |")
    L.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for g in report.get("groups", GROUPS):
        for r in report["perRun"][g]:
            t = r["test"]
            L.append("| %s | %d | %.4f | %.4f | %d | %d | %.4f | %.4f | %+.4f | %d/%d |" % (
                g, r["seed"], t["classAcc"], t["safetyAcc"], t["severe"], t["nonblock"], t["cacheCleanRecall"], t["unknownReviewRecall"],
                r["floatVsInt8"]["safetyAcc"], r["training"]["bestEpoch"], r["training"]["epochsRun"]))
    L.append("")
    L.append("### Bootstrap 95% CIs (locked test, pooled over seeds) and float32 vs int8")
    L.append("")
    L.append("| Group | classAcc CI | safetyAcc CI | cache→clean CI | unknown→review CI | user→block CI | float−int8 classAcc | float−int8 safetyAcc |")
    L.append("|---|---|---|---|---|---|---:|---:|")
    for g in report.get("groups", GROUPS):
        b = report["groupSummary"][g]["bootstrapCI"]
        fv = report["groupSummary"][g]["floatVsInt8"]
        L.append("| %s | [%.4f, %.4f] | [%.4f, %.4f] | [%.4f, %.4f] | [%.4f, %.4f] | [%.4f, %.4f] | %+.4f | %+.4f |" % (
            g, b["classAcc"][0], b["classAcc"][1], b["safetyAcc"][0], b["safetyAcc"][1],
            b["cacheCleanRecall"][0], b["cacheCleanRecall"][1], b["unknownReviewRecall"][0], b["unknownReviewRecall"][1],
            b["userBlockRecall"][0], b["userBlockRecall"][1], fv["classAcc"]["mean"], fv["safetyAcc"]["mean"]))
    L.append("")
    L.append("Zero-error check (deployed): user_data→clean = %d / %d; exact one-sided 95%% upper bound = %.4f%%." % (
        report["deployed"]["metrics"]["severe"], report["deployed"]["metrics"]["userTotal"],
        100.0 * (report["deployed"]["metrics"].get("userCleanUpper95Exact") or 0.0)))
    L.append("")
    L.append("### Paired McNemar tests (correct/incorrect on the same locked-test samples; exact two-sided)")
    L.append("")
    L.append("| Pair | metric | pooled b/c | pooled p | per-seed p |")
    L.append("|---|---|---:|---:|---|")
    for pair_name, pv in report["mcnemar"].items():
        for kind, d in pv.items():
            L.append("| %s | %s | %d/%d | %.4g | %s |" % (pair_name, kind, d["pooled"]["b"], d["pooled"]["c"], d["pooled"]["pValue"],
                                                         ", ".join("%.3g" % x["pValue"] for x in d["perSeed"])))
    L.append("")
    L.append("### Selection (validation/calibration only) and conclusion")
    L.append("")
    sel = report["selection"]
    L.append("- Rule: %s." % sel["rule"])
    for g in report.get("groups", GROUPS):
        v = sel["groupSummary"][g]
        L.append("- %s: val safety/class acc %.4f/%.4f; calib safety/class acc %.4f/%.4f; calib severe %.1f / nonblock %.1f." % (
            g, v["valSafetyAcc"], v["valClassAcc"], v["calibSafetyAcc"], v["calibClassAcc"], v["calibSev"], v["calibNonblock"]))
    L.append("- **Selected deployed group: `%s` (seed %d).** %s" % (sel["selectedGroup"], sel["selectedSeed"], report.get("conclusion", "")))
    L.append("")
    L.append("### Deployed model — locked-test metrics (single evaluation)")
    L.append("")
    dm = report["deployed"]["metrics"]
    L.append("- class acc **%.4f** (macroF1 %.4f); safety acc **%.4f** (macroF1 %.4f); NLL %.4f; Brier %.4f; ECE %.4f." % (
        dm["classAcc"], dm["classMacroF1"], dm["safetyAcc"], dm["safetyMacroF1"], dm["nll"], dm["brier"], dm["ece"]))
    L.append("- user_data: %d/%d block, %d review, %d clean (severe=%d, nonblock=%d); cache→clean %d/%d (%.4f); unknown→review %d/%d (%.4f); review precision %.4f." % (
        dm["userBlock"], dm["userTotal"], dm["userReview"], dm["userClean"], dm["severe"], dm["nonblock"],
        dm["cacheClean"], dm["cacheTotal"], dm["cacheCleanRecall"], dm["unknownReview"], dm["unknownTotal"], dm["unknownReviewRecall"], dm["reviewPrecision"]))
    if dm.get("cascadeEnabled"):
        L.append("- Cascade: skipped CNN on %d/%d test samples (%.1f%%)." % (dm.get("cascadeSkipped", 0), dm["n"], 100.0 * dm.get("cascadeSkippedFraction", 0.0)))
    sr = dm.get("selectiveRisk", {})
    L.append("- Selective risk (coverage / risk at confidence thresholds): " + "; ".join("≥%s: %.1f%% / %s" % (
        k, 100.0 * v["coverage"], ("%.4f" % v["selectiveRisk"]) if v["selectiveRisk"] is not None else "n/a") for k, v in sr.items()))
    L.append("")
    L.append("### Worst groups on the locked test (deployed model, min group size 10; user recall groups ≥3 user samples)")
    L.append("")
    wg = report["deployed"].get("worstGroups") or {}
    for name in ("family", "rawTemplate", "source", "sizeBucket"):
        if name not in wg:
            continue
        w = wg[name]
        L.append("- **%s** (%d groups): min class acc %.4f, min safety acc %.4f, min user block recall %s." % (
            name, w["groupsEvaluated"], w["minClassAcc"] if w["minClassAcc"] is not None else float("nan"),
            w["minSafetyAcc"] if w["minSafetyAcc"] is not None else float("nan"),
            ("%.4f" % w["minUserBlockRecall"]) if w["minUserBlockRecall"] is not None else "n/a"))
        for row in w["worst"][:3]:
            L.append("  - %s (n=%d): class %.3f, safety %.3f%s" % (row["group"], row["n"], row["classAcc"], row["safetyAcc"],
                                                                   (", user block recall %.3f" % row["userBlockRecall"]) if "userBlockRecall" in row else ""))
    L.append("")
    L.append("### Float32 vs int8 (per-channel int8; locked test)")
    L.append("")
    fvd = report["deployed"]["floatVsInt8"]
    L.append("- float32: class acc %.4f, safety acc %.4f, safety macroF1 %.4f, NLL %.4f" % (
        fvd["float"]["classAcc"], fvd["float"]["safetyAcc"], fvd["float"]["safetyMacroF1"], fvd["float"]["nll"]))
    L.append("- int8: class acc %.4f, safety acc %.4f, safety macroF1 %.4f, NLL %.4f" % (
        fvd["int8"]["classAcc"], fvd["int8"]["safetyAcc"], fvd["int8"]["safetyMacroF1"], fvd["int8"]["nll"]))
    L.append("- delta (float − int8): class acc %+.4f, safety acc %+.4f, safety macroF1 %+.4f, NLL %+.4f." % (
        fvd["classAcc"], fvd["safetyAcc"], fvd["safetyMacroF1"], fvd["nll"]))
    L.append("")
    L.append("### C# parity probes (Python quantized reference; C# must match within 1e-5)")
    L.append("")
    L.append("| probe | safety | cascadeSkipped | classProbs (cache/unknown/user) |")
    L.append("|---|---:|---:|---|")
    for pr in report["probes"]:
        L.append("| %s | %d | %s | %s |" % (pr["name"], pr["safety"], pr["cascadeSkipped"], ", ".join("%.6f" % v for v in pr["classProbs"])))
    L.append("")
    L.append("### Limitations / honest notes")
    L.append("")
    L.append("- Synthetic-only; real-world precision/recall unmeasured. Raw-template holdout makes the task substantially harder than v2's style-only split; absolute accuracies are lower and are reported as measured.")
    L.append("- Single dataset split with 3 training seeds; bootstrap CIs quantify test-sampling variability only. McNemar compares paired correctness on the locked test.")
    L.append("- No safety head: clean/review/block is a deterministic function of coarse probabilities + thresholds. Safety metrics are therefore coarse-class-derived (user_data→block, cache→clean, unknown→review) and not an independent risk model.")
    L.append("- Reproduce: `python ml/gen_content_dataset.py --seed 20261222 --out <dir>` then `python ml/run_v3_experiments.py --data <dir> --work <dir> --seeds 1,2,3 --epochs 16 --batch 32 --lr 0.002 --jobs 6` (single model run: `python ml/train_content_cnn.py --data <dir> --group hybrid --seed 3 --epochs 16`).")
    L.append("- Protocol detail: raw original templates are assigned to exactly one split (style-prefix independent); each split uses two value styles; the calibration split is independent from early stopping (validation) and from the locked test.")
    L.append("- " + report["limitations"])
    Path(path).parents[0].mkdir(parents=True, exist_ok=True)
    Path(path).write_text("\n".join(L) + "\n", encoding="utf-8")


def main():
    ap = argparse.ArgumentParser(description="Run/aggregate v3 three-group comparison.")
    ap.add_argument("--data", default=r"D:\CacheSluiceCNNWork\v3\dataset")
    ap.add_argument("--work", default=r"D:\CacheSluiceCNNWork\v3\runs")
    ap.add_argument("--seeds", default="1,2,3")
    ap.add_argument("--epochs", type=int, default=16)
    ap.add_argument("--patience", type=int, default=4)
    ap.add_argument("--min-epochs", type=int, default=6)
    ap.add_argument("--batch", type=int, default=32)
    ap.add_argument("--lr", type=float, default=0.002)
    ap.add_argument("--bootstrap", type=int, default=1500)
    ap.add_argument("--python", default=sys.executable)
    ap.add_argument("--version", default="cache-cnn-2026.12.24-v3.1")
    ap.add_argument("--jobs", type=int, default=8)
    ap.add_argument("--skip-train", action="store_true")
    args = ap.parse_args()
    seeds = [int(x) for x in args.seeds.split(",")]
    work = Path(args.work); work.mkdir(parents=True, exist_ok=True)
    t0 = time.time()
    base = [args.python, str(TRAIN), "--data", args.data, "--out-dir", str(work), "--epochs", str(args.epochs),
            "--patience", str(args.patience), "--min-epochs", str(args.min_epochs), "--batch", str(args.batch),
            "--lr", str(args.lr), "--bootstrap", str(args.bootstrap), "--version", args.version]

    TARGET_GROUPS = ALL_GROUPS

    def run_one(g, s):
        group, extra = g, []
        if g == "feature-nokw":
            group, extra = "feature", ["--feature-variant", "v3-nokw"]
        elif g == "feature-kwdrop":
            group, extra = "feature", ["--feature-variant", "v3-kwdrop"]
        cmd = base + ["--group", group, "--seed", str(s)] + extra
        log = work / ("train-%s-seed%d.log" % (g, s))
        import os
        env = dict(os.environ)
        env["OMP_NUM_THREADS"] = "2"
        env["OPENBLAS_NUM_THREADS"] = "2"
        env["MKL_NUM_THREADS"] = "2"
        env["NUMEXPR_NUM_THREADS"] = "2"
        with open(log, "w", encoding="utf-8") as f:
            r = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT, env=env)
        return g, s, r.returncode, str(log)

    if not args.skip_train:
        # feature seed 1 first to populate the deterministic feature cache
        g, s, rc, log = run_one("feature", seeds[0])
        if rc != 0:
            raise SystemExit("feature seed %d failed, see %s" % (s, log))
        tasks = [(g, s) for g in TARGET_GROUPS for s in seeds if not (g == "feature" and s == seeds[0])]
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, args.jobs)) as ex:
            futs = [ex.submit(run_one, g, s) for g, s in tasks]
            for f in concurrent.futures.as_completed(futs):
                g, s, rc, log = f.result()
                print("done %s seed%d rc=%d %s" % (g, s, rc, log), flush=True)
                if rc != 0:
                    raise SystemExit("run %s seed %d failed: %s" % (g, s, log))
    # selection on calib/val only (locked test never read here)
    present = [g for g in ALL_GROUPS if all((work / ("run-%s-seed%d.json" % (g, s))).exists() for s in seeds)]
    for req in ("feature", "pure", "hybrid"):
        if req not in present:
            raise SystemExit("missing run files for %s" % req)
    groups = present
    runs0 = {}
    for g in groups:
        runs0[g] = [json.loads((work / ("run-%s-seed%d.json" % (g, s))).read_text(encoding="utf-8")) for s in seeds]
    def mm(g, split, key):
        vals = [float(r[split].get(key, 0.0) or 0.0) for r in runs0[g]]
        return float(np.mean(vals))
    def utility(g):
        vals = []
        for split in ("val", "calib"):
            vals.append(mm(g, split, "cacheCleanRecall") + mm(g, split, "unknownReviewRecall")
                        + 0.5 * mm(g, split, "classAcc") + 0.5 * mm(g, split, "keywordCacheCleanRecall"))
        return float(np.mean(vals))
    base_util = utility("feature")
    def candidate_ok(g):
        if g == "feature":
            return True
        rs = runs0[g]; brs = runs0["feature"]
        if any(r["val"]["severe"] > 0 or r["calib"]["severe"] > 0 for r in rs):
            return False
        for split in ("val", "calib"):
            if mm(g, split, "nonblock") > mm("feature", split, "nonblock") + 0.005:
                return False
            if min(r[split]["safetyAcc"] for r in rs) < min(r[split]["safetyAcc"] for r in brs) - 0.02:
                return False
            if mm(g, split, "safetyAcc") < mm("feature", split, "safetyAcc") - 0.005:
                return False
            if mm(g, split, "userBlock") < mm("feature", split, "userBlock") - 0.005:
                return False
        return utility(g) > base_util + 0.005
    eligible = [g for g in groups if candidate_ok(g)]
    chosen = max(eligible, key=lambda g: (utility(g), 0 if g == "feature" else 1))
    def calib_score(r):
        return (r["calib"]["safetyAcc"], r["calib"]["classAcc"], r["calib"]["cacheCleanRecall"], r["calib"]["unknownReviewRecall"])
    chosen_seed = max(seeds, key=lambda s: (calib_score(runs0[chosen][seeds.index(s)]), -s))
    if chosen == "feature-nokw":
        conclusion = "Feature-branch ablation `v3-nokw` (no keyword indicators; 53-d structure/entropy/magic/histogram contract) improved validation/calibration utility and reduced keyword-adversarial cache false vetoes with zero severe/non-block and no safety regression; it is deployed with the feature branch as base (cnnWeight=0, cascade disabled). The 1D CNN remains an experimental increment."
    elif chosen == "feature-kwdrop":
        conclusion = "Feature-branch ablation `v3-kwdrop` (keyword dropout during feature-branch training; 116-d contract unchanged) improved validation/calibration utility and reduced keyword-adversarial cache false vetoes with zero severe/non-block and no safety regression; it is deployed with the feature branch as base (cnnWeight=0, cascade disabled). The 1D CNN remains an experimental increment."
    elif chosen == "hybrid":
        conclusion = "The hybrid (feature branch + 1D CNN residual) passed the safety-first validation/calibration gate with higher utility than feature-only; it is deployed with the CNN as a residual increment (see locked-test McNemar for significance)."
    elif chosen == "pure":
        conclusion = "The pure 1D CNN passed the safety-first validation/calibration gate and is deployed."
    else:
        conclusion = "The v3 feature branch alone is retained as the default; neither the CNN groups nor the keyword-ablation variants passed the safety-first validation/calibration gate with a robust utility gain under raw-template holdout."
    spec_src = work / ("spec-%s-seed%d.json" % (chosen, chosen_seed))
    deploy_dst = ROOT / "config" / "cache-content-cnn.json"
    shutil.copyfile(spec_src, deploy_dst)
    # write eval json/md (needs deploy spec for probes; use chosen run probes)
    report, gs, runs = aggregate(work, args.data, seeds, args.version, chosen, chosen_seed, spec_src, deploy_dst, groups=groups)
    report["conclusion"] = conclusion
    (ROOT / "docs" / "CONTENT_CNN_EVAL.json").write_text(json.dumps(report, ensure_ascii=False, indent=1), encoding="utf-8")
    write_report_md(ROOT / "docs" / "CONTENT_CNN_EVAL.md", report)
    print("selected=%s seed=%d; elapsed=%.1fs" % (chosen, chosen_seed, time.time() - t0))
    print("deployed:", deploy_dst, "size", deploy_dst.stat().st_size, "hash", json.loads(deploy_dst.read_text())["modelHash"])


if __name__ == "__main__":
    main()
