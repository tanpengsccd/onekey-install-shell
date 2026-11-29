#!/usr/bin/env bash
# ==============================================================================
# GOST v3 SOCKS5 代理服务一键安装与管理脚本
# 适用系统: Debian 11 (bullseye) / 12 (bookworm) / 13 (trixie) 及 Ubuntu 各版本
# 功能说明:
#   - 基于 GOST v3 单二进制部署标准 SOCKS5 服务 (默认开启 TCP + UDP Associate)
#   - 支持无参进入交互式配置向导 / 运维管理菜单 (兼容 bash <(curl ...) 与管道调用)
#   - 支持命令行参数或 -y 一键非交互式安装与增量修改配置
#   - 默认随机未占用高端口 (10000-60000) + 随机高强度账密，支持 --no-auth 与 IP 白名单
#   - 支持指定监听地址、出站网卡/源 IP、NAT 公网 IP 及 UDP 中继端口池
#   - 独立 gost-socks.service 与 /etc/gost-socks 配置目录，自动联动 ufw / firewalld
#   - 输出标准 socks5:// 链接、Clash/Mihomo 节点配置、Telegram 一键代理链接与 curl 测试命令
# ==============================================================================

set -euo pipefail

# 常量与路径定义
SCRIPT_VERSION="1.0.0"
SERVICE_NAME="gost-socks"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
GOST_BIN="/usr/local/bin/gost"
CONFIG_DIR="/etc/gost-socks"
CONFIG_FILE="${CONFIG_DIR}/config.yaml"
ENV_FILE="${CONFIG_DIR}/socks.env"
GITHUB_REPO="go-gost/gost"
FALLBACK_GOST_VERSION="v3.3.3"
UDP_PORT_SPAN=64

# 运行时状态与命令行入参缓存
ACTION=""
HAS_CONFIG_ARGS="false"
FORCE_AUTO="false"
FORCE_INTERACTIVE="false"
SKIP_FIREWALL="false"
GH_PROXY=""
TARGET_VERSION=""

ARG_PORT=""
ARG_LISTEN=""
ARG_LISTEN_SET="false"
ARG_USER=""
ARG_PASS=""
ARG_AUTH_MODE=""       # "auth" | "no-auth" | ""
ARG_UDP_MODE=""        # "true" | "false" | ""
ARG_UDP_RANGE=""
ARG_ALLOW_IPS=""
ARG_ALLOW_IPS_SET="false"
ARG_OUTBOUND=""
ARG_OUTBOUND_SET="false"
ARG_PUBLIC_IP=""
ARG_PUBLIC_IP_SET="false"

# 最终生效配置变量
SOCKS_PORT=""
SOCKS_LISTEN=""
SOCKS_AUTH="true"
SOCKS_USER=""
SOCKS_PASS=""
SOCKS_UDP="true"
SOCKS_UDP_MIN=""
SOCKS_UDP_MAX=""
SOCKS_ALLOW_IPS=""
SOCKS_OUTBOUND=""
SOCKS_PUBLIC_IP=""

TMP_WORK_DIR=""

cleanup() {
    if [[ -n "${TMP_WORK_DIR:-}" && -d "${TMP_WORK_DIR}" ]]; then
        rm -rf "${TMP_WORK_DIR}"
    fi
}
trap cleanup EXIT

# 终端颜色
if [[ -t 1 ]]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    CYAN='\033[0;36m'
    BOLD='\033[1m'
    NC='\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' CYAN='' BOLD='' NC=''
fi

info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
die()     { error "$*"; exit 1; }

usage() {
    cat <<'EOF'
GOST v3 SOCKS5 服务一键安装与管理脚本
适配: Debian 11 / 12 / 13 与 Ubuntu

用法:
  bash <(curl -fsSL https://iilog.com/socks.sh) [选项]

模式说明:
  - 不带参数运行       未安装时进入交互式配置向导；已安装时进入交互式运维菜单
  - 带配置参数或 -y    直接执行一键非交互部署（未指定的端口/账密自动生成或保留原值）

配置选项:
  -p, --port <端口>          设置 SOCKS5 监听端口 (1-65535，新装默认: 10000-60000 随机空闲端口)
  -u, --user <用户名>        设置认证用户名 (新装默认: 随机生成)
  -P, --pass <密码>          设置认证密码 (新装默认: 随机生成 18 位高强度密码)
      --no-auth              禁用账密认证 (免密访问，公网监听时建议配合 --allow-ip)
  -l, --listen <IP>          设置监听 IP 地址 (默认: 双栈监听全部网卡，传 all 恢复双栈)
      --no-udp               禁用 UDP Associate 转发 (默认开启 TCP + UDP)
      --udp-range <MIN-MAX>  自定义 UDP 中继端口池范围 (默认: <PORT>-<PORT+63>)
      --allow-ip <CIDR,...>  设置来源客户端 IP/CIDR 白名单，多个用逗号分隔 (传 none 清空)
      --interface <网卡名>   指定出站流量绑定的网卡名称，如 eth0 / wgcf (传 none 清空)
      --out-ip <IP>          指定出站流量绑定的源 IP 地址 (传 none 清空)
      --public-ip <IP>       显式指定公网 IP (用于云厂商 NAT 机器 UDP 回包及展示，传 auto 自动探测)
      --gh-proxy <URL>       指定 GitHub 下载加速前缀 (例如: https://gh-proxy.com/)
      --version <TAG>        指定安装的 gost v3 版本 (例如: v3.3.3，默认最新稳定版)
      --no-firewall          跳过自动配置 ufw / firewalld 防火墙规则
  -y, --auto                 非交互全自动安装 (全部采用默认/随机安全参数)
  -i, --interactive          强制进入交互式配置向导

管理选项:
      --status, --info       查看服务状态及客户端连接信息 (socks5:// / Clash / TG / curl)
      --restart              重启 gost-socks 服务
      --update               升级 gost 二进制内核至最新 v3 版本
      --uninstall            卸载 gost-socks 服务并清理配置与防火墙规则
  -h, --help                 显示此帮助信息

示例:
  # 交互式配置或管理菜单
  bash <(curl -fsSL https://iilog.com/socks.sh)

  # 全自动随机高端口 + 随机强账密一键部署
  bash <(curl -fsSL https://iilog.com/socks.sh) -y

  # 一键指定端口与账密安装
  bash <(curl -fsSL https://iilog.com/socks.sh) -p 20808 -u myuser -P MyStrongPass123

  # 限定来源 IP 白名单并指定出口 IP
  bash <(curl -fsSL https://iilog.com/socks.sh) -p 20808 --allow-ip 1.2.3.4,5.6.0.0/16 --out-ip 198.51.100.10

  # 查看连接信息 / 卸载服务
  bash <(curl -fsSL https://iilog.com/socks.sh) --info
  bash <(curl -fsSL https://iilog.com/socks.sh) --uninstall
EOF
}

# 判断是否存在可用交互终端 (兼容 bash <(curl ...) 和 curl ... | bash)
has_tty() {
    if [[ -t 0 ]]; then
        return 0
    fi
    if [[ -c /dev/tty ]] && (: </dev/tty) 2>/dev/null; then
        return 0
    fi
    return 1
}

# 安全交互读取函数
prompt_input() {
    local prompt_text="$1"
    local default_val="${2:-}"
    local input_val=""

    if [[ -n "$default_val" ]]; then
        if [[ -t 0 ]]; then
            read -r -p "${prompt_text} [默认: ${default_val}]: " input_val || true
        else
            read -r -p "${prompt_text} [默认: ${default_val}]: " input_val </dev/tty || true
        fi
        printf '%s' "${input_val:-$default_val}"
    else
        if [[ -t 0 ]]; then
            read -r -p "${prompt_text}: " input_val || true
        else
            read -r -p "${prompt_text}: " input_val </dev/tty || true
        fi
        printf '%s' "$input_val"
    fi
}

validate_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

validate_udp_range() {
    local range="$1"
    if [[ ! "$range" =~ ^([0-9]+)-([0-9]+)$ ]]; then
        return 1
    fi
    local lo="${BASH_REMATCH[1]}"
    local hi="${BASH_REMATCH[2]}"
    validate_port "$lo" && validate_port "$hi" && (( hi >= lo ))
}

validate_no_control_chars() {
    local val="$1"
    [[ ! "$val" =~ [[:cntrl:]] ]]
}

normalize_gh_proxy() {
    local prefix="$1"
    [[ -z "$prefix" ]] && { printf ''; return 0; }
    [[ "$prefix" == */ ]] || prefix="${prefix}/"
    printf '%s' "$prefix"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -p|--port)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个端口号参数"
                validate_port "$2" || die "无效的端口号: $2 (范围 1-65535)"
                ARG_PORT="$2"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            -u|--user)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个用户名参数"
                [[ -n "$2" ]] || die "用户名不能为空 (如需免密请使用 --no-auth)"
                validate_no_control_chars "$2" || die "用户名包含非法控制字符"
                ARG_USER="$2"
                ARG_AUTH_MODE="auth"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            -P|--pass|--password)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个密码参数"
                [[ -n "$2" ]] || die "密码不能为空 (如需免密请使用 --no-auth)"
                validate_no_control_chars "$2" || die "密码包含非法控制字符"
                ARG_PASS="$2"
                ARG_AUTH_MODE="auth"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --no-auth)
                ARG_AUTH_MODE="no-auth"
                HAS_CONFIG_ARGS="true"
                shift
                ;;
            -l|--listen|--bind-ip)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个监听 IP 参数"
                if [[ "$2" == "all" || "$2" == "*" ]]; then
                    ARG_LISTEN=""
                else
                    ARG_LISTEN="$2"
                fi
                ARG_LISTEN_SET="true"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --no-udp)
                ARG_UDP_MODE="false"
                HAS_CONFIG_ARGS="true"
                shift
                ;;
            --udp)
                ARG_UDP_MODE="true"
                HAS_CONFIG_ARGS="true"
                shift
                ;;
            --udp-range)
                [[ $# -ge 2 ]] || die "选项 $1 需要 <MIN-MAX> 格式的端口范围"
                validate_udp_range "$2" || die "无效的 UDP 端口范围: $2 (示例: 20000-20063)"
                ARG_UDP_RANGE="$2"
                ARG_UDP_MODE="true"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --allow-ip)
                [[ $# -ge 2 ]] || die "选项 $1 需要 IP 或 CIDR 参数"
                if [[ "$2" == "none" || "$2" == "clear" ]]; then
                    ARG_ALLOW_IPS=""
                else
                    ARG_ALLOW_IPS="$2"
                fi
                ARG_ALLOW_IPS_SET="true"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --interface)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个网卡名称参数"
                if [[ "$2" == "none" || "$2" == "clear" ]]; then
                    ARG_OUTBOUND=""
                else
                    ARG_OUTBOUND="$2"
                fi
                ARG_OUTBOUND_SET="true"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --out-ip|--outbound-ip)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个出站 IP 参数"
                if [[ "$2" == "none" || "$2" == "clear" ]]; then
                    ARG_OUTBOUND=""
                else
                    ARG_OUTBOUND="$2"
                fi
                ARG_OUTBOUND_SET="true"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --public-ip)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个公网 IP 参数"
                if [[ "$2" == "auto" || "$2" == "none" || "$2" == "clear" ]]; then
                    ARG_PUBLIC_IP=""
                else
                    ARG_PUBLIC_IP="$2"
                fi
                ARG_PUBLIC_IP_SET="true"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --gh-proxy)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个 URL 前缀参数"
                GH_PROXY="$(normalize_gh_proxy "$2")"
                shift 2
                ;;
            --version)
                [[ $# -ge 2 ]] || die "选项 $1 需要一个版本号参数 (如 v3.3.3)"
                TARGET_VERSION="$2"
                HAS_CONFIG_ARGS="true"
                shift 2
                ;;
            --no-firewall)
                SKIP_FIREWALL="true"
                shift
                ;;
            -y|--auto)
                FORCE_AUTO="true"
                shift
                ;;
            -i|--interactive)
                FORCE_INTERACTIVE="true"
                shift
                ;;
            --status|--info)
                ACTION="status"
                shift
                ;;
            --restart)
                ACTION="restart"
                shift
                ;;
            --update)
                ACTION="update"
                shift
                ;;
            --uninstall)
                ACTION="uninstall"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "未知参数: $1 (使用 --help 查看帮助)"
                ;;
        esac
    done

    if [[ "$ARG_AUTH_MODE" == "no-auth" && ( -n "$ARG_USER" || -n "$ARG_PASS" ) ]]; then
        die "--no-auth 不能与 -u/--user 或 -P/--pass 同时使用"
    fi
}

require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        die "请使用 root 权限运行此脚本 (例如: sudo bash $0)"
    fi
}

detect_os() {
    [[ -r /etc/os-release ]] || die "无法读取 /etc/os-release，无法识别操作系统"
    # shellcheck disable=SC1091
    source /etc/os-release

    OS_ID="${ID:-unknown}"
    OS_ID_LIKE="${ID_LIKE:-}"
    OS_VERSION_ID="${VERSION_ID:-unknown}"
    OS_CODENAME="${VERSION_CODENAME:-}"
    OS_PRETTY="${PRETTY_NAME:-$OS_ID $OS_VERSION_ID}"

    case "$OS_ID" in
        debian)
            if [[ ! "$OS_VERSION_ID" =~ ^(11|12|13|14)$ ]]; then
                warn "当前 Debian 版本 (${OS_VERSION_ID}) 不在主要测试范围 (11/12/13) 内，将尝试兼容安装"
            fi
            ;;
        ubuntu)
            :
            ;;
        *)
            if [[ "$OS_ID_LIKE" == *ubuntu* || "$OS_ID_LIKE" == *debian* ]]; then
                warn "检测到 Debian/Ubuntu 衍生系统 (${OS_ID})，将尝试兼容安装"
            else
                die "不支持的操作系统: ${OS_PRETTY} (仅支持 Debian 11/12/13 和 Ubuntu)"
            fi
            ;;
    esac

    local raw_arch
    raw_arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
    case "$raw_arch" in
        amd64|x86_64)       GOST_ARCH="amd64" ;;
        arm64|aarch64)      GOST_ARCH="arm64" ;;
        armhf|armv7l|armv7) GOST_ARCH="armv7" ;;
        armel|armv6l|armv6) GOST_ARCH="armv6" ;;
        i386|i686|x86)      GOST_ARCH="386" ;;
        riscv64)            GOST_ARCH="riscv64" ;;
        s390x)              GOST_ARCH="s390x" ;;
        loong64|loongarch64) GOST_ARCH="loong64" ;;
        *) die "不支持的 CPU 架构: ${raw_arch}" ;;
    esac

    info "检测到系统: ${OS_PRETTY} (ARCH=${GOST_ARCH})"
}

ensure_base_tools() {
    local missing=()
    command -v curl >/dev/null 2>&1 || missing+=("curl")
    command -v tar >/dev/null 2>&1 || missing+=("tar")
    command -v sha256sum >/dev/null 2>&1 || missing+=("coreutils")
    command -v ss >/dev/null 2>&1 || missing+=("iproute2")

    if [[ ! -d /etc/ssl/certs ]]; then
        missing+=("ca-certificates")
    fi

    if (( ${#missing[@]} > 0 )); then
        export DEBIAN_FRONTEND=noninteractive
        info "安装基础依赖组件 (${missing[*]})..."
        apt-get update -qq
        apt-get install -y -qq ca-certificates "${missing[@]}"
    fi
}

is_installed() {
    [[ -f "$CONFIG_FILE" || -f "$SERVICE_FILE" ]]
}

is_gost_v3_ready() {
    [[ -x "$GOST_BIN" ]] || return 1
    local ver_out
    ver_out="$("$GOST_BIN" -V 2>/dev/null || true)"
    [[ "$ver_out" =~ ^gost[[:space:]]+3\. ]]
}

# 生成字母数字随机串 (先定量读取 /dev/urandom 再过滤，避免 SIGPIPE 被忽略时 tr 死循环)
random_alnum() {
    local len="$1"
    local chars=""
    while (( ${#chars} < len )); do
        local chunk
        chunk="$(head -c 256 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' || true)"
        chars+="$chunk"
    done
    printf '%s' "${chars:0:len}"
}

random_username() {
    local suffix=""
    while (( ${#suffix} < 6 )); do
        suffix+="$(head -c 128 /dev/urandom | LC_ALL=C tr -dc 'a-z0-9' || true)"
    done
    printf 'sk_%s' "${suffix:0:6}"
}

is_port_in_use() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -tuln 2>/dev/null | awk '{print $5}' | grep -qE "(^|:|\\])${port}$"
        return $?
    fi
    return 1
}

is_port_range_free() {
    local lo="$1"
    local hi="$2"
    if ! command -v ss >/dev/null 2>&1; then
        return 0
    fi
    local used_ports
    used_ports="$(ss -tuln 2>/dev/null | awk 'NR>1 {sub(/^.*:/, "", $5); if ($5 ~ /^[0-9]+$/) print $5}' | sort -nu)"
    local p
    while read -r p; do
        [[ -z "$p" ]] && continue
        if (( p >= lo && p <= hi )); then
            return 1
        fi
    done <<< "$used_ports"
    return 0
}

compute_default_udp_range() {
    local base_port="$1"
    local min_p="$base_port"
    local max_p=$(( base_port + UDP_PORT_SPAN - 1 ))
    if (( max_p > 65535 )); then
        max_p=65535
        min_p=$(( 65535 - UDP_PORT_SPAN + 1 ))
    fi
    printf '%s-%s' "$min_p" "$max_p"
}

pick_random_free_port() {
    local attempt port max_p
    for (( attempt = 0; attempt < 80; attempt++ )); do
        port=$(( 10000 + (RANDOM * 32768 + RANDOM) % 50000 ))
        max_p=$(( port + UDP_PORT_SPAN - 1 ))
        if ! is_port_in_use "$port" && is_port_range_free "$port" "$max_p"; then
            printf '%s' "$port"
            return 0
        fi
    done
    printf '20808'
}

# 读取已有持久化状态
load_existing_env() {
    OLD_PORT=""
    OLD_UDP="false"
    OLD_UDP_MIN=""
    OLD_UDP_MAX=""

    if [[ -r "$ENV_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$ENV_FILE"
        OLD_PORT="${SOCKS_PORT:-}"
        OLD_UDP="${SOCKS_UDP:-false}"
        OLD_UDP_MIN="${SOCKS_UDP_MIN:-}"
        OLD_UDP_MAX="${SOCKS_UDP_MAX:-}"
    fi
}

save_env_file() {
    install -d -m 0700 "$CONFIG_DIR"
    local tmp_env
    tmp_env="$(mktemp "${CONFIG_DIR}/.socks.env.XXXXXX")"
    chmod 0600 "$tmp_env"
    {
        echo "# Generated by socks.sh - DO NOT EDIT MANUALLY"
        printf 'SOCKS_PORT=%q\n' "$SOCKS_PORT"
        printf 'SOCKS_LISTEN=%q\n' "$SOCKS_LISTEN"
        printf 'SOCKS_AUTH=%q\n' "$SOCKS_AUTH"
        printf 'SOCKS_USER=%q\n' "$SOCKS_USER"
        printf 'SOCKS_PASS=%q\n' "$SOCKS_PASS"
        printf 'SOCKS_UDP=%q\n' "$SOCKS_UDP"
        printf 'SOCKS_UDP_MIN=%q\n' "$SOCKS_UDP_MIN"
        printf 'SOCKS_UDP_MAX=%q\n' "$SOCKS_UDP_MAX"
        printf 'SOCKS_ALLOW_IPS=%q\n' "$SOCKS_ALLOW_IPS"
        printf 'SOCKS_OUTBOUND=%q\n' "$SOCKS_OUTBOUND"
        printf 'SOCKS_PUBLIC_IP=%q\n' "$SOCKS_PUBLIC_IP"
    } >"$tmp_env"
    mv -f "$tmp_env" "$ENV_FILE"
}

# YAML 单引号安全转义: 将 ' 替换为 ''
yaml_quote() {
    local s="$1"
    s="${s//\'/\'\'}"
    printf "'%s'" "$s"
}

# Shell 单引号安全转义: 将 ' 替换为 '\''
shell_quote() {
    local s="$1"
    s="${s//\'/\'\\\'\'}"
    printf "'%s'" "$s"
}

# RFC 3986 URL 百分号编码 (用于含特殊字符的账密生成 URI)
urlencode() {
    local LC_ALL=C
    local str="$1"
    local i ch out=""
    for (( i = 0; i < ${#str}; i++ )); do
        ch="${str:i:1}"
        case "$ch" in
            [a-zA-Z0-9.~_-]) out+="$ch" ;;
            *)
                local hex
                printf -v hex '%%%02X' "'$ch"
                out+="$hex"
                ;;
        esac
    done
    printf '%s' "$out"
}

format_listen_addr() {
    local ip="$1"
    local port="$2"
    if [[ -z "$ip" ]]; then
        printf ':%s' "$port"
    elif [[ "$ip" == *:* && "$ip" != \[*\] ]]; then
        printf '[%s]:%s' "$ip" "$port"
    else
        printf '%s:%s' "$ip" "$port"
    fi
}

detect_public_ipv4() {
    local ip=""
    local endpoints=(
        "https://api4.ipify.org"
        "https://ipv4.icanhazip.com"
        "https://4.ipw.cn"
    )
    local url
    for url in "${endpoints[@]}"; do
        ip="$(curl -4 -fsSL --connect-timeout 2 --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            printf '%s' "$ip"
            return 0
        fi
    done
    printf ''
}

detect_public_ipv6() {
    local ip=""
    local endpoints=(
        "https://api6.ipify.org"
        "https://ipv6.icanhazip.com"
        "https://6.ipw.cn"
    )
    local url
    for url in "${endpoints[@]}"; do
        ip="$(curl -6 -fsSL --connect-timeout 2 --max-time 4 "$url" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ -n "$ip" && "$ip" == *:* && ! "$ip" =~ [[:space:]\<\>] ]]; then
            printf '%s' "$ip"
            return 0
        fi
    done
    printf ''
}

is_local_interface_ipv4() {
    local target_ip="$1"
    [[ -n "$target_ip" ]] || return 1
    if command -v ip >/dev/null 2>&1; then
        ip -4 -o addr show 2>/dev/null | awk '{split($4, a, "/"); print a[1]}' | grep -qxF "$target_ip"
        return $?
    fi
    return 1
}

resolve_latest_gost_tag() {
    if [[ -n "$TARGET_VERSION" ]]; then
        if [[ "$TARGET_VERSION" == v* ]]; then
            printf '%s' "$TARGET_VERSION"
        else
            printf 'v%s' "$TARGET_VERSION"
        fi
        return 0
    fi

    local tag=""
    local release_json=""

    # 1. 尝试通过 GitHub API 查询最新稳定版
    release_json="$(curl -fsSL --connect-timeout 8 --max-time 15 \
        "https://api.github.com/repos/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"
    tag="$(printf '%s\n' "$release_json" | awk -F'"' '/"tag_name"/ {print $4; exit}' || true)"

    # 2. 若触发 API 限流，尝试通过 releases/latest 302 跳转解析 tag
    if [[ -z "$tag" ]]; then
        local redirect_url=""
        redirect_url="$(curl -fsSLI --connect-timeout 8 --max-time 15 -o /dev/null -w '%{url_effective}' \
            "${GH_PROXY}https://github.com/${GITHUB_REPO}/releases/latest" 2>/dev/null || true)"
        if [[ "$redirect_url" == *"/releases/tag/"* ]]; then
            tag="${redirect_url##*/releases/tag/}"
            tag="${tag%%\?*}"
            tag="${tag%%/*}"
        fi
    fi

    if [[ -n "$tag" && "$tag" =~ ^v3\. ]]; then
        printf '%s' "$tag"
    else
        warn "未能从 GitHub 动态查询最新版本号，回退使用稳定版本 ${FALLBACK_GOST_VERSION}" >&2
        printf '%s' "$FALLBACK_GOST_VERSION"
    fi
}

install_or_update_gost_binary() {
    local force_download="${1:-false}"

    if [[ "$force_download" == "false" && -z "$TARGET_VERSION" ]] && is_gost_v3_ready; then
        info "检测到已安装 GOST v3: $("$GOST_BIN" -V 2>/dev/null | head -n 1)"
        return 0
    fi

    local tag ver_num tarball_name download_url checksum_url
    tag="$(resolve_latest_gost_tag)"
    ver_num="${tag#v}"
    tarball_name="gost_${ver_num}_linux_${GOST_ARCH}.tar.gz"
    download_url="${GH_PROXY}https://github.com/${GITHUB_REPO}/releases/download/${tag}/${tarball_name}"
    checksum_url="${GH_PROXY}https://github.com/${GITHUB_REPO}/releases/download/${tag}/checksums.txt"

    TMP_WORK_DIR="$(mktemp -d /tmp/gost-install.XXXXXX)"
    info "正在下载 GOST ${tag} (${tarball_name})..."
    if ! curl -fL --connect-timeout 15 --max-time 300 --retry 2 "$download_url" -o "${TMP_WORK_DIR}/${tarball_name}"; then
        die "下载 GOST 失败: ${download_url} (国内机器可通过 --gh-proxy 指定加速前缀)"
    fi

    # 校验 SHA256 (若 checksums.txt 可正常获取)
    if curl -fsSL --connect-timeout 10 --max-time 30 "$checksum_url" -o "${TMP_WORK_DIR}/checksums.txt" 2>/dev/null; then
        local expected_sum actual_sum
        expected_sum="$(awk -v f="$tarball_name" '$2 == f || $2 == ("*" f) {print $1; exit}' "${TMP_WORK_DIR}/checksums.txt" || true)"
        if [[ -n "$expected_sum" ]]; then
            actual_sum="$(sha256sum "${TMP_WORK_DIR}/${tarball_name}" | awk '{print $1}')"
            if [[ "$expected_sum" != "$actual_sum" ]]; then
                die "SHA256 校验不匹配 (预期: ${expected_sum}, 实际: ${actual_sum})"
            fi
            info "SHA256 完整性校验通过"
        fi
    fi

    tar -xzf "${TMP_WORK_DIR}/${tarball_name}" -C "${TMP_WORK_DIR}"
    [[ -f "${TMP_WORK_DIR}/gost" ]] || die "解压产物中未找到 gost 可执行文件"

    install -d -m 0755 "$(dirname "$GOST_BIN")"
    install -m 0755 "${TMP_WORK_DIR}/gost" "${GOST_BIN}.new"
    mv -f "${GOST_BIN}.new" "$GOST_BIN"

    rm -rf "${TMP_WORK_DIR}"
    TMP_WORK_DIR=""

    success "GOST 内核安装完成: $("$GOST_BIN" -V 2>/dev/null | head -n 1)"
}

generate_gost_yaml() {
    local target_yaml="$1"
    local effective_public_ip="${2:-}"
    local listen_addr
    listen_addr="$(format_listen_addr "$SOCKS_LISTEN" "$SOCKS_PORT")"

    local has_whitelist="false"
    local clean_ips=()
    if [[ -n "$SOCKS_ALLOW_IPS" ]]; then
        local IFS=','
        local item
        for item in $SOCKS_ALLOW_IPS; do
            item="$(printf '%s' "$item" | tr -d '[:space:]')"
            [[ -n "$item" ]] && clean_ips+=("$item")
        done
        (( ${#clean_ips[@]} > 0 )) && has_whitelist="true"
    fi

    {
        echo "# Generated by socks.sh"
        echo "services:"
        echo "  - name: socks5"
        echo "    addr: $(yaml_quote "$listen_addr")"
        if [[ -n "$SOCKS_OUTBOUND" ]]; then
            echo "    interface: $(yaml_quote "$SOCKS_OUTBOUND")"
        fi
        if [[ "$has_whitelist" == "true" ]]; then
            echo "    admission: client-allowlist"
        fi
        echo "    handler:"
        echo "      type: socks5"
        if [[ "$SOCKS_AUTH" == "true" ]]; then
            echo "      auther: socks-auth"
        fi
        echo "      metadata:"
        echo "        notls: true"
        if [[ "$SOCKS_UDP" == "true" ]]; then
            echo "        udp: true"
            echo "        udpBufferSize: 65535"
            if [[ -n "$SOCKS_UDP_MIN" && -n "$SOCKS_UDP_MAX" ]]; then
                echo "        \"udp.minPort\": ${SOCKS_UDP_MIN}"
                echo "        \"udp.maxPort\": ${SOCKS_UDP_MAX}"
            fi
            if [[ -n "$effective_public_ip" ]]; then
                echo "        publicAddr: $(yaml_quote "$effective_public_ip")"
            fi
        else
            echo "        udp: false"
        fi
        echo "    listener:"
        echo "      type: tcp"
        if [[ -n "$SOCKS_OUTBOUND" ]]; then
            echo "    metadata:"
            echo "      interface: $(yaml_quote "$SOCKS_OUTBOUND")"
        fi

        if [[ "$SOCKS_AUTH" == "true" ]]; then
            echo ""
            echo "authers:"
            echo "  - name: socks-auth"
            echo "    auths:"
            echo "      - username: $(yaml_quote "$SOCKS_USER")"
            echo "        password: $(yaml_quote "$SOCKS_PASS")"
        fi

        if [[ "$has_whitelist" == "true" ]]; then
            echo ""
            echo "admissions:"
            echo "  - name: client-allowlist"
            echo "    whitelist: true"
            echo "    matchers:"
            local cidr
            for cidr in "${clean_ips[@]}"; do
                echo "      - $(yaml_quote "$cidr")"
            done
        fi

        echo ""
        echo "log:"
        echo "  level: info"
        echo "  output: stderr"
    } >"$target_yaml"
}

write_and_validate_config() {
    install -d -m 0700 "$CONFIG_DIR"

    # 若服务端处于云厂商 VPC 1:1 NAT 环境 (本机网卡不含公网 IPv4)，自动填入 publicAddr 修复 UDP Associate
    local effective_pub_ip="$SOCKS_PUBLIC_IP"
    if [[ -z "$effective_pub_ip" && "$SOCKS_UDP" == "true" ]]; then
        if [[ "$SOCKS_LISTEN" != "127.0.0.1" && "$SOCKS_LISTEN" != "::1" ]]; then
            local detected_v4
            detected_v4="$(detect_public_ipv4)"
            if [[ -n "$detected_v4" ]] && ! is_local_interface_ipv4 "$detected_v4"; then
                effective_pub_ip="$detected_v4"
                info "检测到 NAT 云主机网络环境，已自动为 UDP Associate 关联公网地址: ${effective_pub_ip}"
            fi
        fi
    fi

    local tmp_cfg_dir tmp_cfg
    tmp_cfg_dir="$(mktemp -d "${CONFIG_DIR}/.tmp.XXXXXX")"
    tmp_cfg="${tmp_cfg_dir}/config.yaml"
    install -m 0600 /dev/null "$tmp_cfg"
    generate_gost_yaml "$tmp_cfg" "$effective_pub_ip"

    if [[ -x "$GOST_BIN" ]]; then
        if ! "$GOST_BIN" -C "$tmp_cfg" -O yaml >/dev/null 2>&1; then
            rm -rf "$tmp_cfg_dir"
            die "生成的 GOST 配置文件语法校验未通过，请检查输入参数"
        fi
    fi

    mv -f "$tmp_cfg" "$CONFIG_FILE"
    rm -rf "$tmp_cfg_dir"
    save_env_file
    success "已写入配置文件: ${CONFIG_FILE}"
}

write_systemd_service() {
    cat >"$SERVICE_FILE" <<EOF
[Unit]
Description=GOST SOCKS5 Proxy Service
Documentation=https://gost.run/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${GOST_BIN} -C ${CONFIG_FILE}
Restart=on-failure
RestartSec=3s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$SERVICE_FILE"
}

enable_and_start_service() {
    write_systemd_service

    if [[ ! -d /run/systemd/system ]]; then
        warn "当前环境未以 systemd 作为 PID 1 运行，跳过 systemctl 启动服务"
        warn "可手动前台或后台运行: ${GOST_BIN} -C ${CONFIG_FILE}"
        return 0
    fi

    info "启用并重启 ${SERVICE_NAME}.service..."
    systemctl daemon-reload
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
    systemctl restart "$SERVICE_NAME"

    sleep 0.5
    if systemctl is-active --quiet "$SERVICE_NAME"; then
        success "${SERVICE_NAME}.service 已启动并设置为开机自启"
    else
        error "${SERVICE_NAME}.service 启动失败，最近日志如下:"
        journalctl -u "$SERVICE_NAME" -n 25 --no-pager >&2 || true
        exit 1
    fi
}

remove_firewall_ports() {
    local tcp_port="${1:-}"
    local udp_enabled="${2:-false}"
    local udp_min="${3:-}"
    local udp_max="${4:-}"

    [[ -n "$tcp_port" ]] || return 0

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
        ufw delete allow "${tcp_port}/tcp" >/dev/null 2>&1 || true
        if [[ "$udp_enabled" == "true" && -n "$udp_min" && -n "$udp_max" ]]; then
            if [[ "$udp_min" == "$udp_max" ]]; then
                ufw delete allow "${udp_min}/udp" >/dev/null 2>&1 || true
            else
                ufw delete allow "${udp_min}:${udp_max}/udp" >/dev/null 2>&1 || true
            fi
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        firewall-cmd --permanent --remove-port="${tcp_port}/tcp" >/dev/null 2>&1 || true
        if [[ "$udp_enabled" == "true" && -n "$udp_min" && -n "$udp_max" ]]; then
            if [[ "$udp_min" == "$udp_max" ]]; then
                firewall-cmd --permanent --remove-port="${udp_min}/udp" >/dev/null 2>&1 || true
            else
                firewall-cmd --permanent --remove-port="${udp_min}-${udp_max}/udp" >/dev/null 2>&1 || true
            fi
        fi
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi
}

configure_firewall() {
    [[ "$SKIP_FIREWALL" == "true" ]] && { info "已按参数跳过防火墙配置"; return 0; }

    # 若端口发生变更，先清理旧防火墙规则
    if [[ -n "${OLD_PORT:-}" ]]; then
        if [[ "$OLD_PORT" != "$SOCKS_PORT" || "${OLD_UDP:-}" != "$SOCKS_UDP" || "${OLD_UDP_MIN:-}" != "$SOCKS_UDP_MIN" || "${OLD_UDP_MAX:-}" != "$SOCKS_UDP_MAX" ]]; then
            remove_firewall_ports "$OLD_PORT" "${OLD_UDP:-false}" "${OLD_UDP_MIN:-}" "${OLD_UDP_MAX:-}"
        fi
    fi

    # 仅监听回环地址时无需开放外部防火墙
    if [[ "$SOCKS_LISTEN" == "127.0.0.1" || "$SOCKS_LISTEN" == "::1" ]]; then
        info "当前仅监听本地回环地址 (${SOCKS_LISTEN})，无需放行外部防火墙端口"
        return 0
    fi

    local udp_ufw_spec="" udp_fw_spec=""
    if [[ "$SOCKS_UDP" == "true" && -n "$SOCKS_UDP_MIN" && -n "$SOCKS_UDP_MAX" ]]; then
        if [[ "$SOCKS_UDP_MIN" == "$SOCKS_UDP_MAX" ]]; then
            udp_ufw_spec="${SOCKS_UDP_MIN}/udp"
            udp_fw_spec="${SOCKS_UDP_MIN}/udp"
        else
            udp_ufw_spec="${SOCKS_UDP_MIN}:${SOCKS_UDP_MAX}/udp"
            udp_fw_spec="${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX}/udp"
        fi
    fi

    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi "Status: active"; then
        info "检测到 UFW 防火墙已启用，正在放行端口..."
        ufw allow "${SOCKS_PORT}/tcp" comment "gost-socks" >/dev/null
        if [[ -n "$udp_ufw_spec" ]]; then
            ufw allow "${udp_ufw_spec}" comment "gost-socks-udp" >/dev/null
            success "UFW 已放行 TCP ${SOCKS_PORT} 与 UDP ${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX}"
        else
            success "UFW 已放行 TCP ${SOCKS_PORT}"
        fi
    elif command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
        info "检测到 firewalld 已启用，正在放行端口..."
        firewall-cmd --permanent --add-port="${SOCKS_PORT}/tcp" >/dev/null
        if [[ -n "$udp_fw_spec" ]]; then
            firewall-cmd --permanent --add-port="${udp_fw_spec}" >/dev/null
        fi
        firewall-cmd --reload >/dev/null
        if [[ -n "$udp_fw_spec" ]]; then
            success "firewalld 已放行 TCP ${SOCKS_PORT} 与 UDP ${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX}"
        else
            success "firewalld 已放行 TCP ${SOCKS_PORT}"
        fi
    else
        if [[ "$SOCKS_UDP" == "true" ]]; then
            warn "未检测到启用的 UFW/firewalld；如使用云服务器安全组，请放行 TCP ${SOCKS_PORT} 及 UDP ${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX}"
        else
            warn "未检测到启用的 UFW/firewalld；如使用云服务器安全组，请放行 TCP ${SOCKS_PORT}"
        fi
    fi
}

# 合并已有配置、命令行参数与随机默认值 (用于非交互一键部署/增量重配)
resolve_noninteractive_config() {
    local was_installed="false"
    if is_installed && [[ -r "$ENV_FILE" ]]; then
        was_installed="true"
        load_existing_env
    fi

    # 1. 端口
    if [[ -n "$ARG_PORT" ]]; then
        SOCKS_PORT="$ARG_PORT"
    elif [[ "$was_installed" == "true" && -n "$SOCKS_PORT" ]]; then
        :
    else
        SOCKS_PORT="$(pick_random_free_port)"
    fi

    if [[ "${OLD_PORT:-}" != "$SOCKS_PORT" ]] && is_port_in_use "$SOCKS_PORT"; then
        warn "端口 ${SOCKS_PORT} 当前已被占用，若非预期进程请使用 -p 更换其他端口"
    fi

    # 2. 监听地址
    if [[ "$ARG_LISTEN_SET" == "true" ]]; then
        SOCKS_LISTEN="$ARG_LISTEN"
    elif [[ "$was_installed" != "true" ]]; then
        SOCKS_LISTEN=""
    fi

    # 3. 认证与账密
    if [[ "$ARG_AUTH_MODE" == "no-auth" ]]; then
        SOCKS_AUTH="false"
        SOCKS_USER=""
        SOCKS_PASS=""
    elif [[ "$ARG_AUTH_MODE" == "auth" ]]; then
        SOCKS_AUTH="true"
        SOCKS_USER="${ARG_USER:-${SOCKS_USER:-$(random_username)}}"
        SOCKS_PASS="${ARG_PASS:-${SOCKS_PASS:-$(random_alnum 18)}}"
    elif [[ "$was_installed" == "true" ]]; then
        if [[ "$SOCKS_AUTH" == "true" ]]; then
            [[ -n "$SOCKS_USER" ]] || SOCKS_USER="$(random_username)"
            [[ -n "$SOCKS_PASS" ]] || SOCKS_PASS="$(random_alnum 18)"
        fi
    else
        SOCKS_AUTH="true"
        SOCKS_USER="$(random_username)"
        SOCKS_PASS="$(random_alnum 18)"
    fi

    # 4. UDP 及端口范围
    if [[ -n "$ARG_UDP_MODE" ]]; then
        SOCKS_UDP="$ARG_UDP_MODE"
    elif [[ "$was_installed" != "true" ]]; then
        SOCKS_UDP="true"
    fi

    if [[ "$SOCKS_UDP" == "true" ]]; then
        local range_str=""
        if [[ -n "$ARG_UDP_RANGE" ]]; then
            range_str="$ARG_UDP_RANGE"
        elif [[ "$was_installed" == "true" && "${OLD_PORT:-}" == "$SOCKS_PORT" && -n "$SOCKS_UDP_MIN" && -n "$SOCKS_UDP_MAX" ]]; then
            range_str="${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX}"
        else
            range_str="$(compute_default_udp_range "$SOCKS_PORT")"
        fi
        SOCKS_UDP_MIN="${range_str%-*}"
        SOCKS_UDP_MAX="${range_str#*-}"
    else
        SOCKS_UDP_MIN=""
        SOCKS_UDP_MAX=""
    fi

    # 5. IP 白名单 / 出站绑定 / 公网 IP
    if [[ "$ARG_ALLOW_IPS_SET" == "true" ]]; then
        SOCKS_ALLOW_IPS="$ARG_ALLOW_IPS"
    elif [[ "$was_installed" != "true" ]]; then
        SOCKS_ALLOW_IPS=""
    fi

    if [[ "$ARG_OUTBOUND_SET" == "true" ]]; then
        SOCKS_OUTBOUND="$ARG_OUTBOUND"
    elif [[ "$was_installed" != "true" ]]; then
        SOCKS_OUTBOUND=""
    fi

    if [[ "$ARG_PUBLIC_IP_SET" == "true" ]]; then
        SOCKS_PUBLIC_IP="$ARG_PUBLIC_IP"
    elif [[ "$was_installed" != "true" ]]; then
        SOCKS_PUBLIC_IP=""
    fi

    check_security_posture
}

check_security_posture() {
    if [[ "$SOCKS_AUTH" == "false" && -z "$SOCKS_ALLOW_IPS" ]]; then
        if [[ "$SOCKS_LISTEN" != "127.0.0.1" && "$SOCKS_LISTEN" != "::1" ]]; then
            warn "安全风险提示: 当前已启用免密模式 (--no-auth) 且监听非回环地址、未限制 --allow-ip 白名单，极易被公网扫描滥用！"
        fi
    fi
}

# 交互式配置向导 (支持新装与已装修改配置)
run_interactive_wizard() {
    local was_installed="false"
    if is_installed && [[ -r "$ENV_FILE" ]]; then
        was_installed="true"
        load_existing_env
    fi

    echo ""
    echo -e "${BOLD}============================================================${NC}"
    if [[ "$was_installed" == "true" ]]; then
        echo -e "${CYAN}  GOST v3 SOCKS5 服务配置向导 (修改现有配置)${NC}"
    else
        echo -e "${CYAN}  GOST v3 SOCKS5 服务交互式安装向导${NC}"
    fi
    echo -e "${BOLD}============================================================${NC}"
    echo "  提示: 直接按回车键将使用括号内的推荐/当前默认值"
    echo ""

    # 1. 监听端口
    local default_port="${ARG_PORT:-${SOCKS_PORT:-$(pick_random_free_port)}}"
    while true; do
        local p_in
        p_in="$(prompt_input "1) 请输入 SOCKS5 监听端口 (1-65535)" "$default_port")"
        if validate_port "$p_in"; then
            if [[ "${OLD_PORT:-}" != "$p_in" ]] && is_port_in_use "$p_in"; then
                warn "端口 ${p_in} 当前已被占用，建议更换其他端口"
                local confirm_p
                confirm_p="$(prompt_input "   是否仍强制使用端口 ${p_in}? (y/N)" "N")"
                [[ "$confirm_p" =~ ^[yY]$ ]] || continue
            fi
            SOCKS_PORT="$p_in"
            break
        fi
        warn "端口号无效，请输入 1-65535 之间的数字"
    done

    # 2. 账密认证
    local default_auth_yn="Y"
    if [[ "$ARG_AUTH_MODE" == "no-auth" ]] || [[ "$was_installed" == "true" && "$SOCKS_AUTH" == "false" && "$ARG_AUTH_MODE" != "auth" ]]; then
        default_auth_yn="N"
    fi
    local auth_in
    auth_in="$(prompt_input "2) 是否启用用户名与密码认证? (Y/n)" "$default_auth_yn")"
    if [[ "$auth_in" =~ ^[nN]$ ]]; then
        SOCKS_AUTH="false"
        SOCKS_USER=""
        SOCKS_PASS=""
    else
        SOCKS_AUTH="true"
        local def_user="${ARG_USER:-${SOCKS_USER:-$(random_username)}}"
        local def_pass="${ARG_PASS:-${SOCKS_PASS:-$(random_alnum 18)}}"
        SOCKS_USER="$(prompt_input "   请输入认证用户名" "$def_user")"
        SOCKS_PASS="$(prompt_input "   请输入认证密码" "$def_pass")"
    fi

    # 3. UDP Associate 支持
    local default_udp_yn="Y"
    if [[ "$ARG_UDP_MODE" == "false" ]] || [[ "$was_installed" == "true" && "$SOCKS_UDP" == "false" && "$ARG_UDP_MODE" != "true" ]]; then
        default_udp_yn="N"
    fi
    local udp_in
    udp_in="$(prompt_input "3) 是否启用 UDP Associate 转发? (Y/n)" "$default_udp_yn")"
    if [[ "$udp_in" =~ ^[nN]$ ]]; then
        SOCKS_UDP="false"
        SOCKS_UDP_MIN=""
        SOCKS_UDP_MAX=""
    else
        SOCKS_UDP="true"
        local def_range
        if [[ -n "$ARG_UDP_RANGE" ]]; then
            def_range="$ARG_UDP_RANGE"
        elif [[ "$was_installed" == "true" && "${OLD_PORT:-}" == "$SOCKS_PORT" && -n "$SOCKS_UDP_MIN" && -n "$SOCKS_UDP_MAX" ]]; then
            def_range="${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX}"
        else
            def_range="$(compute_default_udp_range "$SOCKS_PORT")"
        fi
        while true; do
            local r_in
            r_in="$(prompt_input "   UDP 中继端口池范围 (MIN-MAX)" "$def_range")"
            if validate_udp_range "$r_in"; then
                SOCKS_UDP_MIN="${r_in%-*}"
                SOCKS_UDP_MAX="${r_in#*-}"
                break
            fi
            warn "端口范围格式无效，请按 MIN-MAX 输入 (例如 ${def_range})"
        done
    fi

    # 4. 监听地址
    local def_listen_disp="${SOCKS_LISTEN:-all}"
    [[ "$ARG_LISTEN_SET" == "true" ]] && def_listen_disp="${ARG_LISTEN:-all}"
    local listen_in
    listen_in="$(prompt_input "4) 监听地址 (all 表示 IPv4/IPv6 双栈，或填 0.0.0.0 / 127.0.0.1 / 具体IP)" "$def_listen_disp")"
    if [[ "$listen_in" == "all" || "$listen_in" == "*" ]]; then
        SOCKS_LISTEN=""
    else
        SOCKS_LISTEN="$listen_in"
    fi

    # 5. 客户端来源 IP 白名单
    local def_allow_disp="${SOCKS_ALLOW_IPS:-none}"
    [[ "$ARG_ALLOW_IPS_SET" == "true" ]] && def_allow_disp="${ARG_ALLOW_IPS:-none}"
    local allow_in
    allow_in="$(prompt_input "5) 客户端来源 IP/CIDR 白名单，多个逗号分隔 (none 表示不限制)" "$def_allow_disp")"
    if [[ "$allow_in" == "none" || "$allow_in" == "clear" ]]; then
        SOCKS_ALLOW_IPS=""
    else
        SOCKS_ALLOW_IPS="$allow_in"
    fi

    # 6. 出站网卡或源 IP 绑定
    local def_out_disp="${SOCKS_OUTBOUND:-none}"
    [[ "$ARG_OUTBOUND_SET" == "true" ]] && def_out_disp="${ARG_OUTBOUND:-none}"
    local out_in
    out_in="$(prompt_input "6) 指定出站网卡名或出站源 IP (如 eth0 / wgcf / 1.2.3.4，none 表示系统默认)" "$def_out_disp")"
    if [[ "$out_in" == "none" || "$out_in" == "clear" ]]; then
        SOCKS_OUTBOUND=""
    else
        SOCKS_OUTBOUND="$out_in"
    fi

    SOCKS_PUBLIC_IP="${ARG_PUBLIC_IP:-${SOCKS_PUBLIC_IP:-}}"
    echo ""
    check_security_posture
}

print_connection_info() {
    if ! is_installed || [[ ! -r "$ENV_FILE" ]]; then
        die "当前尚未安装 ${SERVICE_NAME} 服务"
    fi
    load_existing_env

    local gost_ver="未安装"
    if [[ -x "$GOST_BIN" ]]; then
        gost_ver="$("$GOST_BIN" -V 2>/dev/null | head -n 1 || echo "已安装")"
    fi

    local svc_state="unknown (非 systemd 环境)"
    if [[ -d /run/systemd/system ]]; then
        svc_state="$(systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)"
    fi

    local pub_v4="" pub_v6="" display_host=""
    if [[ "$SOCKS_LISTEN" == "127.0.0.1" || "$SOCKS_LISTEN" == "::1" ]]; then
        display_host="$SOCKS_LISTEN"
    else
        pub_v4="${SOCKS_PUBLIC_IP:-$(detect_public_ipv4)}"
        if [[ -z "$SOCKS_LISTEN" || "$SOCKS_LISTEN" == *:* ]]; then
            pub_v6="$(detect_public_ipv6)"
        fi
        if [[ -n "$SOCKS_LISTEN" && "$SOCKS_LISTEN" != "0.0.0.0" && "$SOCKS_LISTEN" != "::" ]]; then
            display_host="$SOCKS_LISTEN"
        elif [[ -n "$pub_v4" ]]; then
            display_host="$pub_v4"
        elif [[ -n "$pub_v6" ]]; then
            display_host="$pub_v6"
        else
            display_host="<服务器IP>"
        fi
    fi

    local listen_desc="${SOCKS_LISTEN:-:: (IPv4/IPv6 双栈)}"
    local udp_desc="已禁用 (仅 TCP)"
    local clash_udp="false"
    if [[ "$SOCKS_UDP" == "true" ]]; then
        udp_desc="已启用 (UDP 中继端口池: ${SOCKS_UDP_MIN}-${SOCKS_UDP_MAX})"
        clash_udp="true"
    fi

    local enc_user="" enc_pass="" auth_prefix=""
    if [[ "$SOCKS_AUTH" == "true" ]]; then
        enc_user="$(urlencode "$SOCKS_USER")"
        enc_pass="$(urlencode "$SOCKS_PASS")"
        auth_prefix="${enc_user}:${enc_pass}@"
    fi

    local host_for_uri="$display_host"
    if [[ "$host_for_uri" == *:* && "$host_for_uri" != \[*\] ]]; then
        host_for_uri="[${host_for_uri}]"
    fi

    echo ""
    echo -e "${BOLD}============================================================${NC}"
    success "GOST SOCKS5 服务状态与连接配置"
    echo "------------------------------------------------------------"
    echo "  内核版本   : ${gost_ver}"
    echo "  服务状态   : ${svc_state} (${SERVICE_NAME}.service)"
    echo "  配置文件   : ${CONFIG_FILE}"
    echo "  监听地址   : ${listen_desc}"
    echo "  TCP 端口   : ${SOCKS_PORT}"
    echo "  UDP 转发   : ${udp_desc}"
    if [[ "$SOCKS_AUTH" == "true" ]]; then
        echo "  认证方式   : 用户名 + 密码"
        echo "  用户名     : ${SOCKS_USER}"
        echo "  密码       : ${SOCKS_PASS}"
    else
        echo "  认证方式   : 免密 (无认证)"
    fi
    echo "  来源白名单 : ${SOCKS_ALLOW_IPS:-不限制}"
    echo "  出站绑定   : ${SOCKS_OUTBOUND:-系统默认路由}"
    echo "------------------------------------------------------------"
    echo -e "${CYAN}  [1] 标准 SOCKS5 链接:${NC}"
    if [[ -n "$pub_v4" && "$SOCKS_LISTEN" != "::1" ]]; then
        echo "      socks5://${auth_prefix}${pub_v4}:${SOCKS_PORT}"
    else
        echo "      socks5://${auth_prefix}${host_for_uri}:${SOCKS_PORT}"
    fi
    if [[ -n "$pub_v6" && "$SOCKS_LISTEN" != "0.0.0.0" && "$SOCKS_LISTEN" != "127.0.0.1" ]]; then
        echo "      socks5://${auth_prefix}[${pub_v6}]:${SOCKS_PORT}"
    fi

    echo ""
    echo -e "${CYAN}  [2] Clash / Mihomo 节点配置片段:${NC}"
    echo "      proxies:"
    echo "        - name: \"SOCKS5-${display_host}\""
    echo "          type: socks5"
    echo "          server: $(yaml_quote "$display_host")"
    echo "          port: ${SOCKS_PORT}"
    if [[ "$SOCKS_AUTH" == "true" ]]; then
        echo "          username: $(yaml_quote "$SOCKS_USER")"
        echo "          password: $(yaml_quote "$SOCKS_PASS")"
    fi
    echo "          udp: ${clash_udp}"

    echo ""
    echo -e "${CYAN}  [3] Telegram 一键代理链接:${NC}"
    if [[ "$SOCKS_AUTH" == "true" ]]; then
        echo "      https://t.me/socks?server=${display_host}&port=${SOCKS_PORT}&user=${enc_user}&pass=${enc_pass}"
        echo "      tg://socks?server=${display_host}&port=${SOCKS_PORT}&user=${enc_user}&pass=${enc_pass}"
    else
        echo "      https://t.me/socks?server=${display_host}&port=${SOCKS_PORT}"
        echo "      tg://socks?server=${display_host}&port=${SOCKS_PORT}"
    fi

    echo ""
    echo -e "${CYAN}  [4] 终端 curl 连通性测试命令:${NC}"
    if [[ "$SOCKS_AUTH" == "true" ]]; then
        echo "      curl --socks5-hostname ${host_for_uri}:${SOCKS_PORT} --proxy-user $(shell_quote "${SOCKS_USER}:${SOCKS_PASS}") https://ipinfo.io"
    else
        echo "      curl --socks5-hostname ${host_for_uri}:${SOCKS_PORT} https://ipinfo.io"
    fi
    echo -e "${BOLD}============================================================${NC}"
}

is_gost_used_by_other_services() {
    local unit_file
    for unit_file in /etc/systemd/system/*.service /lib/systemd/system/*.service /usr/lib/systemd/system/*.service; do
        [[ -f "$unit_file" ]] || continue
        [[ "$(basename "$unit_file")" == "${SERVICE_NAME}.service" ]] && continue
        if grep -qF "$GOST_BIN" "$unit_file" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

uninstall_socks() {
    info "开始卸载 ${SERVICE_NAME} 服务..."

    if [[ -r "$ENV_FILE" ]]; then
        load_existing_env
    fi

    if [[ -d /run/systemd/system ]]; then
        systemctl stop "$SERVICE_NAME" 2>/dev/null || true
        systemctl disable "$SERVICE_NAME" 2>/dev/null || true
    fi

    if [[ "$SKIP_FIREWALL" == "false" && -n "${OLD_PORT:-}" ]]; then
        info "清理防火墙端口规则..."
        remove_firewall_ports "$OLD_PORT" "${OLD_UDP:-false}" "${OLD_UDP_MIN:-}" "${OLD_UDP_MAX:-}"
    fi

    rm -f "$SERVICE_FILE"
    rm -rf "$CONFIG_DIR"

    if [[ -d /run/systemd/system ]]; then
        systemctl daemon-reload
    fi

    if [[ -f "$GOST_BIN" ]]; then
        if is_gost_used_by_other_services; then
            info "检测到其他 systemd 服务仍在使用 ${GOST_BIN}，保留该二进制文件"
        else
            rm -f "$GOST_BIN"
            info "已移除二进制文件 ${GOST_BIN}"
        fi
    fi

    success "${SERVICE_NAME} 已卸载完成"
}

perform_deploy() {
    detect_os
    ensure_base_tools
    install_or_update_gost_binary "false"
    write_and_validate_config
    enable_and_start_service
    configure_firewall
    print_connection_info
}

run_management_menu() {
    while true; do
        local svc_state="stopped"
        if [[ -d /run/systemd/system ]] && systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            svc_state="running"
        fi

        echo ""
        echo -e "${BOLD}============================================================${NC}"
        echo -e "${CYAN}  GOST v3 SOCKS5 服务管理面板${NC} (当前状态: ${svc_state})"
        echo -e "${BOLD}============================================================${NC}"
        echo "  1) 查看当前状态与客户端连接信息"
        echo "  2) 修改配置参数 (端口 / 账密 / UDP / 白名单 / 出口)"
        echo "  3) 重启服务"
        echo "  4) 停止 / 启动 服务"
        echo "  5) 升级 GOST 内核版本"
        echo "  6) 卸载 SOCKS5 服务"
        echo "  0) 退出"
        echo "------------------------------------------------------------"

        local choice
        choice="$(prompt_input "请选择操作编号" "1")"
        case "$choice" in
            1)
                print_connection_info
                ;;
            2)
                run_interactive_wizard
                perform_deploy
                return 0
                ;;
            3)
                if [[ -d /run/systemd/system ]]; then
                    systemctl restart "$SERVICE_NAME"
                    success "${SERVICE_NAME} 服务已重启"
                else
                    warn "当前非 systemd 环境，无法通过 systemctl 重启"
                fi
                ;;
            4)
                if [[ -d /run/systemd/system ]]; then
                    if systemctl is-active --quiet "$SERVICE_NAME"; then
                        systemctl stop "$SERVICE_NAME"
                        success "${SERVICE_NAME} 服务已停止"
                    else
                        systemctl start "$SERVICE_NAME"
                        success "${SERVICE_NAME} 服务已启动"
                    fi
                else
                    warn "当前非 systemd 环境，无法通过 systemctl 操作"
                fi
                ;;
            5)
                detect_os
                ensure_base_tools
                install_or_update_gost_binary "true"
                if [[ -d /run/systemd/system ]] && systemctl is-active --quiet "$SERVICE_NAME"; then
                    systemctl restart "$SERVICE_NAME"
                    success "已重启 ${SERVICE_NAME} 以加载新内核"
                fi
                ;;
            6)
                local confirm_un
                confirm_un="$(prompt_input "确认卸载 ${SERVICE_NAME} 并清理配置吗? (y/N)" "N")"
                if [[ "$confirm_un" =~ ^[yY]$ ]]; then
                    uninstall_socks
                    return 0
                fi
                info "已取消卸载"
                ;;
            0|q|Q)
                exit 0
                ;;
            *)
                warn "无效选项: ${choice}"
                ;;
        esac
    done
}

main() {
    parse_args "$@"
    require_root

    case "$ACTION" in
        status)
            print_connection_info
            exit 0
            ;;
        restart)
            [[ -d /run/systemd/system ]] || die "当前环境不支持 systemctl"
            systemctl restart "$SERVICE_NAME"
            success "${SERVICE_NAME}.service 已重启"
            exit 0
            ;;
        update)
            detect_os
            ensure_base_tools
            install_or_update_gost_binary "true"
            if [[ -d /run/systemd/system ]] && is_installed; then
                systemctl restart "$SERVICE_NAME"
                success "${SERVICE_NAME}.service 已重启并应用新版本"
            fi
            exit 0
            ;;
        uninstall)
            uninstall_socks
            exit 0
            ;;
    esac

    # 决定走交互模式还是非交互一键模式
    if [[ "$FORCE_INTERACTIVE" == "true" ]]; then
        has_tty || die "当前终端不支持交互式输入，请移除 -i 或改用命令行参数 / -y"
        run_interactive_wizard
        perform_deploy
    elif [[ "$FORCE_AUTO" == "true" || "$HAS_CONFIG_ARGS" == "true" ]]; then
        resolve_noninteractive_config
        perform_deploy
    else
        # 无任何参数时：若有交互终端，已安装进管理菜单，未安装进配置向导
        if has_tty; then
            if is_installed; then
                run_management_menu
            else
                run_interactive_wizard
                perform_deploy
            fi
        else
            die "未检测到交互式终端 (TTY)；如需非交互全自动部署请附加 -y 或传入配置参数 (详见 --help)"
        fi
    fi
}

main "$@"
