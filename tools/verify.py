#!/usr/bin/env python3
"""Read-only local Debian kernel package and GRUB menu validation."""
import hashlib
import json
import pathlib
import re
import subprocess
import sys

RELEASE = re.compile(r"[0-9][A-Za-z0-9.+_~-]*\Z")
FILENAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9.+_~-]*\.deb\Z")


def verify(release, directory):
    if not RELEASE.fullmatch(release):
        raise ValueError("无效的内核 release")
    root = pathlib.Path(directory).resolve(strict=True)
    manifest = root / "SHA256SUMS"
    if manifest.is_symlink() or not manifest.is_file():
        raise ValueError("缺少普通文件 SHA256SUMS")
    entries = {}
    for line in manifest.read_text().splitlines():
        if not line.strip():
            continue
        match = re.fullmatch(r"([a-fA-F0-9]{64}) [ *](.+)", line)
        if not match or not FILENAME.fullmatch(match[2]):
            raise ValueError("哈希清单格式错误，或包含目录、通配符及非法文件名")
        digest, name = match.groups()
        if name in entries:
            raise ValueError("哈希清单存在重复文件")
        entries[name] = digest.lower()
    if not entries or len(entries) > 8:
        raise ValueError("清单应包含 1–8 个软件包")
    actual = {p.name for p in root.glob("*.deb")}
    if actual != set(entries):
        raise ValueError("目录 .deb 与清单不一致；请使用只含目标版本的空目录")
    arch = subprocess.check_output(["dpkg", "--print-architecture"], text=True).strip()
    names = set()
    result = []
    for name, digest in entries.items():
        package = root / name
        if package.is_symlink() or not package.is_file():
            raise ValueError("软件包必须是普通文件，不能是符号链接")
        h = hashlib.sha256()
        with package.open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                h.update(block)
        if h.hexdigest() != digest:
            raise ValueError("SHA256 不匹配：" + name)
        raw = subprocess.check_output(
            ["dpkg-deb", "-f", str(package), "Package", "Version", "Architecture"],
            text=True,
        )
        fields = dict(line.split(": ", 1) for line in raw.splitlines() if ": " in line)
        package_name = fields.get("Package")
        if package_name not in {"linux-image-" + release, "linux-headers-" + release}:
            raise ValueError("只接受目标 release 的 image/headers；拒绝混版、libc 或元软件包：" + str(package_name))
        if package_name in names:
            raise ValueError("同一软件包出现多个版本")
        names.add(package_name)
        if fields.get("Architecture") != arch:
            raise ValueError("软件包架构与系统不一致")
        result.append({"file": name, **fields})
    if "linux-image-" + release not in names:
        raise ValueError("必须包含目标 linux-image 软件包")
    return result


def grub_entry(release, config):
    if not RELEASE.fullmatch(release):
        raise ValueError("无效的内核 release")
    # Standard update-grub output: one advanced submenu, normal and recovery entries.
    submenu = None
    entry = None
    matches = []
    for line in pathlib.Path(config).read_text().splitlines():
        sub = re.match(r"^submenu .*\$menuentry_id_option '([^']+)'", line)
        if sub:
            submenu = sub[1]
        menu = re.match(r"^\s*menuentry '([^']+)' .*\$menuentry_id_option '([^']+)'", line)
        if menu:
            entry = None
            if submenu and "recovery mode" not in menu[1]:
                entry = submenu + ">" + menu[2]
        if entry and re.match(r"\s*linux(?:efi)?\s+", line):
            image = line.split()[1]
            if pathlib.PurePosixPath(image).name == "vmlinuz-" + release:
                matches.append(entry)
    if len(matches) != 1:
        raise ValueError("无法唯一识别普通内核启动项；不支持此 GRUB 布局，请人工检查")
    if not re.fullmatch(r"[A-Za-z0-9_.+~>-]+", matches[0]):
        raise ValueError("GRUB ID 含不支持的字符")
    return matches[0]


def main():
    command, *args = sys.argv[1:]
    if command in {"verify", "files"} and len(args) == 2:
        packages = verify(*args)
        if command == "files":
            print("\n".join(p["file"] for p in packages))
        else:
            print(json.dumps(packages, ensure_ascii=False, indent=2))
    elif command == "grub-entry" and len(args) == 2:
        print(grub_entry(*args))
    elif command == "grub-default" and len(args) == 2:
        entry, filename = args
        if 'set default="' + entry + '"' not in pathlib.Path(filename).read_text():
            raise ValueError("生成后的默认启动项与预期不一致，可能存在其他覆盖配置")
        print("已验证生成后的 GRUB 默认项")
    else:
        raise ValueError("参数错误")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print("校验失败：" + str(error), file=sys.stderr)
        sys.exit(1)
