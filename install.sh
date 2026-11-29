#!/usr/bin/env bash
# Installs the management tool only. No kernel installation or reboot here.
set -Eeuo pipefail
IFS=$'\n\t'
SOURCE_REF=d31f409cddbd8dc991cbd36d94505621bb9469cc
SOURCE_BASE="https://raw.githubusercontent.com/hoho9043/kernel-guard/$SOURCE_REF"
PREFIX=/usr/local
SKIP_DEPS=0
STAGE=
BOOTSTRAP=
die() { printf '安装失败：%s\n' "$*" >&2; exit 1; }
cleanup() {
    [[ -z $STAGE ]] || rm -rf -- "$STAGE"
    [[ -z $BOOTSTRAP ]] || rm -rf -- "$BOOTSTRAP"
}
trap cleanup EXIT
usage() {
    cat <<'EOF'
Kernel Guard 工具安装器（不安装内核、不更改 GRUB、不自动重启）
用法：sudo bash install.sh [--prefix /absolute/path] [--skip-deps]
默认安装到 /usr/local，通过 APT 安装依赖。
--skip-deps 仅供自定义 prefix 的离线依赖/隔离测试，不执行 APT。
EOF
}
download() {
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        --retry 2 --connect-timeout 10 --max-time 60 "$1" -o "$2"
}
check_files() {
    (
        cd "$1"
        if command -v sha256sum >/dev/null; then
            sha256sum --check SHA256SUMS
        elif command -v shasum >/dev/null; then
            shasum -a 256 --check SHA256SUMS
        else
            die '缺少 SHA256 校验工具。'
        fi
    )
}
check_launcher() {
    local launcher="$PREFIX/bin/kernel-guard"
    if [[ -e $launcher || -L $launcher ]]; then
        [[ ! -L $launcher && -f $launcher ]] || die '已有同名命令不是本安装器的普通文件，拒绝覆盖。'
        grep -q '^# Managed by kernel-guard installer$' "$launcher" || die '已有同名命令不属于本工具，拒绝覆盖。'
    fi
}
main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help|-h) usage; return ;;
            --prefix) [[ $# -ge 2 ]] || die '--prefix 缺少路径。'; PREFIX=$2; shift 2 ;;
            --skip-deps) SKIP_DEPS=1; shift ;;
            *) die "未知参数：$1" ;;
        esac
    done
    [[ $(uname -s) == Linux ]] || die '仅支持 Debian/Ubuntu Linux。'
    [[ $PREFIX =~ ^/[A-Za-z0-9_./-]+$ && $PREFIX != / && $PREFIX != */../* && $PREFIX != */.. ]] || die 'prefix 必须为不含空格或 .. 的绝对目录。'
    PREFIX=${PREFIX%/}
    if [[ $SKIP_DEPS == 1 ]]; then
        [[ $PREFIX != /usr/local && $PREFIX != /usr ]] || die '--skip-deps 只允许自定义隔离安装目录。'
    else
        [[ $EUID -eq 0 ]] || die '默认安装需要 root；请使用 sudo bash install.sh。'
        [[ -f /etc/os-release ]] || die '找不到 /etc/os-release。'
        # shellcheck source=/dev/null
        . /etc/os-release
        [[ ${ID:-} == debian || ${ID:-} == ubuntu ]] || die '自动依赖安装仅支持 Debian/Ubuntu。'
        command -v apt-get >/dev/null || die '找不到 apt-get。'
        command -v dpkg >/dev/null || die '找不到 dpkg。'
        local lock audit
        if command -v fuser >/dev/null; then
            for lock in /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock; do
                if fuser "$lock" >/dev/null 2>&1; then die 'APT/dpkg 正在运行，请稍后重试。'; fi
            done
        fi
        audit=$(dpkg --audit)
        [[ -z $audit ]] || die "dpkg 状态不完整，先修复：$audit"
    fi
    check_launcher
    # In a curl|bash bootstrap, curl should already exist; an apt-only host may not have it.
    if ! command -v curl >/dev/null; then
        [[ $SKIP_DEPS == 0 ]] || die '缺少 curl。'
        apt-get -o APT::Update::Error-Mode=any update
        apt-get -o DPkg::Lock::Timeout=60 install --yes --no-remove --no-install-recommends ca-certificates curl
    fi
    # Download and validate everything before modifying the installed tool.
    BOOTSTRAP=$(mktemp -d)
    chmod 0700 "$BOOTSTRAP"
    mkdir "$BOOTSTRAP/tools"
    download "$SOURCE_BASE/kernel-guard.sh" "$BOOTSTRAP/kernel-guard.sh"
    download "$SOURCE_BASE/tools/verify.py" "$BOOTSTRAP/tools/verify.py"
    cat > "$BOOTSTRAP/SHA256SUMS" <<'EOF'
f5e72ea1c5b128960fac91a9bb3110b10caadfaee90f1166b629c37609cdc23c  kernel-guard.sh
44e9307e1c69b84948877654572ec6c1356e4531611bf172f3c955f04f03fc67  tools/verify.py
EOF
    check_files "$BOOTSTRAP"
    bash -n "$BOOTSTRAP/kernel-guard.sh"
    if [[ $SKIP_DEPS == 0 ]]; then
        apt-get -o APT::Update::Error-Mode=any update
        apt-get -o DPkg::Lock::Timeout=60 install --yes --no-remove --no-install-recommends \
            ca-certificates curl python3 psmisc util-linux initramfs-tools-core
    fi
    command -v python3 >/dev/null || die '缺少 python3。'
    local home="$PREFIX/lib/kernel-guard" dest launcher
    install -d -m 0755 "$PREFIX/bin" "$home/releases"
    STAGE=$(mktemp -d "$home/releases/.stage-XXXXXX")
    install -d -m 0755 "$STAGE/tools"
    install -m 0755 "$BOOTSTRAP/kernel-guard.sh" "$STAGE/kernel-guard.sh"
    install -m 0755 "$BOOTSTRAP/tools/verify.py" "$STAGE/tools/verify.py"
    install -m 0644 "$BOOTSTRAP/SHA256SUMS" "$STAGE/SHA256SUMS"
    check_files "$STAGE"
    printf '%s\n' "$SOURCE_REF" > "$STAGE/SOURCE_REF"
    chmod 0644 "$STAGE/SOURCE_REF"
    # Verify the entry point before touching an existing installation.
    bash "$STAGE/kernel-guard.sh" --help >/dev/null
    # Install immutable per-run directories and switch via an atomic launcher rename.
    dest="$home/releases/$SOURCE_REF-$(basename "$STAGE")"
    chmod 0755 "$STAGE"
    mv -- "$STAGE" "$dest"
    STAGE=
    launcher=$(mktemp "$PREFIX/bin/.kernel-guard-XXXXXX")
    printf '#!/usr/bin/env bash\n# Managed by kernel-guard installer\nexec bash %q "$@"\n' "$dest/kernel-guard.sh" > "$launcher"
    chmod 0755 "$launcher"
    # Recheck after the downloads/apt transaction, before replacing the command.
    check_launcher
    if [[ -f $PREFIX/bin/kernel-guard ]]; then
        cp -p "$PREFIX/bin/kernel-guard" "$dest/previous-launcher"
    fi
    mv -f -- "$launcher" "$PREFIX/bin/kernel-guard"
    printf '\n安装完成，源码固定为：%s\n命令：%s/bin/kernel-guard menu\n只读检查：%s/bin/kernel-guard status\n' "$SOURCE_REF" "$PREFIX" "$PREFIX"
    printf '未安装任何内核、未修改 GRUB、未自动重启。旧工具版本保存在 %s/releases/。\n' "$home"
}
main "$@"
