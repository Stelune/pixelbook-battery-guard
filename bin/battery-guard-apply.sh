#!/bin/bash
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    echo "用法: $0 <MIN_PCT:10-90> <MAX_PCT:20-100> <INTERVAL_MIN:1-60> [LIMIT_MODE:idle|discharge]" >&2
    exit 1
fi

MIN_PCT="$1"
MAX_PCT="$2"
INTERVAL="$3"
LIMIT_MODE="${4:-idle}"

# 严格校验参数，杜绝配置/命令注入
if ! [[ "$MIN_PCT" =~ ^[0-9]+$ && "$MAX_PCT" =~ ^[0-9]+$ && "$INTERVAL" =~ ^[0-9]+$ ]]; then
    echo "错误：阈值与间隔参数必须为纯整数" >&2
    exit 1
fi

if [ "$MIN_PCT" -lt 10 ] || [ "$MIN_PCT" -gt 90 ]; then
    echo "错误：开始充电阈值必须在 10-90 之间" >&2
    exit 1
fi

if [ "$MAX_PCT" -lt 20 ] || [ "$MAX_PCT" -gt 100 ]; then
    echo "错误：停止充电阈值必须在 20-100 之间" >&2
    exit 1
fi

if [ "$MIN_PCT" -ge "$MAX_PCT" ]; then
    echo "错误：开始充电阈值必须小于停止充电阈值" >&2
    exit 1
fi

if [ "$INTERVAL" -lt 1 ] || [ "$INTERVAL" -gt 60 ]; then
    echo "错误：后台检查间隔必须在 1-60 分钟之间" >&2
    exit 1
fi

if [ "$LIMIT_MODE" != "idle" ] && [ "$LIMIT_MODE" != "discharge" ]; then
    echo "错误：静音模式仅支持 idle 或 discharge" >&2
    exit 1
fi

# 原子写入配置文件
TMP_CONF=$(mktemp /etc/battery-guard.conf.XXXXXX)
trap 'rm -f "$TMP_CONF"' EXIT
cat << EOF > "$TMP_CONF"
MIN_PCT=${MIN_PCT}
MAX_PCT=${MAX_PCT}
INTERVAL=${INTERVAL}
LIMIT_MODE=${LIMIT_MODE}
EOF
chmod 644 "$TMP_CONF"
mv -f "$TMP_CONF" /etc/battery-guard.conf
trap - EXIT

# 使用 systemd drop-in 覆盖检查间隔，不直接修改 /usr/lib/systemd/system 下的打包文件
DROPIN_DIR="/etc/systemd/system/battery-guard.timer.d"
install -d -m 755 "$DROPIN_DIR"
cat << EOF > "${DROPIN_DIR}/override.conf"
[Timer]
OnUnitActiveSec=
OnUnitActiveSec=${INTERVAL}min
EOF

# 兼容 Fedora 等开启 SELinux 的发行版，确保上下文正确
if command -v restorecon >/dev/null 2>&1; then
    restorecon -F /etc/battery-guard.conf "${DROPIN_DIR}" "${DROPIN_DIR}/override.conf" 2>/dev/null || true
fi

systemctl daemon-reload
systemctl restart battery-guard.timer

# 立即执行一次检查使新阈值与模式马上生效
GUARD_BIN="/usr/local/bin/battery-guard.sh"
STATUS_OUT=""
if [ -x "$GUARD_BIN" ]; then
    STATUS_OUT=$("$GUARD_BIN" 2>&1 || true)
fi

if [ "$LIMIT_MODE" = "discharge" ]; then
    MODE_TEXT="静音放电 (force-discharge)"
else
    MODE_TEXT="旁路供电 (idle)"
fi

echo "配置已保存：${MIN_PCT}% - ${MAX_PCT}%，每 ${INTERVAL} 分钟检查，模式：${MODE_TEXT}。"
[ -n "$STATUS_OUT" ] && echo "$STATUS_OUT"
