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

## 2. KB-level content model — content evidence for deletion safety (Beta, v3)

### Data and training (synthetic, offline)

- `ml/gen_content_dataset.py` deterministically generates v3 synthetic samples
  from the reviewed rule catalogue (`config/app-rules.json`: 49 families / 165
  cache rules) using the legacy format generators (`ml/gen_content_legacy.py`):
  Chromium/Electron cache index/data/simple-cache, V8 code cache, GPU/shader
  blobs (DXBC/DXIL/GL/vendor), LevelDB, cache SQLite, cache logs, crash dumps,
  package caches, fonts, plus hard negatives (Cookies/Login Data/History/Web
  Data/Bookmarks/Preferences, Local Storage + IndexedDB LevelDB, chat DB/text,
  game saves, configs, DOCX/XLSX/PPTX/PDF/PNG/JPG, source code, notes,
  passwords, email, personal DB/log/archives, disguised user data) and unknown
  noise. Seed 20261222; **6,034 samples (train 2,346 / validation 1,170 /
  calibration 1,182 / locked test 1,336)**.
- **Raw original-template holdout (v3)**: every ORIGINAL template name (without
  style prefix) is assigned to exactly one split (train 62 / val 22 / calib 23 /
  test 25 templates; common/core formats stay in train, rarer formats and one variant of every adversarial template are held out); `rawTemplateOverlap` is 0 for every split pair and is
  computed on raw template names (the v2 style-prefixed overlap statistic could
  not detect template leakage). App families are also disjoint (29/10/10/10 of
  49). Each split uses **two value styles** (train 0–1, val 2–3, calib 4–5, test
  6–7; test styles unseen in training).
- **Adversarial/edge raw templates** (one variant per split): cached HTTP/JS/
  dictionary text containing `password`/`user`/`login`/`CREATE TABLE` (cache
  label); plain user notes and CJK user text without keyword shortcuts; short
  (<4KB zero-padded) user and cache files; encrypted and compressed user
  backups; CJK unknown text, short random binary and compressed/encrypted
  unknown blobs. The 116-d feature vector replaces the old constant sample
  length with the trailing-zero fraction.
- **No safety head/labels**: only coarse content (`cache_artifact`/`unknown`/
  `user_data`) and fine content (22) labels exist. `clean`/`review`/`block` is
  derived deterministically from calibrated coarse probabilities, confidence/
  entropy and cost-sensitive thresholds (safety is not an independent risk
  model).
- Dataset/schema are generated outside the repo (`D:\CacheSluiceCNNWork\v3\
  dataset`); the repo commits scripts, `ml/content-dataset-schema.json`, the
  stripped deployment model and the evaluation report. Manifest records
  Python/numpy/zlib/platform versions, generator/legacy source hashes, a
  compression-independent logical content hash `a0b6ff54…` and the npz artifact
  hash `1f7e560c…`.
- Input sampling (identical in Python and C#): at most **4 KB per file** — files
  ≤ 4 KB read whole and zero-padded; larger files contribute four 1 KB segments
  at offsets `0`, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`.
- **Model v3** (`cache-cnn-2026.12.24-v3`, schemaVersion 3, architecture
  `byte-seg-conv1d-v3`): 1D byte+segment model, pure numpy CPU training
  (`ml/train_content_cnn.py`): byte embedding (256→12) + 4-segment embedding
  (4→4) → Conv1d k=8 stride=8 (16→32) → 3 depthwise-separable blocks (DW k=5
  stride 2 pad 2 + Squeeze-Excite + pointwise 1×1 ReLU; 32→48, 48→64, 64→96) →
  concat(global avg pool, global max pool) → fine content head (22);
  **27,178 CNN parameters, no safety head**. A fixed linear branch (fine 22)
  over 116 content-only handcrafted features (2,574 parameters; no path/
  filename/metadata) is trained on the train split, quantized per-channel int8
  and kept fixed. Logits: `feat_logits + cnnWeight * cnn_logits` (hybrid;
  `cnnWeight=1`), pure CNN (`featureMode=none`) or feature-only (`cnnWeight=0`).
  Per-channel int8 (one scale per output channel; embedding scales per channel);
  stripped deployment JSON **56,565 bytes (55.24 KB)** (weights/config/
  thresholds/cascade/hash only; parity probes/metrics/training metadata live in
  `docs/CONTENT_CNN_EVAL.json`). Model SHA-256:
  `f80f7f3447025ff92636ee78ac33206778a47f951b1eb1f927a031b56ca40391`.
- **Training/evaluation protocol**: 3 seeds × 3 comparable groups (feature-only,
  pure 1D CNN, hybrid) on the same data; CE + coarse auxiliary loss (user_data
  samples weighted 2×), class-weighted frequencies, Adam lr 0.002, cosine decay,
  batch 32, max 16 epochs, early stopping patience 4, augmentation (zero-tail
  truncation / byte perturbation / segment drop), seed 20261222; early stopping
  and model selection use **validation only**; temperature scaling, thresholds
  and cascade threshold are fitted on the independent **calibration** split;
  the **locked test** is evaluated once by the final run. Selection is
  safety-first and robust: a CNN group is eligible only if every seed has zero
  severe misses on val/calib and no seed drops >0.02 below feature-only val/
  calib safety, and its mean val/calib safety or class accuracy beats
  feature-only by a margin; otherwise feature-only is retained. Safety-first interior
  grids (clean 0.55–0.95, block 0.10–0.30, conf 0.55–0.95, entropy 0.20–0.85)
  keep the rule conservative. Deployed (feature-only default) thresholds:
  clean 0.55, block 0.20, conf 0.55, entropy 0.70; temperature fine/feat 1.96;
  `featureMode=base`, `cnnWeight=0`, cascade disabled. The C# runtime supports
  cascade for a hybrid spec (feature-only max prob ≥ threshold skips the CNN)
  but the robust selection retained the feature branch, so the CNN remains an
  experimental increment.
- Decision rule (mirrored in `build/ContentCnn.cs`): `block` if
  `p_coarse[user_data] ≥ thresholds.block`; else `clean` if
  `p_coarse[cache_artifact] ≥ thresholds.clean` AND `max(p_coarse) ≥
  thresholds.conf` AND normalized entropy of `p_coarse ≤ thresholds.entropy`;
  else `review`. `contentClass` = argmax coarse; `contentScore` = `p_coarse(
  cache_artifact)`.

### Measured synthetic holdout results (v3, locked test; 3 seeds)

Source: [CONTENT_CNN_EVAL.md](CONTENT_CNN_EVAL.md) (generated by
`ml/run_v3_experiments.py`; **synthetic-only, not real-world accuracy**).

<!-- METRICS_START -->
- Locked test: **1,336** samples (738 cache_artifact, 400 user_data, 198
  unknown); 25 raw templates / 10 held-out families; styles 6–7 unseen in
  training; synthetic-only.
- Group means (3 seeds, same data/decision/calibration pipeline):
  feature-only class **0.641** / safety **0.605** (severe 0, non-block 0,
  cache→clean 0.472, unknown→review 0.303, review precision 0.368); pure 1D CNN
  class 0.582 / safety 0.545 (severe 2.33, non-block 80.0, cache→clean 0.424,
  unknown→review 0.481); hybrid class 0.641 / safety 0.542 (severe 0, non-block
  0, cache→clean 0.367, unknown→review 0.269).
- Deployed feature-only (seed 1, selected on validation/calibration only):
  class acc **64.07%** (macro F1 0.6048), safety acc **60.48%** (macro F1
  0.5421), NLL 0.6828, Brier 0.4191, ECE 0.1206; user_data **400/400 block
  (100%), 0 review, 0 clean** (severe 0; exact one-sided 95% upper bound
  0.746%); cache→clean 348/738 = 47.15%; unknown→review 60/198 = 30.30%;
  review precision 0.3681.
- Bootstrap 95% CIs (feature-only, pooled across seeds): class [0.6138,
  0.6669], safety [0.5793, 0.6317], cache→clean [0.4350, 0.5081],
  unknown→review [0.2374, 0.3687], user→block [1.0, 1.0]. Pure CNN safety
  [0.5274, 0.5615]; hybrid safety [0.5171, 0.5666].
- Exact paired McNemar (pooled 3×1,336): hybrid vs feature-only safety b=0 /
  c=252, p=2.8e-76 (**feature-only better**); class b=3 / c=3, p=1.0 (tie).
  Pure CNN vs feature-only safety b=509 / c=749, p=1.4e-11 (feature better);
  class b=346 / c=582, p=8.8e-15 (feature better).
  **Conclusion:** the 1D CNN does not show a robust gain over the feature
  branch (pure CNN has 2.33 average severe misses; hybrid is significantly
  worse on safety accuracy); the deployed default keeps the feature branch and
  treats the 1D CNN as an experimental increment (cascade logic implemented in
  C# for a future hybrid spec, not claimed as a win).
- Float32 vs per-channel int8 (deployed, locked test): class 0.6415/0.6407
  (Δ +0.0007), safety 0.6048/0.6048 (Δ 0.0000), safety macro F1
  0.5421/0.5421, NLL 0.6818/0.6828; severe/non-block 0/0 both.
- Worst groups (deployed): family min class 0.491 / safety 0.537
  (`mozilla-firefox`); raw template min 0.000 (25 templates; entirely-unseen
  formats such as `gl_cache`, `tar_plain`, `unknown_text`, `unknown_tiny`, and
  `log` 0.007 are failures); source min 0.000; size buckets min class 0.613 /
  safety 0.552.
- C# parity: max abs difference 5.0e-7 vs Python-exported quantized class/fine
  probabilities, derived safety rule, cascade decision and class (tolerance
  1e-5). Cold `ClassifySample` latency measured in
  `tests/Run-ContentCnnTests.ps1` is within the ≤25 ms avg/p95 budget (see test
  output).
<!-- METRICS_END -->

Honest limitations: v3 raw-template holdout makes whole formats (including
several legacy cache/user/unknown templates such as `gl_cache`, `tar_plain`,
`log`, `user_zip`, `unknown_text`, `unknown_tiny`) unseen in training, so
absolute accuracy and worst-template groups are much worse than v2's style-only
split: the deployed feature-only default reaches class 64.1% / safety 60.5%,
cache→clean 47%, unknown→review 30%, review precision 0.37 on this synthetic
test. The feature-only fallback also still relies on keyword/format features and
**blocks** cached JS/HTTP containing `password`/`user`/`login`/`CREATE TABLE`
(a false veto, not a false clean — safety-first); the hybrid seeds handled that
adversarial cache better in calibration but hybrid was not robust overall and
is not deployed. Pure 1D CNN and hybrid were trained and evaluated with the
same data/decision/calibration pipeline; neither produced a robust gain. Real
caches contain formats not represented here; do not deploy thresholds against
real user data without read-only fixture validation. The model is experimental
and advisory only.

### Runtime integration (C# in-process + PowerShell)

- `build/ContentCnn.cs` (`CacheSluice.ContentCnn`, compiled into both CLI and GUI
  hosts) loads the stripped JSON model, validates schema/architecture/modelType/
  input geometry/labels (rejecting safety-head labels)/fineToClass/thresholds/
  temperatures/cnnWeight/featureMode/cascade/feature contract (kind, 116-d
  normalisation, magic/keyword lists)/embedding/segment/stem/3 blocks/head/
  featureHead shapes, per-channel scale lengths, weight counts and the SHA-256
  model hash (including cnnWeight, featureMode, cascade, feature contract and
  all tensors). JSON numbers are parsed via `decimal` → nearest double so
  Windows PowerShell 5.1 (.NET Framework) and Python hash identical doubles.
  Missing/corrupt/incompatible/hash-mismatch models return neutral
  (`Ok=false, Neutral=true`, no throw).
- Inference: byte+segment embedding → 1D Conv/DW/SE/PW → fine head; feature
  branch (116 content-only features; v3 trailing-zero fraction) with
  feature-first **cascade** (CNN skipped when feature-only max prob ≥ 0.80) and
  calibrated derived safety rule; per-channel int8 dequantization in float64;
  content-hash prediction cache (512 entries) for repeated samples. Returns
  `ContentClass/Safety/CleanScore/BlockProbability/ReviewProbability/ClassProbs/
  SafetyProbs/FineProbs/LatencyMs/SampledBytes/CascadeSkipped`.
- `lib/ContentClassifier.ps1` (`Get-CacheSluiceContentAdvice`) samples at most
  12 files per candidate (bounded enumeration 240 entries, skip reparse points),
  classifies each, and aggregates conservatively: **any** file predicted
  `block` ⇒ candidate `block`; else every sampled file must be `clean` and mean
  `CleanScore` ≥ clean threshold ⇒ `clean`; otherwise `review`. **Fail-closed:**
  if any sampled file cannot be read/classified (or no predictions), the whole
  candidate returns neutral advice (`Available=false`, never `clean`). Missing/
  corrupt/incompatible model or unreadable files return neutral.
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
- GUI: toggle confirms misjudgement risk, local sampling (≤4 KB/file, ≤12
  files/candidate), no network/upload and veto-only behavior; defaults OFF and
  shows neutral fields after a default scan.
- Privacy: all inference is local in the host process; no content is uploaded,
  logged to disk, or written into scan JSON beyond derived field values.
- Latency: measured on this machine by `Run-ContentCnnTests.ps1` (cold
  `ClassifySample` with distinct samples bypassing the content-hash cache, 200
  calls after warm-up; values in test output and [CONTENT_CNN.md](CONTENT_CNN.md)).
  Each `ClassifyFile` reads at most 4 KB.

### Tests

- `tests/Run-ContentCnnTests.ps1` covers real-model inference on cache/user/
  unknown fixtures plus v3 adversarial fixtures (cached JS/HTTP with sensitive
  keywords, plain/CJK user notes, short <4KB user/cache files, encrypted user
  backup), Python↔C# parity (<1e-5, including cascade), neutral degradation
  (missing, corrupt, wrong schema/architecture/type/shape/temperature/hash,
  old v2 model rejected, injected safety-head labels rejected, feature-contract
  mismatch), wrapper aggregation, fail-closed read failure, 4 KB sampling,
  cold latency avg/p95 ≤25 ms and content-hash cache, Discovery scan integration
  (default off, clean evidence, block veto downgrade, missing/corrupt model
  neutral), content-veto enforcement on delete/compress, GUI Beta markers,
  locked-test acceptance (`user_data→clean = 0`, block recall ≥95%, non-block
  ≤15%, cache→clean ≥0.40, unknown→review ≥0.25, class ≥0.60 / safety ≥0.55,
  review precision ≥0.30), training-metadata
  and doc consistency, raw-template overlap/multi-style/short-file/CJK/
  keyword-adversarial checks, calibration independence, three-group multi-seed/
  CI/McNemar/worst-group/float-vs-int8 reporting, and deterministic generator
  reproducibility / logical hash / C#↔Python sampling parity when a
  numpy-capable Python is found (`CACHESLUICE_PYTHON` or `python`/`py`).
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
