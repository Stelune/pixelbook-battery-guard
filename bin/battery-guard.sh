#!/bin/bash
set -u

FORCE=0
if [ "${1:-}" = "--force" ]; then
    FORCE=1
fi

CONF_FILE="/etc/battery-guard.conf"
STATE_DIR="/var/lib/battery-guard"
STATE_FILE="${STATE_DIR}/state"
RUN_DIR="/run/battery-guard"
APPLIED_FILE="${RUN_DIR}/applied"

BAT_DIR="/sys/class/power_supply/BAT0"
AC_ONLINE_FILE="/sys/class/power_supply/AC/online"
CHARGE_BEHAVIOUR_FILE="${BAT_DIR}/charge_behaviour"

# 安全解析配置文件（禁止 source，避免命令注入）
MIN_PCT=50
MAX_PCT=70
if [ -r "$CONF_FILE" ]; then
    while IFS='=' read -r key val; do
        key="${key//[[:space:]]/}"
        val="${val//[[:space:]]/}"
        case "$key" in
            MIN_PCT) [[ "$val" =~ ^[0-9]+$ ]] && MIN_PCT="$val" ;;
            MAX_PCT) [[ "$val" =~ ^[0-9]+$ ]] && MAX_PCT="$val" ;;
        esac
    done < "$CONF_FILE"
fi

# 阈值兜底校验
if [ "$MIN_PCT" -lt 10 ] || [ "$MIN_PCT" -gt 90 ]; then MIN_PCT=50; fi
if [ "$MAX_PCT" -lt 20 ] || [ "$MAX_PCT" -gt 100 ]; then MAX_PCT=70; fi
if [ "$MIN_PCT" -ge "$MAX_PCT" ]; then
    MIN_PCT=50
    MAX_PCT=70
fi

# 确保状态目录安全归属 root
install -d -m 755 "$STATE_DIR" "$RUN_DIR" 2>/dev/null || {
    mkdir -p "$STATE_DIR" "$RUN_DIR"
    chmod 755 "$STATE_DIR" "$RUN_DIR"
}

# 读取上次迟滞目标状态
TARGET_STATE="normal"
if [ -r "$STATE_FILE" ]; then
    SAVED_STATE=$(head -n 1 "$STATE_FILE" 2>/dev/null | tr -d '[:space:]')
    if [ "$SAVED_STATE" = "idle" ] || [ "$SAVED_STATE" = "normal" ]; then
        TARGET_STATE="$SAVED_STATE"
    fi
fi

# 优先使用内核原生 cros-charge-control 接口，若不支持则回退到 ectool
USE_SYSFS=0
if [ -w "$CHARGE_BEHAVIOUR_FILE" ] && [ -r "${BAT_DIR}/charge_now" ] && [ -r "${BAT_DIR}/charge_full" ]; then
    USE_SYSFS=1
fi

if [ "$USE_SYSFS" -eq 1 ]; then
    CHARGE_NOW=$(cat "${BAT_DIR}/charge_now" 2>/dev/null)
    CHARGE_FULL=$(cat "${BAT_DIR}/charge_full" 2>/dev/null)
    if [[ "$CHARGE_NOW" =~ ^[0-9]+$ && "$CHARGE_FULL" =~ ^[0-9]+$ && "$CHARGE_FULL" -gt 0 ]]; then
        REAL_PCT=$((CHARGE_NOW * 100 / CHARGE_FULL))
    elif [ -r "${BAT_DIR}/capacity" ]; then
        REAL_PCT=$(cat "${BAT_DIR}/capacity" 2>/dev/null)
    else
        echo "错误：无法读取 sysfs 电池电量" >&2
        exit 1
    fi

    # 更新迟滞状态并始终持久化，防止拔电/插电丢失状态
    if [ "$REAL_PCT" -ge "$MAX_PCT" ]; then
        TARGET_STATE="idle"
    elif [ "$REAL_PCT" -le "$MIN_PCT" ]; then
        TARGET_STATE="normal"
    fi
    printf '%s\n' "$TARGET_STATE" > "$STATE_FILE"

    CURRENT_BEHAVIOUR=$(grep -o '\[[^]]*\]' "$CHARGE_BEHAVIOUR_FILE" 2>/dev/null | tr -d '[]')
    if [ "$TARGET_STATE" = "idle" ]; then
        DESIRED_BEHAVIOUR="inhibit-charge"
    else
        DESIRED_BEHAVIOUR="auto"
    fi

    ACTION="保持现状"
    if [ "$FORCE" -eq 1 ] || [ "$CURRENT_BEHAVIOUR" != "$DESIRED_BEHAVIOUR" ]; then
        if printf '%s\n' "$DESIRED_BEHAVIOUR" > "$CHARGE_BEHAVIOUR_FILE" 2>/dev/null; then
            if [ "$TARGET_STATE" = "idle" ]; then
                ACTION="已触发断电 (inhibit-charge)"
            else
                ACTION="已恢复充电 (auto)"
            fi
        else
            echo "错误：写入 ${CHARGE_BEHAVIOUR_FILE} (${DESIRED_BEHAVIOUR}) 失败" >&2
            exit 1
        fi
    fi

    echo "真实电量: ${REAL_PCT}% | 设定区间: ${MIN_PCT}%-${MAX_PCT}% | 模式: ${DESIRED_BEHAVIOUR} | 动作: ${ACTION}"
    exit 0
fi

# 回退模式：使用 ectool 直接与 Chrome EC 通信
ECTOOL=$(command -v ectool || echo "/usr/local/bin/ectool")
if [ ! -x "$ECTOOL" ]; then
    echo "错误：系统不支持 cros-charge-control 且未找到 ectool" >&2
    exit 1
fi

BATTERY_INFO=$("$ECTOOL" battery 2>/dev/null)
REMAINING=$(printf '%s\n' "$BATTERY_INFO" | awk '/Remaining capacity/ {print $3}')
FULL=$(printf '%s\n' "$BATTERY_INFO" | awk '/Last full charge/ {print $4}')
CURRENT=$(printf '%s\n' "$BATTERY_INFO" | awk '/Present current/ {print $3}')
FLAGS=$(printf '%s\n' "$BATTERY_INFO" | grep "Flags")

if [[ ! "$REMAINING" =~ ^[0-9]+$ || ! "$FULL" =~ ^[0-9]+$ || "$FULL" -eq 0 ]]; then
    echo "错误：无法读取 EC 电池信息" >&2
    exit 1
fi

REAL_PCT=$((REMAINING * 100 / FULL))
IS_PLUGGED=$(printf '%s\n' "$FLAGS" | grep -wc "AC_PRESENT")
IS_CHARGING=$(printf '%s\n' "$FLAGS" | grep -wc "CHARGING")
[[ "${CURRENT:-}" =~ ^-?[0-9]+$ ]] || CURRENT=0

# 更新并持久化迟滞状态
if [ "$REAL_PCT" -ge "$MAX_PCT" ]; then
    TARGET_STATE="idle"
elif [ "$REAL_PCT" -le "$MIN_PCT" ]; then
    TARGET_STATE="normal"
fi
printf '%s\n' "$TARGET_STATE" > "$STATE_FILE"

APPLIED_STATE=""
[ -r "$APPLIED_FILE" ] && APPLIED_STATE=$(head -n 1 "$APPLIED_FILE" 2>/dev/null | tr -d '[:space:]')

ACTION="保持现状"
if [ "$TARGET_STATE" = "idle" ]; then
    if [ "$FORCE" -eq 1 ] || [ "$APPLIED_STATE" != "idle" ] || { [ "$IS_CHARGING" -gt 0 ] && [ "$CURRENT" -gt 0 ]; }; then
        if ERR=$("$ECTOOL" chargecontrol idle 2>&1); then
            printf 'idle\n' > "$APPLIED_FILE"
            ACTION="已触发断电 (idle)"
        else
            echo "错误：ectool chargecontrol idle 失败: ${ERR}" >&2
            exit 1
        fi
    fi
else
    if [ "$FORCE" -eq 1 ] || [ "$APPLIED_STATE" != "normal" ] || { [ "$IS_PLUGGED" -gt 0 ] && [ "$IS_CHARGING" -eq 0 ]; }; then
        if ERR=$("$ECTOOL" chargecontrol normal 2>&1); then
            printf 'normal\n' > "$APPLIED_FILE"
            ACTION="已恢复充电 (normal)"
        else
            echo "错误：ectool chargecontrol normal 失败: ${ERR}" >&2
            exit 1
        fi
    fi
fi

echo "真实电量: ${REAL_PCT}% | 设定区间: ${MIN_PCT}%-${MAX_PCT}% | 动作: ${ACTION}"
