#!/usr/bin/env python3
"""Mohist 模组管理 CLI（Modrinth）——在终端搜索和安装模组。

用法：
  python3 modctl.py search "jei" [--mc 1.20.1] [--loader forge] [-n 10]
  python3 modctl.py install jei [--mc 1.20.1] [--loader forge]
  python3 modctl.py list
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request
from pathlib import Path

API = "https://api.modrinth.com/v2"
BUNDLE_ID = "com.yggdrasil.launcher"
DEFAULT_INSTANCE = Path.home() / "Developer/MinecraftServer/instances/1.20.1-mohist"


def _resolve_server_dir() -> Path:
    """优先用面板记录的当前实例目录，否则退回主实例目录。"""
    try:
        out = subprocess.check_output(
            ["defaults", "read", BUNDLE_ID, "yggdrasil.serverDir"],
            stderr=subprocess.DEVNULL, text=True,
        ).strip()
        p = Path(out)
        if p.is_dir():
            return p
    except Exception:
        pass
    return DEFAULT_INSTANCE


SERVER_DIR = _resolve_server_dir()
MODS_DIR = SERVER_DIR / "mods"
UA = "Yggdrasil-CLI/2.0.3 (macOS)"


def fetch_json(url: str):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode("utf-8"))


def detect_mc() -> str:
    try:
        out = subprocess.check_output(
            ["defaults", "read", BUNDLE_ID, "yggdrasil.activeJar"],
            stderr=subprocess.DEVNULL, text=True,
        ).strip()
        m = re.search(r"mohist-(\d+\.\d+(?:\.\d+)?)-", out)
        if m:
            return m.group(1)
    except Exception:
        pass
    versions = []
    for p in SERVER_DIR.glob("mohist-*-server.jar"):
        m = re.match(r"mohist-(\d+\.\d+(?:\.\d+)?)-", p.name)
        if m:
            versions.append(m.group(1))
    if versions:
        return sorted(set(versions))[-1]
    return "1.20.1"


def detect_loader(mc: str) -> str:
    return "neoforge" if mc.startswith("1.21") else "forge"


def search(term: str, mc: str, loader: str, limit: int):
    facets = json.dumps([
        ["project_type:mod"],
        [f"versions:{mc}"],
        [f"categories:{loader}"],
    ], separators=(",", ":"))
    params = urllib.parse.urlencode({
        "query": term,
        "facets": facets,
        "limit": str(limit),
        "index": "relevance" if term.strip() else "downloads",
    })
    data = fetch_json(f"{API}/search?{params}")
    hits = data.get("hits", [])
    print(f"Modrinth 搜索 “{term}” · {loader} {mc} · 共 {data.get('total_hits', len(hits))} 个匹配")
    for i, h in enumerate(hits, 1):
        print(f"{i:2d}. {h.get('title')} [{h.get('slug')}]  ({h.get('downloads', 0):,} 下载)")
        print(f"    {h.get('description', '')}")
        print(f"    project_id={h.get('project_id')}  author={h.get('author', '?')}")
    return hits


def latest_version(project: str, mc: str, loader: str):
    versions = fetch_json(f"{API}/project/{urllib.parse.quote(project)}/version")
    compatible = [
        v for v in versions
        if loader.lower() in [x.lower() for x in v.get("loaders", [])]
        and mc in v.get("game_versions", [])
    ]
    if not compatible:
        return None
    for v in compatible:
        if v.get("version_type") == "release":
            return v
    return compatible[0]


def sha512(path: Path) -> str:
    h = hashlib.sha512()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def install_recursive(project: str, mc: str, loader: str, visited: set, installed: list, main: bool):
    if project in visited:
        return
    visited.add(project)
    v = latest_version(project, mc, loader)
    if not v:
        if main:
            raise RuntimeError(f"Modrinth 没有适配 {loader} {mc} 的版本：{project}")
        print(f"  ! 依赖 {project} 没有适配版本，跳过")
        return
    files = v.get("files") or []
    f = next((x for x in files if x.get("primary")), files[0] if files else None)
    if not f:
        if main:
            raise RuntimeError(f"{project} 的版本没有可下载文件")
        return
    filename = Path(f["filename"]).name
    dest = MODS_DIR / filename
    if dest.exists():
        print(f"  = 已存在 {filename}")
        installed.append(filename)
    else:
        print(f"  ↓ 下载 {filename} ({f.get('size', 0)/1024/1024:.1f} MB)…", flush=True)
        req = urllib.request.Request(f["url"], headers={"User-Agent": UA})
        tmp = dest.with_suffix(dest.suffix + ".part")
        with urllib.request.urlopen(req, timeout=120) as r, open(tmp, "wb") as out:
            shutil.copyfileobj(r, out, length=1024 * 256)
        expected = (f.get("hashes") or {}).get("sha512", "")
        if expected and sha512(tmp).lower() != expected.lower():
            tmp.unlink(missing_ok=True)
            raise RuntimeError(f"{filename} SHA512 校验失败")
        tmp.replace(dest)
        print(f"  ✓ 已安装 {filename}")
        installed.append(filename)
    for dep in v.get("dependencies") or []:
        if dep.get("dependency_type") == "required" and dep.get("project_id") and dep["project_id"] != project:
            install_recursive(dep["project_id"], mc, loader, visited, installed, False)


def main():
    ap = argparse.ArgumentParser(description="Mohist 模组搜索/安装工具（Modrinth）")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sp = sub.add_parser("search", help="搜索模组")
    sp.add_argument("query", nargs="?", default="")
    sp.add_argument("--mc", default=None)
    sp.add_argument("--loader", default=None)
    sp.add_argument("-n", "--limit", type=int, default=10)

    ip = sub.add_parser("install", help="安装模组（自动补齐必需依赖）")
    ip.add_argument("project", help="Modrinth 的 slug 或 project_id，例如 jei")
    ip.add_argument("--mc", default=None)
    ip.add_argument("--loader", default=None)

    sub.add_parser("list", help="列出 mods/ 里已安装的 jar")

    args = ap.parse_args()
    if args.cmd == "list":
        MODS_DIR.mkdir(parents=True, exist_ok=True)
        jars = sorted(p for p in MODS_DIR.glob("*.jar"))
        print(f"mods/ 共 {len(jars)} 个模组：")
        for p in jars:
            print(f"  {p.name}  ({p.stat().st_size/1024/1024:.2f} MB)")
        return

    mc = args.mc or detect_mc()
    loader = args.loader or detect_loader(mc)
    if args.cmd == "search":
        search(args.query, mc, loader, args.limit)
    elif args.cmd == "install":
        MODS_DIR.mkdir(parents=True, exist_ok=True)
        print(f"安装 {args.project} → {MODS_DIR}（{loader} {mc}）")
        installed = []
        install_recursive(args.project, mc, loader, set(), installed, True)
        print("完成，安装/已存在：" + "、".join(installed))


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        print(f"错误：{e}", file=sys.stderr)
        sys.exit(1)
