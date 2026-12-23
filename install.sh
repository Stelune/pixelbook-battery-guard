#!/bin/bash
set -e

if [ "$EUID" -ne 0 ]; then
    echo "请使用 sudo 运行安装脚本：sudo ./install.sh"
    exit 1
fi

if [ ! -w /sys/class/power_supply/BAT0/charge_behaviour ] && ! command -v ectool &>/dev/null && [ ! -x /usr/local/bin/ectool ]; then
    echo "警告：系统既未暴露 BAT0/charge_behaviour 也未检测到 ectool，安装将继续，但运行前请确保至少满足其一。"
fi

# 检查 Python GUI / 托盘依赖（Fedora / Arch 友好提示）
if ! python3 -c "import gi; gi.require_version('Gtk', '4.0'); from gi.repository import Gtk" >/dev/null 2>&1; then
    echo "提示：未检测到 GTK4 Python 绑定，设置窗口可能无法启动。"
    echo "  Fedora: sudo dnf install -y python3-gobject gtk4 gtk3 libayatana-appindicator-gtk3 libnotify"
    echo "  Arch:   sudo pacman -S --needed python-gobject gtk4 gtk3 libayatana-appindicator libnotify"
fi

install -Dm755 bin/battery-guard.sh /usr/local/bin/battery-guard.sh
install -Dm755 bin/battery-guard-apply.sh /usr/local/bin/battery-guard-apply.sh
install -Dm755 bin/battery-guard-status.sh /usr/local/bin/battery-guard-status.sh
install -Dm755 bin/battery-guard-gui.py /usr/local/bin/battery-guard-gui.py
install -Dm755 bin/battery-guard-tray.py /usr/local/bin/battery-guard-tray.py

if [ ! -f /etc/battery-guard.conf ]; then
    cat << 'EOF' > /etc/battery-guard.conf
MIN_PCT=50
MAX_PCT=70
INTERVAL=2
WORK_MODE=guard
LIMIT_MODE=idle
EOF
    chmod 644 /etc/battery-guard.conf
fi

install -Dm644 systemd/battery-guard.service /etc/systemd/system/battery-guard.service
install -Dm644 systemd/battery-guard.timer /etc/systemd/system/battery-guard.timer
install -Dm755 systemd/battery-wake.sh /usr/lib/systemd/system-sleep/battery-wake.sh
install -Dm644 assets/battery-guard.desktop /usr/share/applications/battery-guard.desktop
install -Dm644 assets/battery-guard-tray.desktop /etc/xdg/autostart/battery-guard-tray.desktop
install -Dm644 assets/50-pixelbook-battery-guard.rules /etc/polkit-1/rules.d/50-pixelbook-battery-guard.rules
install -Dm644 assets/99-pixelbook-battery-guard.rules /etc/udev/rules.d/99-pixelbook-battery-guard.rules

rm -f /tmp/battery_guard_state
if command -v restorecon >/dev/null 2>&1; then
    restorecon -RF \
        /usr/local/bin/battery-guard.sh \
        /usr/local/bin/battery-guard-apply.sh \
        /usr/local/bin/battery-guard-status.sh \
        /usr/local/bin/battery-guard-gui.py \
        /usr/local/bin/battery-guard-tray.py \
        /etc/battery-guard.conf \
        /etc/systemd/system/battery-guard.service \
        /etc/systemd/system/battery-guard.timer \
        /usr/lib/systemd/system-sleep/battery-wake.sh \
        /etc/polkit-1/rules.d/50-pixelbook-battery-guard.rules \
        /etc/udev/rules.d/99-pixelbook-battery-guard.rules \
        /usr/share/applications/battery-guard.desktop \
        /etc/xdg/autostart/battery-guard-tray.desktop 2>/dev/null || true
fi
udevadm control --reload-rules 2>/dev/null || true
systemctl daemon-reload
systemctl enable --now battery-guard.timer
systemctl start battery-guard.service >/dev/null 2>&1 || true

echo "安装完成！可在应用启动器中搜索 'Pixelbook 电池管家'。"
