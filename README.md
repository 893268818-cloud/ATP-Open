# ATP — 开源跨平台影院级影音播放器（macOS / Apple TV / Android TV / Windows）

简体中文 | [English](README.en.md) · [项目官网](https://893268818-cloud.github.io/ATP-Open/) · [下载最新版本 (v1.5.0)](https://github.com/893268818-cloud/ATP-Open/releases/latest) · [MIT 许可证](LICENSE)

**ATP** 是一款免费开源的跨平台影音播放器与个人影院片库客户端，覆盖 **macOS（Apple Silicon 原生 Swift + 内置 `libmpv` 硬解）**、**Apple TV（tvOS 原生 SwiftUI + MPVKit + SMB/NAS）**、**Android TV / Google TV** 与 **Windows**。支持在线片源搜索与聚合播放、局域网 NAS / SMB 本地片库刮削、TMDB 全景影院海报墙、多路清晰度与网速优选、HLS 去插播广告、顶部黑边跑马灯屏蔽、片单收藏与离线下载。

> **为什么选择 ATP？** macOS 原生版彻底告别 Chromium / Electron 臃肿外壳，**仅约 35.6 MB 安装包即内置全套 50 个 `libmpv` 解码动态库**，免装 Homebrew 开箱即播，冷启动物理内存仅约 73 MB；Apple TV 版原生直连家庭 SMB / NAS，支持 MKV / HEVC 硬解与 ASS / SRT 中文字幕，是轻量免费的家庭观影与开源影院播放器方案。

---

## 界面预览

### 无框 16:9 全景推荐首页与沉浸式标题栏
![ATP macOS 原生影音播放器无框 16:9 全景推荐首页与继续观看界面](docs/screenshots/mac-home.jpg)

### 全景影院详情页（高清剧照 · ClearLogo · 16:9 分集剧照 · 演职员墙 · 一键收藏）

| 剧集详情与 16:9 分集剧照 | 电影详情与演职员头像墙 |
| :---: | :---: |
| ![ATP 剧集全景影院详情页与 16:9 分集剧照列表](docs/screenshots/mac-detail-series.jpg) | ![ATP 电影全景详情页、收藏按钮与演职员头像墙](docs/screenshots/mac-detail-movie.jpg) |

### 原生窗口 / 全屏播控（液态玻璃悬浮控制栏 · 自动选线 · 去广告 · 跑马灯屏蔽）
![ATP macOS 原生 libmpv 硬件解码播放器与液态玻璃悬浮控制栏](docs/screenshots/mac-player.jpg)

---

## 多平台能力一览

| 平台 | 技术架构 | 在线片源与多路优选 | 本地片库 / NAS SMB | TMDB 影院刮削 | 硬件解码与字幕 | 离线下载 / 收藏 |
| --- | --- | :---: | :---: | :---: | :---: | :---: |
| **macOS**（14+） | 原生 Swift + `WKWebView` + 内置 `libmpv` | 支持（含去广告、跑马灯屏蔽） | 支持本地文件夹与播放列表 | 支持（全景背景、ClearLogo、分集剧照、演职员） | VideoToolbox 硬解，多音轨与内外挂字幕 | 支持收藏夹与离线下载 |
| **Apple TV**（tvOS 17+） | 原生 SwiftUI + AVKit + MPVKit + AMSMB2 | 支持（遥控器影院视图） | 支持局域网 Bonjour / SMB 自动发现与直连 | 支持自动识别刮削与海报墙 | MPVKit 硬解 MKV/HEVC，内嵌中文字体 ASS/SRT | 支持续播与观看记录 |
| **Android TV**（7.0+） | 原生 Kotlin Android TV 应用 | 支持（方向键筛选、选线） | — | — | 系统与流媒体直播 | 支持播放记录续播 |
| **Windows**（x64） | Python 桌面端 + 独立安装器 | 支持 | 支持本地文件夹与片库索引 | — | MPV / 流媒体播放 | 支持离线下载 |

---

## 核心特性

- **极致轻量与低内存架构（macOS 原生版）**：移除 PySide6 与 Chromium（QtWebEngineCore）后，安装包从 `234 MB` 降至约 **`35.6 MB`**（且已内置全部 50 个 `libmpv` 依赖动态库，免装 Homebrew），片库冷启动物理内存仅约 **`73 MB`**，退回片库立即释放视频与显存上下文。
- **Apple 风格沉浸式影院界面**：无 Logo 沉浸式 macOS 透明标题栏、连续曲率圆角（Squircle）液态玻璃控件、无框 16:9 四边渐隐推荐首页、隐藏横向滚动条并带左右双侧动态渐隐、历史前进/后退导航（`⌘[` / `⌘]`）、独立「观看记录」与持久化搜索历史。
- **一键收藏与片单管理**：在线片源与本地片库均支持在详情页一键收藏，持久化写入本地 SQLite，通过顶栏独立「我的收藏」海报墙与首页「我的收藏」横排快速找到想看的内容。
- **零跳变高速详情加载**：后端长连接复用 + TMDB 单次合并请求与本地磁盘缓存 + 前端悬停/按下意图预取与 1:1 影院骨架屏，切换页面与返回首页首帧即显。
- **高清晰度 + 高速优先多路侦测**：自动并发解析真实视频分辨率（区分虚标 4K/蓝光源）与首包延迟/下载速度，优先起播最清晰、最流畅的线路；多码率片源支持播放栏手动切换画质。
- **测速优选与移动端**：「测速优选」会并行检测最多四条包含同一集的线路，优先播放最先返回可用媒体的线路；手动选线立即生效，桌面播放栏仍可独立开关失败自动换线。Android 手机 / 平板与 iPadOS 可直接连接在线片源，支持搜索、分类、播放、手动换线和自动测速，观看记录保存在当前设备。
- **双重去广告与硬解护航**：自动过滤 HLS 插播广告片段，并支持 GPU 零拷贝自动识别与遮盖/裁去顶部黑边硬编码跑马灯；默认启用 VideoToolbox 硬件解码与内存缓冲封顶。
- **Apple TV 家庭 NAS / SMB 影院**：原生支持局域网 SMB/NAS 自动发现（Bonjour + 子网探测）、影视文件自动识别与 TMDB 刮削、MPVKit 硬件直解 MKV/HEVC 多音轨及内嵌中文字体的 ASS/SRT 字幕渲染。

---

## macOS 安装与使用

在 [GitHub Releases 最新版本](https://github.com/893268818-cloud/ATP-Open/releases/latest) 下载安装镜像（需要 macOS 14 Sonoma 或更新版本）。

| Mac 处理器 | 安装镜像 | 说明 |
| --- | --- | --- |
| Apple 芯片（M1 / M2 / M3 / M4，推荐） | `ATP-1.5.0-macOS-arm64.dmg`（约 35.6 MB） | 原生 Swift + 系统 `WKWebView` + **内置全套 `libmpv` 解码库**，免装 Homebrew 开箱即播 |
| Intel 处理器 | 查看 [v1.3.0](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.3.0) 或按下方步骤从源码构建 | 历史 `x86_64` 镜像 |

打开 DMG 镜像后将 `ATP.app` 拖入「应用程序」即可直接观看；如需使用离线下载功能，可按需安装下载工具：

```sh
brew install aria2 ffmpeg
```

> 发布镜像内的 App 使用临时签名，未提交 Apple 公证，首次打开如提示受限，可在「系统设置 → 隐私与安全性」中允许打开。

- **TMDB 影院增强（可选）**：在 `~/Library/Application Support/ATP/settings.json` 中写入 `{"tmdb_api_key": "你的 TMDB v3 Key"}`（或设置环境变量 `ATP_TMDB_API_KEY`），即可启用首页与详情页 16:9 高清背景、透明 ClearLogo、分集 16:9 剧照与演职员头像墙；不配置也可正常使用全部基础功能。
- **离线下载**：点击顶栏「下载」可粘贴链接，或在详情/播放页下载当前剧集。HTTP/HTTPS 直链与磁力链接由 aria2 下载，HLS 分段视频由 FFmpeg 封装为 MKV，默认保存至 `~/Downloads/ATP`。
- **智能选线与去广告**：播放栏默认开启「自动选线」与「去广告」（支持自动过滤插播广告及顶部黑边跑马灯 GPU 遮罩/裁黑边）；窗口与全屏模式下静置 2.5 秒自动隐藏上下控制栏。

### macOS 从源码重建

需要 Xcode 命令行工具、Homebrew `mpv`（仅用于打包内置解码库）与 Python 3.12：

```sh
brew install mpv
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt pyinstaller==6.22.3
./macOS/scripts/build_mac_app.sh
```

片库、收藏、缓存与续播记录保存在 `~/Library/Application Support/ATP`。架构与接口文档见 [macOS 原生架构重构方案](docs/macOS原生架构重构/01技术设计方案.md)、[桌面界面优化文档](docs/桌面界面优化/01技术设计方案.md) 与 [离线下载前端接口契约](docs/离线下载/03前端接口契约.md)。

---

## Apple TV（tvOS）

[Apple TV 工程](tvOS/ATP-TV.xcodeproj)使用原生 SwiftUI、AVKit、MPVKit 与 AMSMB2，最低支持 tvOS 17，包含**在线片库影院视图**与**本地 NAS / SMB 片库**两大模块：

- **在线片库**：遥控器浏览、筛选、中文/拼音搜索、全景影院详情、自动多路优选、续播与观看记录。
- **本地 NAS / SMB 片库**：支持局域网 SMB/NAS 自动发现（Bonjour + 子网探测）、影视文件自动识别与 TMDB 刮削、MPVKit 原生解码（支持 MKV / HEVC / 多音轨）与内嵌 NotoSansSC 字体的 ASS/SRT 字幕渲染。

构建与安装：

1. 如需启用 TMDB 刮削与影院增强，复制 `tvOS/Secrets.xcconfig.example` 为 `tvOS/Secrets.xcconfig`（已加入 `.gitignore`，不会提交）并填入你的 TMDB v3 API Key。
2. 用 Xcode 打开 `tvOS/ATP-TV.xcodeproj`，选择 `ATP-TV` 方案；在实体 Apple TV 运行前，于 Xcode 配对设备并为 `ATPTV` 目标选择自己的签名团队。

详细设计与验证记录见 [Apple TV 在线版文档](docs/AppleTV版/01技术设计方案.md) 与 [Apple TV 本地片库文档](docs/AppleTV本地片库/01技术设计方案.md)。

---

## Android TV / Google TV

[安卓电视工程](androidTV)适用于 Android TV 和 Google TV（最低 Android TV 7.0），支持方向键搜索、筛选、选集、切换线路与播放记录续播。

```sh
./androidTV/gradlew -p androidTV :app:assembleDebug
adb install -r androidTV/app/build/outputs/apk/debug/app-debug.apk
```

详见 [安卓电视项目文档](docs/安卓电视版/01技术设计方案.md)。

---

## Android 手机 / 平板与 iPadOS

移动端可以直接连接在线片源，支持搜索、分类、播放、手动换线和自动测速，观看记录保存在当前设备。Android 和 iPadOS 的工程及构建步骤见[移动端文档](mobile/README.md)。

---

## Windows、Android 与 iPadOS

- **Windows 安装器（1.3.0）**：联网下载依赖并在本机生成 `ATP.exe`。[下载 Windows 安装器](https://github.com/893268818-cloud/ATP-Open/releases/download/v1.3.0-windows-mobile/ATP-1.3.0-Setup.exe)
- **Android 手机 / 平板（1.3.0）**：[下载 Android APK](https://github.com/893268818-cloud/ATP-Open/releases/download/v1.3.0-windows-mobile/ATP-1.3.0-Android.apk)
- **iPadOS（1.3.0）**：提供 Xcode 工程与构建说明（安装到实体 iPad 需要 Apple 签名）。[iPadOS 工程与构建说明](https://github.com/893268818-cloud/ATP-Open/blob/windows-mobile-1.3.0/mobile/README.md#ipados)
- 完整发布说明与源码见 [v1.3.0-windows-mobile](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.3.0-windows-mobile)。

### Windows 从源码重建

使用 64 位 Windows 与 64 位 Python 3.13.16：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Setup HLS Player.ps1" -BuildDependencies
.\.venv\Scripts\python.exe -m unittest discover -s tests -q
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm ATP.spec
```

构建产物位于 `dist\ATP.exe`，详见 [server/README.md](server/README.md)。

---

## 常见问题（FAQ）

<details>
<summary><strong>macOS 版安装后还需要额外安装 Homebrew 或 mpv 吗？</strong></summary>

不需要。自 `v1.5.0` 起，macOS 安装包已将 `libmpv.2.dylib` 及其全部 50 个解码依赖动态库直接重定位并打包进 `ATP.app` 内，拖入「应用程序」即可直接硬解播放。只有当你使用「离线下载」功能时，才需要按需安装 `aria2` 和 `ffmpeg`。
</details>

<details>
<summary><strong>支持哪些常见视频格式、编码和字幕？</strong></summary>

macOS 端与 Apple TV 本地片库均基于 `libmpv / MPVKit`，原生支持 MKV、MP4、MOV、TS、HLS（M3U8）、HEVC（H.265）、H.264、AV1 等常见封装与编码，支持多音轨切换与内封 / 外挂 ASS、SRT 中文字幕。
</details>

<details>
<summary><strong>没有配置 TMDB API Key 能正常使用吗？</strong></summary>

完全可以。所有片源搜索、多路自动选线、去广告、播放、收藏夹、观看记录和离线下载都不依赖 TMDB Key；配置 TMDB v3 API Key 后会额外解锁 16:9 首页与详情全景剧照、透明 ClearLogo、分集剧照与演职员头像墙。
</details>

<details>
<summary><strong>和 Infuse、IINA 等播放器有什么区别？</strong></summary>

IINA 擅长本地单文件播放，Infuse 是成熟的商业多端片库播放器；ATP 的定位是**完全开源（MIT）且轻量免费**的跨端家庭影院播放器，同时打通了 macOS / Apple TV 在线影院增强（智能选线、去广告、跑马灯遮罩、收藏夹）与 Apple TV 局域网 NAS / SMB + TMDB 海报墙，并坚持原生低内存架构。
</details>

---

### Windows 离线 MSI

在已准备好运行依赖的源码目录中，使用 WiX Toolset 6.0.2 和对应版本的 `WixToolset.UI.wixext` 构建。MSI 安装时一次性解包，并允许选择安装目录。

```powershell
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm --distpath build\msi-payload ATP.spec -- --installed
wix extension add WixToolset.UI.wixext/6.0.2
$payload = (Resolve-Path build\msi-payload\ATP).Path
$version = (Get-Content VERSION -Raw).Trim()
wix build tools\home-installer.wxs -arch x64 -culture zh-CN -ext WixToolset.UI.wixext `
    -d "ATPVersion=$version" -bindpath . -bindpath "Payload=$payload" `
    -bindpath "Runtime=$payload\_internal" -pdbtype none -o "dist\ATP-$version-Windows-x64-Offline.msi"
```

## 许可证

ATP 自有源码使用 [MIT 许可证](LICENSE)。
