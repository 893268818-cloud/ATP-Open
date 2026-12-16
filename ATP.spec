import argparse
from pathlib import Path

from PyInstaller.utils.hooks import collect_data_files
from PyInstaller.utils.win32.versioninfo import (
    FixedFileInfo, StringFileInfo, StringStruct, StringTable, VarFileInfo, VarStruct, VSVersionInfo,
)


parser = argparse.ArgumentParser()
parser.add_argument("--installed", action="store_true", help="Build the Windows installer payload.")
options = parser.parse_args()

root = Path(SPECPATH)
static = root / "server" / "static"
mpv = root / "runtime" / "mpv"
version_file = root / "VERSION"
version_parts = tuple(int(part) for part in version_file.read_text(encoding="ascii").strip().split(".")) + (0,)
windows_version = ".".join(map(str, version_parts))
download_tools = root / "runtime" / "download-tools"
tool_data = [(str(download_tools / tool), f"runtime/download-tools/{tool}")
             for tool in ("ffmpeg", "aria2c") if (download_tools / tool / f"{tool}.exe").is_file()]

a = Analysis(
    [str(root / "desktop.py")],
    pathex=[str(root)],
    datas=[
        (str(version_file), "."),
        (str(static), "server/static"),
        (str(mpv / "mpv.exe"), "runtime/mpv"),
        (str(mpv / "d3dcompiler_43.dll"), "runtime/mpv"),
        *tool_data,
        *collect_data_files("pypinyin"),
    ],
)
pyz = PYZ(a.pure)

version = VSVersionInfo(
    ffi=FixedFileInfo(filevers=version_parts, prodvers=version_parts),
    kids=[
        StringFileInfo([StringTable("040904B0", [
            StringStruct("FileDescription", "ATP"),
            StringStruct("FileVersion", windows_version),
            StringStruct("InternalName", "ATP"),
            StringStruct("OriginalFilename", "ATP.exe"),
            StringStruct("ProductName", "ATP"),
            StringStruct("ProductVersion", windows_version),
        ])]),
        VarFileInfo([VarStruct("Translation", [0x0409, 1200])]),
    ],
)

exe_options = {
    "name": "ATP",
    "console": False,
    "icon": str(static / "atp.ico"),
    "version": version,
    "upx": False,
}

if options.installed:
    exe = EXE(pyz, a.scripts, exclude_binaries=True, **exe_options)
    bundle = COLLECT(exe, a.binaries, a.datas, name="ATP", upx=False)
else:
    exe = EXE(pyz, a.scripts, a.binaries, a.datas, **exe_options)
