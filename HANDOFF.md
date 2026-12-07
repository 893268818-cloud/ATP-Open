# Windows HLS 播放器开发交接

交接日期 2026-12-07。项目是可直接继续开发的 Python 桌面播放器。当前支持按片名搜索、选择剧集、导入本地视频文件夹和 M3U 片库，以及粘贴 HTTP(S) 播放地址。播放支持暂停、拖动进度条和关闭后续播。

## 在新电脑上运行

在 Windows x64 上解压 ZIP，在 `hls-player` 目录打开 PowerShell。需要已安装的 64 位 Python 3.10–3.14，已验证 Python 3.14.8。初始化时需要访问 Python 包索引和 GitHub Releases。Windows 自带的 `curl.exe` 和 `tar.exe` 用于下载和解压播放组件。

```powershell
powershell.exe -NoProfile -File ".\Setup HLS Player.ps1"
```

安装完成后双击 `Start HLS Player.cmd`。开发时也可从项目目录运行 `.\.venv\Scripts\python.exe -B app.py`，这样启动错误会显示在终端里。Python 未加入 PATH 时，在初始化命令后追加 `-Python "D:\实际路径\python.exe"`。

初始化脚本在项目目录创建 `.venv` 和 `runtime\mpv`，固定 PySide6 6.12.0 和 mpv 20261204，并校验 mpv 压缩包的 SHA-256。若公司电脑需要使用本地下载的 mpv 压缩包，可用 `-MpvArchive "D:\实际路径\mpv-x86_64-20261204-git-97f1d50712.7z"` 传入同一版本。脚本中的下载链接和校验值是版本依据。

首次启动会创建 `data\progress.sqlite3`。交接包省略原电脑的续播进度、导入路径、临时播放 URL、浏览器数据和运行时，适合用作全新的工作副本。

## 代码入口

| 文件 | 职责 |
| --- | --- |
| `app.py` | 播放窗口、拖动进度、播放状态、进度保存和关闭顺序 |
| `library_panel.py` | 搜索和剧集列表，使用后台任务，快速重复搜索时只保留最新的待处理请求 |
| `media_catalog.py` | 本地视频目录和 M3U 片库、片名和集数解析、公开测试样片 |
| `keke_online.py` | 本地无命中时从当前在线来源的公开页面搜索、列出剧集并缓存元数据 |
| `online_playback.py` | Qt WebEngine 打开当前来源的剧集页面，待其播放器就绪后读取公开给网页播放器的地址 |
| `mpv_player.py` | 将 mpv 嵌入窗口，通过 Windows 命名管道发送 JSON 指令和接收播放事件 |
| `resume_store.py` | SQLite 进度存储，支持从早期地址键迁移到稳定的剧集键 |
| `tests/` | 独立测试库和 Windows 桌面播放检查 |

标题搜索优先显示本地结果。本地无命中时才查在线来源，选中影片后可以查看剧集。在线来源依赖该站点的网页结构和网络可达性，页面、地区限制或访问流程变化都可能影响搜索或播放。当前搜索框文案是「输入电影或电视剧片名」，在线结果使用通用界面文案。播放地址按每次选择解析，在线剧集以稳定集数键记录播放进度。

mpv 的加载状态根据播放列表条目 ID 和加载代数核对，旧加载结果不会覆盖新选择。定位完成后才保存已确认的播放位置。关闭窗口时会停止定时器、清理在线页面、保存进度并关闭 mpv。

## 在公司电脑上验证

在项目目录运行。第二条需要 Windows 桌面会话，会短暂打开播放器窗口。

```powershell
.\.venv\Scripts\python.exe -B -m unittest discover -s tests -v
.\.venv\Scripts\python.exe -B -m tests.smoke_playback
```

第一条检查续播兼容、片库导入排序和在线页面解析。第二条在本机生成带测试图和音轨的 HLS 分片，在本机回环地址提供给播放器，验证按片名选集、拖动、暂停、关闭和粘贴地址恢复进度。两个检查都使用独立的临时数据库。

联网功能可手工复验。此前在原电脑验证过《谷雨》第 1、2 集和《两京十五日》第 3 集。当前网络无法访问在线来源时，可用本地验证命令检查 HLS 播放。

## 交给 Codex

把解压后的 `hls-player` 设为项目目录。可以直接发这句话给公司 Codex。

> 请先读 HANDOFF.md，初始化并跑通里面的两个检查。现有项目是 Windows PySide6 + mpv 播放器，后续改动基于这套源码。我接下来会给你新的开发需求。
