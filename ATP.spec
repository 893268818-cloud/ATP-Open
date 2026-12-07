from pathlib import Path

from PyInstaller.utils.hooks import collect_data_files
from PyInstaller.utils.win32.versioninfo import (
    FixedFileInfo, StringFileInfo, StringStruct, StringTable, VarFileInfo, VarStruct, VSVersionInfo,
)


root = Path(SPECPATH)
static = root / "server" / "static"
mpv = root / "runtime" / "mpv"

a = Analysis(
    [str(root / "desktop.py")],
    pathex=[str(root)],
    datas=[
        (str(static), "server/static"),
        (str(mpv / "mpv.exe"), "runtime/mpv"),
        (str(mpv / "d3dcompiler_43.dll"), "runtime/mpv"),
        *collect_data_files("pypinyin"),
    ],
)
pyz = PYZ(a.pure)

version = VSVersionInfo(
    ffi=FixedFileInfo(filevers=(1, 0, 0, 0), prodvers=(1, 0, 0, 0)),
    kids=[
        StringFileInfo([StringTable("040904B0", [
            StringStruct("FileDescription", "ATP"),
            StringStruct("FileVersion", "1.0.0"),
            StringStruct("InternalName", "ATP"),
            StringStruct("OriginalFilename", "ATP.exe"),
            StringStruct("ProductName", "ATP"),
            StringStruct("ProductVersion", "1.0.0"),
        ])]),
        VarFileInfo([VarStruct("Translation", [0x0409, 1200])]),
    ],
)

exe = EXE(
    pyz,
    a.scripts,
    a.binaries,
    a.datas,
    name="ATP",
    console=False,
    icon=str(static / "atp.ico"),
    version=version,
    upx=False,
)
