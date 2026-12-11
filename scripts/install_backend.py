#!/usr/bin/env python3
"""Install only this repository's allowlisted Lua mod into an existing UE4SS.

No downloads, process control, game execution or save/registry access.
An approved exact executable fingerprint may enable its reviewed level flow.
--dry-run and --check never create directories or files.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import re
import stat
import sys
import tempfile
from typing import Optional

REPOSITORY = Path(__file__).resolve().parent.parent
SHIPPING_NAME = "PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe"
MOD_NAME = "BacchusTrainer"
LUA_FILES = (
    "main.lua", "trainer-core.lua", "ue-wrappers.lua",
    "bindings-coin-level.lua", "bindings-drinks.lua", "bindings-cards.lua",
    "bindings-rules.lua", "bindings-card-upgrades.lua",
    "bindings-card-alcohol-limits.lua", "json.lua",
)
NOTICES = ("LICENSE", "NOTICE.md")
LEVEL_FLOW_MARKER = "level-flow-verified.txt"
# Reviewed native reload flow passed live room and active-dialogue transitions
# to level 3 on this exact executable. Other target levels remain unvalidated.
LEVEL_FLOW_RELEASE_APPROVED = True
LEVEL_FLOW_BUILDS = {
    (151353856, "498b3bd52c0a5b8131d474858ada084de1a419ed41862414fde3948dd8784297"): "27229662",
}


class InstallError(Exception):
    pass


@dataclass(frozen=True)
class Layout:
    game: Path
    ue4ss: Path
    mods: Path
    mod: Path
    scripts: Path
    mods_file: Path
    ipc: Path


@dataclass(frozen=True)
class Change:
    target: Path
    content: bytes
    previous: Optional[bytes]


def normal_path(value: Path) -> Path:
    return value.expanduser().resolve()


def reject_links(path: Path) -> None:
    """Installer-owned destinations must not redirect writes outside the layout."""
    junction = getattr(path, "is_junction", None)
    if path.is_symlink() or (junction is not None and junction()):
        raise InstallError(f"安装目标含符号链接或联接，请先核对实际目录：{path}")


def layout(game_dir: Path, wine_prefix: Optional[Path]) -> Layout:
    game = normal_path(game_dir)
    if game.name.casefold() != "win64" or not game.is_dir():
        raise InstallError("--game-dir 必须是 Shipping.exe 所在的 Win64 文件夹")
    if not (game / SHIPPING_NAME).is_file():
        raise InstallError(f"指定文件夹没有 {SHIPPING_NAME}")
    ue4ss = game / "ue4ss"
    if not (ue4ss / "UE4SS.dll").is_file():
        raise InstallError("未发现 ue4ss/UE4SS.dll；请先自行安装官方 UE4SS v4.0.0")
    mods = ue4ss / "Mods"
    mod = mods / MOD_NAME
    scripts = mod / "Scripts"
    for target in (ue4ss, mods, mod, scripts, mods / "mods.txt"):
        reject_links(target)
    for directory in (mods, mod, scripts):
        if directory.exists() and not directory.is_dir():
            raise InstallError(f"应为文件夹的路径已被文件占用：{directory}")
    if os.name == "nt":
        if wine_prefix is not None:
            raise InstallError("Windows 本机安装不使用 --wine-prefix")
        ipc = Path("C:/codex_trainer")
    else:
        if wine_prefix is not None:
            drive_c = normal_path(wine_prefix) / "drive_c"
            if not drive_c.is_dir():
                raise InstallError("--wine-prefix 必须指向含 drive_c 的现有 Wine prefix")
        else:
            drive_c = next((part for part in game.parents if part.name == "drive_c"), None)
            if drive_c is None:
                raise InstallError("无法从游戏路径确定 Wine prefix；请明确传入 --wine-prefix")
        ipc = drive_c / "codex_trainer"
    if ipc.exists() and not ipc.is_dir():
        raise InstallError(f"通信目录路径已被文件占用：{ipc}")
    return Layout(game, ue4ss, mods, mod, scripts, mods / "mods.txt", ipc)


def enabled_mods(original: bytes) -> bytes:
    bom = original.startswith(b"\xef\xbb\xbf")
    try:
        text = original.decode("utf-8-sig")
    except UnicodeDecodeError as exc:
        raise InstallError("mods.txt 不是 UTF-8，未修改；请先检查其编码") from exc
    newline = "\r\n" if "\r\n" in text else "\n"
    lines = text.splitlines(keepends=True)
    found = False
    result = []
    for line in lines:
        body = line.rstrip("\r\n")
        ending = line[len(body):]
        if re.match(r"^\s*BacchusTrainer\s*:", body, flags=re.IGNORECASE):
            match = re.fullmatch(r"(\s*)BacchusTrainer\s*:\s*([01])(\s*(?:(?:;|#|//).*)?)", body, flags=re.IGNORECASE)
            if not match:
                raise InstallError("mods.txt 的 BacchusTrainer 项格式异常，未修改")
            result.append(f"{match[1]}BacchusTrainer : 1{match[3]}{ending}")
            found = True
        else:
            result.append(line)
    if not found:
        if result and not result[-1].endswith(("\r", "\n")):
            result[-1] += newline
        result.append(f"{MOD_NAME} : 1{newline}")
    encoded = "".join(result).encode("utf-8")
    return (b"\xef\xbb\xbf" if bom else b"") + encoded


def level_flow_build(where: Layout) -> Optional[str]:
    """Read only the explicitly selected executable; never trust a local flag."""
    if not LEVEL_FLOW_RELEASE_APPROVED:
        return None
    executable = where.game / SHIPPING_NAME
    size = executable.stat().st_size
    if not any(length == size for length, _ in LEVEL_FLOW_BUILDS):
        return None
    digest = hashlib.sha256()
    with executable.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return LEVEL_FLOW_BUILDS.get((size, digest.hexdigest()))


def change_relative(where: Layout, target: Path) -> Path:
    """Keep IPC backups distinct from paths rooted under the UE4SS install."""
    if target == where.ipc / LEVEL_FLOW_MARKER:
        return Path("IPC") / LEVEL_FLOW_MARKER
    try:
        return target.relative_to(where.ue4ss)
    except ValueError as exc:
        raise InstallError(f"安装计划包含未允许的目标：{target}") from exc


def plan(where: Layout, repository: Path = REPOSITORY) -> list[Change]:
    sources = [(repository / "backend" / name, where.scripts / name) for name in LUA_FILES]
    sources += [(repository / name, where.mod / name) for name in NOTICES]
    desired = []
    for source, target in sources:
        if source.is_symlink() or not source.is_file():
            raise InstallError(f"发布包缺少正规源码文件：{source}")
        reject_links(target)
        if target.exists() and not target.is_file():
            raise InstallError(f"应为文件的安装目标被其他类型占用：{target}")
        content = source.read_bytes()
        previous = target.read_bytes() if target.exists() else None
        if content != previous:
            desired.append(Change(target, content, previous))
    previous = where.mods_file.read_bytes() if where.mods_file.exists() else None
    updated = enabled_mods(previous or b"")
    if updated != previous:
        desired.append(Change(where.mods_file, updated, previous))
    build = level_flow_build(where)
    if build is not None:
        target = where.ipc / LEVEL_FLOW_MARKER
        reject_links(target)
        if target.exists() and not target.is_file():
            raise InstallError(f"关卡版本标记位置被其他类型占用：{target}")
        content = build.encode("ascii")
        previous = target.read_bytes() if target.exists() else None
        if previous != content:
            desired.append(Change(target, content, previous))
    return desired


def atomic_write(path: Path, content: bytes) -> None:
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o644
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(prefix=".bacchus-", dir=path.parent, delete=False) as output:
            temporary = Path(output.name)
            output.write(content)
            output.flush()
            os.fsync(output.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
        temporary = None
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def install(where: Layout, changes: list[Change]) -> Optional[Path]:
    # All package/layout/mods validation above runs before the first write.
    for change in changes:
        change_relative(where, change.target)
    where.scripts.mkdir(parents=True, exist_ok=True)
    where.ipc.mkdir(parents=True, exist_ok=True)
    backup = None
    if any(change.previous is not None for change in changes):
        root = where.ue4ss / "BacchusTrainer-backups"
        reject_links(root)
        root.mkdir(exist_ok=True)
        stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S-UTC-")
        backup = Path(tempfile.mkdtemp(prefix=stamp, dir=root))
        for change in changes:
            if change.previous is not None:
                target = backup / change_relative(where, change.target)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(change.previous)
    written = []
    try:
        for change in changes:
            # Include attempted writes so an exception after replacement can
            # still roll back this destination.
            written.append(change)
            atomic_write(change.target, change.content)
    except OSError as exc:
        failed = []
        for change in reversed(written):
            try:
                if change.previous is None:
                    change.target.unlink(missing_ok=True)
                else:
                    atomic_write(change.target, change.previous)
            except OSError:
                failed.append(str(change.target))
        suffix = "；部分恢复失败，请使用备份核对：" + ", ".join(failed) if failed else "；已回滚本次文件写入"
        raise InstallError(f"安装失败：{exc}{suffix}") from exc
    return backup


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="为现有 UE4SS 安装酒鬼女神本地单人修改器后端（不启动或结束游戏）")
    parser.add_argument("--game-dir", type=Path, required=True, help="Shipping.exe 所在的 Win64 文件夹")
    parser.add_argument("--wine-prefix", type=Path, help="Mac/Wine：含 drive_c 的现有 prefix；游戏在外部磁盘时需指定")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="只检查并列出计划，不写文件")
    mode.add_argument("--check", action="store_true", help="只读检查已安装文件与本发布包是否一致")
    args = parser.parse_args(argv)
    try:
        where = layout(args.game_dir, args.wine_prefix)
        changes = plan(where)
        print(f"游戏目录：{where.game}")
        print(f"后端目录：{where.scripts}")
        print(f"通信目录：{where.ipc}")
        if not LEVEL_FLOW_RELEASE_APPROVED:
            print("选关指纹放行尚待新流程现场验收；本构建不新建选关标记。")
        elif level_flow_build(where) is None:
            print("Shipping.exe 指纹不在受支持列表；不新建选关标记。")
        else:
            print("Shipping.exe 大小与 SHA256 匹配受支持构建 27229662；计划启用已审查选关链。")
        if args.check:
            for change in changes:
                print(f"未安装或版本不同：{change_relative(where, change.target)}")
            if not where.ipc.is_dir():
                print("通信目录尚未创建")
            good = not changes and where.ipc.is_dir()
            print("检查通过" if good else "检查未通过；可运行安装命令修复上述项目")
            return 0 if good else 1
        if args.dry_run:
            for change in changes:
                print(f"计划写入：{change_relative(where, change.target)}")
            if not where.ipc.is_dir():
                print("计划创建空通信目录")
            print(f"只读检查完成；共 {len(changes)} 个文件需要安装或更新")
            return 0
        backup = install(where, changes)
        print(f"安装完成：写入 {len(changes)} 个文件；已启用 {MOD_NAME}")
        if backup is not None:
            print(f"原文件备份：{backup}")
        print("未启动或结束任何进程；未修改 UE4SS 本体、游戏配置或存档；未创建开发测试标记。")
        print("下次启动游戏后，再打开对应系统的修改器界面。")
        return 0
    except (InstallError, OSError) as exc:
        print(f"错误：{exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
