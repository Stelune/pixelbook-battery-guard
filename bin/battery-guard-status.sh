#!/bin/bash
set -u

CONF_FILE="/etc/battery-guard.conf"
STATE_FILE="/var/lib/battery-guard/state"
BAT_DIR="/sys/class/power_supply/BAT0"
AC_ONLINE_FILE="/sys/class/power_supply/AC/online"
CHARGE_BEHAVIOUR_FILE="${BAT_DIR}/charge_behaviour"

# 安全解析配置（禁止 source）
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

REAL_PCT=""
CURRENT_MA="0"
IS_PLUGGED=0
IS_IDLE=0
IS_DISCHARGING=0

# 优先读取内核 sysfs（无需 root / pkexec）
if [ -r "${BAT_DIR}/charge_now" ] && [ -r "${BAT_DIR}/charge_full" ]; then
    CHARGE_NOW=$(cat "${BAT_DIR}/charge_now" 2>/dev/null)
    CHARGE_FULL=$(cat "${BAT_DIR}/charge_full" 2>/dev/null)
    if [[ "$CHARGE_NOW" =~ ^[0-9]+$ && "$CHARGE_FULL" =~ ^[0-9]+$ && "$CHARGE_FULL" -gt 0 ]]; then
        REAL_PCT=$((CHARGE_NOW * 100 / CHARGE_FULL))
    elif [ -r "${BAT_DIR}/capacity" ]; then
        REAL_PCT=$(cat "${BAT_DIR}/capacity" 2>/dev/null)
    fi

    if [ -r "${BAT_DIR}/current_now" ]; then
        CUR_UA=$(cat "${BAT_DIR}/current_now" 2>/dev/null)
        [[ "$CUR_UA" =~ ^-?[0-9]+$ ]] && CURRENT_MA=$((CUR_UA / 1000))
    fi

    BAT_STATUS=$(cat "${BAT_DIR}/status" 2>/dev/null)
    if [ -r "$AC_ONLINE_FILE" ]; then
        AC_VAL=$(cat "$AC_ONLINE_FILE" 2>/dev/null)
        [ "$AC_VAL" = "1" ] && IS_PLUGGED=1
    elif [ "$BAT_STATUS" != "Discharging" ]; then
        IS_PLUGGED=1
    fi

    if [ "$IS_PLUGGED" -eq 0 ] || [ "$BAT_STATUS" = "Discharging" ]; then
        IS_DISCHARGING=1
    elif [ "$BAT_STATUS" = "Charging" ] && [ "$CURRENT_MA" -gt 0 ]; then
        # 即使内核 charge_behaviour 缓存仍是 inhibit-charge，只要有正向充电电流就如实显示充电中
        IS_IDLE=0
    else
        BEHAVIOUR=""
        [ -r "$CHARGE_BEHAVIOUR_FILE" ] && BEHAVIOUR=$(grep -o '\[[^]]*\]' "$CHARGE_BEHAVIOUR_FILE" 2>/dev/null | tr -d '[]')
        SAVED_STATE=""
        [ -r "$STATE_FILE" ] && SAVED_STATE=$(head -n 1 "$STATE_FILE" 2>/dev/null | tr -d '[:space:]')
        if [ "$BEHAVIOUR" = "inhibit-charge" ] || { [ "$CURRENT_MA" -eq 0 ] && [ "$SAVED_STATE" = "idle" ]; }; then
            IS_IDLE=1
        fi
    fi
else
    # 回退到 ectool
    ECTOOL=$(command -v ectool || echo "/usr/local/bin/ectool")
    if [ -x "$ECTOOL" ]; then
        BATTERY_INFO=$("$ECTOOL" battery 2>/dev/null)
        REMAINING=$(printf '%s\n' "$BATTERY_INFO" | awk '/Remaining capacity/ {print $3}')
        FULL=$(printf '%s\n' "$BATTERY_INFO" | awk '/Last full charge/ {print $4}')
        CURRENT=$(printf '%s\n' "$BATTERY_INFO" | awk '/Present current/ {print $3}')
        FLAGS=$(printf '%s\n' "$BATTERY_INFO" | grep "Flags")
        if [[ "$REMAINING" =~ ^[0-9]+$ && "$FULL" =~ ^[0-9]+$ && "$FULL" -gt 0 ]]; then
            REAL_PCT=$((REMAINING * 100 / FULL))
            [[ "${CURRENT:-}" =~ ^-?[0-9]+$ ]] && CURRENT_MA="$CURRENT"
            [ "$(printf '%s\n' "$FLAGS" | grep -wc "AC_PRESENT")" -gt 0 ] && IS_PLUGGED=1
            IS_CHARGING=$(printf '%s\n' "$FLAGS" | grep -wc "CHARGING")
            if [ "$IS_PLUGGED" -eq 0 ]; then
                IS_DISCHARGING=1
            elif [ "$IS_CHARGING" -eq 0 ] || [ "$CURRENT_MA" -eq 0 ]; then
                IS_IDLE=1
            fi
        fi
    fi
fi

if [[ ! "$REAL_PCT" =~ ^[0-9]+$ ]]; then
    echo '{"text": "🔋 N/A", "tooltip": "无法读取电池数据", "class": "error"}'
    exit 0
fi

if [ "$IS_DISCHARGING" -eq 1 ]; then
    ICON="🔋"
    MODE="电池放电"
    CLASS="discharging"
    [ "$REAL_PCT" -le 20 ] && CLASS="critical"
elif [ "$IS_IDLE" -eq 1 ]; then
    ICON="🔌"
    MODE="旁路供电 (idle)"
    CLASS="idle"
else
    ICON="⚡"
    MODE="充电中 (normal)"
    CLASS="charging"
fi

TOOLTIP="真实电量: ${REAL_PCT}%\\n当前模式: ${MODE}\\n实时电流: ${CURRENT_MA} mA\\n设定区间: ${MIN_PCT}% - ${MAX_PCT}%\\n左键: 打开设置 | 右键: 立即检查"

printf '{"text": "%s %s%%", "tooltip": "%s", "class": "%s"}\n' \
    "$ICON" "$REAL_PCT" "$TOOLTIP" "$CLASS"
