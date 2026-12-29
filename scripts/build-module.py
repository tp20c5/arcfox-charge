#!/usr/bin/env python3
"""Build the arcfox-charge KernelSU module zip with preserved file modes."""

from __future__ import annotations

import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST_DIR = ROOT / "dist"

# 这些是安装包顶层内容；docs/、scripts/、.git/ 等仓库文件不会进入模块 zip。
MODULE_ITEMS = (
    "README.md",
    "LICENSE",
    "action.sh",
    "bin",
    "customize.sh",
    "hotinstall.sh",
    "module.prop",
    "service.sh",
    "system",
    "uninstall.sh",
    "webroot",
)


def read_version(module_prop: Path) -> str:
    values = {}
    for line in module_prop.read_text(encoding="utf-8").splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip()
    version = values.get("version")
    if not version:
        raise SystemExit("module.prop 缺少 version")
    return version[1:] if version.startswith("v") else version


def module_files() -> list[Path]:
    files: list[Path] = []
    for item in MODULE_ITEMS:
        path = ROOT / item
        if not path.exists():
            raise SystemExit(f"缺少模块文件或目录: {item}")
        if path.is_file():
            files.append(path)
        else:
            files.extend(p for p in path.rglob("*") if p.is_file())
    return sorted(set(files))


def main() -> int:
    version = read_version(ROOT / "module.prop")
    DIST_DIR.mkdir(exist_ok=True)
    out = DIST_DIR / f"arcfox-charge-v{version}.zip"
    if out.exists():
        out.unlink()

    files = module_files()
    if not files:
        raise SystemExit("模块目录为空")

    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in files:
            rel = path.relative_to(ROOT).as_posix()
            info = zipfile.ZipInfo(rel)
            info.create_system = 3  # Unix
            info.external_attr = (path.stat().st_mode & 0xFFFF) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(info, path.read_bytes())

    print(f"已生成: {out}")
    for path in files:
        print(f"  {path.relative_to(ROOT).as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
