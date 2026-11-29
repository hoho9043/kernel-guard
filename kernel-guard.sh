#!/usr/bin/env bash
# Debian/Ubuntu custom kernel installation and GRUB trial-boot guard.
set -Eeuo pipefail
IFS=$'\n\t'
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/tools/verify.py"
STATE=/var/lib/kernel-guard
OVERRIDE=/etc/default/grub.d/zz-kernel-guard.cfg

die() { printf '错误：%s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "缺少命令：$1"; }
root_only() { [[ $EUID -eq 0 ]] || die '此操作需要 root。'; }
version_ok() { [[ $1 =~ ^[0-9][A-Za-z0-9.+_~-]*$ ]] || die '无效的内核 release。'; }
boot_files() {
    version_ok "$1"
    [[ -s /boot/vmlinuz-$1 && -s /boot/initrd.img-$1 && -s /lib/modules/$1/modules.dep ]] ||
        die "内核 $1 的 image、initramfs 或 modules.dep 缺失；停止操作。"
    lsinitramfs "/boot/initrd.img-$1" >/dev/null || die 'initramfs 无法读取。'
}
grub_entry() { python3 "$HELPER" grub-entry "$1" /boot/grub/grub.cfg; }
prepare() {
    root_only
    [[ $(uname -s) == Linux ]] || die '仅支持 Linux。'
    [[ -d /boot/grub && -f /etc/default/grub ]] || die '仅支持 GRUB 2；不支持直接内核启动或其他引导器。'
    for c in python3 dpkg-query apt-get update-grub grub-editenv grub-reboot grub-script-check lsinitramfs flock; do need "$c"; done
    install -d -m 0700 "$STATE"
    exec 9>"$STATE/lock"
    flock -n 9 || die '已有 kernel-guard 操作运行中。'
    local audit
    audit=$(dpkg --audit)
    [[ -z $audit ]] || die "dpkg 状态不完整，先修复包管理器：$audit"
    local lock
    # Do not remove lock files. Refuse while apt/dpkg owns a package-manager lock.
    need fuser
    for lock in /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock; do
        if fuser "$lock" >/dev/null 2>&1; then die 'APT/dpkg 正在运行，请等待完成后重试。'; fi
    done
}
snapshot() {
    local dest
    dest=$(mktemp -d "$STATE/backup-$(date +%Y%m%d-%H%M%S)-XXXXXX")
    cp -a /etc/default/grub "$dest/grub"
    [[ ! -d /etc/default/grub.d ]] || cp -a /etc/default/grub.d "$dest/grub.d"
    cp -a /boot/grub/grub.cfg "$dest/grub.cfg"
    [[ ! -f /boot/grub/grubenv ]] || cp -a /boot/grub/grubenv "$dest/grubenv"
    printf '配置备份：%s\n' "$dest"
}
pin_default() {
    local ver=$1 entry
    boot_files "$ver"
    entry=$(grub_entry "$ver") || die '找不到内核对应的普通 GRUB 菜单项。'
    install -d -m 0755 /etc/default/grub.d
    if [[ -e $OVERRIDE ]]; then
        grep -q '^# Managed by kernel-guard;' "$OVERRIDE" || die '目标 GRUB 配置已存在且不属于本工具，拒绝覆盖。'
    fi
    # IDs are parsed from the existing GRUB menu, never guessed from distro names.
    printf '# Managed by kernel-guard; confirmed bootable release: %s\nGRUB_DEFAULT="%s"\nGRUB_SAVEDEFAULT=false\nGRUB_TIMEOUT_STYLE=menu\nGRUB_TIMEOUT=10\n' "$ver" "$entry" > "$OVERRIDE"
    chmod 0644 "$OVERRIDE"
    grub-editenv /boot/grub/grubenv unset next_entry
    update-grub
    grub-script-check /boot/grub/grub.cfg
    python3 "$HELPER" grub-default "$entry" /boot/grub/grub.cfg
}
usage() {
    cat <<'EOF'
用法（无参数默认 status）：
  kernel-guard.sh status
  kernel-guard.sh menu
  kernel-guard.sh verify RELEASE PACKAGE_DIR
  kernel-guard.sh install RELEASE PACKAGE_DIR [--apply]
  kernel-guard.sh keep-current
  kernel-guard.sh trial RELEASE
  kernel-guard.sh confirm RELEASE

RELEASE 是 uname -r 使用的完整名称，例如 7.3.6+，不是上游版本标签。
PACKAGE_DIR 必须含 SHA256SUMS 和且仅含该版本的 image/headers .deb。
install 默认只校验和显示计划，--apply 才安装。脚本从不自动重启。
EOF
}
menu() {
    [[ -t 0 ]] || die '交互菜单需要终端；也可直接使用 --help 中的子命令。'
    local choice release directory answer
    while true; do
        printf '\nKernel Guard（不会自动重启）\n1) 检查当前状态\n2) 校验内核包\n3) 安装已校验的内核包\n4) 设置一次性试启动\n5) 确认当前内核为默认\n6) 固定当前可用内核\n0) 退出\n'
        read -r -p '请选择：' choice || return 0
        case "$choice" in
            0) return 0 ;;
            1) status ;;
            2|3)
                read -r -p '完整内核 release：' release || return 0
                read -r -p '软件包目录：' directory || return 0
                main verify "$release" "$directory"
                if [[ $choice == 3 ]]; then
                    read -r -p '确认来源可信且要安装？输入 INSTALL：' answer || return 0
                    if [[ $answer == INSTALL ]]; then main install "$release" "$directory" --apply; fi
                fi
                ;;
            4|5)
                read -r -p '完整内核 release：' release || return 0
                if [[ $choice == 4 ]]; then main trial "$release"; else main confirm "$release"; fi
                ;;
            6) main keep-current ;;
            *) printf '无效选择。\n' ;;
        esac
    done
}
status() {
    printf '当前运行：'; uname -r
    printf '\n已安装的启动镜像：\n'
    if [[ -d /boot ]]; then find /boot -maxdepth 1 -name 'vmlinuz-*' -print | sort -V; fi
    printf '\nGRUB 环境：\n'
    if command -v grub-editenv >/dev/null && [[ -f /boot/grub/grubenv ]]; then grub-editenv /boot/grub/grubenv list; fi
    printf '\n脚本管理的默认项：\n'
    [[ ! -f $OVERRIDE ]] || cat "$OVERRIDE"
    printf '\nTCP 算法（名称 bbr 不能证明实现版本）：\n'
    if command -v sysctl >/dev/null; then sysctl net.ipv4.tcp_congestion_control 2>/dev/null || true; fi
}
main() {
    local cmd=${1:-status}
    case "$cmd" in
        -h|--help|help) usage ;;
        status) status ;;
        menu) [[ $# == 1 ]] || die 'menu 不需要参数。'; menu ;;
        verify)
            [[ $# == 3 ]] || die 'verify 需要 RELEASE PACKAGE_DIR。'
            version_ok "$2"
            python3 "$HELPER" verify "$2" "$3"
            ;;
        install)
            [[ $# == 3 || ( $# == 4 && $4 == --apply ) ]] || die 'install 需要 RELEASE PACKAGE_DIR [--apply]。'
            version_ok "$2"
            local ver=$2 directory=$3 current stage pkg
            local -a packages=()
            python3 "$HELPER" verify "$ver" "$directory"
            if [[ $# == 3 ]]; then
                printf '\n仅校验，未修改系统。确认包来源可信后，添加 --apply 执行安装。\n'
                return
            fi
            prepare
            current=$(uname -r)
            [[ $current != "$ver" ]] || die '目标就是当前运行内核，无需重装。'
            boot_files "$current"
            snapshot
            # Freeze the known-running kernel BEFORE package postinst regenerates GRUB.
            pin_default "$current"
            stage=$(mktemp -d "$STATE/packages-XXXXXX")
            cp -- "$directory/SHA256SUMS" "$stage/SHA256SUMS"
            while IFS= read -r pkg; do cp -- "$directory/$pkg" "$stage/$pkg"; done < <(python3 "$HELPER" files "$ver" "$directory")
            # Validate again after copying into root-owned staging (avoid source TOCTOU).
            python3 "$HELPER" verify "$ver" "$stage"
            while IFS= read -r pkg; do packages+=("$stage/$pkg"); done < <(python3 "$HELPER" files "$ver" "$stage")
            [[ ${#packages[@]} -gt 0 ]] || die '没有可安装的软件包。'
            apt-get --no-remove install "${packages[@]}"
            boot_files "$ver"
            pin_default "$current"
            printf '\n已安装 %s；默认仍为 %s。未重启、未删除任何旧内核。\n' "$ver" "$current"
            printf '下一步可在具备 VNC 控制台时执行：%s trial %s\n' "$0" "$ver"
            ;;
        keep-current)
            [[ $# == 1 ]] || die 'keep-current 不需要参数。'
            prepare; snapshot
            pin_default "$(uname -r)"
            printf '已固定默认启动当前内核：%s；未重启。\n' "$(uname -r)"
            ;;
        trial)
            [[ $# == 2 ]] || die 'trial 需要 RELEASE。'
            prepare
            local target=$2 entry current
            version_ok "$target"; current=$(uname -r)
            [[ $target != "$current" ]] || die '目标内核已在运行。'
            boot_files "$target"; boot_files "$current"
            snapshot; pin_default "$current"
            entry=$(grub_entry "$target")
            grub-reboot "$entry"
            grub-editenv /boot/grub/grubenv list | grep -Fx -- "next_entry=$entry" >/dev/null || die '一次性启动项写入失败。'
            printf '%s\n' "$target" > "$STATE/pending-trial"
            printf '下一次 GRUB 启动将试用 %s；长期默认保留 %s。未重启。\n' "$target" "$current"
            printf '警告：无法保证死机后自动重启或自动恢复网络；必须预先准备供应商 VNC。\n'
            ;;
        confirm)
            [[ $# == 2 ]] || die 'confirm 需要 RELEASE。'
            prepare; version_ok "$2"
            [[ $(uname -r) == "$2" ]] || die '当前没有运行目标内核，拒绝确认。'
            [[ -f $STATE/pending-trial && $(cat "$STATE/pending-trial") == "$2" ]] || die '没有匹配的一次性试启动记录。'
            snapshot; pin_default "$2"
            mv "$STATE/pending-trial" "$STATE/last-confirmed-trial"
            printf '已确认 %s 为默认启动内核。请自行确认网络、磁盘及业务均正常。\n' "$2"
            ;;
        *) usage; die "未知操作：$cmd" ;;
    esac
}
main "$@"
