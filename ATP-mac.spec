"""构建 macOS 的 ATP.app。"""
from pathlib import Path

from PyInstaller.utils.hooks import collect_data_files

root = Path(SPECPATH)
static = root / "server" / "static"

a = Analysis(
    [str(root / "desktop.py")],
    pathex=[str(root)],
    datas=[(str(static), "server/static"), (str(root / "LICENSE"), "."), *collect_data_files("pypinyin")],
)
pyz = PYZ(a.pure)
exe = EXE(pyz, a.scripts, [], exclude_binaries=True, name="ATP", console=False, upx=False)
files = COLLECT(exe, a.binaries, a.datas, name="ATP", upx=False)
app = BUNDLE(
    files, name="ATP.app", bundle_identifier="app.atp.player",
    icon=str(static / "atp.png"),
    info_plist={
        "CFBundleDisplayName": "ATP",
        "CFBundleShortVersionString": "1.3.0",
        "LSMinimumSystemVersion": "14.0",
        "NSHighResolutionCapable": True,
    },
)
