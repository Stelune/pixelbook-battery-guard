# Pixelbook Battery Guard

专为运行 Linux（Arch Linux / Wayland / Niri / KDE）的 **Google Pixelbook (2017)** 设计的轻量级底层电池充电控制工具。优先通过 Linux 内核原生 `cros-charge-control`（`BAT0/charge_behaviour`）接口（旧内核自动回退到 `ectool`）实现无感、静音的区间限充与旁路供电保护。

## 核心功能

* **真实物理电量读取**：直接基于 `charge_now / charge_full` 计算真实百分比，绕过桌面电源管理在高电量插电时误报 100% 的问题。
* **内核原生闭环静音控制**：优先读写 `/sys/class/power_supply/BAT0/charge_behaviour`（`inhibit-charge` / `auto`），与内核状态完全同步；仅在状态真正需要切换（或休眠唤醒 `--force`）时下发一次指令，消除定时盲发命令引起的电感啸叫。
* **安全持久化迟滞状态机**：状态保存在 `/var/lib/battery-guard/state`，跨越阈值即持久化，避免拔插电源或重启导致区间内误充；配置文件采用纯字段解析且严格校验整数范围。
* **规范的 Systemd 管理**：结合 `systemd` 定时器（默认每 2 分钟巡检）与 `system-sleep` 休眠唤醒钩子，并通过 `/etc/systemd/system/battery-guard.timer.d/override.conf` drop-in 动态调整检查间隔，不污染包管理文件。
* **GTK4 图形界面**：实时显示当前电量、充电模式与电流，异步调用 `pkexec` 不卡顿，支持随时调整充电下限、断电上限、巡检间隔与手动触发检查。
* **系统托盘后台图标**：内置 `AyatanaAppIndicator3`（StatusNotifierItem）托盘程序，开机自动驻留 KDE Plasma / Waybar / GNOME 状态栏，实时显示真实电量与供电模式，点击即可打开设置或立即检查。
* **Waybar 原生集成**：基于 sysfs 的 JSON 状态输出脚本，**无需 `pkexec` root 权限**即可实时显示真实电量、充放电模式与电流。

## 依赖项

```bash
sudo pacman -S --needed python-gobject gtk4 gtk3 libayatana-appindicator polkit libnotify
```

## 安装方法

### 方式一：Arch Linux 原生打包安装（推荐）
```bash
makepkg -si
```
卸载：`sudo pacman -Rns pixelbook-battery-guard`

### 方式二：跨发行版通用脚本安装
```bash
sudo ./install.sh
```
卸载：`sudo ./uninstall.sh`

## Waybar 配置说明

在 `~/.config/waybar/config.jsonc` 中添加：
```jsonc
"custom/pixelbook-battery": {
    "exec": "/usr/bin/battery-guard-status.sh",
    "return-type": "json",
    "interval": 15,
    "on-click": "/usr/bin/battery-guard-gui.py",
    "on-click-right": "OUT=$(pkexec /usr/bin/battery-guard.sh 2>&1); notify-send -i battery -t 3000 'Pixelbook 电池管家' \"$OUT\"; pkill -RTMIN+8 waybar",
    "signal": 8
}
```

在 `~/.config/waybar/style.css` 中添加：
```css
#custom-pixelbook-battery.charging { color: #a6e3a1; }
#custom-pixelbook-battery.idle { color: #89b4fa; }
#custom-pixelbook-battery.discharging { color: #cdd6f4; }
#custom-pixelbook-battery.critical { color: #f38ba8; }
```

## License

MIT
