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

- `ml/gen_content_dataset.py` deterministically generates v2 synthetic samples
  from the reviewed rule catalogue (`config/app-rules.json`: 49 families / 165
  cache rules): Chromium/Electron cache index/data/simple-cache, V8 code cache,
  GPU/shader blobs (DXBC/DXIL/GL/vendor), LevelDB, cache SQLite, cache logs,
  crash dumps, package caches (wheel/gzip/npm index/NuGet/Go archive), plus hard
  negatives (Cookies/Login Data/History/Web Data/Bookmarks/Preferences, Local
  Storage + IndexedDB LevelDB, chat DB/text, game saves, configs, DOCX/XLSX/PPTX/
  PDF/PNG/JPG, source code, notes, passwords, email, personal DB/log/archives,
  disguised user data) and unknown noise. Seed 20261222; **4,684 samples (train
  2,751 / validation 972 / locked test 961)**; app families are split disjoint
  (29 train / 10 validation / 10 test) and validation/test families use template
  styles (4 / 5) never seen in training (styles 0–3); template overlap counts
  are 0. Dataset/schema is written outside the repo (`D:\CacheSluiceDatasetV2`
  by default); the repo commits scripts, `ml/content-dataset-schema.json`, the
  final model and the evaluation report.
- Input sampling (identical in Python and C#): at most **4 KB per file** — files
  ≤ 4 KB are read whole and zero-padded; larger files contribute four 1 KB
  blocks at offsets `0`, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`.
- Labels: coarse content `cache_artifact` / `unknown` / `user_data`, deletion
  safety `clean` / `review` / `block` (aligned index order 0/1/2), and a fine
  content head of 22 types mapped to the coarse classes by `fineToClass` (cache
  0–9, user 10–18, unknown 19–21; cache LevelDB vs user Local Storage distinct).
  Compression ratio is not a label.
- Model (`cache-cnn-2026.12.24-v2`, `res-se-mbconv-v2`, schemaVersion 2): pure
  numpy CPU training (`ml/train_content_cnn.py`). The CNN is a residual
  SE/MBConv network: stem Conv 3×3 s2 (1→16, BN folded) → 5 MBConv blocks (1×1
  expand, depthwise 3×3, Squeeze-Excite, 1×1 project; BN folded): 16→16 s1,
  16→32 s2, 32→32 s1, 32→48 s2, 48→48 s1 → concat(global avg pool, global max
  pool) → fine content head (22) + independent safety head (3); 47,777 CNN
  parameters. A **fixed content-feature linear branch** (fine 22 + safety 3;
  2,925 parameters) over 116 standardised **content-only** handcrafted features
  of the same 4096-byte sample — 9 scalar statistics (entropy, printable, nul,
  high-bit, alpha, digit, space, newline, length), 28 magic signatures, 63
  keyword flags, 16 byte-histogram bins; no path, filename, extension or other
  metadata — is trained on the train split, quantized int8 and kept fixed. The
  CNN is trained as a zero-initialised residual: `logits = feat_logits +
  cnnWeight * cnn_logits` (`cnnWeight=1.0`; set to 0 if the residual never
  improves validation). Total exported parameters 50,702, per-tensor int8
  quantization; exported JSON model `config/cache-content-cnn.json` is
  **120,763 bytes (117.93 KB)** including parity probes, model hash and metrics
  metadata (under the ≤120 KB target; no ONNX Runtime / torch / external ML
  runtime). Model SHA-256: `32c7ecfe64b0bdd4989ae7b7012937d1ba1fa482851f1fc2d50907931d146777`.
- Training recipe: CE with label smoothing 0.02, class-weighted sqrt-inverse
  frequencies, coarse auxiliary loss, Adam lr 0.001, cosine decay, wd 1e-4,
  batch 64, max 32 epochs, early stopping on validation (patience 4, best epoch
  4), seed 20261222. Temperature scaling and decision thresholds are fitted on
  the validation split of the deployed int8 model only (T_safety 0.6000,
  T_fine 0.6600; clean 0.500, block 0.200, user 0.200, conf 0.350, entropy
  0.500). The locked test is evaluated once by the final run; ablation runs see
  validation only.
- Decision rule (also in `build/ContentCnn.cs`): `block` if
  `p_safety[block] ≥ thresholds.block` OR `p_coarse[user_data] ≥ thresholds.user`;
  else `clean` if `p_safety[clean] ≥ thresholds.clean` AND
  `p_coarse[cache_artifact] ≥ thresholds.clean` AND `max(p_safety) ≥
  thresholds.conf` AND normalized entropy of `p_safety ≤ thresholds.entropy`;
  else `review`. `contentClass` = argmax coarse (grouped fine) probabilities;
  `contentScore` = min(`p_safety[clean]`, `p_coarse[cache_artifact]`).

### Measured synthetic holdout results (int8, locked test split)

Source: [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md) (generated by the training
run; **synthetic-only, not real-world accuracy**).

<!-- METRICS_START -->
- Locked test split: **961** samples (554 cache_artifact, 276 user_data, 131
  unknown); 10 held-out app families, template style 5; synthetic-only.
- Content class accuracy **98.54%** (macro F1 0.9786); safety accuracy **98.23%**
  (macro F1 0.9742). Baseline (116 content-only features + 3-class logistic
  regression, legacy decision): class 98.65% / macro F1 0.9801; safety 98.13% /
  macro F1 0.9731. Old v1 model (trained on the old v1 data, evaluated on the
  v2 test): class 84.29% / macro F1 0.7527; safety 84.39% / macro F1 0.7745.
- Per-class (v2 int8): cache_artifact P 0.9963 / R 0.9783 / F1 0.9872; unknown
  P 0.9149 / R 0.9847 / F1 0.9485; user_data P 1.0000 / R 1.0000 / F1 1.0000;
  safety clean P 0.9963 / R 0.9729 / F1 0.9845; review P 0.8958 / R 0.9847 /
  F1 0.9382; block P 1.0000 / R 1.0000 / F1 1.0000.
- Safety-critical user_data (276): **276 block (`不建议清理`), 0 review, 0 clean
  (zero severe misses, zero non-block misses)**; old v1: 5 clean, 14 review, 19
  non-block misses. cache_artifact → clean: 539/554 (97.29%); unknown → review:
  129/131 (98.47%); review precision 0.8958.
- Calibration: ECE **0.0088** (safety, 10 bins; baseline 0.0213, old v1 0.0745).
- Validation (972 samples, selection only): class accuracy 0.9907 / macro F1
  0.9860; safety accuracy 0.9907 / macro F1 0.9862; user_data→clean 0, non-block
  0; cache→clean 554/562; unknown→review 130/131. Validation ablations:
  baseline 0.9897/0.9846, content-feature branch only 0.9887/0.9897, pure-CNN
  v1 architecture + legacy recipe retrained 0.9352/0.8642 (class/safety
  accuracy).
- C# parity: max abs difference 5.0e-7 vs Python-exported quantized
  probabilities (tolerance 1e-5). C# warmed latency measured by
  `Run-ContentCnnTests.ps1`: avg 6.82 ms, p95 8.78 ms per `ClassifySample` call
  (200 calls after warm-up, max 11.0 ms, budget avg/p95 ≤ 25 ms); `ClassifyFile` reads at
  most 4,096 bytes.
<!-- METRICS_END -->

Known synthetic limitation / honest gap: on the locked test the v2 hybrid's
content-class accuracy and macro F1 are one sample below the strong feature-only
baseline (0.9854/0.9786 vs 0.9865/0.9801), while validation class metrics and
locked-test safety accuracy, safety macro F1 and calibration are above the
baseline. Local Storage / IndexedDB hard negatives are blocked in the synthetic
fixtures (the Local Storage fixture is `user_data/block`), but real caches
contain formats not represented here. Treat the model as experimental and
advisory only.

### Runtime integration (C# in-process + PowerShell)

- `build/ContentCnn.cs` (`CacheSluice.ContentCnn`, compiled into both CLI and GUI
  hosts) loads the JSON model, validates schema/architecture/modelType/input
  shape/labels/fineToClass/thresholds/temperatures, stem/block/head shapes,
  content-feature metadata (kind, 116-d normalisation, magic/keyword lists,
  feature tensors), weight counts and the SHA-256 model hash (**including**
  `cnnWeight`, feature contract and feature tensors; JSON numbers are parsed
  via `decimal` so .NET Framework and Python hash identical doubles); corrupt
  or incompatible models return neutral (`Ok=false, Neutral=true`, no throw).
  It samples files, extracts the content-only features, runs the CNN residual +
  temperature-scaled decision rule and returns `ContentClass/Safety/CleanScore/
  ClassProbs/SafetyProbs/AvgProbs/FineProbs/LatencyMs/SampledBytes`; model
  loading is cached by path+timestamp.
- `lib/ContentClassifier.ps1` (`Get-CacheSluiceContentAdvice`) samples at most
  12 files per candidate (bounded enumeration 240 entries, skip reparse points),
  classifies each, and aggregates conservatively: **any** file predicted
  `block` ⇒ candidate `block` (`不建议清理`); else every sampled file must be
  `clean` and mean `CleanScore` ≥ clean threshold ⇒ `clean` (`建议可清理`);
  otherwise `review` (`建议确认`). Missing/corrupt model, missing type or
  unreadable files return neutral `Available=false`.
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
  unknown fixtures (including Local Storage vs cache LevelDB), Python↔C# parity
  (<1e-5), neutral degradation (missing, corrupt, wrong schema/architecture/
  type/shape/temperature, tampered weights hash), wrapper aggregation, sampling
  bounds/zero padding, latency (avg/p95 ≤ 25 ms), Discovery scan integration
  (default off, clean evidence, block veto downgrade, missing/corrupt model
  neutral), content-veto enforcement on delete/compress, GUI Beta markers,
  locked-test safety acceptance (`user_data→clean = 0`, `cache→clean ≥ 0.95`,
  `unknown→review ≥ 0.90`, `user_data→non-block ≤ 2`, beats old v1), training
  metadata/docs consistency, no-network static checks, Python sampling parity
  and deterministic quick-dataset reproducibility (no network).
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
