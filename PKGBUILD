# Maintainer: Stelune <chaotingzhang1@gmail.com>
pkgname=pixelbook-battery-guard
pkgver=1.4.1
pkgrel=1
pkgdesc="Lightweight Chrome EC battery charge threshold controller with GTK4 GUI, system tray icon, and Waybar support for Pixelbook 2017"
arch=('any')
url="https://github.com/Stelune/pixelbook-battery-guard"
license=('MIT')
depends=('bash' 'python' 'python-gobject' 'gtk4' 'gtk3' 'libayatana-appindicator' 'polkit')
optdepends=(
    'fw-ectool-git: Chrome EC utility (fallback when cros-charge-control sysfs is unavailable)'
    'waybar: Status bar integration'
    'libnotify: Desktop notifications for tray and Waybar actions'
)
backup=('etc/battery-guard.conf')
install="${pkgname}.install"

package() {
    local src="${startdir}"

    install -Dm755 "${src}/bin/battery-guard.sh" "${pkgdir}/usr/bin/battery-guard.sh"
    install -Dm755 "${src}/bin/battery-guard-apply.sh" "${pkgdir}/usr/bin/battery-guard-apply.sh"
    install -Dm755 "${src}/bin/battery-guard-status.sh" "${pkgdir}/usr/bin/battery-guard-status.sh"
    install -Dm755 "${src}/bin/battery-guard-gui.py" "${pkgdir}/usr/bin/battery-guard-gui.py"
    install -Dm755 "${src}/bin/battery-guard-tray.py" "${pkgdir}/usr/bin/battery-guard-tray.py"

    install -dm755 "${pkgdir}/etc"
    cat << 'EOF' > "${pkgdir}/etc/battery-guard.conf"
MIN_PCT=50
MAX_PCT=70
INTERVAL=2
WORK_MODE=guard
LIMIT_MODE=idle
EOF
    chmod 644 "${pkgdir}/etc/battery-guard.conf"

    install -Dm644 "${src}/systemd/battery-guard.service" "${pkgdir}/usr/lib/systemd/system/battery-guard.service"
    install -Dm644 "${src}/systemd/battery-guard.timer" "${pkgdir}/usr/lib/systemd/system/battery-guard.timer"
    install -Dm755 "${src}/systemd/battery-wake.sh" "${pkgdir}/usr/lib/systemd/system-sleep/battery-wake.sh"
    install -Dm644 "${src}/assets/battery-guard.desktop" "${pkgdir}/usr/share/applications/battery-guard.desktop"
    install -Dm644 "${src}/assets/battery-guard-tray.desktop" "${pkgdir}/etc/xdg/autostart/battery-guard-tray.desktop"
    install -Dm644 "${src}/assets/50-pixelbook-battery-guard.rules" \
        "${pkgdir}/usr/share/polkit-1/rules.d/50-pixelbook-battery-guard.rules"
    install -Dm644 "${src}/assets/99-pixelbook-battery-guard.rules" \
        "${pkgdir}/usr/lib/udev/rules.d/99-pixelbook-battery-guard.rules"

    sed -i 's|/usr/local/bin/|/usr/bin/|g' \
        "${pkgdir}/usr/lib/systemd/system/battery-guard.service" \
        "${pkgdir}/usr/lib/systemd/system-sleep/battery-wake.sh" \
        "${pkgdir}/usr/bin/battery-guard-apply.sh" \
        "${pkgdir}/usr/bin/battery-guard-gui.py" \
        "${pkgdir}/usr/bin/battery-guard-tray.py" \
        "${pkgdir}/usr/share/applications/battery-guard.desktop" \
        "${pkgdir}/etc/xdg/autostart/battery-guard-tray.desktop" \
        "${pkgdir}/usr/share/polkit-1/rules.d/50-pixelbook-battery-guard.rules"
}
