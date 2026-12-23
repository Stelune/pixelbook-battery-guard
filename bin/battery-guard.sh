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

# 读取上次迟滞目标状态（仅 guard 保护模式使用）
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

    CURRENT_MA=0
    if [ -r "${BAT_DIR}/current_now" ]; then
        CUR_UA=$(cat "${BAT_DIR}/current_now" 2>/dev/null)
        [[ "$CUR_UA" =~ ^-?[0-9]+$ ]] && CURRENT_MA=$((CUR_UA / 1000))
    fi

    BAT_STATUS=$(cat "${BAT_DIR}/status" 2>/dev/null)
    AC_ONLINE=0
    if [ -r "$AC_ONLINE_FILE" ]; then
        [ "$(cat "$AC_ONLINE_FILE" 2>/dev/null)" = "1" ] && AC_ONLINE=1
    elif [ "$BAT_STATUS" != "Discharging" ]; then
        AC_ONLINE=1
    fi

    IS_ACTUALLY_CHARGING=0
    if [ "$BAT_STATUS" = "Charging" ] && [ "$CURRENT_MA" -gt 0 ]; then
        IS_ACTUALLY_CHARGING=1
    fi

    case "$WORK_MODE" in
        bypass)
            DESIRED_BEHAVIOUR="inhibit-charge"
            ;;
        charge)
            DESIRED_BEHAVIOUR="auto"
            ;;
        battery)
            DESIRED_BEHAVIOUR="force-discharge"
            ;;
        *)
            # guard 保护模式：根据迟滞区间决定目标状态并持久化
            if [ "$REAL_PCT" -ge "$MAX_PCT" ]; then
                TARGET_STATE="idle"
            elif [ "$REAL_PCT" -le "$MIN_PCT" ] || [ "$REAL_PCT" -le 15 ]; then
                TARGET_STATE="normal"
            fi
            printf '%s\n' "$TARGET_STATE" > "$STATE_FILE"

            if [ "$TARGET_STATE" = "idle" ]; then
                if [ "$LIMIT_MODE" = "discharge" ]; then
                    DESIRED_BEHAVIOUR="force-discharge"
                else
                    DESIRED_BEHAVIOUR="inhibit-charge"
                fi
            else
                DESIRED_BEHAVIOUR="auto"
            fi
            ;;
    esac

    CURRENT_BEHAVIOUR=$(grep -o '\[[^]]*\]' "$CHARGE_BEHAVIOUR_FILE" 2>/dev/null | tr -d '[]')

    # 注意：Chrome EC 在拔插 USB-C 电源后会自动复位为 normal，
    # 但内核 cros-charge-control 驱动仍缓存旧的状态，
    # 因此必须同时结合真实充电电流判断是否需要重新下发指令。
    NEED_APPLY=0
    if [ "$FORCE" -eq 1 ] || [ "$CURRENT_BEHAVIOUR" != "$DESIRED_BEHAVIOUR" ]; then
        NEED_APPLY=1
    elif [ "$DESIRED_BEHAVIOUR" != "auto" ] && [ "$IS_ACTUALLY_CHARGING" -eq 1 ]; then
        NEED_APPLY=1
    elif [ "$DESIRED_BEHAVIOUR" = "auto" ] && [ "$AC_ONLINE" -eq 1 ] && [ "$IS_ACTUALLY_CHARGING" -eq 0 ] && [ "$REAL_PCT" -lt 98 ]; then
        NEED_APPLY=1
    fi

    ACTION="保持现状"
    if [ "$NEED_APPLY" -eq 1 ]; then
        if printf '%s\n' "$DESIRED_BEHAVIOUR" > "$CHARGE_BEHAVIOUR_FILE" 2>/dev/null; then
            case "$DESIRED_BEHAVIOUR" in
                inhibit-charge) ACTION="已切换旁路供电 (inhibit-charge)" ;;
                force-discharge) ACTION="已切换电池供电 (force-discharge)" ;;
                auto) ACTION="已切换充电模式 (auto)" ;;
            esac
        else
            echo "错误：写入 ${CHARGE_BEHAVIOUR_FILE} (${DESIRED_BEHAVIOUR}) 失败" >&2
            exit 1
        fi
    fi

    echo "真实电量: ${REAL_PCT}% | 电流: ${CURRENT_MA} mA | 策略: ${WORK_MODE} | 模式: ${DESIRED_BEHAVIOUR} | 动作: ${ACTION}"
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

case "$WORK_MODE" in
    bypass)
        DESIRED_EC_MODE="idle"
        ;;
    charge)
        DESIRED_EC_MODE="normal"
        ;;
    battery)
        DESIRED_EC_MODE="discharge"
        ;;
    *)
        if [ "$REAL_PCT" -ge "$MAX_PCT" ]; then
            TARGET_STATE="idle"
        elif [ "$REAL_PCT" -le "$MIN_PCT" ] || [ "$REAL_PCT" -le 15 ]; then
            TARGET_STATE="normal"
        fi
        printf '%s\n' "$TARGET_STATE" > "$STATE_FILE"

        if [ "$TARGET_STATE" = "idle" ]; then
            DESIRED_EC_MODE="$LIMIT_MODE"
        else
            DESIRED_EC_MODE="normal"
        fi
        ;;
esac

APPLIED_STATE=""
[ -r "$APPLIED_FILE" ] && APPLIED_STATE=$(head -n 1 "$APPLIED_FILE" 2>/dev/null | tr -d '[:space:]')

NEED_APPLY=0
if [ "$FORCE" -eq 1 ] || [ "$APPLIED_STATE" != "$DESIRED_EC_MODE" ]; then
    NEED_APPLY=1
elif [ "$DESIRED_EC_MODE" != "normal" ] && [ "$IS_CHARGING" -gt 0 ] && [ "$CURRENT" -gt 0 ]; then
    NEED_APPLY=1
elif [ "$DESIRED_EC_MODE" = "normal" ] && [ "$IS_PLUGGED" -gt 0 ] && [ "$IS_CHARGING" -eq 0 ] && [ "$REAL_PCT" -lt 98 ]; then
    NEED_APPLY=1
fi

ACTION="保持现状"
if [ "$NEED_APPLY" -eq 1 ]; then
    if ERR=$("$ECTOOL" chargecontrol "$DESIRED_EC_MODE" 2>&1); then
        printf '%s\n' "$DESIRED_EC_MODE" > "$APPLIED_FILE"
        case "$DESIRED_EC_MODE" in
            idle) ACTION="已切换旁路供电 (idle)" ;;
            discharge) ACTION="已切换电池供电 (discharge)" ;;
            normal) ACTION="已切换充电模式 (normal)" ;;
        esac
    else
        echo "错误：ectool chargecontrol ${DESIRED_EC_MODE} 失败: ${ERR}" >&2
        exit 1
    fi
fi

echo "真实电量: ${REAL_PCT}% | 电流: ${CURRENT} mA | 策略: ${WORK_MODE} | 模式: ${DESIRED_EC_MODE} | 动作: ${ACTION}"
