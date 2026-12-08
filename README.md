# ATP

ATP 是桌面视频播放器，支持搜索、分类、选集、续播和线路切换。在线搜索使用可可影视，也支持添加本地文件夹和 M3U 片库。

在线电影和电视剧分类页支持按国家/地区、类型、年份组合筛选。海报显示片源提供的豆瓣评分。综艺等频道按片源提供的选项显示筛选条件。

## Windows、Android 和 iPadOS 1.3.0

- Windows 安装器会联网下载依赖，并在本机生成 `ATP.exe`。[下载 Windows 安装器](https://github.com/893268818-cloud/ATP-Open/releases/download/v1.3.0-windows-mobile/ATP-1.3.0-Setup.exe)
- Android 提供手机和平板使用的测试 APK。[下载 Android APK](https://github.com/893268818-cloud/ATP-Open/releases/download/v1.3.0-windows-mobile/ATP-1.3.0-Android.apk)
- iPadOS 提供 Xcode 工程和构建说明。安装到实体 iPad 需要 Apple 签名。[iPadOS 工程和构建说明](https://github.com/893268818-cloud/ATP-Open/blob/windows-mobile-1.3.0/mobile/README.md#ipados)

[发布说明和完整源码](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.3.0-windows-mobile)

## Apple TV

[Apple TV 工程](tvOS/ATP-TV.xcodeproj)使用 SwiftUI 和 AVKit，最低支持 tvOS 17。Apple TV 直接访问在线片源，使用遥控器搜索、筛选、切换线路和选集。默认自动检测同一集的线路，播放失败或持续缓冲时尝试换线。也可以在详情页手动固定播放线路。

在 Xcode 打开工程并选择 ATP-TV 方案，可以在 Apple TV 模拟器中运行。安装到实体 Apple TV 时，先在 Xcode 的 Device Hub 配对设备，然后为 ATPTV 目标选择自己的签名团队，选择电视并运行。只支持片源提供的可直接播放地址，遇到不兼容的线路可返回选集并更换线路。操作和验证记录见 [Apple TV 项目文档](docs/AppleTV版/01技术设计方案.md)。

## 安卓电视

[安卓电视工程](androidTV)适用于 Android TV 和 Google TV，最低系统版本为 Android TV 7.0。用方向键搜索、筛选、选集、切换播放线路或从播放记录续播。应用直接读取在线片源。

用 JDK 17、Android SDK 36 和 Build Tools 37.0.0 构建。连接已授权的电视后，可用 ADB 安装调试包。

```sh
./androidTV/gradlew -p androidTV :app:assembleDebug
adb install -r androidTV/app/build/outputs/apk/debug/app-debug.apk
```

用法和验证记录见 [安卓电视项目文档](docs/安卓电视版/01技术设计方案.md)。

## macOS

在 [最新发布](https://github.com/893268818-cloud/ATP-Open/releases/latest) 下载对应的安装镜像。应用需要 macOS 14 或更新版本。

| Mac 处理器 | 安装镜像 |
| --- | --- |
| Apple 芯片 | 文件名包含 `macOS-arm64` |
| Intel 处理器 | 文件名包含 `macOS-x86_64` |

打开镜像后，把 `ATP.app` 拖进「应用程序」。在终端用当前架构的 Homebrew 安装播放和下载组件。

```sh
brew install mpv aria2 ffmpeg
```

发布镜像内的 App 使用临时签名，未提交 Apple 公证，首次打开时可能受到 macOS 的应用验证限制。

点顶栏的「下载」可粘贴链接，或在在线详情和播放页打开当前剧集的下载。HTTP/HTTPS 文件直链和磁力链接由 aria2 下载，HLS 分段视频由 FFmpeg 保存为 MKV。默认保存到 `~/Downloads/ATP`，下载前可修改位置。可以关闭下载窗口继续使用 ATP，退出应用会结束进行中的下载。

在线播放默认开启「自动选线」，每批同时检查最多三条同集线路，先播放最早通过网页检查并拿到媒体地址的线路。播放失败或连续缓冲 10 秒后，自动尝试另一条线路并恢复同集进度。关闭自动选线后，可在「线路」菜单固定手选的线路。

用与目标 Mac 处理器架构一致的 Python 3.12 从源码重建。构建后用 `file dist/ATP.app/Contents/MacOS/ATP` 确认架构。

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt pyinstaller==6.22.3 pillow==13.0.0
.venv/bin/python -m PyInstaller --noconfirm ATP-mac.spec
```

生成的 `dist/ATP.app` 使用打包机器的架构。片库和续播记录保存在 `~/Library/Application Support/ATP`。下载模块的 [前端接口契约](docs/离线下载/03前端接口契约.md) 记录网页与桌面窗口的动作。

## Windows 下载运行

在 [Windows v1.0.1 发布页](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.0.1) 下载并运行 `ATP-Setup.exe`。首次安装需要联网下载固定版本的依赖并在当前电脑上生成 `ATP.exe`。安装完成后，可以从 Windows 开始菜单启动 ATP。片库和续播记录保存在 `%LOCALAPPDATA%\ATP`。

## Windows 从源码重建

从发布页下载源码或克隆仓库。使用 64 位 Windows 和 64 位 Python 3.13.16。在源码目录打开 PowerShell，运行下面的命令。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Setup HLS Player.ps1" -BuildDependencies
.\.venv\Scripts\python.exe -m unittest discover -s tests -q
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm ATP.spec
```

构建产物位于 `dist\ATP.exe`。初始化需要联网安装 Python 依赖，也会下载并校验固定版本的 mpv。用法和项目结构见[项目文档](server/README.md)。

Windows x64 的 Python 3.13 构建使用带校验值的 [wheel 下载清单](requirements-windows-x64.txt)。更新 `requirements-build.txt` 后，在此环境运行 `tools/lock_build_wheels.py` 重新生成清单。

在 Git 工作副本中运行 `tools/build-public-installer.ps1`，可以从当前提交生成公开安装器。

## 许可证

ATP 自有源码使用 [MIT 许可证](LICENSE)。仓库中的 [hls.js 1.6.2](https://github.com/video-dev/hls.js/tree/v1.6.2) 及其原作者声明遵循 [Apache 2.0](server/static/vendor/APACHE-2.0.txt)，见[随附声明](server/static/vendor/hls.LICENSE.txt)。

macOS 镜像包含 PySide6、Qt 和 Qt WebEngine。第三方许可和源码见 [Qt for Python](https://doc.qt.io/qtforpython-6/licenses.html)、[Qt 源码档案](https://download.qt.io/archive/qt/6.12/)和 [Qt WebEngine 许可证](https://doc.qt.io/qt-6/qtwebengine-licensing.html)。

公开安装器在本机从上游下载 Python、Qt/PySide6、mpv 和其余依赖。安装的第三方组件保留各自的许可证。
