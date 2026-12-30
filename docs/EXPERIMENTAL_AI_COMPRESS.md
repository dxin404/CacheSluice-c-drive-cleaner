# Dynamic NTFS compression (Beta) + KB content recognition (standard)

Status: dynamic compression is **experimental (Beta)**; content recognition was **graduated to a standard, always-on read-only advisory-only feature in v1.3.5/v1.3.6** (original addition 2026-12-22 on branch `feature/ai-compress`). Both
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

The right-hand column has a card titled **“实验性功能（Beta）”** (amber
title) with the subtitle “动态压缩（NTFS 透明压缩）” and an amber risk line:
“默认关闭；可能影响兼容性/性能；可解压回退。” The card contains **only dynamic
compression**; the old bottom yellow status line was removed. Content recognition
is a standard, always-on read-only advisory feature (moved out of the Beta card)
and is described in the **设置** page. The card is visible in full at the default
1120×720 window; the right-column AutoScroll remains for smaller windows.

- One custom round checkbox, unchecked on every launch:
  `启用实验性动态压缩（Beta）` — checking opens a warning confirmation dialog
  (`MessageBoxButtons.YesNo`, default **No**). Only after “是” do the
  `压缩所选` / `解压所选` buttons become enabled.
- Clicking `压缩所选` or `解压所选` requires a **second** warning/confirmation
  dialog (default **No**) that lists the selected item count/size and risks.
- After execution the result summary goes to **清理控制** status and **清理日志**
  (and the journal), e.g. “已压缩 N 个文件，节省 X（Beta）” /
  “收益不足，已回滚 N 个文件（Beta）” / “已解压 N 个文件，恢复 X（Beta）”.
- **清理所选** now executes cleanup directly without a second confirmation
  dialog; deletion is not recoverable, so review the selected items first.
- The **设置** page has a “内容识别（已实装，本机离线）” block (samples ≤4 KB/file,
  ≤12 files/candidate, advisory/veto, neutral fallback on failure, synthetic-model
  limits), an “实验性功能（Beta，默认关闭）” block describing only dynamic
  compression (risks, protections, rollback/journal), and an updated disclaimer.
  Row tooltips for content evidence are prefixed “内容识别（本机离线，仅作删除建议/误判风险）”;
  content-warning rows show “· 内容识别提示” and remain selectable; no row is vetoed or downgraded
  (content evidence is advisory-only in v1.3.6).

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

## 2. KB-level content model — content evidence for deletion safety (standard, v3.1)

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
- **Frozen dataset is reproducible and retained:** two independent
  `ml/gen_content_dataset.py --seed 20261222 --out <dir>` processes produced
  identical logicalHash `dd20b936d6da116e9fc2f5120771a97e2435581b94e8ba281085bee373ff09c1`,
  artifactHash/npz SHA-256 `7dac251a9b02e64463a45778dea6d88e213d626b657f68ed93b16c6d14165d31`
  and 6,034 samples (train 2,346 / val 1,170 / calib 1,182 / test 1,336;
  rawTemplateOverlap all 0; styles 0–1/2–3/4–5/6–7; templates/split 62/22/23/25).
  Environment/versions and generator/legacy sha256 are recorded in the manifest
  and `docs/CONTENT_CNN_FREEZE.json` (Python 3.12.14, numpy 2.3.5, zlib 1.3.2,
  generator `1d04797f…` (LF-normalized `55cd036a…`), legacy `c4737fc1…`). The frozen dataset lives outside
  the repo at `D:\CacheSluiceCNNWork\v3\dataset` (dataset.npz + manifest.json
  + schema.json) and is **retained** as the evaluation baseline/only recovery
  source; the repo commits only scripts, `ml/content-dataset-schema.json`, the
  stripped deployment model and reports.
- Input sampling (identical in Python and C#): at most **4 KB per file** — files
  ≤ 4 KB read whole and zero-padded; larger files contribute four 1 KB segments
  at offsets `0`, `(size-1024)//3`, `(2*(size-1024))//3`, `size-1024`.
- **Model v3.1** (`cache-cnn-2026.12.24-v3.1`, schemaVersion 3, architecture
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
  stripped deployment JSON **56,569 bytes (55.24 KB)** (weights/config/
  thresholds/cascade/hash only; parity probes/metrics/training metadata live in
  `docs/CONTENT_CNN_EVAL.json`). Model SHA-256:
  `a7141a344c2606f159953192e6f0e1b24b66a669adfe192b72d8e0bd252fbda9`.
- **Training/evaluation protocol**: 3 seeds × 5 comparable runs on the same
  frozen data: feature-only, pure 1D CNN, hybrid, and two feature-branch
  ablations — `v3-nokw` (53-d structure/entropy/magic/histogram features, no
  keyword indicators) and `v3-kwdrop` (116-d with 50% keyword-block dropout
  during feature-branch training); CE + coarse auxiliary loss (user_data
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
  keep the rule conservative. Deployed (feature-only default, unchanged config)
  thresholds:
  clean 0.55, block 0.20, conf 0.55, entropy 0.70; temperature fine/feat 1.96;
  `featureMode=base`, `cnnWeight=0`, cascade disabled, feature contract
  `handcrafted-content-v3` (116-d). The C# runtime supports both the 116-d v3
  and 53-d structured feature contracts and cascade for a hybrid spec, but the
  robust safety-first selection retained the feature-only v3 configuration.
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
  training; synthetic-only. Frozen dataset hashes and reproducibility:
  `docs/CONTENT_CNN_FREEZE.json` (logical `dd20b936…`, artifact `7dac251a…`).
- Run means (3 seeds, same data/decision/calibration pipeline): feature-only
  (deployed) class **0.6407** / safety **0.6048** (severe 0, non-block 0,
  cache→clean 0.4715, unknown→review 0.3030, keyword-cache clean 0.8553,
  short-cache clean 0.4324, review precision 0.3681); pure 1D CNN class 0.6325
  / safety 0.5484 (severe 22.00, non-block 148.67, cache→clean 0.4756,
  unknown→review 0.6582, keyword-cache 0.6974); hybrid class 0.6400 / safety
  0.5734 (severe 0, non-block 0, cache→clean 0.4190, unknown→review 0.2862,
  keyword-cache 0.7346); feature-nokw (no keyword features; 53-d) class 0.4918
  / safety 0.3361 (cache→clean 0.0000, unknown→review 0.2475, keyword-cache
  0.0000); feature-kwdrop (keyword dropout; 116-d) class 0.6265 / safety 0.5586
  (non-block 35.67, cache→clean 0.4146, unknown→review 0.3838, keyword-cache
  0.8114).
- Deployed feature-only (seed 1, selected on validation/calibration only):
  class acc **64.07%** (macro F1 0.6048), safety acc **60.48%** (macro F1
  0.5421), NLL 0.6827, Brier 0.4190, ECE 0.1206; user_data **400/400 block
  (100%), 0 review, 0 clean** (severe 0; exact one-sided 95% upper bound
  0.746%); cache→clean 348/738 = 47.15%; unknown→review 60/198 = 30.30%;
  review precision 0.3681; keyword-adversarial cache clean/not-block 85.53%
  (14.47% blocked); short-cache slice clean/not-block 43.24% (56.76% blocked).
- Bootstrap 95% CIs (feature-only, pooled across seeds): class [0.6183,
  0.6662], safety [0.5801, 0.6310], cache→clean [0.4350, 0.5075],
  unknown→review [0.2424, 0.3687]. Pure safety [0.5277, 0.5700]; hybrid safety
  [0.5494, 0.5981]; feature-nokw safety [0.3106, 0.3612]; feature-kwdrop safety
  [0.5353, 0.5833].
- Exact paired McNemar (pooled 3×1,336): hybrid vs feature-only safety b=0 /
  c=126, p=2.4e-38 (**feature-only better**); class b=3 / c=6, p=0.508 (tie).
  Pure CNN vs feature-only safety b=554 / c=780, p=6.6e-10 (feature better);
  class b=365 / c=398, p=0.247 (tie). feature-kwdrop vs feature-only safety
  b=49 / c=234, p=4.4e-30 (feature better); class b=82 / c=139, p=1.5e-4
  (feature better). feature-nokw vs feature-only safety b=0 / c=1077; class
  b=153 / c=750, p=3.6e-95 (feature better).
- **Keyword false-veto ablation conclusion:** removing keyword features
  collapses cache recognition (cache→clean 0.0, safety 0.336); keyword dropout
  raises class/unknown but lowers cache/keyword-cache clean and adds
  user→non-block (val 0.67, calib 0.33, test 35.67) and lowers safety; hybrid
  and pure CNN are worse; threshold/rule analysis (raising block from 0.20 to
  0.30) creates 37 user→clean severe misses on calib because user-like samples
  reach p_cache 0.729/p_user 0.225, overlapping blocked caches (0.61–0.72 /
  0.24–0.29). No controlled variant reduced keyword/short false veto while
  keeping severe=0/non-block=0, so the safety-first best compromise is the
  unchanged feature-only v3 configuration (retrained model v3.1). The
  keyword-heavy script/HTTP probe remains blocked (false veto) and short cache
  remains blocked; documented as a known limitation.
- Float32 vs per-channel int8 (deployed, locked test): class 0.6415/0.6407
  (Δ +0.0007), safety 0.6048/0.6048 (Δ 0.0000), safety macro F1
  0.5421/0.5421, NLL 0.6818/0.6827; severe/non-block 0/0 both.
- Worst groups (deployed): family min class 0.500 / safety 0.528; raw template
  min 0.000 (25 templates; entirely-unseen formats `gl_cache`, `tar_plain`,
  `unknown_text`, `unknown_tiny` are failures); source min 0.000; size buckets
  min class 0.614 / safety 0.552.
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
split: the deployed feature-only default reaches class 64.07% / safety 60.48%,
cache→clean 47.15%, unknown→review 30.30%, review precision 0.37 on this
synthetic test. **Keyword/short-cache false veto is not fixed**: 14.47% of the
keyword-adversarial cache slice and 56.76% of the short-cache slice on the
locked test are still blocked, and the keyword-heavy script/HTTP probe is
blocked; controlled ablations (no keyword features, keyword dropout, hybrid
CNN, threshold/rule tuning) could not remove this without severe user→clean
misses or user→non-block regressions, so the safety-first compromise keeps the
feature-only v3 configuration. Real caches contain formats not represented
here; do not deploy thresholds against real user data without read-only fixture
validation. The model is experimental and advisory only.

### Runtime integration (C# in-process + PowerShell)

- `build/ContentCnn.cs` (`CacheSluice.ContentCnn`, compiled into both CLI and GUI
  hosts) loads the stripped JSON model, validates schema/architecture/modelType/
  input geometry/labels (rejecting safety-head labels)/fineToClass/thresholds/
  temperatures/cnnWeight/featureMode/cascade/feature contract (kind: 116-d v3
  with 63 keywords or 53-d structured without keywords; normalisation, magic/
  keyword lists)/embedding/segment/stem/3 blocks/head/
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
- Advisory-only (v1.3.6): when content analysis is enabled and a candidate
  aggregates to `block`, the scan still exposes the advisory
  `ContentSafety/Hint/Score/Reason`, but keeps `ContentVeto=false` and leaves
  `Deletable`, `Tier`, keys and `Reason` rule-based; the row/tooltip shows
  “内容识别提示：疑似用户数据，请人工确认（仅提示，不阻止清理）”. The v1.3.5
  always-on hard veto was removed because the synthetic-only model misclassified
  most real cache files as user_data and made cleanup practically impossible.
  Content evidence never upgrades a non-deletable candidate and never bypasses
  PathGuard/never/running checks.
- GUI: content recognition is always on (no toggle/confirmation), local sampling
  (≤4 KB/file, ≤12 files/candidate), no network/upload; results are advisory
  hints only and never block cleanup. Dynamic compression keeps its opt-in
  confirmation and second action confirmation.
- Privacy: all inference is local in the host process; no content is uploaded,
  logged to disk, or written into scan JSON beyond derived field values.
- Latency: measured on this machine by `Run-ContentCnnTests.ps1` (cold
  `ClassifySample` with distinct samples bypassing the content-hash cache, 200
  calls after warm-up; values in test output and [CONTENT_CNN.md](CONTENT_CNN.md)).
  Each `ClassifyFile` reads at most 4 KB.

### Tests

- `tests/Run-ContentCnnTests.ps1` covers frozen-dataset hashes and cross-process
  generator determinism, real-model inference on cache/user/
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
  review precision ≥0.30), ablation-group selection/known keyword-false-veto
  limitation assertions, training-metadata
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
