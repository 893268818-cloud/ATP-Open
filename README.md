# ATP

ATP 是 Windows x64 桌面视频播放器，支持搜索、分类、选集、续播和线路切换。

## 下载运行

打开 [最新发布](https://github.com/893268818-cloud/ATP-Open/releases/latest)，下载并运行 `ATP-Setup.exe`。首次安装需要联网下载固定版本的依赖并在当前电脑上生成 `ATP.exe`。安装完成后，可以从 Windows 开始菜单启动 ATP。片库和续播记录保存在 `%LOCALAPPDATA%\ATP`。

在程序的「片源」页可以查看当前版本和发布页。升级时关闭 ATP，再运行新版安装器。安装器替换程序文件，沿用现有片库和观看记录。

## 从源码重建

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

公开安装器在本机从上游下载 Python、Qt/PySide6、mpv 和其余依赖。安装的第三方组件保留各自的许可证。
