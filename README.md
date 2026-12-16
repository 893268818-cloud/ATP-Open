# ATP

ATP 是视频播放器，支持搜索、分类、选集、续播和线路切换。在线搜索使用可可影视，桌面版也支持添加本地文件夹和 M3U 片库。

在线电影和电视剧分类页支持按国家/地区、类型、年份组合筛选。海报显示片源提供的豆瓣评分。综艺等频道按片源提供的选项显示筛选条件。

选集时，「测速优选」会并行检测最多四条包含同一集的线路，优先播放最先返回可用媒体的线路。手动选线立即生效。桌面播放栏仍可独立开启或关闭失败自动换线。

## Android 和 iPadOS

移动端可以直接连接在线片源，支持搜索、分类、播放、手动换线和自动测速，观看记录保存在当前设备。Android 和 iPadOS 的工程及构建步骤见[移动端文档](mobile/README.md)。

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

用与目标 Mac 处理器架构一致的 Python 3.12 从源码重建。构建后用 `file dist/ATP.app/Contents/MacOS/ATP` 确认架构。

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt pyinstaller==6.22.3 pillow==13.0.0
.venv/bin/python -m PyInstaller --noconfirm ATP-mac.spec
```

生成的 `dist/ATP.app` 使用打包机器的架构。片库和续播记录保存在 `~/Library/Application Support/ATP`。下载模块的 [前端接口契约](docs/离线下载/03前端接口契约.md) 记录网页与桌面窗口的动作。

## Windows 下载运行

在 [Windows v1.0.1 发布页](https://github.com/893268818-cloud/ATP-Open/releases/tag/v1.0.1) 下载并运行 `ATP-Setup.exe`。首次安装需要联网下载固定版本的依赖并在当前电脑上生成 `ATP.exe`。安装完成后，可以从 Windows 开始菜单启动 ATP。片库和续播记录保存在 `%LOCALAPPDATA%\ATP`。

在程序的「片源」页可以查看当前版本和发布页。升级时关闭 ATP，再运行新版安装器。安装器替换程序文件，沿用现有片库和观看记录。

Windows 版也可以从顶栏、在线详情或播放页打开下载面板。安装器会尝试从上游获取 aria2 和 FFmpeg。源码构建时，可以先运行 `tools/install-download-tools.ps1`，把这两个下载工具加入本机打包。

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

ATP 自有源码使用 [MIT 许可证](LICENSE)。仓库中的 [hls.js 1.6.2](https://github.com/video-dev/hls.js/tree/v1.6.2) 及其原作者声明遵循 [Apache 2.0](server/static/vendor/APACHE-2.0.txt)，见[随附声明](server/static/vendor/hls.LICENSE.txt)。

macOS 镜像包含 PySide6、Qt 和 Qt WebEngine。第三方许可和源码见 [Qt for Python](https://doc.qt.io/qtforpython-6/licenses.html)、[Qt 源码档案](https://download.qt.io/archive/qt/6.12/)和 [Qt WebEngine 许可证](https://doc.qt.io/qt-6/qtwebengine-licensing.html)。

公开安装器在本机从上游下载 Python、Qt/PySide6、mpv 和其余依赖。安装的第三方组件保留各自的许可证。
