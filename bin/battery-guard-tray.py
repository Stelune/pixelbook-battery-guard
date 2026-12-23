#!/usr/bin/env python3
import fcntl
import json
import os
import shutil
import signal
import subprocess
import sys
import threading
import gi

gi.require_version("Gtk", "3.0")
try:
    gi.require_version("AyatanaAppIndicator3", "0.1")
    from gi.repository import AyatanaAppIndicator3 as AppIndicator
except ValueError:
    gi.require_version("AppIndicator3", "0.1")
    from gi.repository import AppIndicator3 as AppIndicator
from gi.repository import GLib, Gtk

STATUS_BIN = "/usr/local/bin/battery-guard-status.sh"
GUARD_BIN = "/usr/local/bin/battery-guard.sh"
GUI_BIN = "/usr/local/bin/battery-guard-gui.py"
REFRESH_SECONDS = 15


def acquire_single_instance_lock():
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
    lock_path = os.path.join(runtime_dir, f"battery-guard-tray-{os.getuid()}.lock")
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        return None
    return fd


def icon_for_state(css_class):
    mapping = {
        "charging": "battery-good-charging",
        "idle": "battery-full-charged",
        "discharge": "battery-good",
        "discharging": "battery-good",
        "critical": "battery-caution",
        "error": "battery-missing",
    }
    return mapping.get(css_class, "battery")


class BatteryGuardTray:
    def __init__(self):
        self.indicator = AppIndicator.Indicator.new(
            "pixelbook-battery-guard",
            "battery",
            AppIndicator.IndicatorCategory.HARDWARE,
        )
        self.indicator.set_status(AppIndicator.IndicatorStatus.ACTIVE)
        self.indicator.set_title("Pixelbook 电池管家")

        self.menu = Gtk.Menu()

        self.status_item = Gtk.MenuItem(label="正在读取电池状态...")
        self.status_item.set_sensitive(False)
        self.menu.append(self.status_item)

        self.detail_item = Gtk.MenuItem(label="实时电流: -- | 区间: --")
        self.detail_item.set_sensitive(False)
        self.menu.append(self.detail_item)

        self.menu.append(Gtk.SeparatorMenuItem())

        self.open_gui_item = Gtk.MenuItem(label="打开电池管家设置")
        self.open_gui_item.connect("activate", self.on_open_gui)
        self.menu.append(self.open_gui_item)

        self.run_now_item = Gtk.MenuItem(label="立即检查并执行")
        self.run_now_item.connect("activate", self.on_run_now)
        self.menu.append(self.run_now_item)

        refresh_item = Gtk.MenuItem(label="刷新状态")
        refresh_item.connect("activate", lambda _w: self.refresh_status())
        self.menu.append(refresh_item)

        self.menu.append(Gtk.SeparatorMenuItem())

        quit_item = Gtk.MenuItem(label="退出托盘图标")
        quit_item.connect("activate", lambda _w: Gtk.main_quit())
        self.menu.append(quit_item)

        self.menu.show_all()
        self.indicator.set_menu(self.menu)
        self.indicator.set_secondary_activate_target(self.open_gui_item)

        self.refresh_status()
        GLib.timeout_add_seconds(REFRESH_SECONDS, self.refresh_status)
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, self.refresh_status)

    def refresh_status(self):
        def worker():
            text = "🔋 N/A"
            css_class = "error"
            status_line = "无法读取电池状态"
            detail_line = "请检查电池接口"

            try:
                res = subprocess.run([STATUS_BIN], capture_output=True, text=True, timeout=5)
                if res.returncode == 0 and res.stdout.strip():
                    data = json.loads(res.stdout.strip())
                    text = data.get("text", text)
                    css_class = data.get("class", css_class)
                    lines = data.get("tooltip", "").splitlines()
                    if len(lines) >= 2:
                        status_line = f"{lines[0]}  |  {lines[1]}"
                    else:
                        status_line = text
                    if len(lines) >= 4:
                        detail_line = f"{lines[2]}  |  {lines[3]}"
                    elif len(lines) >= 3:
                        detail_line = lines[2]
            except (OSError, ValueError, subprocess.SubprocessError):
                pass

            def update_ui():
                icon_name = icon_for_state(css_class)
                self.indicator.set_icon_full(icon_name, status_line)
                pct_label = text.split()[-1] if text else ""
                self.indicator.set_label(pct_label, "100%")
                self.indicator.set_title(f"Pixelbook 电池管家 - {status_line}")
                self.status_item.set_label(status_line)
                self.detail_item.set_label(detail_line)
                return False

            GLib.idle_add(update_ui)

        threading.Thread(target=worker, daemon=True).start()
        return True

    def on_open_gui(self, _widget):
        try:
            subprocess.Popen([GUI_BIN], start_new_session=True)
        except OSError:
            pass

    def on_run_now(self, _widget):
        self.run_now_item.set_sensitive(False)

        def worker():
            msg = "执行失败"
            try:
                res = subprocess.run(
                    ["pkexec", GUARD_BIN], capture_output=True, text=True, timeout=30
                )
                if res.returncode == 0:
                    msg = res.stdout.strip() or "检查完成"
                else:
                    msg = res.stderr.strip() or res.stdout.strip() or f"退出码 {res.returncode}"
            except (OSError, subprocess.SubprocessError) as exc:
                msg = str(exc)

            if shutil.which("notify-send"):
                try:
                    subprocess.run(
                        ["notify-send", "-i", "battery", "-t", "3000", "Pixelbook 电池管家", msg],
                        check=False,
                    )
                except OSError:
                    pass

            def finish():
                self.run_now_item.set_sensitive(True)
                self.refresh_status()
                return False

            GLib.idle_add(finish)

        threading.Thread(target=worker, daemon=True).start()


def main():
    lock_fd = acquire_single_instance_lock()
    if lock_fd is None:
        sys.exit(0)

    signal.signal(signal.SIGINT, lambda *_: Gtk.main_quit())
    signal.signal(signal.SIGTERM, lambda *_: Gtk.main_quit())

    BatteryGuardTray()
    try:
        Gtk.main()
    finally:
        os.close(lock_fd)


if __name__ == "__main__":
    main()
