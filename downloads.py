"""管理 ATP 的链接下载和本地文件交付。"""
from pathlib import Path
import re
import tempfile
from urllib.parse import parse_qs, unquote, urlsplit

from PySide6.QtCore import QProcess, Qt, QUrl
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import (
    QButtonGroup, QDialog, QFileDialog, QGridLayout, QHBoxLayout, QLabel, QLineEdit,
    QPushButton, QScrollArea, QSizePolicy, QStackedWidget, QVBoxLayout, QWidget,
)

from atp_config import find_tool


DOWNLOAD_STYLE = """
QDialog#downloads { background: #121318; }
QDialog#downloads QLabel, QDialog#downloads QLineEdit { color: #ecedf0; }
QDialog#downloads QLabel#downloadMessage { color: #d5c6b4; }
QDialog#downloads QLabel#downloadSection { font-size: 15px; font-weight: 700; }
QDialog#downloads QLineEdit, QDialog#downloads QPushButton {
    background: #1f2129; border: 1px solid #333540; border-radius: 7px;
}
QDialog#downloads QLineEdit#downloadLocation { background: #181a21; color: #b8bac5; }
QDialog#downloads QLineEdit { placeholder-text-color: #aeb1be; }
QDialog#downloads QLineEdit:focus, QDialog#downloads QPushButton:focus { border-color: #f2b35b; }
QDialog#downloads QPushButton:enabled:hover { background: #292b36; }
QDialog#downloads QPushButton:disabled { background: #181a21; color: #7f8290; }
QDialog#downloads QPushButton#startDownload {
    background: #f2b35b; border-color: #f2b35b; color: #211306; font-weight: 700;
}
QDialog#downloads QPushButton#startDownload:enabled:hover { background: #ffc679; }
QDialog#downloads QPushButton#startDownload:focus { border-color: #fff2df; }
QDialog#downloads QPushButton#startDownload:disabled { background: #181a21; border-color: #333540; color: #9a9da9; }
QStackedWidget#downloadTasks { background: #181a21; border: 1px solid #333540; border-radius: 8px; }
QDialog#downloads QLabel#downloadEmpty { color: #aeb1be; }
QDialog#downloads QScrollArea { background: #181a21; border: 0; }
QWidget#downloadRows { background: #181a21; }
QWidget#downloadHeader { background: #1f2129; border-bottom: 1px solid #333540; }
QDialog#downloads QWidget#downloadHeader QLabel { color: #b8bac5; }
QDialog#downloads QPushButton#downloadTask {
    background: #181a21; border: 1px solid transparent; border-bottom-color: #292b34; border-radius: 0; padding: 0;
}
QDialog#downloads QPushButton#downloadTask:hover { background: #22242d; }
QDialog#downloads QPushButton#downloadTask:checked { background: #34291f; }
QDialog#downloads QPushButton#downloadTask:focus { border-color: #f2b35b; }
"""


def link_kind(address: str) -> str:
    """校验用户提交的链接，并识别明确标注的 HLS。"""
    try:
        url = urlsplit(address)
        if any(char.isspace() or ord(char) < 32 for char in address):
            return ""
        if url.scheme == "magnet" and not url.netloc and not url.path:
            for value in parse_qs(url.query).get("xt", []):
                if re.fullmatch(r"urn:btih:(?:[0-9a-f]{40}|[a-z2-7]{32})", value, re.I):
                    return "magnet"
        if url.scheme in {"https", "http"} and url.hostname:
            return "hls" if unquote(url.path).lower().endswith(".m3u8") else "file"
    except ValueError:
        pass
    return ""


def safe_name(text: str) -> str:
    """生成能在目标文件夹中使用的单层文件名。"""
    return re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", text).strip(" .")[:64] or "视频"


class DownloadJob(QProcess):
    """下载到隐藏临时目录，成功后再交付文件。"""

    def __init__(self, address, title, directory, row, status, panel):
        super().__init__(panel)
        self.address = address
        self.title = title
        self.directory = directory
        self.row = row
        self.status = status
        self.panel = panel
        self.kind = link_kind(address)
        self.temporary = None
        self.result = None
        self.cancelled = False
        self.working = False
        self.output = ""
        self.setProcessChannelMode(QProcess.ProcessChannelMode.MergedChannels)
        self.readyReadStandardOutput.connect(self._progress)
        self.finished.connect(self._finished)
        self.errorOccurred.connect(self._process_error)

    def begin(self):
        """启动与链接类型对应的下载程序。"""
        tool = "ffmpeg" if self.kind == "hls" else "aria2c"
        if not (executable := find_tool(tool)):
            package = "ffmpeg" if self.kind == "hls" else "aria2"
            self._end(f"缺少 {tool}，可用 brew install {package} 安装。")
            return
        try:
            if self.temporary is None:
                self.directory.mkdir(parents=True, exist_ok=True)
                self.temporary = tempfile.TemporaryDirectory(prefix=".atp-", dir=self.directory)
        except OSError:
            self._end("无法写入下载位置，请换一个文件夹。")
            return
        self.work = Path(self.temporary.name)
        self.working = True
        self.output = ""
        if self.kind == "hls":
            self.media = self.work / f"{safe_name(self.title)}.mkv"
            args = [
                "-nostdin", "-v", "error", "-xerror", "-progress", "pipe:1", "-nostats", "-n",
                "-rw_timeout", "15000000", "-protocol_whitelist", "http,https,tcp,tls,crypto",
                "-f", "hls", "-i", self.address, "-map", "0:v:0?", "-map", "0:a:0?",
                "-c", "copy", str(self.media),
            ]
            self._status("正在下载 HLS 视频…")
        else:
            args = [
                "--no-conf=true", f"--dir={self.work}", "--seed-time=0", "--summary-interval=1",
                "--show-console-readout=true", "--enable-color=false", "--timeout=15",
                "--connect-timeout=10", "--max-tries=3", "--follow-torrent=false",
                "--follow-metalink=false", "--auto-file-renaming=false",
                "--", self.address,
            ]
            self._status("正在通过 aria2 下载…")
        self.start(executable, args)

    def _progress(self):
        self.output = (self.output + bytes(self.readAllStandardOutput()).decode("utf-8", "replace"))[-2500:]
        if self.kind == "hls":
            results = re.findall(r"out_time=(\d\d:\d\d:\d\d)", self.output)
            if results:
                self._status(f"已写入视频 {results[-1]}")
        else:
            results = re.findall(r"\((\d+%)\)", self.output)
            if results:
                self._status(f"aria2 下载中 · {results[-1]}")

    def _finished(self, code, exit_status):
        if self.cancelled:
            self._end("已取消")
            return
        if code or exit_status != QProcess.ExitStatus.NormalExit:
            self._end("下载失败，链接可能失效、无法访问或格式不受支持。")
            return
        try:
            if self.kind == "hls":
                if not self.media.is_file() or self.media.stat().st_size == 0:
                    raise ValueError("HLS 未生成视频文件。")
                self.result = self._publish_file(self.media)
            elif self.kind == "file":
                files = [path for path in self.work.iterdir() if path.is_file() and not path.name.endswith(".aria2")]
                if len(files) != 1:
                    raise ValueError("下载未生成完整文件。")
                media = files[0]
                with media.open("rb") as stream:
                    prefix = stream.read(1024).decode("utf-8-sig", "ignore").lstrip().lower()
                if prefix.startswith("#extm3u"):
                    media.unlink()
                    self.kind = "hls"
                    self.begin()
                    return
                if media.stat().st_size == 0 or prefix.startswith(("<!doctype html", "<html", "<head")):
                    raise ValueError("链接没有返回可下载的文件。")
                self.result = self._publish_file(media)
            else:
                files = [path for path in self.work.iterdir() if path.suffix != ".aria2"]
                if not files:
                    raise ValueError("磁力链接未生成文件。")
                self.result = Path(tempfile.mkdtemp(prefix=f"{safe_name(self.title)}-", dir=self.directory))
                for path in files:
                    path.rename(self.result / path.name)
        except ValueError as exc:
            self._end(str(exc))
            return
        except OSError:
            self._end("无法保存下载文件，请检查磁盘空间和目录权限。")
            return
        self._end("已完成")

    def _publish_file(self, source: Path) -> Path:
        """预留不重名的目标路径，再在同一个文件系统内移动文件。"""
        number = 1
        destination = self.directory / source.name
        while True:
            try:
                destination.touch(exist_ok=False)
            except FileExistsError:
                number += 1
                destination = self.directory / f"{source.stem} ({number}){source.suffix}"
                continue
            try:
                return source.replace(destination)
            except OSError:
                destination.unlink(missing_ok=True)
                raise

    def cancel(self):
        """取消仍在运行的下载，并清理本次临时文件。"""
        if self.working:
            self.cancelled = True
            self.kill()

    def _process_error(self, error):
        if error == QProcess.ProcessError.FailedToStart:
            self._end("下载程序未能启动，请检查安装。")

    def _status(self, message):
        self.status.setText(message)
        self.row.setToolTip(f"{self.title}\n{message}")
        self.row.setAccessibleName(f"{self.title}，{message}")

    def _end(self, message):
        self.working = False
        if self.temporary is not None:
            self.temporary.cleanup()
            self.temporary = None
        self._status(message)
        self.panel.update_actions()


class DownloadsDialog(QDialog):
    """在固定大小的面板内提交链接并查看任务状态。"""

    def __init__(self, parent):
        super().__init__(parent)
        self.setObjectName("downloads")
        self.setStyleSheet(DOWNLOAD_STYLE)
        self.setWindowTitle("下载")
        self.resize(720, 420)
        self.setMinimumSize(620, 390)
        self.jobs = []
        self.directory = Path.home() / "Downloads" / "ATP"
        self.title = ""
        self.url = QLineEdit()
        self.url.setAccessibleName("下载链接")
        self.url.setPlaceholderText("粘贴文件直链、HLS 链接或磁力链接")
        self.url.textEdited.connect(self._clear_title)
        self.url.returnPressed.connect(self.submit)
        self.location = QLineEdit(str(self.directory))
        self.location.setObjectName("downloadLocation")
        self.location.setAccessibleName("保存位置")
        self.location.setReadOnly(True)
        self.location.home(False)
        choose = QPushButton("选择位置…")
        choose.clicked.connect(self._choose_directory)
        self.add_button = QPushButton("开始下载")
        self.add_button.setObjectName("startDownload")
        self.add_button.clicked.connect(self.submit)
        form = QGridLayout()
        form.setHorizontalSpacing(12)
        form.setVerticalSpacing(10)
        form.setColumnStretch(1, 1)
        for row, (name, field, action) in enumerate((
            ("链接", self.url, self.add_button),
            ("保存到", self.location, choose),
        )):
            label = QLabel(name)
            label.setBuddy(field)
            form.addWidget(label, row, 0)
            field.setFixedHeight(38)
            form.addWidget(field, row, 1)
            action.setFixedSize(112, 38)
            form.addWidget(action, row, 2)
        self.message = QLabel()
        self.message.setObjectName("downloadMessage")
        self.message.setTextFormat(Qt.TextFormat.PlainText)
        self.message.setWordWrap(True)
        self.message.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Fixed)
        self.message.setFixedHeight(32)
        self.task_items = QButtonGroup(self)
        self.task_items.buttonToggled.connect(self.update_actions)
        body = QWidget()
        body.setObjectName("downloadRows")
        self.task_rows = QVBoxLayout(body)
        self.task_rows.setContentsMargins(0, 0, 0, 0)
        self.task_rows.setSpacing(0)
        self.task_rows.addStretch()
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setWidget(body)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarPolicy.ScrollBarAlwaysOff)
        header = QWidget()
        header.setObjectName("downloadHeader")
        header.setFixedHeight(34)
        self._task_columns(header, "任务", "状态")
        task_list = QWidget()
        rows = QVBoxLayout(task_list)
        rows.setContentsMargins(0, 0, 0, 0)
        rows.setSpacing(0)
        rows.addWidget(header)
        rows.addWidget(scroll, 1)
        self.cancel_button = QPushButton("取消下载")
        self.cancel_button.clicked.connect(self._cancel_selected)
        self.open_button = QPushButton("打开位置")
        self.open_button.clicked.connect(self._open_selected)
        self.cancel_button.setMinimumWidth(96)
        self.open_button.setMinimumWidth(96)
        footer = QHBoxLayout()
        footer.setSpacing(10)
        footer.addStretch()
        footer.addWidget(self.cancel_button)
        footer.addWidget(self.open_button)
        self.tasks = QStackedWidget()
        self.tasks.setObjectName("downloadTasks")
        self.tasks.setContentsMargins(1, 1, 1, 1)
        empty = QLabel("暂无下载任务")
        empty.setObjectName("downloadEmpty")
        empty.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.tasks.addWidget(empty)
        self.tasks.addWidget(task_list)
        layout = QVBoxLayout(self)
        layout.setContentsMargins(22, 20, 22, 18)
        layout.setSpacing(8)
        layout.addLayout(form)
        task_heading = QHBoxLayout()
        task_heading.setSpacing(16)
        task_label = QLabel("下载任务")
        task_label.setObjectName("downloadSection")
        task_heading.addWidget(task_label)
        task_heading.addWidget(self.message, 1)
        layout.addLayout(task_heading)
        layout.addWidget(self.tasks, 1)
        layout.addSpacing(6)
        layout.addLayout(footer)
        self.update_actions()

    @staticmethod
    def _task_columns(row, title, status):
        """用原生控件展示任务和状态，保留固定列宽与键盘选中状态。"""
        columns = QHBoxLayout(row)
        columns.setContentsMargins(12, 0, 12, 0)
        columns.setSpacing(12)
        for text in (title, status):
            label = QLabel(text)
            label.setTextFormat(Qt.TextFormat.PlainText)
            label.setWordWrap(True)
            label.setSizePolicy(QSizePolicy.Policy.Ignored, QSizePolicy.Policy.Preferred)
            label.setAttribute(Qt.WidgetAttribute.WA_TransparentForMouseEvents)
            columns.addWidget(label, 1)
        return label

    def present(self, address="", title=""):
        """从下载菜单或当前播放地址打开面板。"""
        if address:
            self.set_resolving(False)
            self.title = title
            self.url.setText(address)
            self.url.home(False)
            self.set_message(f"准备下载 {title}" if title else "")
        self.show()
        self.raise_()
        self.activateWindow()
        if address:
            self.add_button.setFocus()
        else:
            self.url.setFocus()

    def submit(self):
        """校验链接后创建下载任务，重复提交进行中的链接时定位到已有任务。"""
        address = self.url.text().strip()
        kind = link_kind(address)
        if not kind:
            self.set_message("请输入有效的 HTTP、HTTPS 或磁力链接。")
            return
        for job in self.jobs:
            if job.address == address and job.working:
                job.row.setChecked(True)
                self.update_actions()
                self.set_message("这条链接正在下载。")
                return
        title = self.title or unquote(Path(urlsplit(address).path).name) or ("磁力下载" if kind == "magnet" else "视频")
        row = QPushButton()
        row.setObjectName("downloadTask")
        row.setCheckable(True)
        row.setFixedHeight(44)
        status = self._task_columns(row, title, "正在准备…")
        self.task_items.addButton(row, len(self.jobs))
        self.task_rows.insertWidget(self.task_rows.count() - 1, row)
        job = DownloadJob(address, title, self.directory, row, status, self)
        self.jobs.append(job)
        self.tasks.setCurrentIndex(1)
        row.setChecked(True)
        job.begin()
        self.update_actions()
        self.url.clear()
        self.title = ""
        self.set_message("")

    def set_message(self, text):
        """显示操作反馈，悬停时可查看完整文字。"""
        self.message.setText(text)
        self.message.setToolTip(text)

    def set_resolving(self, resolving):
        """获取新剧集地址时先清掉旧地址，避免提交错集。"""
        self.url.setEnabled(not resolving)
        self.add_button.setEnabled(not resolving)
        if resolving:
            self.url.clear()
            self.title = ""
            self.set_message("正在获取剧集的下载链接…")

    def _clear_title(self):
        self.title = ""
        self.set_message("")

    def _choose_directory(self):
        folder = QFileDialog.getExistingDirectory(self, "选择下载位置", str(self.directory.parent))
        if folder:
            self.directory = Path(folder)
            self.location.setText(folder)
            self.location.home(False)

    def _selected_job(self):
        row = self.task_items.checkedId()
        return self.jobs[row] if 0 <= row < len(self.jobs) else None

    def update_actions(self):
        job = self._selected_job()
        self.cancel_button.setEnabled(bool(job and job.working and not job.cancelled))
        self.open_button.setEnabled(bool(job and job.result))

    def _cancel_selected(self):
        if job := self._selected_job():
            job.cancel()
            self.update_actions()

    def _open_selected(self):
        if (job := self._selected_job()) and job.result:
            folder = job.result if job.result.is_dir() else job.result.parent
            QDesktopServices.openUrl(QUrl.fromLocalFile(str(folder)))

    def shutdown(self):
        """退出应用前终止活动下载，避免残留后台进程。"""
        for job in self.jobs:
            if job.working:
                job.cancel()
                job.waitForFinished(1000)
