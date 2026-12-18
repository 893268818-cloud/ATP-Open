# ATP

ATP 是一款面向 macOS、Apple TV、Android TV 与 Windows 的开源影音播放器，支持在线片源搜索、全景影院详情、多路清晰度与网速优选、去插播广告、顶部黑边跑马灯屏蔽、离线下载以及本地文件夹 / NAS SMB 片库播放。

## 界面预览

### 沉浸式液态玻璃首页
![ATP 首页](docs/screenshots/mac-home.jpg)

### 全景影院详情页（高清背景 · ClearLogo · 16:9 分集剧照 · 演职员墙）

| 剧集详情与分集剧照 | 电影详情与演职员墙 |
| :---: | :---: |
| ![剧集详情](docs/screenshots/mac-detail-series.jpg) | ![电影详情](docs/screenshots/mac-detail-movie.jpg) |

### 原生全屏 / 窗口播控（悬浮液态玻璃控制栏 · 多路优选 · 去广告）
![ATP 原生播放器](docs/screenshots/mac-player.jpg)

---

## 核心特性

- **现代液态玻璃与全景影院界面**：macOS 沉浸式透明标题栏、连续曲率圆角（Squircle）液态玻璃控件、历史前后导航（`⌘[` / `⌘]`）、独立观看记录页与持久化搜索历史。
- **零跳变高速详情加载**：后端长连接复用 + TMDB 单次合并请求与本地磁盘缓存 + 前端悬停/按下意图预取与 1:1 影院骨架屏，消除旧布局向新布局突变。
- **高清晰度 + 高速优先多路侦测**：自动并发解析真实视频分辨率（区分虚标源）与首包延迟/下载速度，优先起播最清晰、最流畅的线路；多码率片源支持底部「画质」手动切换。
- **双重去广告与低占用硬解**：自动过滤 HLS 插播广告片段，并支持 GPU 零拷贝自动识别与遮盖/裁去顶部黑边硬编码跑马灯；默认启用 VideoToolbox 硬件解码、内存缓冲封顶与退回片库即时释放。
- **Apple TV 在线 + 本地 NAS 片库**：支持在线影院增强与家庭局域网 SMB/NAS 片库自动发现、TMDB 元数据刮削、MPVKit 硬件直解及内外挂 ASS/SRT 中文字幕。

---

## macOS

在 [最新发布](https://github.com/893268818-cloud/ATP-Open/releases/latest) 下载安装镜像（需要 macOS 14 或更新版本）。

| Mac 处理器 | 安装镜像 |
| --- | --- |
| Apple 芯片 | 文件名包含 `macOS-arm64` |
| Intel 处理器 | 文件名包含 `macOS-x86_64`（若最新 Release 仅提供 arm64，可参考下方从源码重建或查看 v1.3.0） |

打开 DMG 镜像后将 `ATP.app` 拖入「应用程序」，并在终端安装当前架构的播放与下载依赖：

```sh
brew install mpv aria2 ffmpeg
```

> 发布镜像内的 App 使用临时签名，未提交 Apple 公证，首次打开如提示受限，可在「系统设置 → 隐私与安全性」中允许打开。

- **TMDB 影院增强（可选）**：在 `~/Library/Application Support/ATP/settings.json` 中写入 `{"tmdb_api_key": "你的 TMDB v3 Key"}`（或设置环境变量 `ATP_TMDB_API_KEY`），即可启用全景背景图、透明 ClearLogo、分集 16:9 剧照与演职员头像墙；不配置也可正常使用全部基础功能。
- **离线下载**：点击顶栏「下载」可粘贴链接，或在详情/播放页下载当前剧集。HTTP/HTTPS 直链与磁力链接由 aria2 下载，HLS 分段视频由 FFmpeg 封装为 MKV，默认保存至 `~/Downloads/ATP`。
- **智能选线与去广告**：播放栏默认开启「自动选线」与「去广告」（支持自动过滤插播广告及顶部黑边跑马灯 GPU 遮罩/裁黑边）；窗口与全屏模式下静置 2.5 秒自动隐藏上下控制栏。

### macOS 从源码重建

使用与目标 Mac 架构一致的 Python 3.12：

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt pyinstaller==6.22.3 pillow==13.0.0
.venv/bin/python -m PyInstaller --noconfirm ATP-mac.spec
file dist/ATP.app/Contents/MacOS/ATP
```

片库、缓存与续播记录保存在 `~/Library/Application Support/ATP`。更多桌面端与下载契约见 [桌面界面优化文档](docs/桌面界面优化/01技术设计方案.md) 与 [离线下载前端接口契约](docs/离线下载/03前端接口契约.md)。

---

## Windows、Android 和 iPadOS 1.3.0

- Windows 安装器会联网下载依赖，并在本机生成 `ATP.exe`。[下载 Windows 安装器](https://github.com/893268818-cloud/ATP-Open/releases/download/v1.3.0-windows-mobile/ATP-1.3.0-Setup.exe)
- Android 提供手机和平板使用的测试 APK。[下载 Android APK](https://github.com/893268818-cloud/ATP-Open/releases/download/v1.3.0-windows-mobile/ATP-1.3.0-Android.apk)
- iPadOS 提供 Xcode 工程和构建说明。安装到实体 iPad 需要 Apple 签名。[iPadOS 工程和构建说明](https://github.com/893268818-cloud/ATP-Open/blob/windows-mobile-1.3.0/mobile/README.md#ipados)

[发布说明和完整源码](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.3.0-windows-mobile)

## Apple TV

[Apple TV 工程](tvOS/ATP-TV.xcodeproj)使用 SwiftUI、AVKit、MPVKit 与 AMSMB2，最低支持 tvOS 17，包含**在线片库影院视图**与**本地 NAS / SMB 片库**两大模块：

- **在线片库**：遥控器浏览、筛选、中文/拼音搜索、全景影院详情、自动多路优选、续播与观看记录。
- **本地 NAS 片库**：支持局域网 SMB/NAS 自动发现（Bonjour + 子网探测）、影视文件自动识别与 TMDB 刮削、MPVKit 原生解码（支持 MKV / HEVC / 多音轨）与内嵌 NotoSansSC 字体的 ASS/SRT 字幕渲染。

构建与安装：

1. 如需启用 TMDB 刮削与影院增强，复制 `tvOS/Secrets.xcconfig.example` 为 `tvOS/Secrets.xcconfig`（已加入 `.gitignore`，不会提交）并填入你的 TMDB v3 API Key。
2. 用 Xcode 打开 `tvOS/ATP-TV.xcodeproj`，选择 `ATP-TV` 方案；在实体 Apple TV 运行前，于 Xcode 配对设备并为 `ATPTV` 目标选择自己的签名团队。

详细设计与验证记录见 [Apple TV 在线版文档](docs/AppleTV版/01技术设计方案.md) 与 [Apple TV 本地片库文档](docs/AppleTV本地片库/01技术设计方案.md)。

---

## 安卓电视

[安卓电视工程](androidTV)适用于 Android TV 和 Google TV（最低 Android TV 7.0），支持方向键搜索、筛选、选集、切换线路与播放记录续播。

```sh
./androidTV/gradlew -p androidTV :app:assembleDebug
adb install -r androidTV/app/build/outputs/apk/debug/app-debug.apk
```

详见 [安卓电视项目文档](docs/安卓电视版/01技术设计方案.md)。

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

## 许可证

ATP 自有源码使用 [MIT 许可证](LICENSE)。

- [hls.js 1.6.2](https://github.com/video-dev/hls.js/tree/v1.6.2) 遵循 [Apache 2.0](server/static/vendor/APACHE-2.0.txt)，见 [随附声明](server/static/vendor/hls.LICENSE.txt)。
- Apple TV 端内嵌字幕字体 `NotoSansSC-Medium.otf` 遵循 SIL Open Font License 1.1，见 [LICENSE-NotoSansSC.txt](tvOS/Resources/SubtitleFonts/LICENSE-NotoSansSC.txt)。
- macOS 镜像包含 PySide6、Qt 与 Qt WebEngine，第三方许可见 [Qt for Python](https://doc.qt.io/qtforpython-6/licenses.html) 与 [Qt WebEngine 许可证](https://doc.qt.io/qt-6/qtwebengine-licensing.html)。
