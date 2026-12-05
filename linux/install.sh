#!/usr/bin/env bash
# LiteLoaderQQNT Linux 最小安装器
#
#   ./install.sh              安装 / 重新安装（自动选择 sudo）
#   ./install.sh --uninstall  卸载
#   ./install.sh --status     查看当前状态
#
# 做的事只有三步：
#   1. 把 LiteLoaderQQNT 与引导层部署到 <app>/LiteLoaderQQNT/ 与 <app>/app_launcher/llqqnt.js
#   2. 把 resources/app/package.json 的 main 改指向引导层（其余字段原样保留）
#   3. 备份原 package.json 到 package.json.llqqnt.bak
#
# 不碰 QQ 的二进制、不装 DLL、不做任何内存 patch —— Linux 版 QQ 没有文件校验。

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PAYLOAD_SRC="$(cd "${HERE}/.." && pwd)"   # 仓库根目录

QNAME="LiteLoaderQQNT"
BOOT_NAME="llqqnt.js"
PKG_BAK_SUFFIX=".llqqnt.bak"

info() { printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }
fail() { printf '\033[31m[-]\033[0m %s\n' "$*" >&2; }

# ---------------------------------------------------------------- QQ 定位

qq_running() {
    # 只判定这个 QQ_ROOT 自己的进程，避免便携副本/另一个安装互相误伤
    pgrep -f -- "${QQ_ROOT:-/opt/QQ}/qq" >/dev/null 2>&1
}

# QQ 在跑时改 package.json 不会立刻生效（进程已加载完 JS），但文件本身可以安全改写。
# 默认仍然拦一下，避免用户装完以为没生效；--force 或 LLQQNT_FORCE=1 可以放行。
require_qq_stopped() {
    if [ "${FORCE:-0}" = "1" ]; then
        qq_running && warn "QQ 正在运行，已按 --force 继续；重启 QQ 后生效。"
        return 0
    fi
    if qq_running; then
        fail "QQ 正在运行，请完全退出后再试（或加 --force 只写文件，重启后生效）。"
        exit 1
    fi
}

find_qq_root() {
    local c
    for c in "${QQ_ROOT:-}" /opt/QQ /usr/lib/QQ /usr/share/QQ "${HOME}/QQ" "${HOME}/Applications/QQ"; do
        [ -n "$c" ] || continue
        if [ -x "${c}/qq" ] && [ -d "${c}/resources/app" ]; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    return 1
}

# ---------------------------------------------------------------- 权限

# 把 SUDO 设为可用的提权前缀；不需要提权时为空
setup_sudo() {
    SUDO=()
    if [ -w "${APP_DIR}" ]; then
        return 0
    fi
    if [ "$(id -u)" -eq 0 ]; then
        return 0
    fi
    if ! command -v sudo >/dev/null 2>&1; then
        fail "${APP_DIR} 不可写，且没有可用的 sudo。请用 root 运行，或设置 QQ_ROOT 指向可写副本。"
        exit 1
    fi
    if sudo -n true 2>/dev/null; then
        SUDO=(sudo -n)          # 免密
    elif [ -n "${SUDO_ASKPASS:-}" ] && sudo -A true </dev/null 2>/dev/null; then
        SUDO=(sudo -A)          # 无人值守：由 SUDO_ASKPASS 提供密码
    else
        SUDO=(sudo)             # 交互式要密码
    fi
}

as_root() { "${SUDO[@]}" "$@"; }

# 与 linux/boot.js 的 defaultProfile() 保持一致
profile_dir() {
    printf '%s\n' "${LITELOADERQQNT_PROFILE:-${XDG_DATA_HOME:-$HOME/.local/share}/LiteLoaderQQNT}"
}

# ---------------------------------------------------------------- 状态

read_main() {
    python3 - "${APP_DIR}/package.json" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get("main", ""))
except Exception:
    print("")
PY
}

installed() {
    [ -f "${APP_DIR}/app_launcher/${BOOT_NAME}" ] && [ -f "${APP_DIR}/${QNAME}/src/main.js" ]
}

cmd_status() {
    if ! QQ_ROOT="$(find_qq_root)"; then
        fail "未找到 QQ 安装目录"
        return 1
    fi
    APP_DIR="${QQ_ROOT}/resources/app"
    printf 'QQ 目录      : %s\n' "$QQ_ROOT"
    printf '版本         : %s\n' "$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "${APP_DIR}/package.json" 2>/dev/null || echo '?')"
    printf 'package.json : main = %s\n' "$(read_main)"
    printf '已安装       : %s\n' "$(installed && echo yes || echo no)"
    printf '插件目录     : %s\n' "$(profile_dir)/plugins"
    [ -d "$(profile_dir)/plugins" ] || printf '               （首次启动 QQ 后创建）\n' 
    if [ -f "${APP_DIR}/package.json${PKG_BAK_SUFFIX}" ]; then
        printf '备份         : %s\n' "${APP_DIR}/package.json${PKG_BAK_SUFFIX}"
    fi
    command -v qq >/dev/null 2>&1 && printf 'qq 命令      : %s\n' "$(command -v qq)"
    if qq_running; then warn "QQ 正在运行，改 main 前需要完全退出。"; fi
}

# ---------------------------------------------------------------- 安装

cmd_install() {
    if ! QQ_ROOT="$(find_qq_root)"; then
        fail "未找到 QQ 安装目录（试过 /opt/QQ 等）。可用 QQ_ROOT=/path/to/QQ 指定。"
        exit 1
    fi
    APP_DIR="${QQ_ROOT}/resources/app"
    PKG="${APP_DIR}/package.json"
    [ -f "$PKG" ] || { fail "缺少 $PKG"; exit 1; }

    info "QQ 目录: $QQ_ROOT"
    require_qq_stopped

    # --- 校验源目录 ---
    [ -f "${PAYLOAD_SRC}/${QNAME}/src/main.js" ] || { fail "安装包缺少 ${QNAME}/，请确认解压完整。"; exit 1; }
    [ -f "${PAYLOAD_SRC}/linux/boot.js" ]        || { fail "安装包缺少 linux/boot.js。"; exit 1; }

    setup_sudo

    # --- 备份 ---
    if [ ! -f "${PKG}${PKG_BAK_SUFFIX}" ]; then
        as_root cp -p "$PKG" "${PKG}${PKG_BAK_SUFFIX}"
        ok "已备份 package.json -> package.json${PKG_BAK_SUFFIX}"
    else
        info "备份已存在，保留原备份"
    fi

    # --- 部署 ---
    as_root mkdir -p "${APP_DIR}/app_launcher"
    as_root rm -rf "${APP_DIR}/${QNAME}"
    as_root cp -a "${PAYLOAD_SRC}/${QNAME}" "${APP_DIR}/${QNAME}"
    ok "已部署 ${QNAME} -> ${APP_DIR}/${QNAME}"

    as_root install -m 644 "${PAYLOAD_SRC}/linux/boot.js" "${APP_DIR}/app_launcher/${BOOT_NAME}"
    ok "已部署引导层 -> ${APP_DIR}/app_launcher/${BOOT_NAME}"

    # --- 改 main（其余字段原样保留，写无 BOM UTF-8） ---
    # 先在 /tmp 生成，再用提权 cp 覆盖：/opt/QQ 属 root，直接写会失败
    local boot_main="./app_launcher/${BOOT_NAME}"
    local tmp_pkg
    tmp_pkg="$(mktemp)"
    trap 'rm -f "${tmp_pkg:-}"' EXIT
    python3 - "$PKG" "$boot_main" "$tmp_pkg" <<'PY'
import json, sys
src, main, dst = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src, encoding="utf-8") as fh:
    data = json.load(fh)
prev = data.get("main")
data["main"] = main
with open(dst, "w", encoding="utf-8", newline="\n") as fh:
    json.dump(data, fh, indent=2, ensure_ascii=False)
    fh.write("\n")
print(prev or "")
PY
    as_root cp "$tmp_pkg" "$PKG"
    as_root chmod 644 "$PKG"
    ok "package.json main -> ${boot_main}"

    echo
    ok "安装完成。启动 QQ 即可。"
    printf '    插件目录: %s\n' "$(profile_dir)/plugins"
    printf '    日志    : 启动 QQ 的终端输出，前缀 [llqqnt] 与 [Main]/[Preload]/[Renderer]\n'
    echo
    warn "QQ 自动更新后会把新版本解压到 ~/.config/QQ/versions/<ver>/ 并从那里加载，"
    warn "届时需要对本脚本重新指向（详见 README-linux.md）。"
}

# ---------------------------------------------------------------- 卸载

cmd_uninstall() {
    if ! QQ_ROOT="$(find_qq_root)"; then
        fail "未找到 QQ 安装目录"
        exit 1
    fi
    APP_DIR="${QQ_ROOT}/resources/app"
    PKG="${APP_DIR}/package.json"
    setup_sudo
    require_qq_stopped

    local bak="${PKG}${PKG_BAK_SUFFIX}"
    if [ -f "$bak" ]; then
        # 仅当 main 仍指向本加载器时才恢复，避免覆盖用户自己的改动
        local cur
        cur="$(read_main)"
        case "$cur" in
            *"${BOOT_NAME}"*)
                as_root cp -p "$bak" "$PKG"
                ok "package.json 已从备份恢复"
                ;;
            *)
                warn "main 已不是 LiteLoader 引导层（当前: ${cur}），跳过恢复"
                ;;
        esac
    else
        warn "没有备份文件 $bak，不动 package.json"
    fi

    as_root rm -f "${APP_DIR}/app_launcher/${BOOT_NAME}"
    ok "已移除引导层"

    if [ -d "${APP_DIR}/${QNAME}" ]; then
        local stamp
        stamp="$(date +%Y%m%d-%H%M%S)"
        as_root mv "${APP_DIR}/${QNAME}" "${APP_DIR}/${QNAME}.uninstalled-${stamp}"
        ok "目录已改名 ${QNAME}.uninstalled-${stamp}（插件与配置保留）"
    fi
}

# ---------------------------------------------------------------- 入口

FORCE=0
ACTION=""
for arg in "$@"; do
    case "$arg" in
        --uninstall|-u) ACTION="uninstall" ;;
        --status|-s)    ACTION="status" ;;
        --force|-f)     FORCE=1 ;;
        --help|-h)      ACTION="help" ;;
        *)              fail "未知参数: $arg"; exit 1 ;;
    esac
done
[ "${LLQQNT_FORCE:-0}" = "1" ] && FORCE=1

case "$ACTION" in
    uninstall) cmd_uninstall ;;
    status)    cmd_status ;;
    help)      sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' ;;
    *)         cmd_install ;;
esac
