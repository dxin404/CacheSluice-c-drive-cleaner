# Experimental features (Beta): dynamic NTFS compression + KB content CNN

Status: **experimental (Beta)**, added 2026-12-22 on branch `feature/ai-compress`. Both
features are **off by default**, require an explicit opt-in confirmation in the GUI
(and a second action confirmation for compression/decompression), and must not be
treated as default safety features. All work is local and in-process; no network,
no telemetry, no external processes, no elevation.

## 1. Dynamic compression — NTFS transparent compression (Beta)

### What it does

- Uses the native NTFS compression attribute (`FSCTL_SET_COMPRESSION` via
  `DeviceIoControl`) through the in-process helper `build/NtfsCompression.cs`
  (`CacheSluice.NtfsCompression`). Cache files are **not** replaced by a custom
  archive; applications keep reading/writing the same paths transparently.
- `Query` reports attributes/compressed state/logical size/actual on-disk bytes
  (`GetCompressedFileSizeW`); `SetCompression` sets or clears the attribute and
  returns explicit status/error codes.
- "解压" = removing the compression attribute. No external `compact.exe` or
  other process is started (the zero-subprocess product rule is preserved).

### Engine (`lib/Compression.ps1`)

- `Invoke-CacheSluiceCompress` only accepts **currently scanned cache candidates
  explicitly selected by the user** (selection keys, same model as delete). The
  selection JSON may carry `{"keys":[...],"enableContent":true|false}` (written
  by the GUI) and the engine also accepts `-EnableContentAnalysis`; the rescan
  uses that same setting. Content-analysis keys embed that state in the key
  hash, so a stale content-analysis key presented without `enableContent` /
  `-EnableContentAnalysis` proof is rejected as `skipped-not-found` instead of
  being silently processed without the veto. A vetoed candidate returns
  `skipped-content-veto` on both delete and compress, including when content
  changed after the scan (re-evaluated on the destructive rescan).
- Hard guards before any file is touched: candidate must be currently
  `Deletable` (so running apps and content-vetoed items are refused),
  `Test-CacheSluicePathAllowed` (PathGuard, protected paths, reparse points),
  and a **fresh per-item process check** right before applying (apps started
  after the scan are skipped as `skipped-running`); local fixed **NTFS** volume
  check.
- Per candidate, files are walked without following junctions/reparse points and
  bounded (`MaxFilesPerItem`, default 20000). Always skipped: rule `never`
  patterns (basename, relative path, or any path segment), the shared global
  user-data names from `lib/PathGuard.ps1` (the same list used by deletion:
  `Cookies`, `Login Data`, `Login Data For Account`, `History`, `Bookmarks`,
  `Web Data`, `Local State`, `Preferences`, `Local Storage`, `IndexedDB`,
  `Session Storage`, `Saved Games`, `*.sav`, `*.docx`, `*.xlsx`, `*.pptx`,
  `*.pdf`, `*.txt`, `*.kdbx`, `*.pst`, `*.ost`; the candidate root's own name
  segment is checked too), protected paths, EFS-encrypted files, sparse files,
  zero-length files, files already compressed, and read-only/failed opens.
- Only individual files are compressed (the directory compression flag is not
  set, so newly created never files are not silently compressed).
- Measured gain is `GetCompressedFileSize` before minus after. A file with no
  measured gain is decompressed immediately; if the candidate's total measured
  gain is **≤ `MinGainBytes` (default 4096)** the whole candidate is rolled back
  and reported `rolled-back`.
- Locked files fail with `ERROR_SHARING_VIOLATION` (32), are counted as errors in
  item/notes, and are left uncompressed; other files continue.
- Default is a **dry run** (preview `planned`, no attribute change, no journal);
  only `-Apply` (used by the GUI after the second confirmation) touches files.
- Operation journal (JSONL, one entry per changed file with path, candidate root,
  app, before/after bytes, action/status) is appended by default to
  `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl` (overridable with
  `-JournalFile`). `Invoke-CacheSluiceCompressionUndo` re-validates recorded
  paths (exists, within recorded candidate dir, not protected, no reparse,
  NTFS/fixed) and decompresses them (dry run unless `-Apply`); it appends
  `undo` audit entries. The GUI also exposes **解压所选** for the current
  selection.
- Result object: `Ok, Applied, Operation, Selected, Items[], Notes[],
  JournalFile, Volume, CompressedFiles, DecompressedFiles, RolledBackFiles,
  SkippedFiles, Errors, TotalSavedBytes, TotalReleasedBytes`. Each item carries
  `Key, Path, AppName, Tier, Status, Message, CompressedFiles, DecompressedFiles,
  RolledBackFiles, SkippedFiles, Errors, SavedBytes, ReleasedBytes`.

### GUI placement and risk notice (default OFF)

The right-hand column now has a card titled **“实验性功能（Beta）”** (amber
title) with the subtitle “动态压缩（NTFS 透明压缩） / 内容识别” and an amber risk
line: “默认关闭。可能影响兼容性/性能/数据；需二次确认，可解压回退。” The card is
visible in full at the default 1120×720 window (verified by screenshot of the
built exe at 1120×720; the existing right-column layout/1000×700 minimum is
unchanged).

- Two custom round checkboxes, both unchecked on every launch:
  - `启用实验性动态压缩（Beta）` — checking opens a warning confirmation dialog
    (`MessageBoxButtons.YesNo`, default **No**). Only after “是” do the
    `压缩所选` / `解压所选` buttons become enabled.
  - `启用实验性内容识别（Beta）` — same opt-in confirmation, then a read-only
    rescan; results are marked Beta.
- Clicking `压缩所选` or `解压所选` requires a **second** warning/confirmation
  dialog (default **No**) that lists the selected item count/size and risks.
- After execution the card shows a one-line summary (ellipsized; full details go
  to **清理日志** and the journal), e.g. “已压缩 N 个文件，节省 X（Beta）” /
  “收益不足，已回滚 N 个文件（Beta）” / “已解压 N 个文件，恢复 X（Beta）”.
- Default status text: “实验性功能默认关闭（Beta）”; after a content-enabled scan:
  “内容识别（Beta）：分析 N 项，否决 M 项”.
- The **设置** page has an “实验性功能（Beta，默认关闭）” block describing risks,
  protections, rollback/journal and limits. Row tooltips for content evidence
  are prefixed “实验性内容识别（Beta，仅供建议/误判风险）”; content-vetoed rows
  show “· 实验性内容否决(Beta)”, are downgraded to 中置信 and their checkbox is
  disabled.

### Limitations / not covered

- NTFS compression is only meaningful on local fixed NTFS volumes. Non-NTFS or
  non-fixed volumes are rejected (testable via the existing test-harness env
  overrides `CACHESLUICE_TEST_VOLUME_FS` / `CACHESLUICE_TEST_DRIVE_TYPE`, honored
  only when `CACHESLUICE_TEST_HARNESS=1`; test hooks are not a security boundary).
- NTFS compression may add CPU overhead for some apps or interact with
  backup/sync/antivirus tools; it is offered as an experimental, user-confirmed
  space-saving option only. It is not a substitute for cleanup.
- EFS-encrypted files are skipped in code but the EFS branch is not exercised by
  the automated tests (creating an EFS file requires a certificate). Sparse,
  locked, already-compressed, empty, junction and never/protected cases are
  covered by `tests/Run-CompressionTests.ps1`.
- Compressing a directory does not change its compression flag; new files
  written later stay uncompressed until the user compresses again.

## 2. KB-level content CNN — content evidence for deletion safety (Beta)

### Data and training (synthetic, offline)

- `ml/gen_content_dataset.py` deterministically generates synthetic samples from
  the reviewed rule catalogue (`config/app-rules.json`: 49 families / 165
  cache rules): Chromium/Electron cache index/data/simple-cache, V8 code cache,
  GPU/shader blobs (DXBC/GL/vendor), LevelDB, cache SQLite, cache logs, crash
  dumps, package caches (wheel/gzip/npm index/NuGet/Go archive), plus hard
  negatives (Cookies/Login Data/History/Web Data/Bookmarks/Preferences/Local
  Storage SQLite/LevelDB, chat DB/text, game saves, configs, DOCX/XLSX/PPTX/PDF/
  PNG/JPG, source code, notes, passwords, email, disguised user data) and unknown
  noise. Seed 20261222; 2,190 samples (train 1,607 / test 583) split **by app
  family** (every 4th of 49 families held out: 13 families, including unseen
  families). Dataset/schema is written outside the repo (`D:\CacheSluiceDataset`
  by default); the repo commits scripts, `ml/content-dataset-schema.json`, the
  final model and the evaluation report.
- Input sampling (identical in Python and C#): at most **4 KB per file** — files
  ≤ 4 KB are read whole and zero-padded; larger files contribute four 1 KB
  blocks at offsets `0`, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`.
  Zero padding is reserved for tiny/truncated unknown files (user/cache
  fixtures are naturally ≥ 4 KB) to avoid a spurious padding cue.
- Labels: `cache_artifact` / `unknown` / `user_data` and deletion-safety
  `clean` / `review` / `block` (aligned index order 0/1/2). Compression ratio is
  not a label.
- Model: pure numpy CPU training (`ml/train_content_cnn.py`), tiny
  depthwise-separable CNN `ds-conv-v1`: Conv 3×3 (1→16) → DW 3×3 s2 (16) + PW
  1×1 (16→32) → DW 3×3 s2 (32) + PW 1×1 (32→48) → DW 3×3 s2 (48) + PW 1×1
  (48→64) → GAP → two 3-class heads; 6,774 float parameters; per-tensor int8
  quantization; exported JSON model `config/cache-content-cnn.json` is
  **35,398 bytes (34.57 KB)** including parity probes and metrics metadata
  (well under the ≤2 MB budget). No ONNX Runtime / torch / external ML runtime.
- Decision rule (also in `build/ContentCnn.cs`): predictions of both heads are
  combined as `p_avg = normalize(sqrt(P_class * P_safety))`; `block` if
  `p_avg[block] ≥ 0.70`; else `clean` if `p_avg[clean] ≥ 0.70`; else `review`.
  `contentClass` = argmax of the class head; `contentScore` = `p_avg(clean)`
  (higher = more cache-like / safer to clean). Thresholds live in the model JSON.

### Measured synthetic holdout results (int8, family-grouped test split)

Source: [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md) (generated by the training
run; **synthetic-only, not real-world accuracy**).

<!-- METRICS_START -->
- Test split: **583** samples (352 cache_artifact, 188 user_data, 43 unknown);
  13 held-out app families; synthetic-only.
- Content class accuracy **96.05%** (macro F1 0.9139); safety accuracy **95.37%**
  (macro F1 0.9015). Baseline (format/entropy/keyword features + LR): class
  90.05% / macro F1 0.8270; safety 88.51% / macro F1 0.8219.
- Per-class (CNN int8): cache_artifact P .9582 / R .9773 / F1 .9677; unknown
  P .8421 / R .7442 / F1 .7901; user_data P .9892 / R .9787 / F1 .9840;
  safety clean P .9767 / R .9545 / F1 .9655; review P .6727 / R .8605 / F1
  .7551; block P .9946 / R .9734 / F1 .9839.
- Safety-critical user_data (188): **183 block (`不建议清理`), 3 review, 2 clean
  (severe misses)**; non-block misses = 5. cache_artifact → clean: 336/352;
  unknown → review: 37/43.
- Calibration: ECE **0.0239** (safety, 10 bins); at confidence ≥ 0.70 coverage
  95.71% / selective accuracy 98.21%; at ≥ 0.90 coverage 87.65% / 99.61%.
- C# parity: max abs difference 5.0e-7 vs Python-exported quantized
  probabilities. C# latency measured by `Run-ContentCnnTests.ps1`: **5.404 ms**
  avg per warmed `ClassifySample` call (200 calls, includes PowerShell call
  overhead); `ClassifyFile` on an 11 KB file **4.43 ms** reading 4,096 bytes.
<!-- METRICS_END -->

Known synthetic failure mode: LevelDB-like `Local Storage` user data can be
confused with cache LevelDB (both severe clean misses and one of the review
misses in the final run come from `user_local_storage`; the third review miss is
`user_chat_text`). Real caches contain formats not represented in the synthetic
set. Treat the model as experimental and advisory only.

### Runtime integration (C# in-process + PowerShell)

- `build/ContentCnn.cs` (`CacheSluice.ContentCnn`, compiled into both CLI and GUI
  hosts) loads the JSON model, validates schema/architecture/labels/weights
  (corrupt/incompatible → neutral `Ok=false, Neutral=true`, no throw), samples
  files, runs the forward pass and returns `ContentClass/Safety/CleanScore/
  ClassProbs/SafetyProbs/AvgProbs/LatencyMs/SampledBytes`. Model loading is
  cached by path+timestamp.
- `lib/ContentClassifier.ps1` (`Get-CacheSluiceContentAdvice`) samples at most
  12 files per candidate (bounded enumeration 240 entries, skip reparse points),
  classifies each, and aggregates conservatively: **any** file predicted
  `block` ⇒ candidate `block` (`不建议清理`); else mean `CleanScore` ≥ clean
  threshold ⇒ `clean` (`建议可清理`); else `review` (`建议确认`). Missing/corrupt
  model, missing type or unreadable files return neutral `Available=false`.
- `Get-CacheSluiceCacheScan` adds fields to every candidate (even when disabled):
  `ContentClass, ContentSafety, ContentHint, ContentScore, ContentReason,
  ContentFilesAnalyzed, ContentModelVersion, ContentVeto`. Existing `Ai*` fields
  are unchanged. `-EnableContentAnalysis` is **off by default**; the GUI passes
  `enableContent` via its scan options only after the opt-in toggle.
- Veto-only downgrade: when content analysis is enabled and a candidate
  aggregates to `block`, the scan sets `ContentVeto=true`, `Deletable=false`,
  downgrades `Tier` `high`→`medium`, and appends “实验性内容识别（Beta）：疑似用户
  数据，已否决自动可清理状态” to `Reason`. Content evidence never upgrades a
  non-deletable candidate and never bypasses PathGuard/never/running checks.
  `Tier`/`Deletable` rule logic before the content pass is unchanged.
- GUI: the content toggle confirmation warns about misjudgement risk, local
  sampling (≤4 KB/file, ≤12 files/candidate), no network/upload and veto-only
  behavior; row tooltips show the Beta content evidence; vetoed rows are
  labelled and disabled. The GUI defaults the feature OFF and shows neutral
  fields after a default scan.
- Privacy: all inference is local in the host process; no content is uploaded,
  logged to disk, or written into scan JSON beyond the derived field values.
- Latency: measured on this machine by `Run-ContentCnnTests.ps1`
  (`ClassifySample`, 200 calls after warm-up) — see test output / summary values
  recorded in [CONTENT_CNN.md](CONTENT_CNN.md). Each `ClassifyFile` reads at most
  4 KB; scan integration is bounded per candidate.

### Tests

- `tests/Run-ContentCnnTests.ps1` covers real-model inference on cache/user/
  unknown fixtures, Python↔C# parity (<1e-3), neutral degradation (missing,
  corrupt, wrong schema, wrong architecture), wrapper aggregation, sampling
  bounds/zero padding, latency, Discovery scan integration (default off, clean
  evidence, block veto downgrade, missing/corrupt model neutral), GUI Beta
  markers, no-network static checks, Python sampling parity and deterministic
  quick-dataset reproducibility (no network).
- `tests/Run-CompressionTests.ps1` covers the compression engine and GUI
  default-off source checks as listed in [TESTING.md](TESTING.md).

## 3. How to disable / revert

- GUI: both features start disabled on every launch; unchecking the toggles
  (or restarting the app) turns them off. Content results revert to neutral on
  the next scan without the toggle.
- Compression: **解压所选** removes the compression attribute for the selected
  candidates; `Invoke-CacheSluiceCompressionUndo` can revert recorded files from
  the journal (default `%LOCALAPPDATA%\CacheSluice\compression-journal.jsonl`);
  preview by omitting `-Apply`.
- Model: deleting `config/cache-content-cnn.json` (or an incompatible/corrupt
  file) makes content analysis degrade to neutral with no error; the rest of the
  app is unaffected. The GUI build requires the model at build time only.
- Removing the feature entirely: revert the branch `feature/ai-compress`; no
  legacy ClearC / Store files were modified by this work.
