import ctypes
import os
import sys
from pathlib import Path

from PySide6.QtCore import Qt
from PySide6.QtGui import QIcon
from PySide6.QtWidgets import QApplication


APP_NAME = "ATP"
ROOT = Path(__file__).resolve().parent
ICON = ROOT / "server" / "static" / "atp.ico"


def data_directory() -> Path:
    if override := os.environ.get("ATP_DATA_DIR"):
        return Path(override).expanduser()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / APP_NAME
    if not getattr(sys, "frozen", False):
        return ROOT / "data"
    adjacent = Path(sys.executable).resolve().parent / "data"
    if adjacent.is_dir():
        return adjacent
    local = os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local"
    return Path(local) / APP_NAME


DATA = data_directory()


def find_tool(name: str) -> str | None:
    """查找命令行工具，兼容从 Finder 打开时精简的 PATH。"""
    from shutil import which

    if sys.platform == "win32":
        executable = ROOT / "runtime" / "download-tools" / name / f"{name}.exe"
        if executable.is_file():
            return os.fspath(executable)
        return which(f"{name}.exe")
    if path := which(name):
        return path
    for directory in ("/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"):
        path = Path(directory) / name
        if path.is_file() and os.access(path, os.X_OK):
            return os.fspath(path)
    return None


def create_application() -> QApplication:
    if sys.platform == "darwin":
        from mac_video import configure_graphics

        configure_graphics()
    if sys.platform == "win32":
        set_app_id = ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID
        set_app_id.argtypes = [ctypes.c_wchar_p]
        set_app_id(APP_NAME)
    application = QApplication(sys.argv)
    if sys.platform == "darwin":
        application.styleHints().setColorScheme(Qt.ColorScheme.Dark)
    application.setApplicationName(APP_NAME)
    application.setApplicationDisplayName(APP_NAME)
    application.setApplicationVersion((ROOT / "VERSION").read_text(encoding="ascii").strip())
    application.setWindowIcon(QIcon(str(ICON)))
    return application
