# Pixelbook Battery Guard

专为运行 Linux（Arch Linux / Fedora Workstation / KDE / GNOME / Wayland / Niri）的 **Google Pixelbook (2017)** 设计的轻量级底层电池充电控制工具。优先通过 Linux 内核原生 `cros-charge-control`（`BAT0/charge_behaviour`）接口（旧内核自动回退到 `ectool`）实现无感、静音的区间限充与旁路供电保护。

## 核心功能

* **真实物理电量读取**：直接基于 `charge_now / charge_full` 计算真实百分比，绕过桌面电源管理在高电量插电时误报 100% 的问题。
* **内核原生闭环静音控制**：优先读写 `/sys/class/power_supply/BAT0/charge_behaviour`（`inhibit-charge` / `auto`），并结合实时电流自动识别 Chrome EC 拔插电源后的状态复位；仅在状态真正需要切换（或休眠唤醒 `--force`）时下发一次指令，消除定时盲发命令引起的电感啸叫。
* **插电瞬时触发 + 双重守护**：新增 `udev` 电源接入规则，拔插 USB-C 电源瞬间自动重新应用限充策略，配合 `systemd` 定时巡检与 `system-sleep` 唤醒钩子消除所有盲区。
* **安全持久化迟滞状态机**：状态保存在 `/var/lib/battery-guard/state`，跨越阈值即持久化，避免拔插电源或重启导致区间内误充；配置文件采用纯字段解析且严格校验整数范围，兼容 Fedora SELinux。
* **规范的 Systemd 管理**：通过 `/etc/systemd/system/battery-guard.timer.d/override.conf` drop-in 动态调整检查间隔，不污染包管理文件。
* **GTK4 图形界面**：实时显示当前电量、状态与电流，支持一键切换 4 种运行模式：
  * **🛡 保护模式 (`guard`)**：按设定的电量上下限自动守护，并可选择到达上限后采用 **旁路供电 (`idle`)** 或 **静音放电 (`force-discharge`)**。
  * **🔌 旁路供电 (`bypass`)**：无视电量，强制锁定旁路供电不充电。
  * **⚡ 充电模式 (`charge`)**：无视电量，正常充电至满电。
  * **🔋 电池供电 (`battery`)**：无视电量，强制由电池供电。
* **系统托盘后台图标**：内置 `AyatanaAppIndicator3` / `AppIndicator3` 托盘程序，开机自动驻留 KDE Plasma / GNOME / Waybar 状态栏，支持直接在托盘右键菜单一键切换 4 种模式及保护上限方式。
* **Waybar 原生集成**：基于 sysfs 的 JSON 状态输出脚本，**无需 `pkexec` root 权限**即可实时显示真实电量、充放电模式与电流。

## 安装方法

### 方式一：Arch Linux（推荐，原生打包安装）
```bash
sudo pacman -S --needed python-gobject gtk4 gtk3 libayatana-appindicator polkit libnotify
makepkg -si
```
卸载：`sudo pacman -Rns pixelbook-battery-guard`

### 方式二：Fedora Workstation / 通用 Linux 发行版
Fedora 内核已原生内置 `cros-charge-control` 驱动，**无需额外编译 `ectool`**，`install.sh` 会自动处理 SELinux 上下文与 `udev` 规则：
```bash
# 1. 安装依赖（若使用 GNOME 桌面显示托盘图标，建议同时安装 AppIndicator 扩展）
sudo dnf install -y python3-gobject gtk4 gtk3 libayatana-appindicator-gtk3 libnotify

# 2. 安装并立即启用后台服务与托盘自启
sudo ./install.sh

# 3. 立即在当前桌面启动托盘图标（下次登录会自动启动）
nohup /usr/local/bin/battery-guard-tray.py >/dev/null 2>&1 &
```
> **Fedora GNOME 托盘提示**：默认 GNOME 不显示系统托盘图标，如需在右上角显示图标，可安装并启用扩展：
> ```bash
> sudo dnf install -y gnome-shell-extension-appindicator
> gnome-extensions enable appindicatorsupport@rgcjonas.gmail.com
> ```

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
#custom-pixelbook-battery.discharge { color: #f9e2af; }
#custom-pixelbook-battery.discharging { color: #cdd6f4; }
#custom-pixelbook-battery.critical { color: #f38ba8; }
```

## License

MIT
