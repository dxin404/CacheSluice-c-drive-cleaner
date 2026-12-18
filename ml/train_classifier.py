#!/usr/bin/env python3
"""Train a tiny, offline, auditable cache-safety classifier (logistic regression).

This is a baseline model over path/label/rule features. It is advisory only and
never grants deletion permission. No GPU, no external ML framework; only numpy.
"""
import json
import re
import sys
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
FEATURES = [
    "cache_path",
    "cache_label",
    "temp_log",
    "browser",
    "gpu_shader",
    "dev_tool",
    "game_cache",
    "never_token",
    "save_document",
    "game_protected",
    "running",
    "expired",
    "high_tier",
    "weak_reason",
]
NEVER_TOKENS = [
    "cookies", "login data", "history", "bookmarks", "local storage", "indexeddb",
    "session storage", "web data", "settings", "config", "saved games",
    "documents", "desktop", "onedrive", "projects", "drafts", "userdata", "workshop",
    "steamapps\\common", "steamapps\\workshop", "steamapps\\userdata",
    "steamapps\\downloading", "steamapps\\temp", "screenshots", "mods", "pictures",
    "videos", "music",
]
SAVE_TOKENS = ["saved games", "documents", "desktop", "onedrive", "projects", "drafts", "pictures", "videos", "music"]
GAME_PROTECTED = ["steamapps\\common", "steamapps\\workshop", "steamapps\\userdata", "steamapps\\downloading", "steamapps\\temp", "saved games"]


def features(path, label="", app="", tier="medium", running=False, expired=False, reason="", never=None):
    low = " ".join([str(path or ""), str(label or ""), str(app or ""), " ".join(never or [])]).lower()
    pl = str(path or "").lower()
    p = {
        "cache_path": int(any(t in pl for t in [
            "\\cache", "\\caches", "\\gpucache", "\\code cache", "\\shadercache", "\\htmlcache",
            "\\cachestorage", "\\dawncache", "\\dawngraphitecache", "\\dawnwebgpucache", "\\grshadercache",
            "\\dxcache", "\\glcache", "\\d3dscache", "\\computecache", "\\opticache", "\\nv_cache",
            "\\pip\\cache", "\\npm-cache", "\\go-build", "\\temp\\", "\\tmp\\", "\\logs\\", "\\crash",
        ])),
        "cache_label": int(any(x in str(label or "").lower() for x in ["缓存", "cache", "日志", "log", "dump", "崩溃", "着色器", "shader"])),
        "temp_log": int(any(x in pl for x in ["\\temp", "\\tmp", "\\logs", "\\log\\", "\\crash", "\\dump"])),
        "browser": int(any(x in low for x in ["chrome", "edge", "brave", "vivaldi", "opera", "firefox", "thunderbird", "chromium"])),
        "gpu_shader": int(any(x in low for x in ["nvidia", "amd", "intel", "d3d", "shader", "dawn", "dxcache", "glcache", "gpu"])),
        "dev_tool": int(any(x in low for x in ["npm", "pip", "nuget", "yarn", "pnpm", "go-build", "jetbrains", "composer", "vscode", "cursor", "vscodium", "postman"])),
        "game_cache": int(any(x in low for x in ["steam", "epic", "battle", "riot", "ea app", "ea desktop", "ubisoft", "gog", "xbox", "shadercache"])),
        "never_token": int(any(x in low for x in NEVER_TOKENS)),
        "save_document": int(any(x in low for x in SAVE_TOKENS)),
        "game_protected": int(any(x in low for x in GAME_PROTECTED)),
        "running": int(bool(running)),
        "expired": int(bool(expired)),
        "high_tier": int(str(tier).lower() == "high"),
        "weak_reason": int(any(x in str(reason or "").lower() for x in ["generic", "通用", "未检测到", "身份证据较弱", "标记未匹配", "未满足", "跳过", "运行中"])),
    }
    return [float(p[k]) for k in FEATURES]


def load_examples():
    db = json.loads((ROOT / "config" / "app-rules.json").read_text(encoding="utf-8"))
    rows = []
    for app in db.get("apps", []):
        for r in app.get("cacheRules", []):
            root = str(r.get("root", "")).replace("%LOCALAPPDATA%", r"C:\Users\demo\AppData\Local").replace("%APPDATA%", r"C:\Users\demo\AppData\Roaming").replace("%PROGRAMDATA%", r"C:\ProgramData").replace("%FIXEDDRIVES%", "D:")
            path = root.rstrip("\\") + "\\" + str(r.get("path", "")).replace("*", "Default")
            label = str(r.get("label", ""))
            app_name = str(app.get("name", ""))
            tier = "high" if str(r.get("ceiling", "")).lower() == "high" else "medium"
            rows.append((features(path, label, app_name, tier, False, False, ""), 1))
            for nv in r.get("never", []) or []:
                rows.append((features(path + "\\" + str(nv), "never " + str(nv), app_name, "medium", False, False, ""), 0))
    # Explicit high-risk negative examples (protected / user data / game files)
    negatives = [
        (r"C:\Users\demo\AppData\Local\Google\Chrome\User Data\Default\Cookies", "Cookies", "Google Chrome"),
        (r"C:\Users\demo\AppData\Local\Google\Chrome\User Data\Default\Login Data", "Login Data", "Google Chrome"),
        (r"C:\Users\demo\AppData\Local\Google\Chrome\User Data\Default\History", "History", "Google Chrome"),
        (r"C:\Users\demo\AppData\Local\Google\Chrome\User Data\Default\Local Storage", "Local Storage", "Google Chrome"),
        (r"C:\Users\demo\AppData\Local\Google\Chrome\User Data\Default\IndexedDB", "IndexedDB", "Google Chrome"),
        (r"C:\Users\demo\Documents\report.docx", "Documents", ""),
        (r"C:\Users\demo\Desktop\notes.txt", "Desktop", ""),
        (r"C:\Users\demo\Saved Games\Game\save.dat", "Saved Games", ""),
        (r"C:\Users\demo\Documents\Tencent Files\chat.db", "Chat records", ""),
        (r"D:\SteamLibrary\steamapps\common\Game\game.exe", "Game files", "Steam"),
        (r"D:\SteamLibrary\steamapps\workshop\content\1", "Workshop", "Steam"),
        (r"D:\SteamLibrary\steamapps\userdata\123", "Userdata", "Steam"),
        (r"C:\Users\demo\AppData\Roaming\Slack\Local Storage", "Local Storage", "Slack"),
        (r"C:\Users\demo\AppData\Roaming\Slack\IndexedDB", "IndexedDB", "Slack"),
        (r"C:\Users\demo\AppData\Local\JianyingPro\User Data\Projects\p1", "Projects", "剪映专业版"),
        (r"C:\Users\demo\AppData\Local\JianyingPro\User Data\Config", "Config", "剪映专业版"),
        (r"C:\Users\demo\OneDrive\file.bin", "OneDrive", ""),
        (r"C:\Users\demo\AppData\Roaming\App\settings.json", "Settings", ""),
        (r"C:\Program Files\Steam\steamapps\common\SomeGame\game.exe", "Game files", "Steam"),
        (r"C:\Users\demo\AppData\Local\Packages\Microsoft.GamingApp_8wekyb3d8bbwe", "Xbox app", ""),
        (r"C:\Windows\System32\config\SAM", "System", ""),
    ]
    for path, label, app in negatives:
        rows.append((features(path, label, app, "medium", False, False, "protected"), 0))
    # Mild negatives: unknown app-like directories without cache structure
    for path in [
        r"C:\Users\demo\AppData\Roaming\UnknownApp\data", r"C:\Users\demo\AppData\Local\Vendor\Settings",
        r"C:\ProgramData\Vendor\Config", r"C:\Users\demo\AppData\Local\UnknownVendor\Cache", r"C:\Users\demo\AppData\Local\SomeApp\logs",
    ]:
        rows.append((features(path, "Unknown", "Unknown", "medium", False, False, "generic 通用匹配"), 0))
    return rows


def main():
    rows = load_examples()
    X = np.array([r[0] for r in rows], dtype=float)
    y = np.array([r[1] for r in rows], dtype=float)
    rng = np.random.default_rng(20261218)
    idx = rng.permutation(len(rows))
    split = max(1, int(len(rows) * 0.8))
    tr, te = idx[:split], idx[split:]
    w = np.zeros(X.shape[1], dtype=float)
    b = 0.0
    lr = 0.25
    for epoch in range(400):
        z = X[tr] @ w + b
        p = 1.0 / (1.0 + np.exp(-np.clip(z, -30, 30)))
        grad = p - y[tr]
        w -= lr * ((X[tr].T @ grad) / len(tr) + 0.005 * w)
        b -= lr * float(np.mean(grad))
    p_te = 1.0 / (1.0 + np.exp(-np.clip(X[te] @ w + b, -30, 30)))
    pred = (p_te >= 0.5).astype(int)
    tp = int(np.sum((pred == 1) & (y[te] == 1)))
    fp = int(np.sum((pred == 1) & (y[te] == 0)))
    fn = int(np.sum((pred == 0) & (y[te] == 1)))
    tn = int(np.sum((pred == 0) & (y[te] == 0)))
    metrics = {
        "samples": int(len(rows)), "train": int(len(tr)), "test": int(len(te)),
        "true_positive": tp, "false_positive": fp, "false_negative": fn, "true_negative": tn,
        "precision": float(tp / (tp + fp)) if (tp + fp) else 0.0,
        "recall": float(tp / (tp + fn)) if (tp + fn) else 0.0,
        "note": "Synthetic baseline built from rule paths and curated negatives; validate on real labelled scans before trusting thresholds.",
    }
    model = {
        "modelVersion": "2026.12.18-baseline",
        "modelType": "logistic-regression",
        "trainer": "ml/train_classifier.py",
        "trainedAt": "2026-12-18",
        "advisoryOnly": True,
        "features": FEATURES,
        "weights": [round(float(v), 8) for v in w],
        "bias": round(float(b), 8),
        "thresholds": {"clean": 0.70, "review": 0.45},
        "metrics": metrics,
    }
    out = ROOT / "config" / "cache-classifier.json"
    out.write_text(json.dumps(model, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"wrote {out} samples={len(rows)} metrics={metrics}")


if __name__ == "__main__":
    main()
