#!/usr/bin/env bash
# ==============================================================================
# Docker Compose 快捷命令 (dc) 一键配置脚本
# 适用系统: 通用 Linux 发行版（适配新旧 Docker Compose 版本）
# 功能说明:
#   - 默认创建 /usr/local/bin/dc（不与包管理器或系统自带 GNU 计算器 /usr/bin/dc 冲突）
#   - 优先封装 exec docker compose "$@"，兼容任意插件安装路径
#   - 未检测到 docker compose 插件时，自动回退查找独立版 docker-compose 或插件二进制并创建软链接
# ==============================================================================

set -euo pipefail

CMD_NAME=""
TARGET=""
UNINSTALL="false"

usage() {
  cat <<'EOF'
Docker Compose 快捷命令一键配置脚本
默认创建 /usr/local/bin/dc，避免与系统自带的 /usr/bin/dc (GNU 计算器) 冲突。

用法:
  bash <(curl -fsSL iilog.com/setup-dc.sh) [选项]

选项:
  -n, --name <名称>       自定义快捷命令名，安装到 /usr/local/bin/<名称> (默认: dc)
  -t, --target <路径>     自定义完整安装路径 (默认: /usr/local/bin/dc)
  -u, --uninstall         卸载目标快捷命令
  -h, --help              显示此帮助信息

示例:
  # 默认创建 /usr/local/bin/dc
  bash <(curl -fsSL iilog.com/setup-dc.sh)

  # 额外创建 /usr/local/bin/docker-compose 兼容旧脚本
  bash <(curl -fsSL iilog.com/setup-dc.sh) -n docker-compose

  # 卸载 /usr/local/bin/dc
  bash <(curl -fsSL iilog.com/setup-dc.sh) --uninstall
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -n|--name)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "错误：$1 需要指定命令名称。" >&2
        exit 1
      fi
      CMD_NAME="$2"
      shift 2
      ;;
    -t|--target)
      if [ $# -lt 2 ] || [ -z "${2:-}" ]; then
        echo "错误：$1 需要指定目标路径。" >&2
        exit 1
      fi
      TARGET="$2"
      shift 2
      ;;
    -u|--uninstall)
      UNINSTALL="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "错误：未知参数 $1（使用 -h 查看帮助）" >&2
      exit 1
      ;;
  esac
done

if [ -n "$CMD_NAME" ] && [ -n "$TARGET" ]; then
  echo "错误：-n/--name 与 -t/--target 不能同时使用。" >&2
  exit 1
fi

if [ -n "$TARGET" ]; then
  if [[ "$TARGET" != /* ]]; then
    echo "错误：目标路径必须为绝对路径（如 /usr/local/bin/dc）：$TARGET" >&2
    exit 1
  fi
  if [[ "$TARGET" == "/" || "$TARGET" == */ ]]; then
    echo "错误：目标路径不能是目录：$TARGET" >&2
    exit 1
  fi
  CMD_NAME="$(basename "$TARGET")"
else
  CMD_NAME="${CMD_NAME:-dc}"
  if [[ "$CMD_NAME" == */* || "$CMD_NAME" == "." || "$CMD_NAME" == ".." ]]; then
    echo "错误：无效的命令名称：$CMD_NAME" >&2
    exit 1
  fi
  TARGET="/usr/local/bin/$CMD_NAME"
fi

if [ -d "$TARGET" ]; then
  echo "错误：目标路径已存在且是目录：$TARGET" >&2
  exit 1
fi

TARGET_DIR="$(dirname "$TARGET")"

need_sudo() {
  [ "$(id -u)" -ne 0 ] || return 1
  local dir="$TARGET_DIR"
  while [ ! -d "$dir" ] && [ "$dir" != "/" ]; do
    dir="$(dirname "$dir")"
  done
  if [ -w "$dir" ]; then
    if [ ! -k "$dir" ] || { [ ! -e "$TARGET" ] && [ ! -L "$TARGET" ]; } || [ -O "$TARGET" ]; then
      return 1
    fi
  fi
  return 0
}

USE_SUDO="false"
if need_sudo; then
  if ! command -v sudo >/dev/null 2>&1; then
    echo "错误：当前不是 root 用户、对 $TARGET_DIR 无写权限且未安装 sudo，请切换到 root 后重试。" >&2
    exit 1
  fi
  USE_SUDO="true"
fi

run_privileged() {
  if [ "$USE_SUDO" = "true" ]; then
    sudo "$@"
  else
    "$@"
  fi
}

if [ "$UNINSTALL" = "true" ]; then
  if [ ! -e "$TARGET" ] && [ ! -L "$TARGET" ]; then
    echo "未找到 $TARGET，无需卸载。"
    exit 0
  fi

  if [ -L "$TARGET" ] || { [ -f "$TARGET" ] && grep -Fq 'exec docker compose "$@"' "$TARGET" 2>/dev/null; }; then
    run_privileged rm -f "$TARGET"
    hash -r 2>/dev/null || true
    echo "已移除 $TARGET"
    exit 0
  else
    echo "错误：$TARGET 不是由本脚本创建的封装脚本或软链接，已取消删除以防误删系统程序。" >&2
    exit 1
  fi
fi

run_privileged mkdir -p "$TARGET_DIR"

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  # 优先调用 docker compose 插件（推荐，兼容所有安装路径）
  run_privileged rm -f "$TARGET"
  run_privileged tee "$TARGET" >/dev/null <<'EOF'
#!/bin/sh
exec docker compose "$@"
EOF
  run_privileged chmod +x "$TARGET"
  echo "已创建 $TARGET -> docker compose"
else
  # 回退查找独立版 docker-compose 或插件二进制
  COMPOSE_BIN=""
  CANDIDATES=()
  while IFS= read -r p; do
    [ -n "$p" ] && CANDIDATES+=("$p")
  done < <(type -aP docker-compose 2>/dev/null || true)
  CANDIDATES+=(
    /usr/libexec/docker/cli-plugins/docker-compose
    /usr/local/lib/docker/cli-plugins/docker-compose
    /usr/local/libexec/docker/cli-plugins/docker-compose
    /usr/lib/docker/cli-plugins/docker-compose
  )

  for p in "${CANDIDATES[@]}"; do
    if [ -n "$p" ] && [ "$p" != "$TARGET" ] && [ -x "$p" ]; then
      COMPOSE_BIN="$p"
      break
    fi
  done

  if [ -z "$COMPOSE_BIN" ]; then
    echo "错误：未检测到 docker compose 或 docker-compose，请先安装 Docker（官方版请安装 docker-compose-plugin）。" >&2
    exit 1
  fi

  run_privileged ln -sfn "$COMPOSE_BIN" "$TARGET"
  echo "已创建 $TARGET -> $COMPOSE_BIN"
fi

hash -r 2>/dev/null || true
RESOLVED="$(command -v "$CMD_NAME" 2>/dev/null || true)"
if [ "$RESOLVED" != "$TARGET" ]; then
  echo "提示：当前 PATH 中 $CMD_NAME 指向 ${RESOLVED:-（未找到）}，而非 $TARGET，请检查 PATH 顺序。" >&2
fi

"$TARGET" version
