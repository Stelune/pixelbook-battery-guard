#!/bin/bash
set -e

if [ "$EUID" -ne 0 ]; then
    echo "请使用 sudo 运行卸载脚本：sudo ./uninstall.sh"
    exit 1
fi

systemctl disable --now battery-guard.timer 2>/dev/null || true

rm -f /etc/systemd/system/battery-guard.service
rm -f /etc/systemd/system/battery-guard.timer
rm -f /etc/systemd/system/battery-guard.timer.d/override.conf
rmdir /etc/systemd/system/battery-guard.timer.d 2>/dev/null || true
rm -f /usr/lib/systemd/system-sleep/battery-wake.sh
rm -f /usr/local/bin/battery-guard.sh
rm -f /usr/local/bin/battery-guard-apply.sh
rm -f /usr/local/bin/battery-guard-status.sh
rm -f /usr/local/bin/battery-guard-gui.py
rm -f /usr/local/bin/battery-guard-tray.py
rm -f /usr/share/applications/battery-guard.desktop
rm -f /etc/xdg/autostart/battery-guard-tray.desktop
rm -f /etc/polkit-1/rules.d/50-pixelbook-battery-guard.rules
rm -f /etc/udev/rules.d/99-pixelbook-battery-guard.rules
rm -f /etc/battery-guard.conf
rm -rf /var/lib/battery-guard /run/battery-guard /tmp/battery_guard_state

udevadm control --reload-rules 2>/dev/null || true

systemctl daemon-reload

if [ -w /sys/class/power_supply/BAT0/charge_behaviour ]; then
    printf 'auto\n' > /sys/class/power_supply/BAT0/charge_behaviour 2>/dev/null || true
else
    ECTOOL=$(command -v ectool || echo "/usr/local/bin/ectool")
    [ -x "$ECTOOL" ] && "$ECTOOL" chargecontrol normal >/dev/null 2>&1 || true
fi

echo "已彻底卸载并恢复硬件默认充电模式。"
