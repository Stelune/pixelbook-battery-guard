#!/usr/bin/env python3
import json
import os
import subprocess
import threading
import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk

CONF_FILE = "/etc/battery-guard.conf"
APPLY_BIN = "/usr/local/bin/battery-guard-apply.sh"
GUARD_BIN = "/usr/local/bin/battery-guard.sh"
STATUS_BIN = "/usr/local/bin/battery-guard-status.sh"
TRAY_BIN = "/usr/local/bin/battery-guard-tray.py"

LIMIT_MODES = [
    ("idle", "旁路供电 (idle)"),
    ("discharge", "静音放电 (force-discharge)"),
]


class BatteryGuardWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Pixelbook 电池管家")
        self.set_default_size(440, 380)

        min_val, max_val, interval_val, limit_mode = self.load_config()

        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        box.set_margin_top(20)
        box.set_margin_bottom(20)
        box.set_margin_start(20)
        box.set_margin_end(20)
        self.set_child(box)

        self.live_label = Gtk.Label(label="正在读取实时电池状态...", xalign=0)
        self.live_label.set_wrap(True)
        box.append(self.live_label)

        box.append(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL))

        self.min_spin = self.add_spin_row(box, "低于此电量开始充电 (%):", min_val, 10, 90)
        self.max_spin = self.add_spin_row(box, "高于此电量停止充电 (%):", max_val, 20, 100)
        self.int_spin = self.add_spin_row(box, "后台检查间隔 (分钟):", interval_val, 1, 60)

        mode_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        mode_label = Gtk.Label(label="静音模式 (到达上限后):", xalign=0)
        mode_label.set_hexpand(True)
        self.mode_dropdown = Gtk.DropDown.new_from_strings([label for _, label in LIMIT_MODES])
        selected_idx = 1 if limit_mode == "discharge" else 0
        self.mode_dropdown.set_selected(selected_idx)
        mode_row.append(mode_label)
        mode_row.append(self.mode_dropdown)
        box.append(mode_row)

        hint_label = Gtk.Label(
            label="提示：旁路供电零循环但可能存在电感电流声；静音放电彻底消除电流声，会在设定区间内浅放浅充。",
            xalign=0,
        )
        hint_label.set_wrap(True)
        hint_label.add_css_class("dim-label")
        box.append(hint_label)

        btn_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        btn_box.set_homogeneous(True)
        box.append(btn_box)

        self.save_btn = Gtk.Button(label="保存并应用配置")
        self.save_btn.add_css_class("suggested-action")
        self.save_btn.connect("clicked", self.on_save_clicked)
        btn_box.append(self.save_btn)

        self.run_btn = Gtk.Button(label="立即检查并执行")
        self.run_btn.connect("clicked", self.on_run_clicked)
        btn_box.append(self.run_btn)

        self.status_label = Gtk.Label(label="就绪", xalign=0)
        self.status_label.set_wrap(True)
        box.append(self.status_label)

        self.refresh_live_status()

    def add_spin_row(self, parent, label_text, value, lower, upper):
        row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        label = Gtk.Label(label=label_text, xalign=0)
        label.set_hexpand(True)
        spin = Gtk.SpinButton.new_with_range(lower, upper, 1)
        spin.set_value(value)
        row.append(label)
        row.append(spin)
        parent.append(row)
        return spin

    def load_config(self):
        cfg = {"MIN_PCT": 50, "MAX_PCT": 70, "INTERVAL": 2, "LIMIT_MODE": "idle"}
        bounds = {"MIN_PCT": (10, 90), "MAX_PCT": (20, 100), "INTERVAL": (1, 60)}
        try:
            if os.path.exists(CONF_FILE):
                with open(CONF_FILE, "r", encoding="utf-8") as f:
                    for line in f:
                        if "=" in line:
                            k, v = line.strip().split("=", 1)
                            if k in bounds and v.isdigit():
                                lo, hi = bounds[k]
                                cfg[k] = max(lo, min(hi, int(v)))
                            elif k == "LIMIT_MODE" and v in ("idle", "discharge"):
                                cfg[k] = v
        except OSError:
            pass
        if cfg["MIN_PCT"] >= cfg["MAX_PCT"]:
            cfg["MIN_PCT"], cfg["MAX_PCT"] = 50, 70
        return cfg["MIN_PCT"], cfg["MAX_PCT"], cfg["INTERVAL"], cfg["LIMIT_MODE"]

    def set_busy(self, busy, message=None):
        self.save_btn.set_sensitive(not busy)
        self.run_btn.set_sensitive(not busy)
        self.mode_dropdown.set_sensitive(not busy)
        if message is not None:
            self.status_label.set_text(message)

    def refresh_live_status(self):
        def worker():
            text = "实时状态读取失败"
            try:
                res = subprocess.run([STATUS_BIN], capture_output=True, text=True, timeout=5)
                if res.returncode == 0 and res.stdout.strip():
                    data = json.loads(res.stdout.strip())
                    tooltip_lines = data.get("tooltip", "").splitlines()
                    summary = " | ".join(tooltip_lines[:3]) if tooltip_lines else data.get("text", "")
                    text = f"当前状态：{summary}"
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
            GLib.idle_add(self.live_label.set_text, text)

        threading.Thread(target=worker, daemon=True).start()

    def run_async_cmd(self, cmd, busy_msg, fail_prefix):
        self.set_busy(True, busy_msg)

        def worker():
            try:
                res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
                if res.returncode == 0:
                    msg = res.stdout.strip() or "操作成功"
                else:
                    err = res.stderr.strip() or res.stdout.strip() or f"退出码 {res.returncode}"
                    msg = f"{fail_prefix}{err}"
            except (OSError, subprocess.SubprocessError) as exc:
                msg = f"{fail_prefix}{exc}"

            def finish():
                self.set_busy(False, msg)
                self.refresh_live_status()
                self.notify_tray_refresh()
                return False

            GLib.idle_add(finish)

        threading.Thread(target=worker, daemon=True).start()

    def notify_tray_refresh(self):
        try:
            subprocess.run(
                ["pkill", "-USR1", "-f", os.path.basename(TRAY_BIN)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
        except OSError:
            pass

    def on_save_clicked(self, _button):
        min_v = int(self.min_spin.get_value())
        max_v = int(self.max_spin.get_value())
        int_v = int(self.int_spin.get_value())
        idx = self.mode_dropdown.get_selected()
        mode_v = LIMIT_MODES[idx][0] if 0 <= idx < len(LIMIT_MODES) else "idle"

        if min_v >= max_v:
            self.status_label.set_text("错误：开始充电阈值必须小于停止充电阈值！")
            return

        self.run_async_cmd(
            ["pkexec", APPLY_BIN, str(min_v), str(max_v), str(int_v), mode_v],
            "正在保存并应用配置...",
            "保存失败或已取消授权：",
        )

    def on_run_clicked(self, _button):
        self.run_async_cmd(
            ["pkexec", GUARD_BIN],
            "正在检查电池状态...",
            "执行失败：",
        )


class BatteryGuardApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="com.pixelbook.BatteryGuard")

    def ensure_tray_running(self):
        if os.path.exists(TRAY_BIN):
            try:
                subprocess.Popen(
                    [TRAY_BIN],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
            except OSError:
                pass

    def do_activate(self):
        self.ensure_tray_running()
        win = BatteryGuardWindow(self)
        win.present()


if __name__ == "__main__":
    app = BatteryGuardApp()
    app.run()
