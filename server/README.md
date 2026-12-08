# ATP 桌面程序

双击 `ATP.exe` 启动。单文件版已内置 Python、Qt WebEngine 和 mpv。放在原项目目录运行会沿用现有的 `data` 目录，单独复制到其他目录运行时会把数据保存在 `%LOCALAPPDATA%\ATP`。

macOS 使用 `ATP.app`。Mac 构建、播放和下载组件见[项目首页](../README.md#macos)。

程序是一个窗口，分两页：

- **片库页**：首页、搜索、详情、选集、片源管理，界面由 Qt WebEngine 显示 `server/static`。
- **播放页**：内置 mpv 播放器，支持 MKV、HEVC 等全部格式。快捷键：`Esc` 返回片库，`空格` 暂停，`← →` 快退/快进 10 秒，`Ctrl+→` 下一集，`F11` 全屏。看完一集 3 秒后自动播下一集。

首次启动即可按片名在线搜索。已有安装升级时会移除旧版自动添加的示例片库。

首页展示可切换的电影推荐，以及热播电视剧、动漫和综艺纪录。顶栏的电影、电视剧、动漫、综艺·纪录和短剧各有独立推荐页。片单来自同一个在线片源，卡片可以打开详情并播放。本地电影和电视剧仍可从对应分类页进入。

短剧推荐先显示排行榜，并跳过片源没有标注更新状态的条目。搜索仍能找到这类作品。在线详情页提供「打开来源网页」入口，片源没有提供剧集时会显示提示。

后端（FastAPI + SQLite）在程序进程内启动，只监听 127.0.0.1 上的随机端口。每次启动都会生成随机令牌，本机其他程序无法调用接口。添加片源时使用 Windows 原生的文件夹和文件选择框。

## 源码环境

在项目目录打开 PowerShell，运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Setup HLS Player.ps1"
```

脚本会创建 `.venv` 并安装运行依赖。如果目录中没有 mpv，脚本会使用源码复现包内的压缩包，或下载并校验固定版本的 mpv。

- 入口：`desktop.py`。旧的单窗口播放器 `app.py` 仍可单独运行。
- 数据：`data\library.sqlite3` 存片库索引，`data\progress.sqlite3` 存续播进度（与 `app.py` 共用），`data\app.log` 是日志。
- 测试：`.\.venv\Scripts\python.exe -B -m unittest discover -s tests -v`
- 桌面播放联调可运行 `.\.venv\Scripts\python.exe -B -m tests.smoke_desktop`。需要 Windows 桌面会话，会短暂打开片库窗口。
- 只调试后端：`.\.venv\Scripts\python.exe -B -m server`，然后打开 http://127.0.0.1:8765/docs 查看接口文档。

**注意**：项目路径不要太深。PySide6 插件路径超过 Windows 260 字符限制时，Qt 会报“Could not load the Qt platform plugin "windows"”。

## 构建 EXE

在源码目录运行以下命令，生成 `dist\ATP.exe`。初始化会使用 `requirements-build.txt` 中固定的运行和打包依赖。修改字标后，先运行 `tools/make_atp_icon.py` 重新生成 PNG 和 ICO。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\Setup HLS Player.ps1" -BuildDependencies
.\.venv\Scripts\python.exe -m PyInstaller --noconfirm ATP.spec
```

## 架构

```
片库页（Qt WebEngine）
   │  REST JSON
   ▼
desktop.py ── 窗口、mpv 播放页、网页动作桥接、进程内启动后端
main.py ── 路由、令牌校验、安全响应头、静态页面
   ├─ search.py   召回（FTS5 trigram + LIKE + 同音拼音）→ 打分 → 分面 → 分页
   ├─ indexer.py  后台单线程扫描，增量合并 title / episode，删除已消失条目
   │    └─ providers.py  FolderProvider（目录 + NFO + 海报）/ PlaylistProvider（扩展 M3U）
   ├─ relay.py    同源 HLS 中继（仅限 HMAC 签名地址）
   └─ db.py       SQLite WAL，版本化迁移（PRAGMA user_version）
```

数据模型：`source`（来源）→ `episode`（可播放条目，含季/集号与排序键）→ `title`（按规范化片名合并，多来源同名自动归并）；`progress` 以播放地址为键，与桌面端 `ResumeStore` 一致。

## 搜索

| 输入 | 命中方式 |
| --- | --- |
| `谷雨`、`谷` | 片名子串（1～2 字走 LIKE，3 字以上走 FTS5 trigram 索引） |
| `guyu` / `gy` | 拼音全拼 / 首字母（pypinyin，入库时预计算） |
| `谷语` | 同音字容错：输入法选错字时按拼音匹配，打 0.6 折 |
| `Grain Rain` | 原名（NFO 的 `originaltitle`） |
| `家庭` | 题材；简介里的词也能搜到，但权重最低 |
| `谷雨 第3集`、`gy ep3`、`S01E03` | 拆出集数，结果卡片带「直达」按钮，回车直接播放该集 |
| 无结果 | 返回「你要找的是 …？」纠错建议 |

多个关键字可用空格、逗号或顿号分开，每个词都需要匹配。本地搜索沿用片名、拼音、题材和简介的排序规则。在线候选会结合片名、演员、题材和简介匹配，并把精准片名放在前面。

单个关键词常规匹配无结果时，会尝试按片名的同音字、错字和漏字寻找，并在下拉候选和在线结果中标注「模糊匹配」。例如「彪和狼」可以找到《JOJO的奇妙冒险 飙马野郎》。

**搜索预览**：输入时会分组显示本地片库和在线片源的候选。下拉框支持键盘选择，并显示片源提供的海报、类型和简介。空输入时显示最近搜索和热门搜索。直接按 Enter 查看全部搜索结果，使用 ↑↓ 选择后按 Enter 打开对应影片。按 `/` 或 `Ctrl+K` 聚焦搜索框。

提交关键词后，搜索结果页会同时查询本地片库和在线片源，可以按剧集、电影、动漫、综艺纪录和短剧筛选，两边的结果一起计数。每页最多显示 12 部，可以点页码换页。题材和年份筛选用于本地片库。

本地结果会在在线片源响应前显示。在线搜索失败时，可以继续操作本地结果，并单独重试在线搜索。推荐页会先显示上一次成功加载的片单，等待刷新结果。

在线详情页显示片源提供的海报、剧情、导演、主演和播出信息。长剧集列表支持按集名筛选，并显示各集的已播时间。在线观看沿用原播放器的续播记录，剧集可用性取决于在线来源和当前网络。

首页顶部的「继续观看」汇总本地和在线播放记录。点击最近观看的在线影片，会重新核对可用线路和剧集，并接着原进度播放。某一集已播完时，会尝试打开下一集。

在线详情按片源网页的线路面板分别显示选集。片源明确标明总集数时，会排除出现超范围集号的线路，并优先展示剧集较齐全的线路。切换线路后，选集、上一集和下一集都使用所选线路。

播放页的「线路」菜单可重试当前线路，或挑选有本集的其他线路。自动换线默认开启，线路加载或播放失败后，每集最多自动尝试三条备用线路。手动或自动切换时会接续最近确认的播放进度。返回详情后会保留所选线路。
**悬停预览**：在卡片上停留 0.55 秒会弹出预览卡，静音播放第一集或续播集，从 15% 处开始，跳过片头。

## API

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/search/suggest?q=` | 边输边搜，最多 20 条 |
| GET | `/api/search?q=&kind=&genre=&year=&sort=&page=&size=&include_online=` | 完整搜索，带分面统计和分页。`include_online=true` 会在关键词搜索中加入在线片源。`sort` 可选 relevance / added / year / rating / name |
| GET | `/api/online/search?q=` | 按片名查询原播放器的在线来源 |
| GET | `/api/online/titles/{id}?name=&line=` | 在线影片资料、可选线路、所选线路的剧集与观看进度 |
| GET | `/api/online/recommendations/{category}` | 首页或分类推荐片单，支持 `home`、`movies`、`series`、`anime`、`variety`、`shorts` |
| GET | `/api/home` | 本地片库的继续观看、最近添加和题材分组 |
| GET | `/api/titles/{id}` | 详情、剧集列表与进度，`resume` 为该播哪一集（看完自动跳下一集） |
| GET | `/api/titles/{id}/poster` | 海报：本地图 / 远程 URL 重定向 / 生成 SVG 占位 |
| GET | `/api/episodes/{id}` | 播放信息：`address`、`resume`、上一集 / 下一集 |
| GET | `/api/episodes/{id}/stream` | 本地文件走 Range 流式传输，远程地址 307 跳转 |
| GET | `/api/episodes/{id}/relay.m3u8` | 同源中继入口 |
| PUT | `/api/episodes/{id}/progress` | `{seconds, duration}`，同步写入桌面端进度库 |
| DELETE | `/api/titles/{id}/progress` | 清除该影片各集的片库进度和桌面续播进度 |
| GET/POST/DELETE | `/api/sources`，POST `/api/sources/{id}/scan` | 片源管理与重新扫描 |

完整的交互式文档在 http://127.0.0.1:8765/docs （OpenAPI）。

## 片源约定

- 目录：`谷雨\Season 1\谷雨 S01E03.mkv`、`谷雨\第3集.mp4`、`某电影 (2020)\某电影.1080p.mkv`。会读取 `tvshow.nfo` / `movie.nfo`（Kodi / Jellyfin 格式）、`poster.jpg`、`fanart.jpg`。
- M3U：`#EXTINF:-1 tvg-logo="海报URL" group-title="剧情/悬疑" x-year="2024" x-overview="简介",谷雨 第1集`。
- 新来源类型：实现 `providers.py` 里的 `Provider.entries(path) -> Iterator[Entry]`，再在 `PROVIDERS` 注册。

## 片库页与窗口的通信

片库页通过 Qt WebChannel 把 `play` 和 `add-source` 动作发给桌面窗口。窗口调用页面里的 `desktopRefresh()` 和 `desktopSourceMessage()` 刷新片库。mpv 播放进度通过 `PUT /api/episodes/{id}/progress` 写回片库。看完的集会标记为已看完，重看时从头开始。

下载动作见[离线下载前端接口契约](../docs/离线下载/03前端接口契约.md)。

## 安全说明

- 只监听本机随机端口，每次启动生成随机令牌（以 HttpOnly Cookie 注入片库页）。
- 本地文件只允许读取已登记来源目录内的文件，防止路径穿越。所有文本都用 DOM 文本节点渲染，有 CSP。
- 中继只转发自己签名过的地址，不是开放代理；它只解决跨域问题，不伪造 Referer 或 Cookie。
