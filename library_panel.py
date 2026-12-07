import sqlite3

from PySide6.QtCore import QObject, QRunnable, Qt, QThreadPool, Signal
from PySide6.QtWidgets import (
    QFileDialog, QHBoxLayout, QLabel, QLineEdit, QListWidget,
    QListWidgetItem, QMenu, QPushButton, QVBoxLayout, QWidget,
)

from keke_online import episodes_for, search_online
from media_catalog import MediaCatalog, MediaItem, SearchResult


class SearchSignals(QObject):
    finished = Signal(object, str)


class CatalogSearch(QRunnable):
    def __init__(self, catalog: MediaCatalog, title: str, show: MediaItem | None = None):
        super().__init__()
        self.catalog = catalog
        self.title = title
        self.show = show
        self.signals = SearchSignals()

    def run(self):
        try:
            if self.show is not None:
                result = SearchResult(episodes_for(self.show), 0)
            else:
                result = self.catalog.search(self.title)
                if not result.items:
                    result = SearchResult(search_online(self.title), result.unavailable_sources)
        except ValueError as exc:
            self.signals.finished.emit(None, str(exc))
        except (OSError, sqlite3.Error):
            self.signals.finished.emit(None, "无法读取片库，请检查片库路径。")
        else:
            self.signals.finished.emit(result, "")


class LibraryPanel(QWidget):
    play_requested = Signal(object)

    def __init__(self, catalog: MediaCatalog, parent=None):
        super().__init__(parent)
        self.catalog = catalog
        self.worker = None
        self.next_search = None
        self.closing = False
        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(8)
        search_row = QHBoxLayout()
        search_row.setSpacing(10)
        self.query = QLineEdit()
        self.query.setPlaceholderText("输入电影或电视剧片名")
        self.query.setAccessibleName("片名")
        self.query.returnPressed.connect(self.search)
        search_row.addWidget(self.query, 1)
        self.search_button = QPushButton("搜索")
        self.search_button.clicked.connect(self.search)
        search_row.addWidget(self.search_button)

        source_button = QPushButton("添加片库")
        menu = QMenu(source_button)
        menu.addAction("添加视频文件夹…", self._add_folder)
        menu.addAction("导入 M3U 片库…", self._add_playlist)
        source_button.setMenu(menu)
        search_row.addWidget(source_button)
        layout.addLayout(search_row)

        self.results = QListWidget()
        self.results.setAccessibleName("影片及剧集搜索结果")
        self.results.setMaximumHeight(152)
        self.results.itemActivated.connect(self._play_item)
        self.results.currentItemChanged.connect(self._selection_changed)
        self.results.hide()
        layout.addWidget(self.results)
        feedback = QHBoxLayout()
        self.status = QLabel()
        self.status.setObjectName("status")
        self.status.setWordWrap(True)
        self.status.hide()
        feedback.addWidget(self.status, 1)
        self.play_button = QPushButton("播放所选")
        self.play_button.clicked.connect(self._play_selected)
        self.play_button.hide()
        feedback.addWidget(self.play_button)
        layout.addLayout(feedback)

    def search(self):
        self._search()

    def _search(self, show: MediaItem | None = None):
        title = self.query.text().strip()
        if self.worker is not None:
            self.next_search = (title, show)
            return
        self._start_search(title, show)

    def _start_search(self, title: str, show: MediaItem | None):
        self.results.clear()
        self.results.hide()
        self.play_button.hide()
        if not title:
            self._set_status("请输入片名。")
            return
        self._set_status("正在加载剧集…" if show else "正在搜索片库…")
        self.worker = CatalogSearch(self.catalog, title, show)
        self.worker.signals.finished.connect(self._show_results, Qt.ConnectionType.QueuedConnection)
        QThreadPool.globalInstance().start(self.worker)

    def _show_results(self, result: SearchResult | None, error: str):
        submitted_title = self.worker.title
        self.worker = None
        if self.closing:
            return
        if self.next_search is not None:
            (title, show), self.next_search = self.next_search, None
            self._start_search(title, show)
            return
        if self.query.text().strip() != submitted_title:
            self._set_status("按回车搜索当前片名。")
            return
        if error:
            self._set_status(error)
            return
        if not result.items:
            message = "没有找到匹配的影片。可以换个片名，或添加片库。"
            if result.unavailable_sources:
                message = f"{message} 有 {result.unavailable_sources} 个片库暂时无法读取。"
            self._set_status(message)
            return
        if len(result.items) == 1:
            self.status.hide()
            self._open(result.items[0])
            return

        for entry in result.items:
            label = f"{entry.label}    {entry.source}" if entry.source else entry.label
            item = QListWidgetItem(label)
            item.setData(Qt.ItemDataRole.UserRole, entry)
            self.results.addItem(item)
        self.results.setCurrentRow(0)
        self.results.show()
        self.play_button.show()
        self._set_status(f"找到 {len(result.items)} 项，选择影片或剧集播放。")

    def _play_selected(self):
        item = self.results.currentItem()
        if item is not None:
            self._play_item(item)

    def _selection_changed(self, current, _previous):
        self.play_button.setEnabled(current is not None)
        if current is not None:
            entry = current.data(Qt.ItemDataRole.UserRole)
            self.play_button.setText("查看剧集" if entry.kind == "online-title" else "播放所选")

    def _play_item(self, item: QListWidgetItem):
        self._open(item.data(Qt.ItemDataRole.UserRole))

    def _open(self, entry: MediaItem):
        if entry.kind == "online-title":
            self._search(entry)
        else:
            self.play_requested.emit(entry)

    def _add_folder(self):
        path = QFileDialog.getExistingDirectory(self, "选择视频文件夹")
        if path:
            try:
                self.catalog.add_folder(path)
                self._set_status("视频文件夹已添加，输入片名即可搜索。")
            except (OSError, sqlite3.Error, ValueError) as exc:
                self._set_status(str(exc) if isinstance(exc, ValueError) else "无法添加这个文件夹。")

    def _add_playlist(self):
        path, _ = QFileDialog.getOpenFileName(self, "导入 M3U 片库", "", "M3U 片库 (*.m3u *.m3u8)")
        if path:
            try:
                self.catalog.add_playlist(path)
                self._set_status("M3U 片库已添加，输入片名即可搜索。")
            except (OSError, sqlite3.Error, ValueError) as exc:
                self._set_status(str(exc) if isinstance(exc, ValueError) else "无法读取此片库，请使用 UTF-8 编码。")

    def stop(self):
        self.closing = True
        self.next_search = None

    def _set_status(self, message: str):
        self.status.setText(message)
        self.status.show()

