import ctypes
import os
import sys
from pathlib import Path

from PySide6.QtGui import QIcon
from PySide6.QtWidgets import QApplication


APP_NAME = "ATP"
ROOT = Path(__file__).resolve().parent
ICON = ROOT / "server" / "static" / "atp.ico"


def data_directory() -> Path:
    if not getattr(sys, "frozen", False):
        return ROOT / "data"
    adjacent = Path(sys.executable).resolve().parent / "data"
    if adjacent.is_dir():
        return adjacent
    local = os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local"
    return Path(local) / APP_NAME


DATA = data_directory()


def create_application() -> QApplication:
    if sys.platform == "win32":
        set_app_id = ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID
        set_app_id.argtypes = [ctypes.c_wchar_p]
        set_app_id(APP_NAME)
    application = QApplication(sys.argv)
    application.setApplicationName(APP_NAME)
    application.setApplicationDisplayName(APP_NAME)
    application.setApplicationVersion((ROOT / "VERSION").read_text(encoding="ascii").strip())
    application.setWindowIcon(QIcon(str(ICON)))
    return application
