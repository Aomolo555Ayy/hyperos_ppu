#!/usr/bin/env python3
"""把仓库打包成 Magisk / KernelSU 模块 zip。

版本号从 module.prop 读取，输出到 dist/<id>-<version>.zip。
源码、文档、工具与运行时生成物都会被排除。
"""
import os
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_DIR = os.path.join(ROOT, "dist")

# 不打包的目录（开发用 / 运行时生成）
EXCLUDE_DIRS = {
    "dist",
    "build",
    "tools",
    "docs",
    "src",
    "webroot/icons",
    ".git",
    ".github",
}
# 不打包的顶层文件
EXCLUDE_FILES = {".gitignore", "LICENSE", "README.md", "NOTICE"}


def read_prop(path):
    props = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            props[k.strip()] = v.strip()
    return props


def collect():
    entries = []
    for dirpath, dirnames, filenames in os.walk(ROOT):
        rel_dir = os.path.relpath(dirpath, ROOT)
        rel_dir = "" if rel_dir == "." else rel_dir.replace("\\", "/") + "/"

        dirnames[:] = [d for d in dirnames if (rel_dir + d) not in EXCLUDE_DIRS]

        for d in dirnames:
            entries.append((rel_dir + d + "/", None))

        for name in filenames:
            rel = rel_dir + name
            if rel in EXCLUDE_FILES:
                continue
            if name.endswith((".class", ".zip")):
                continue
            entries.append((rel, os.path.join(dirpath, name)))

    entries.sort(key=lambda e: (0 if e[0] == "module.prop" else 1, e[0]))
    return entries


def main():
    prop = read_prop(os.path.join(ROOT, "module.prop"))
    mod_id = prop.get("id", "module")
    version = prop.get("version", "v0")
    os.makedirs(OUT_DIR, exist_ok=True)
    out = os.path.join(OUT_DIR, "%s-%s.zip" % (mod_id, version))

    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name, path in collect():
            zi = zipfile.ZipInfo(name)
            zi.date_time = (2026, 1, 1, 0, 0, 0)
            if path is None:
                zi.external_attr = (0o40755 << 16) | 0x10
                z.writestr(zi, b"")
                continue
            executable = name.startswith("bin/") or name.endswith(".sh")
            zi.external_attr = ((0o755 if executable else 0o644) << 16) | 0x20
            with open(path, "rb") as fh:
                z.writestr(zi, fh.read())

    print("packed: %s (%d KB)" % (out, os.path.getsize(out) // 1024))
    print("files:")
    with zipfile.ZipFile(out) as z:
        for n in z.namelist():
            print("  " + n)
    return 0


if __name__ == "__main__":
    sys.exit(main())
