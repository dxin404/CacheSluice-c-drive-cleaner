# Microsoft Store listing — working draft

> Fill the Partner Center identity values after reserving the app name. Do not submit until the package identity in `msix/Package.appxmanifest` matches the Partner Center product identity.

> **Legacy vs. new name:** Store ID `9NJPMG5780LS` and identity `isana.ClearC` belong to the **legacy `ClearC` 1.0.0 submission currently in certification**. **`CacheSluice` is not yet reserved** in Partner Center; the `isana.CacheSluice` value is a draft only. Do not submit this draft to the legacy product.

## Identity (legacy Store product / draft new product)

| Field | Value |
|---|---|
| Legacy Store app name | `ClearC` (in certification, untouched) |
| Legacy Store ID | `9NJPMG5780LS` |
| Legacy Package/Identity/Name | `isana.ClearC` |
| Proposed new name | `CacheSluice` (not yet reserved) |
| Draft Package/Identity/Name | `isana.CacheSluice` (placeholder, must match Partner Center after reservation) |
| Publisher | `CN=16CBEB3E-CA4A-4125-AB75-6AA1686BEC7D` |
| Publisher display name | `isana` |
| Category | Utilities |
| Pricing | Free |
| Age rating | Everyone / 3+ (no user-generated content, no ads, no purchases) |

## Listing text (English)

**Name:** CacheSluice — Cache Cleaner  
**Short description (≤ 270 chars):** Open-source Windows cache cleaner with read-only preview, protected user data, and no telemetry. Press 1 to preview, 2 for standard cleanup, 3 for deep cleanup, 4 to exit.

**Description:**

CacheSluice frees space on your Windows C: drive by removing regenerable caches from browsers, GPU drivers, development tools, game launchers, communication/media apps, and Windows temporary/diagnostic files.

It is designed to be conservative:
- Press 1 to preview, 2 for standard cleanup, 3 for deep cleanup, 4 to exit. Only the number keys are used; there are no ads, upsells, or bundled software.
- Chat histories, editing drafts/projects, game saves, browser cookies/logins, Office/OneNote documents, project sources, and Windows install/repair data are never automatically deleted.
- Running applications cause their cache rules to be skipped; locked files are skipped rather than force-unlocked. CacheSluice never kills processes or elevates itself.
- No network access, no telemetry, no accounts. Reports do not include your computer name or user name.
- Open source under MIT; the Windows executable is built from the public repository by GitHub Actions.

**What it does not do:** it does not install services, change startup entries, edit the registry, run external cleaning tools, or download anything. It only processes the C: drive; administrator-only items are skipped unless the app is elevated by the user (Store apps cannot auto-elevate).

**Permissions:** `runFullTrust` is required because clearing application caches means reading/removing files under the user's AppData and other Windows locations. No network capability is declared.

## Listing text (中文)

**名称：** CacheSluice — 缓存清理  
**简短描述：** 开源 Windows C 盘缓存清理工具：支持只读预览、保护用户数据、无遥测。按 1 预览、2 标准清理、3 深度清理、4 退出。

**描述：**

CacheSluice 清理 C 盘中可再生的缓存，包括浏览器、显卡驱动、开发工具、游戏启动器、通讯/媒体应用以及 Windows 临时/诊断文件。

它刻意保持保守：
- 按 1 只读预览、2 标准清理、3 深度清理、4 退出；只输入数字键。无广告、无捆绑、无内购。
- 聊天记录、剪辑草稿/项目、游戏存档、浏览器 Cookie/登录、Office/OneNote 文档、项目源码、Windows 安装/修复数据永不自动删除。
- 相关应用运行时自动跳过对应缓存；锁定文件跳过，不强制解锁；不结束进程、不自动提权。
- 不联网、无遥测、无账号；报告不记录计算机名或用户名。
- MIT 开源；Windows 可执行文件由 GitHub Actions 从公开仓库构建。

**权限说明：** 需要 `runFullTrust`，因为清理应用缓存要读取/删除用户 AppData 等位置的文件；不声明网络能力。

## Assets

- Store logo 300x300: `assets/cache-sluice-logo-300.png`
- Package icons: `msix/Assets/` generated from `assets/cache-sluice-icon.png`
- Screenshots: `store/screenshots/` (not yet added) — 1–3 images at 1366x768 or larger (prefer 1920x1080), showing the menu and a preview/result; do not include personal file names, chat/draft content, or user names.
- Privacy policy: https://github.com/dxin404/CacheSluice-c-drive-cleaner/blob/main/PRIVACY.md
- Support: https://github.com/dxin404/CacheSluice-c-drive-cleaner/issues
- Source: https://github.com/dxin404/CacheSluice-c-drive-cleaner

## Certification notes

- Category: Utilities. Free app. No ads, no in-app purchases, no telemetry.
- Explain in "Notes to tester": choose `1` to preview, `4` to exit; the app only cleans C: caches and never touches chat/draft/save data; no network; no admin required.
- `runFullTrust` justification: needed to clean user-level application caches in AppData/Local, AppData/Roaming and ProgramData; the app does not install services/startup entries or change system settings.
- Console UI: the app opens a console window with the 1/2/3/4 menu. If certification asks for a windowed UI, a minimal GUI wrapper can be added while keeping the same actions.

## Submission checklist

- [x] Partner Center product created and name reserved (`CacheSluice`, Store ID `9NJPMG5780LS`).
- [x] `msix/Package.appxmanifest` Identity/Publisher updated to the Partner Center values.
- [x] MSIX rebuilt from the updated manifest (unsigned; Store signs).
- [x] MSIX uploaded and validated (`CacheSluice-1.0.0-x64.msix`, 364.4 KB).
- [x] Pricing set to free; listing text, screenshot, privacy/support URLs, developer/copyright filled.
- [x] Age rating questionnaire completed (IARC 3+ / Microsoft Store 3+); IARC terms accepted.
- [x] `runFullTrust` restricted-capability justification submitted (495 characters).
- [x] **Submitted for certification 2026-12-15** — status: certification/pre-processing; up to 3 business days.
- [ ] Wait for certification; fix any failures; resubmit if needed.
- [ ] After publication: add Store link to README; keep portable exe clearly separate (unsigned unless later signed).
- [ ] Optional: add Simplified Chinese Store listing.
