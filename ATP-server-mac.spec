"""构建 macOS 原生 ATP.app 内嵌的无界面轻量 Python 后端（零 PySide6 / 零 Chromium）。"""
from pathlib import Path

from PyInstaller.utils.hooks import collect_data_files

root = Path(SPECPATH)
static = root / "server" / "static"

EXCLUDES = [
    "PySide6",
    "shiboken6",
    "PyQt5",
    "PyQt6",
    "tkinter",
    "_tkinter",
    "unittest",
    "pydoc",
    "doctest",
    "test",
    "idlelib",
    "turtle",
    "turtledemo",
    "lib2to3",
    "ensurepip",
    "venv",
    "distutils",
    "setuptools",
    "pkg_resources",
    "pip",
    "wheel",
    "pytest",
    "pdb",
    "xmlrpc",
    "matplotlib",
    "PIL",
    "numpy",
]

# server_helper 启用 PYPINYIN_NO_PHRASES=true，无需打包庞大的短语词典
PYPINYIN_DATAS = [
    item for item in collect_data_files("pypinyin")
    if "phrases_dict" not in Path(item[0]).name
]

a = Analysis(
    [str(root / "server_helper.py")],
    pathex=[str(root)],
    datas=[
        (str(static), "server/static"),
        (str(root / "LICENSE"), "."),
        *PYPINYIN_DATAS,
    ],
    excludes=EXCLUDES,
)
pyz = PYZ(a.pure)
exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="atp-server",
    console=True,
    upx=False,
)
files = COLLECT(
    exe,
    a.binaries,
    a.datas,
    strip=False,
    upx=False,
    name="atp-server",
)
