#!/usr/bin/env python3
"""收集 libmpv.2.dylib 及全部传递 Homebrew 依赖库，重定位为 @loader_path 并校验零外部硬路径。"""
from __future__ import annotations

import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys


SYSTEM_PREFIXES = ("/System/", "/usr/lib/")
HOMEBREW_LIB_DIRS = (
    Path("/opt/homebrew/lib"),
    Path("/usr/local/lib"),
)


def otool_deps(binary: Path) -> list[str]:
    out = subprocess.check_output(["otool", "-L", str(binary)], text=True)
    deps: list[str] = []
    for line in out.splitlines()[1:]:
        dep = line.strip().split(" ", 1)[0]
        if dep:
            deps.append(dep)
    return deps


def resolve_dep(owner: Path, dep: str) -> Path | None:
    if dep.startswith(SYSTEM_PREFIXES):
        return None
    if dep.startswith("@loader_path/"):
        rel = dep[len("@loader_path/"):]
        cand = (owner.parent / rel).resolve()
        return cand if cand.is_file() else None
    if dep.startswith("@rpath/"):
        rel = dep[len("@rpath/"):]
        cand = (owner.parent / rel).resolve()
        if cand.is_file():
            return cand
        for lib_dir in HOMEBREW_LIB_DIRS:
            cand2 = (lib_dir / rel).resolve()
            if cand2.is_file():
                return cand2
        return None
    cand = Path(dep).resolve()
    return cand if cand.is_file() else None


def bundle_mpv(src_libmpv: Path, dest_dir: Path) -> None:
    if not src_libmpv.is_file():
        raise FileNotFoundError(f"找不到源动态库：{src_libmpv}")

    if dest_dir.exists():
        shutil.rmtree(dest_dir)
    dest_dir.mkdir(parents=True, exist_ok=True)

    root_resolved = src_libmpv.resolve()
    # 规范路径 -> 目标目录中的文件名（入口固定命名为 libmpv.2.dylib）
    target_names: dict[Path, str] = {root_resolved: "libmpv.2.dylib"}
    # 规范路径 -> 原始 otool 依赖列表
    raw_deps_map: dict[Path, list[tuple[str, Path]]] = {}
    queue: list[Path] = [root_resolved]
    visited: set[Path] = set()

    while queue:
        current = queue.pop(0)
        if current in visited:
            continue
        visited.add(current)
        if current not in target_names:
            target_names[current] = current.name

        edges: list[tuple[str, Path]] = []
        for dep in otool_deps(current):
            if dep.startswith(SYSTEM_PREFIXES):
                continue
            resolved = resolve_dep(current, dep)
            if resolved is None:
                raise RuntimeError(f"无法解析动态库依赖：{current.name} -> {dep}")
            if resolved == current:
                continue
            edges.append((dep, resolved))
            if resolved not in target_names:
                target_names[resolved] = resolved.name
            if resolved not in visited:
                queue.append(resolved)
        raw_deps_map[current] = edges

    # 复制并确保可写，便于 install_name_tool 修改
    copied: list[Path] = []
    for real_path, out_name in target_names.items():
        dst = dest_dir / out_name
        shutil.copy2(real_path, dst)
        mode = dst.stat().st_mode
        dst.chmod(mode | stat.S_IWUSR | stat.S_IRUSR | stat.S_IRGRP | stat.S_IROTH)
        copied.append(dst)

    # 重写每个动态库的 install_name ID 与所有非系统依赖路径
    for real_path, out_name in target_names.items():
        dst = dest_dir / out_name
        cmd = ["install_name_tool", "-id", f"@loader_path/{out_name}"]
        seen_changes: set[str] = set()
        for raw_dep, dep_real in raw_deps_map[real_path]:
            if raw_dep in seen_changes:
                continue
            seen_changes.add(raw_dep)
            dep_out_name = target_names[dep_real]
            cmd.extend(["-change", raw_dep, f"@loader_path/{dep_out_name}"])
        cmd.append(str(dst))
        subprocess.check_call(cmd)

    # 校验：零 /opt/homebrew、零 /usr/local、零未解析 @rpath，并对每个 dylib 做 ad-hoc 签名
    total_bytes = 0
    for dst in sorted(copied):
        total_bytes += dst.stat().st_size
        for dep in otool_deps(dst):
            if dep.startswith(SYSTEM_PREFIXES):
                continue
            if not dep.startswith("@loader_path/"):
                raise RuntimeError(f"重定位不彻底：{dst.name} 仍引用 {dep}")
            ref_name = dep[len("@loader_path/"):]
            if not (dest_dir / ref_name).is_file():
                raise RuntimeError(f"缺少重定位目标：{dst.name} -> {dep}")
        subprocess.check_call(["codesign", "--force", "--sign", "-", str(dst)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    # 实际通过独立子进程 dlopen 验收重定位后的 libmpv.2.dylib
    verify_code = (
        "import ctypes, sys; "
        "lib = ctypes.CDLL(sys.argv[1]); "
        "assert hasattr(lib, 'mpv_create') and hasattr(lib, 'mpv_render_context_create')"
    )
    clean_env = {k: v for k, v in os.environ.items() if not k.startswith("DYLD_")}
    subprocess.check_call([sys.executable, "-c", verify_code, str(dest_dir / "libmpv.2.dylib")], env=clean_env)

    print(f"[bundle_mpv] 已打包并验证 {len(copied)} 个动态库，总计 {total_bytes / 1024 / 1024:.1f} MB（零外部硬路径）")


def main() -> int:
    if len(sys.argv) != 3:
        print("用法: bundle_mpv.py <src_libmpv.2.dylib> <dest_frameworks_mpv_dir>", file=sys.stderr)
        return 2
    bundle_mpv(Path(sys.argv[1]), Path(sys.argv[2]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
