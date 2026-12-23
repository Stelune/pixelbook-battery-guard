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

WORK_MODES = [
    ("guard", "🛡 保护模式", "按上下限自动切换，支持旁路供电或静音放电"),
    ("bypass", "🔌 旁路供电", "无视当前电量，强制旁路供电不充电 (inhibit-charge)"),
    ("charge", "⚡ 充电模式", "无视当前电量，恢复正常充电至满电 (auto)"),
    ("battery", "🔋 电池供电", "无视当前电量，强制由电池供电 (force-discharge)"),
]

LIMIT_MODES = [
    ("idle", "旁路供电 (idle)"),
    ("discharge", "静音放电 (force-discharge)"),
]


class BatteryGuardWindow(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="Pixelbook 电池管家")
        self.set_default_size(460, 460)

        self._updating_ui = False
        self._busy = False
        cfg = self.load_config()
        self.current_work_mode = cfg["WORK_MODE"]

        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
        box.set_margin_top(18)
        box.set_margin_bottom(18)
        box.set_margin_start(18)
        box.set_margin_end(18)
        self.set_child(box)

        self.live_label = Gtk.Label(label="正在读取实时电池状态...", xalign=0)
        self.live_label.set_wrap(True)
        box.append(self.live_label)

        box.append(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL))

        mode_title = Gtk.Label(label="运行模式（点击立即切换）", xalign=0)
        mode_title.add_css_class("heading")
        box.append(mode_title)

        grid = Gtk.Grid(column_spacing=10, row_spacing=10)
        grid.set_column_homogeneous(True)
        box.append(grid)

        self.mode_buttons = {}
        first_btn = None
        for idx, (mode_key, label, tooltip) in enumerate(WORK_MODES):
            btn = Gtk.ToggleButton(label=label)
            btn.set_tooltip_text(tooltip)
            if first_btn is None:
                first_btn = btn
            else:
                btn.set_group(first_btn)
            btn.set_active(mode_key == self.current_work_mode)
            btn.connect("toggled", self.on_work_mode_toggled, mode_key)
            grid.attach(btn, idx % 2, idx // 2, 1, 1)
            self.mode_buttons[mode_key] = btn

        self.mode_desc_label = Gtk.Label(xalign=0)
        self.mode_desc_label.set_wrap(True)
        self.mode_desc_label.add_css_class("dim-label")
        box.append(self.mode_desc_label)

        box.append(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL))

        self.guard_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        box.append(self.guard_box)

        guard_title = Gtk.Label(label="保护模式参数", xalign=0)
        guard_title.add_css_class("heading")
        self.guard_box.append(guard_title)

        self.min_spin = self.add_spin_row(
            self.guard_box, "低于此电量开始充电 (%):", cfg["MIN_PCT"], 10, 90
        )
        self.max_spin = self.add_spin_row(
            self.guard_box, "高于此电量停止充电 (%):", cfg["MAX_PCT"], 20, 100
        )
        self.int_spin = self.add_spin_row(
            self.guard_box, "后台检查间隔 (分钟):", cfg["INTERVAL"], 1, 60
        )

        limit_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=10)
        limit_label = Gtk.Label(label="到达上限方式:", xalign=0)
        limit_label.set_hexpand(True)
        self.limit_dropdown = Gtk.DropDown.new_from_strings([label for _, label in LIMIT_MODES])
        self.limit_dropdown.set_selected(1 if cfg["LIMIT_MODE"] == "discharge" else 0)
        limit_row.append(limit_label)
        limit_row.append(self.limit_dropdown)
        self.guard_box.append(limit_row)

        hint_label = Gtk.Label(
            label="提示：旁路供电零循环但可能存在电感电流声；静音放电彻底消除电流声，会在区间内浅放浅充。",
            xalign=0,
        )
        hint_label.set_wrap(True)
        hint_label.add_css_class("dim-label")
        self.guard_box.append(hint_label)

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

        self.update_mode_ui(self.current_work_mode)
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
        cfg = {
            "MIN_PCT": 50,
            "MAX_PCT": 70,
            "INTERVAL": 2,
            "WORK_MODE": "guard",
            "LIMIT_MODE": "idle",
        }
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
                            elif k == "WORK_MODE" and v in ("guard", "bypass", "charge", "battery"):
                                cfg[k] = v
                            elif k == "LIMIT_MODE" and v in ("idle", "discharge"):
                                cfg[k] = v
        except OSError:
            pass
        if cfg["MIN_PCT"] >= cfg["MAX_PCT"]:
            cfg["MIN_PCT"], cfg["MAX_PCT"] = 50, 70
        return cfg

    def update_mode_ui(self, work_mode):
        self._updating_ui = True
        try:
            self.current_work_mode = work_mode
            if work_mode in self.mode_buttons:
                self.mode_buttons[work_mode].set_active(True)
            for key, _label, desc in WORK_MODES:
                if key == work_mode:
                    self.mode_desc_label.set_text(f"当前策略说明：{desc}")
                    break
            self.guard_box.set_sensitive(work_mode == "guard" and not self._busy)
        finally:
            self._updating_ui = False

    def set_busy(self, busy, message=None):
        self._busy = busy
        for btn in self.mode_buttons.values():
            btn.set_sensitive(not busy)
        self.guard_box.set_sensitive((not busy) and self.current_work_mode == "guard")
        self.save_btn.set_sensitive(not busy)
        self.run_btn.set_sensitive(not busy)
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
                    summary = " | ".join(tooltip_lines[:4]) if tooltip_lines else data.get("text", "")
                    text = f"当前状态：{summary}"
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
            GLib.idle_add(self.live_label.set_text, text)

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

    def apply_settings(self, work_mode, busy_msg):
        min_v = int(self.min_spin.get_value())
        max_v = int(self.max_spin.get_value())
        int_v = int(self.int_spin.get_value())
        idx = self.limit_dropdown.get_selected()
        limit_v = LIMIT_MODES[idx][0] if 0 <= idx < len(LIMIT_MODES) else "idle"

        if min_v >= max_v:
            self.status_label.set_text("错误：开始充电阈值必须小于停止充电阈值！")
            self.update_mode_ui(self.current_work_mode)
            return

        prev_mode = self.current_work_mode
        self.set_busy(True, busy_msg)

        def worker():
            ok = False
            try:
                res = subprocess.run(
                    ["pkexec", APPLY_BIN, str(min_v), str(max_v), str(int_v), limit_v, work_mode],
                    capture_output=True,
                    text=True,
                    timeout=30,
                )
                if res.returncode == 0:
                    ok = True
                    msg = res.stdout.strip() or "操作成功"
                else:
                    err = res.stderr.strip() or res.stdout.strip() or f"退出码 {res.returncode}"
                    msg = f"保存失败或已取消授权：{err}"
            except (OSError, subprocess.SubprocessError) as exc:
                msg = f"保存失败：{exc}"

            def finish():
                self.current_work_mode = work_mode if ok else prev_mode
                self.set_busy(False, msg)
                self.update_mode_ui(self.current_work_mode)
                self.refresh_live_status()
                self.notify_tray_refresh()
                return False

            GLib.idle_add(finish)

        threading.Thread(target=worker, daemon=True).start()

    def on_work_mode_toggled(self, button, mode_key):
        if self._updating_ui or self._busy or not button.get_active():
            return
        if mode_key == self.current_work_mode:
            return
        self.apply_settings(mode_key, f"正在切换模式...")

    def on_save_clicked(self, _button):
        self.apply_settings(self.current_work_mode, "正在保存并应用配置...")

    def on_run_clicked(self, _button):
        self.set_busy(True, "正在检查电池状态...")

        def worker():
            try:
                res = subprocess.run(
                    ["pkexec", GUARD_BIN], capture_output=True, text=True, timeout=30
                )
                if res.returncode == 0:
                    msg = res.stdout.strip() or "检查完成"
                else:
                    err = res.stderr.strip() or res.stdout.strip() or f"退出码 {res.returncode}"
                    msg = f"执行失败：{err}"
            except (OSError, subprocess.SubprocessError) as exc:
                msg = f"执行失败：{exc}"

            def finish():
                self.set_busy(False, msg)
                self.refresh_live_status()
                self.notify_tray_refresh()
                return False

            GLib.idle_add(finish)

        threading.Thread(target=worker, daemon=True).start()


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
