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
WORK_MODE="guard"
LIMIT_MODE="idle"
if [ -r "$CONF_FILE" ]; then
    while IFS='=' read -r key val; do
        key="${key//[[:space:]]/}"
        val="${val//[[:space:]]/}"
        case "$key" in
            MIN_PCT) [[ "$val" =~ ^[0-9]+$ ]] && MIN_PCT="$val" ;;
            MAX_PCT) [[ "$val" =~ ^[0-9]+$ ]] && MAX_PCT="$val" ;;
            WORK_MODE)
                case "$val" in
                    guard|bypass|charge|battery) WORK_MODE="$val" ;;
                esac
                ;;
            LIMIT_MODE)
                case "$val" in
                    idle|discharge) LIMIT_MODE="$val" ;;
                esac
                ;;
        esac
    done < "$CONF_FILE"
fi

REAL_PCT=""
CURRENT_MA="0"
IS_PLUGGED=0
STATE_KIND="charging"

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

    BEHAVIOUR=""
    [ -r "$CHARGE_BEHAVIOUR_FILE" ] && BEHAVIOUR=$(grep -o '\[[^]]*\]' "$CHARGE_BEHAVIOUR_FILE" 2>/dev/null | tr -d '[]')
    SAVED_STATE=""
    [ -r "$STATE_FILE" ] && SAVED_STATE=$(head -n 1 "$STATE_FILE" 2>/dev/null | tr -d '[:space:]')

    if [ "$IS_PLUGGED" -eq 0 ]; then
        STATE_KIND="discharging"
    elif [ "$BAT_STATUS" = "Charging" ] && [ "$CURRENT_MA" -gt 0 ]; then
        STATE_KIND="charging"
    elif [ "$BEHAVIOUR" = "force-discharge" ]; then
        STATE_KIND="discharge"
    elif [ "$BAT_STATUS" = "Discharging" ]; then
        if [ "$WORK_MODE" = "battery" ] || { [ "$WORK_MODE" = "guard" ] && [ "$LIMIT_MODE" = "discharge" ] && [ "$SAVED_STATE" = "idle" ]; }; then
            STATE_KIND="discharge"
        else
            STATE_KIND="discharging"
        fi
    elif [ "$BEHAVIOUR" = "inhibit-charge" ] || { [ "$CURRENT_MA" -eq 0 ] && { [ "$WORK_MODE" = "bypass" ] || [ "$SAVED_STATE" = "idle" ]; }; }; then
        STATE_KIND="idle"
    else
        STATE_KIND="charging"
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
            IS_DISCHARGING=$(printf '%s\n' "$FLAGS" | grep -wc "DISCHARGING")
            if [ "$IS_PLUGGED" -eq 0 ]; then
                STATE_KIND="discharging"
            elif [ "$IS_CHARGING" -gt 0 ] && [ "$CURRENT_MA" -gt 0 ]; then
                STATE_KIND="charging"
            elif [ "$IS_DISCHARGING" -gt 0 ] && { [ "$WORK_MODE" = "battery" ] || [ "$LIMIT_MODE" = "discharge" ]; }; then
                STATE_KIND="discharge"
            else
                STATE_KIND="idle"
            fi
        fi
    fi
fi

if [[ ! "$REAL_PCT" =~ ^[0-9]+$ ]]; then
    echo '{"text": "🔋 N/A", "tooltip": "无法读取电池数据", "class": "error"}'
    exit 0
fi

case "$STATE_KIND" in
    discharging)
        ICON="🔋"
        MODE="电池放电"
        CLASS="discharging"
        [ "$REAL_PCT" -le 20 ] && CLASS="critical"
        ;;
    discharge)
        if [ "$WORK_MODE" = "battery" ]; then
            ICON="🔋"
            MODE="强制电池供电 (force-discharge)"
        else
            ICON="🔇"
            MODE="静音放电 (force-discharge)"
        fi
        CLASS="discharge"
        ;;
    idle)
        if [ "$WORK_MODE" = "bypass" ]; then
            ICON="🔌"
            MODE="强制旁路供电 (idle)"
        else
            ICON="🔌"
            MODE="旁路供电 (idle)"
        fi
        CLASS="idle"
        ;;
    *)
        ICON="⚡"
        MODE="充电中 (normal)"
        CLASS="charging"
        ;;
esac

case "$WORK_MODE" in
    bypass) STRATEGY="旁路供电 (无视电量)" ;;
    charge) STRATEGY="充电模式 (正常充电)" ;;
    battery) STRATEGY="电池供电 (无视电量)" ;;
    *)
        if [ "$LIMIT_MODE" = "discharge" ]; then
            STRATEGY="保护模式 (${MIN_PCT}%-${MAX_PCT}%, 静音放电)"
        else
            STRATEGY="保护模式 (${MIN_PCT}%-${MAX_PCT}%, 旁路供电)"
        fi
        ;;
esac

TOOLTIP="真实电量: ${REAL_PCT}%\\n当前状态: ${MODE}\\n实时电流: ${CURRENT_MA} mA\\n运行策略: ${STRATEGY}\\n左键: 打开设置 | 右键: 立即检查"

printf '{"text": "%s %s%%", "tooltip": "%s", "class": "%s"}\n' \
    "$ICON" "$REAL_PCT" "$TOOLTIP" "$CLASS"
