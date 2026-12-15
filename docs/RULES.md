# Cleanup rules

This document is generated from `config/rules.json` and `config/guidance.json`. The JSON files are the source of truth.

**Executable rules:** 81 — Standard (S): 30, Deep (D): 51, sensitive (D only, opt-in): 11.  
**Guidance-only items:** 41 — never deleted automatically.

Sensitive rules are marked with `*`. They are excluded from unattended `-Yes` runs unless explicitly included; the menu choice `3` (deep cleanup) is the explicit opt-in. Standard cleanup never runs sensitive rules.

## Executable rules

| ID | Name | Tier | Sensitive | Admin |
|---|---|---|---|---|
| A1 | 用户临时目录（≥7 天；Deep 为 ≥3 天） | S | no | no |
| A2 | Windows / 服务 Temp | S | no | yes |
| A3 | INetCache（≥7 天） | S | no | no |
| A4 | WER 错误报告（≥30 天） | S | no | no |
| A5 | 用户崩溃转储 CrashDumps（>30 天） | D | no | no |
| A6 | 系统转储 Minidump / LiveKernelReports（>30 天） | D | no | yes |
| A9 | Windows Update 下载缓存（>30 天） | D | no | yes |
| C1 | NVIDIA DXCache（Local + LocalLow + PerDriverVersion） | S | no | no |
| C2 | NVIDIA GLCache / 旧 NV_Cache | S | no | no |
| C3 | NVIDIA ComputeCache / OptiXCache（Deep） | D | no | no |
| C4 | NVIDIA App / Overlay CEF 缓存 | S | no | no |
| C5 | NVIDIA App / FrameView 旧日志（>7 天） | D | no | yes |
| C6 | NVIDIA 安装/OTA/Installer2 残留（>30 天） | D | no | yes |
| C7 | AMD 着色器缓存（Local + LocalLow） | S | no | no |
| C8 | AMD 安装/更新残留（>30 天） | D | no | yes |
| C9 | Intel 着色器缓存（存在 Intel GPU 时） | S | no | no |
| C10 | Windows DirectX Shader Cache | S | no | no |
| C11 | Steam 游戏 shadercache（默认仅 C 盘库） | S | no | no |
| C12 | Steam htmlcache | S | no | no |
| C13 | Steam 默认库 HTTP 缓存/旧日志（Deep） | D | no | no |
| C17 | Epic Games Launcher webcache / 旧日志 | S | no | no |
| C18 | Battle.net 缓存 / 旧日志 | S | no | no |
| C19 | Riot Client 缓存 / 旧日志 | S | no | no |
| C20 | Ubisoft Connect 缓存 / 旧日志 | S | no | no |
| C21 | GOG GALAXY 缓存 / 旧日志 | S | no | no |
| C22 | WeGame 缓存 / 旧日志 | S | no | no |
| D1 | Edge 基础缓存 | S | no | no |
| D2 | Edge 深清（SW CacheStorage/ScriptCache + 组件缓存） | D | no | no |
| D3 | 夸克基础缓存 | S | no | no |
| D4 | 夸克深清（PDF 缓存 + remote_resource + 组件缓存）* | D | yes | no |
| D5 | Chrome / Brave / Vivaldi / Chromium 基础缓存 | S | no | no |
| D6 | Firefox 缓存 | S | no | no |
| D7 | Opera 全系列基础缓存（Stable/GX/Beta/Developer） | S | no | no |
| D10 | 浏览器 Crashpad 崩溃转储（>7 天，Deep） | D | no | no |
| D11 | 浏览器组件/扩展 CRX 缓存（Chrome/Brave/Vivaldi/Chromium，Deep） | D | no | no |
| D12 | 浏览器 Service Worker 缓存（Chrome/Brave/Vivaldi/Chromium，Deep） | D | no | no |
| D13 | 浏览器更新器下载缓存（>30 天，Deep） | D | no | no |
| D15 | Firefox 崩溃报告/旧日志（>7 天，Deep） | D | no | no |
| E1 | 剪映主缓存 User Data\Cache | S | no | no |
| E2 | 剪映 CEF/GPU 缓存 | S | no | no |
| E3 | 剪映旧版本程序（Apps 下旧版本）* | D | yes | no |
| E4 | 剪映 CEF Service Worker CacheStorage + 旧日志* | D | yes | no |
| E7 | 哔哩哔哩客户端缓存 | S | no | no |
| E8 | 哔哩哔哩深清（SW CacheStorage + 旧日志） | D | no | no |
| E9 | 哔哩哔哩直播姬缓存 | S | no | no |
| E10 | KOOK 基础缓存 | S | no | no |
| E11 | KOOK 旧日志（>7 天） | D | no | no |
| E13 | 微信 WebView 缓存* | D | yes | no |
| E14 | 腾讯会议 + Androws WebView/CEF 缓存 | D | no | no |
| E15 | 腾讯游戏启动器轮转旧日志（>7 天） | D | no | no |
| E18 | OneDrive 旧日志（>7 天） | D | no | no |
| E19 | EA App CEF 缓存 + 旧日志 | S | no | no |
| E20 | Adobe Media Cache（存在 Adobe 应用时） | D | no | no |
| E21 | Electron 白名单缓存（Discord / Slack）* | D | yes | no |
| E22 | UWP TempState（白名单外系统包跳过） | D | no | no |
| E23 | 应用更新器旧安装包（>30 天）* | D | yes | no |
| E27 | Microsoft Teams 缓存（经典 + 新版 MSIX WebView2；敏感 Deep）* | D | yes | no |
| E28 | Zoom 旧日志（>7 天） | D | no | no |
| E29 | Telegram Desktop 媒体缓存（敏感 Deep）* | D | yes | no |
| E30 | 钉钉缓存/旧日志（敏感 Deep）* | D | yes | no |
| E31 | CapCut 主缓存/CEF 缓存 | S | no | no |
| E32 | CapCut 旧版本 + 旧日志（敏感 Deep）* | D | yes | no |
| E33 | DaVinci Resolve 旧日志（>7 天） | D | no | no |
| E34 | OBS Studio 日志/崩溃转储（>7 天） | D | no | no |
| F1 | pip 下载缓存 | D | no | no |
| F2 | npm / Yarn 全局缓存 | D | no | no |
| F3 | Cargo / Go build / PyTorch 下载缓存 | D | no | no |
| F8 | Go module 缓存（默认 GOMODCACHE） | D | no | no |
| F9 | NuGet HTTP 缓存（v3-cache / plugins-cache） | D | no | no |
| F10 | Gradle 用户缓存（仅 daemon 停止时） | D | no | no |
| F11 | Composer 下载缓存 | D | no | no |
| F12 | Bundler gem 下载缓存 | D | no | no |
| F13 | Rustup 下载/临时缓存 | D | no | no |
| F14 | JetBrains IDE 索引/缓存 | D | no | no |
| F15 | VS Code 家族缓存（Code / Insiders / VSCodium / Cursor；敏感 Deep）* | D | yes | no |
| F16 | Visual Studio 组件/设计器缓存 | D | no | no |
| F17 | Unity 全局下载/包缓存 | D | no | no |
| F18 | Unreal Engine DDC（派生数据缓存） | D | no | no |
| F19 | Docker Desktop 旧日志（>7 天） | D | no | no |
| F20 | Scoop 下载缓存（>7 天） | D | no | no |
| F21 | Chocolatey 旧日志（>7 天，管理员） | D | no | yes |

## Guidance-only items (R/X)

| ID | Name | Tier |
|---|---|---|
| A10 | Delivery Optimization 缓存 | R |
| A11 | WebCache / INetCookies | X |
| A12 | Prefetch / 字体缓存 / Windows Search 索引 | R |
| A7 | 回收站（需显式开关） | R |
| A8 | 缩略图/图标缓存 | R |
| B1 | Windows.old 旧系统 | R |
| B10 | 系统还原点 / 卷影副本 | R |
| B11 | 休眠文件 hiberfil.sys | R |
| B12 | 页面文件 / 交换文件 | R |
| B13 | MEMORY.DMP / 完整内存转储 | R |
| B2 | 升级/重置暂存 | R |
| B3 | WinSxS 组件存储 | R |
| B4 | Windows 更新/安装/排障日志 | R |
| B5 | Windows Installer 缓存 | X |
| B6 | Package Cache | X |
| B7 | 旧驱动包 DriverStore | R |
| B8 | 恢复/备份镜像与厂商救援工具 | R |
| B9 | 来源不明的根目录项 | R |
| C14 | Steam 下载/预载缓存（downloading/temp/depotcache） | R |
| C15 | 游戏存档 / Saved Games / LocalLow 用户数据 / 游戏安装 | X |
| C16 | NVIDIA NGX 运行库/模型（ProgramData） | X |
| C24 | Xbox App / Microsoft Store 游戏数据 | X |
| D14 | 浏览器旧版本程序目录（仅指引） | R |
| D8 | 浏览器身份与站点数据 | X |
| D9 | Arc 浏览器缓存（MSIX 路径需实测，仅指引） | R |
| E17 | Office / OneNote 文档缓存与加载项 | X |
| E36 | WPS Office 备份与缓存 | X |
| E37 | VLC / PotPlayer / MPV 播放器数据 | R |
| E38 | 飞书 LarkShell 数据/缓存 | X |
| E39 | CapCut 草稿/工程/配置 | X |
| E5 | 剪映 ComponentStore | R |
| E6 | 剪映 Projects / Config / MMKV | X |
| F22 | 旧工具链 / 全局包 / 模型缓存（仅指引） | R |
| F24 | 项目目录内缓存（node_modules/.pytest_cache 等） | X |
| F4 | pnpm / conda / Gradle / Maven / NuGet 仓库 | R |
| F5 | Hugging Face 模型缓存 | R |
| F6 | Docker / WSL 虚拟磁盘 | X |
| F7 | JetBrains / Unity / Unreal 项目级缓存 | R |
| W1 | QQ 聊天记录与接收文件（工作区） | X |
| W2 | 微信聊天文件/运行数据（工作区） | X |
| W3 | QQNT 缓存/日志（工作区内） | X |

## Protection summary

- User data (chat histories, drafts/projects, saves, screenshots, browser identities, Office/OneNote files, project sources) is never auto-deleted.
- Rules only target specific cache/log/old-installer directories; no recursive scans of user home roots.
- Running applications cause the relevant rule/target to be skipped; locked files are skipped rather than forced.
- No external cleaner tools, no process termination, no automatic elevation, no registry/service/task changes, no network.
- See `lib/PathGuard.ps1` for the protected-path list and `docs/ARCHITECTURE.md` for the safety model.
