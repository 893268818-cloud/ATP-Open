# ATP

ATP 是 Windows x64 桌面视频播放器，支持搜索、分类、选集、续播和线路切换。

## 下载运行

登录有仓库访问权限的 GitHub 账号，打开 [最新发布](https://github.com/893268818-cloud/ATP/releases/latest)。下载 `ATP.exe` 后双击即可运行。程序已内置 Python、Qt WebEngine 和 mpv。单独运行时，数据保存在 `%LOCALAPPDATA%\ATP`。

## 从源码重建

发布附件中的 `ATP-Source-Kit.zip` 包含同版本源码、固定版本的依赖清单和已经过校验的 mpv 压缩包。使用 64 位 Windows 和 64 位 Python 3.13.16。解压后在源码目录打开 PowerShell，运行下面的命令。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Setup HLS Player.ps1" -BuildDependencies
.\.venv\Scripts\python.exe -m unittest discover -s tests -q
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm ATP.spec
```

构建产物位于 `dist\ATP.exe`。初始化需要联网安装 Python 依赖。如果直接克隆源码，初始化也会下载并校验同版本的 mpv。用法和项目结构见[项目文档](server/README.md)。
