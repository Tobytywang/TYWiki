#!/usr/bin/env bash
# setup.sh - 初始化本地 nginx 预览服务器（macOS，Homebrew + launchd）
# 用法见 -h / --help
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$SCRIPT_DIR/config.json"
LOCAL_ROOT_ARG=""
PREFIX_ARG=""
PORT_ARG=""
INSTALL=0
APPLY=0
NO_LOCK=0

show_help() {
  cat <<'EOF'
用法: ./setup.sh [-c <配置>] [--local-root <本机Web根>] [--prefix <nginx前缀>] [-p <端口>] [-i|--install] [-a|--apply] [-h|--help]

在 macOS 上初始化本机私有 HTML 预览服务：依次探测端口 80 -> 8080 -> 8086（占用或
无权限自动降级），生成独立 preview.nginx.conf 并把 root 指向本机 Web 根目录（默认
<nginx前缀>/html），与 TYWiki 仓库完全隔离，不需要 sudo。

前提假设:
  - nginx 由 Homebrew 安装（Apple Silicon: /opt/homebrew；Intel: /usr/local）
  - Web 根目录为 <nginx前缀>/html（可由 --local-root 或 NGINX_LOCAL_ROOT 覆盖），与 Windows 端一致
  - 端口按 config.json 的 portCandidates 依次探测，非 root 自动跳过 <1024
  - 缺少 nginx 时只提示自行安装并提供路径，不会自动安装软件

参数:
  -c, --config <路径>     配置文件路径，默认同目录 config.json
      --repo <路径>       TYWiki 仓库根目录（默认环境变量 TYWIKI_REPO > config.json > 上级目录推导）
      --prefix <路径>     nginx 安装前缀，覆盖 config.json 的 macos.nginxPrefix
  -p, --port <端口>       覆盖端口（也可用环境变量 PREVIEW_PORT）
  -i, --install           把 launchd plist 安装到 ~/Library/LaunchAgents
  -a, --apply             可选：额外把 server 片段 include 进主 nginx.conf（先备份）
      --no-lock           内部用：由 publish-local.ps1 已持 preview.lock 时传入；独立运行勿加
  -h, --help              显示本帮助

默认不改动主 nginx.conf 与 LaunchAgents，直接用独立配置启动；
仅当显式带 --install / --apply 时才安装自启或写入主配置。

示例:
  ./setup.sh
  ./setup.sh --repo ~/Repositories/TYWiki --prefix /usr/local --port 8080
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    -c|--config) CONFIG="$2"; shift 2 ;;
    --local-root) LOCAL_ROOT_ARG="$2"; shift 2 ;;
    --prefix) PREFIX_ARG="$2"; shift 2 ;;
    -p|--port) PORT_ARG="$2"; shift 2 ;;
    -i|--install) INSTALL=1; shift ;;
    -a|--apply) APPLY=1; shift ;;
    --no-lock) NO_LOCK=1; shift ;;
    -h|--help) show_help; exit 0 ;;
    *) echo "未知参数: $1（用 -h 查看帮助）" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "错误: setup.sh 仅支持 macOS；Windows 请用 setup.ps1。" >&2
  exit 1
fi

if [ ! -f "$CONFIG" ]; then
  echo "错误: 配置文件不存在: $CONFIG" >&2
  exit 1
fi

# 读取 config.json：优先 python3，缺失时用 grep/sed 提取扁平键值
json_get() {
  local key="$1" section="$2" val
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); s=d.get(sys.argv[2],{}); print(s.get(sys.argv[3], d.get(sys.argv[3], "")))' "$CONFIG" "$section" "$key"
  else
    if [ -n "$section" ]; then
      val="$(sed -n "/\"$section\"/,/}/p" "$CONFIG" | grep "\"$key\"" | head -1 | sed -E 's/.*: *"?([^",}]+)"?.*/\1/')"
    else
      val="$(grep "\"$key\"" "$CONFIG" | head -1 | sed -E 's/.*: *"?([^",}]+)"?.*/\1/')"
    fi
    printf '%s' "$val"
  fi
}

NGINX_PREFIX="${PREFIX_ARG:-${NGINX_PREFIX:-$(json_get nginxPrefix macos)}}"
NGINX_PREFIX="${NGINX_PREFIX:-/opt/homebrew}"
if [ -n "$LOCAL_ROOT_ARG" ]; then
  HTML_ROOT="$LOCAL_ROOT_ARG"
elif [ -n "${NGINX_LOCAL_ROOT:-}" ]; then
  HTML_ROOT="$NGINX_LOCAL_ROOT"
elif [ -n "$PREFIX_ARG" ]; then
  HTML_ROOT="$NGINX_PREFIX/html"
else
  HTML_ROOT="$(json_get localWebRoot macos)"
  HTML_ROOT="${HTML_ROOT:-$NGINX_PREFIX/html}"
fi
mkdir -p "$HTML_ROOT"
LOCK_DIR="$NGINX_PREFIX/var/log/preview.lock"
mkdir -p "$NGINX_PREFIX/var/log"
if [ "$NO_LOCK" -eq 0 ]; then
  for _i in $(seq 1 50); do
    if mkdir "$LOCK_DIR" 2>/dev/null; then break; fi
    sleep 0.2
  done
  if [ ! -d "$LOCK_DIR" ]; then
    echo "错误: 获取预览锁超时: $LOCK_DIR" >&2
    exit 1
  fi
  cleanup_lock() { rm -rf "$LOCK_DIR"; }
  trap cleanup_lock EXIT
fi
LABEL="$(json_get launchAgent macos)"; LABEL="${LABEL:-com.local-html-preview.nginx}"
NGINX_CONF="$NGINX_PREFIX/etc/nginx/nginx.conf"
PREVIEW_CONF="$NGINX_PREFIX/etc/nginx/preview.local.conf"
PREVIEW_FULL="$NGINX_PREFIX/etc/nginx/preview.nginx.conf"
NGINX_BIN="$NGINX_PREFIX/bin/nginx"

port_available() {
  local p="$1"
  if [ "$p" -lt 1024 ] && [ "$(id -u)" -ne 0 ]; then return 1; fi
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import socket' >/dev/null 2>&1; then
    python3 -c 'import socket,sys; s=socket.socket(); s.bind(("0.0.0.0",int(sys.argv[1]))); s.close()' "$p" 2>/dev/null && return 0 || return 1
  fi
  if command -v nc >/dev/null 2>&1; then
    ! nc -z 127.0.0.1 "$p" >/dev/null 2>&1
  else
    return 1
  fi
}

if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
  CANDIDATES="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join(str(x) for x in d.get("portCandidates", [80,8080,8086])))' "$CONFIG")"
else
  CANDIDATES="$(grep '"portCandidates"' "$CONFIG" | grep -oE '[0-9]+' | tr '\n' ' ')"
fi
PORT="${PORT_ARG:-${PREVIEW_PORT:-}}"
if [ -z "$PORT" ]; then
  PORT=""
  for p in $CANDIDATES; do
    if port_available "$p"; then PORT="$p"; break; fi
  done
fi
if [ -z "$PORT" ]; then
  echo "错误: 候选端口均不可用（$CANDIDATES），请关闭占用进程或用 -p 指定端口。" >&2
  exit 1
fi
echo "选定端口: $PORT（候选: $CANDIDATES）"
BASE_URL="http://localhost$([ "$PORT" -eq 80 ] || echo ":$PORT")"

if [ ! -x "$NGINX_BIN" ]; then
  NGINX_BIN="$(command -v nginx || true)"
fi
if [ -z "$NGINX_BIN" ]; then
  echo "错误: 找不到 nginx。请自行安装 nginx 后用 --prefix <路径> 或环境变量 NGINX_DIR 提供 nginx 路径；本脚本不会自动安装软件。" >&2
  exit 1
fi

mkdir -p "$NGINX_PREFIX/var/log"

# 目标端口若已有 HTTP 服务，必须通过同源身份校验，否则拒绝覆盖配置
if curl --noproxy '*' -fsS "$BASE_URL/" >/dev/null 2>&1; then
  IDENT_JSON="$(curl --noproxy '*' -fsS "$BASE_URL/preview-identity.json" 2>/dev/null || true)"
  MATCH="0"
  if [ -n "$IDENT_JSON" ] && command -v python3 >/dev/null 2>&1; then
    MATCH="$(printf '%s' "$IDENT_JSON" | python3 -c 'import json,sys; d=json.load(sys.stdin); print("1" if d.get("skill")=="local-html-preview" and (not d.get("port") or int(d.get("port"))==int(sys.argv[2])) and d.get("webRoot","").replace("\\","/").rstrip("/")==sys.argv[1].replace("\\","/").rstrip("/") else "0")' "$HTML_ROOT" "$PORT" 2>/dev/null || echo 0)"
  fi
  if [ "$MATCH" = "1" ]; then
    echo "端口 $PORT 已存在同源预览服务，跳过重写配置。" >&2
    exit 0
  fi
  echo "错误: 端口 $PORT 已有非本 skill 的 HTTP 服务，已停止以免覆盖其配置。" >&2
  exit 1
fi

EXTRA_CONF="$(dirname "$PREVIEW_CONF")/preview.extra.conf"
EXTRA_LINE=""
[ -f "$EXTRA_CONF" ] && EXTRA_LINE="    include $EXTRA_CONF;"
cat > "$PREVIEW_CONF" <<EOF
server {
    listen $PORT;
    server_name localhost;
    root $HTML_ROOT;
    index index.html;
$EXTRA_LINE
    location ~ /\. { deny all; return 404; }
}
EOF
echo "已生成 server 片段: $PREVIEW_CONF"

# 独立完整配置：用 -c 启动，不改主 nginx.conf（免 sudo）
mkdir -p "$NGINX_PREFIX/etc/nginx" "$NGINX_PREFIX/var/log"
MIME_LINE=""
[ -f "$NGINX_PREFIX/etc/nginx/mime.types" ] && MIME_LINE="    include $NGINX_PREFIX/etc/nginx/mime.types;"
cat > "$PREVIEW_FULL" <<EOF
worker_processes 1;
error_log $NGINX_PREFIX/var/log/preview.error.log;
pid $NGINX_PREFIX/var/log/preview.pid;
events { worker_connections 128; }
http {
$MIME_LINE
    default_type application/octet-stream;
    access_log $NGINX_PREFIX/var/log/preview.access.log;
    include $PREVIEW_CONF;
}
EOF
echo "已生成独立配置: $PREVIEW_FULL"

if [ "$APPLY" -eq 1 ]; then
  [ -f "$NGINX_CONF" ] || { echo "错误: 找不到 $NGINX_CONF" >&2; exit 1; }
  cp "$NGINX_CONF" "$NGINX_CONF.bak-$(date +%Y%m%d-%H%M%S)"
  if ! grep -q 'include preview.local.conf' "$NGINX_CONF"; then
    # 在最后一个非空白行（通常是 http 块的 }）之前插入 include
    awk -v line='    include preview.local.conf;' '
      { a[NR]=$0; if ($0 ~ /[^[:space:]]/) last=NR }
      END { for (i=1;i<=NR;i++) { if (i==last) print line; print a[i] } }
    ' "$NGINX_CONF" > "$NGINX_CONF.tmp" && mv "$NGINX_CONF.tmp" "$NGINX_CONF"
    echo "已备份原配置并追加 include preview.local.conf;"
  else
    echo "nginx.conf 已包含 include preview.local.conf，跳过追加。"
  fi
else
  echo "未改 nginx.conf。确认片段后可在 http 块内加一行: include preview.local.conf;"
fi

PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
if [ "$INSTALL" -eq 1 ]; then
  mkdir -p "$(dirname "$PLIST")"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$NGINX_BIN</string>
    <string>-p</string><string>$NGINX_PREFIX/</string>
    <string>-c</string><string>$PREVIEW_FULL</string>
    <string>-g</string><string>daemon off;</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$NGINX_PREFIX/var/log/local-html-preview.out.log</string>
  <key>StandardErrorPath</key><string>$NGINX_PREFIX/var/log/local-html-preview.err.log</string>
</dict>
</plist>
EOF
  launchctl bootout "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "已安装登录自启: $PLIST"
else
  echo "未安装 launchd Agent。确认后加 --install 写入: $PLIST"
fi

"$NGINX_BIN" -t -p "$NGINX_PREFIX/" -c "$PREVIEW_FULL"

if [ "$INSTALL" -eq 1 ]; then
  launchctl kickstart -k "gui/$(id -u)/$LABEL"
else
  "$NGINX_BIN" -p "$NGINX_PREFIX/" -c "$PREVIEW_FULL"
fi

IDENT_FILE="$HTML_ROOT/preview-identity.json"
if command -v python3 >/dev/null 2>&1; then
  PREV_ID=""
  PREV_CREATED=""
  if [ -f "$IDENT_FILE" ]; then
    PREV_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("instanceId",""))' "$IDENT_FILE" 2>/dev/null || true)"
    PREV_CREATED="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("createdAt",""))' "$IDENT_FILE" 2>/dev/null || true)"
  fi
  [ -n "$PREV_ID" ] || PREV_ID="$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"
  [ -n "$PREV_CREATED" ] || PREV_CREATED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  python3 - "$IDENT_FILE" "$PREV_ID" "$PREV_CREATED" "$HTML_ROOT" "$NGINX_PREFIX" "$PREVIEW_CONF" "$PORT" <<'PY'
import json, sys
p, iid, created, root, prefix, conf, port = sys.argv[1:8]
norm = lambda s: s.replace('\\', '/').rstrip('/')
data = {
  "skill": "local-html-preview",
  "webRoot": norm(root),
  "nginxDir": norm(prefix),
  "conf": norm(conf),
  "port": int(port),
  "instanceId": iid,
  "createdAt": created,
}
with open(p, 'w', encoding='utf-8') as f:
  json.dump(data, f, ensure_ascii=False, indent=2)
PY
else
  echo "警告: 未检测到 python3，跳过写 preview-identity.json（同源识别不可用）。" >&2
fi

if command -v pwsh >/dev/null 2>&1 || command -v powershell >/dev/null 2>&1; then
  PS_BIN="$(command -v pwsh || command -v powershell)"
  "$PS_BIN" -NoProfile -File "$SCRIPT_DIR/build_index.ps1" -Scope local -LocalRoot "$HTML_ROOT" -Config "$CONFIG" -Port "$PORT" >/dev/null
else
  echo "提示: 未检测到 PowerShell，跳过主页索引生成（需 pwsh 运行 build_index.ps1）。"
fi

if curl --noproxy '*' -fsS "$BASE_URL/" >/dev/null 2>&1; then
  echo "初始化完成！主页: $BASE_URL/"
else
  echo "警告: 主页暂不可访问 ($BASE_URL/)，请检查 nginx 配置与日志。" >&2
fi
