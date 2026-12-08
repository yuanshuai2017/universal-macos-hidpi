# Universal macOS One-Key HiDPI (`universal-hidpi.sh`)

通用 macOS / 黑苹果一键原生 Retina HiDPI 配置脚本，解锁「系统设置 → 显示器」中的**原生苹果缩放方块**（较大字体 … 默认 … 更多空间），而不仅仅是一长串文字分辨率列表。

A universal one-key macOS / Hackintosh HiDPI configurator that unlocks the native Apple Retina visual scale tiles (**Larger Text … Default … More Space**) in System Settings > Displays across laptops and multi-monitor desktops.

---

## 适用显卡与环境 / Supported Setups

- **WhateverGreen**：Intel 核显（UHD / Iris，`AppleIntelFramebuffer`）与 AMD 独显（Radeon，`ATY` / `AMDFramebuffer`）
- **IntelXeFB**：Intel Arc BMG / Lunar Lake（Arc 130V / 140V 等）
- **白苹果 Intel Mac** 及通用 `IOFramebuffer` / `AppleDisplay` / `AppleBacklightDisplay`
- **笔记本与台式机多屏**：支持无内屏台式机、单屏、多屏（含同型号双屏），可单独或批量选择指定屏幕开启/关闭

---

## 核心特性 / Features

- **原生苹果 Retina 缩放方块（Chiclet UI）**：严格对齐 macOS `MonitorPanel` (`MPDisplay::bucketizeDisplayModes`) 的分桶规则，支持 **1080p (13"–32")、2K (2560×1440)、4K (3840×2160)、5K、16:10、21:9 带鱼屏、3:2** 等屏幕直接显示原生缩放图标（例如 1080p 自动采用 `1920×1080 / 1706×960 / 1440×810 / 1152×648` 4 档 2× 分桶，避开 3 档陷阱）。
- **单屏 / 多屏精准控制**：支持 `all`、单屏编号（如 `0`）、多屏编号（如 `0,2`），以及 `internal` / `external`，台式机多屏可只改其中一块或几块。
- **自动修复 HDMI-TV / YCbCr 模糊问题**：自动识别带 CTA-861 TV 标记的 EDID 并修补为纯 RGB 4:4:4（同时保留原有高刷 DTD，如 75Hz / 120Hz）；如果显示器依赖 HDMI 音频，可加 `--no-edid-patch` 跳过 EDID 修改。
- **安全备份与一键还原**：覆盖已有第三方 Display Override 前自动备份至 `/Library/Application Support/universal-hidpi/backups/`；`--off` 可精准移除单屏或一键全部还原。

---

## 快速开始 / Quick Start

### 1. 下载并打开交互式菜单（推荐）

```bash
curl -fsSL https://raw.githubusercontent.com/yuanshuai2017/universal-macos-hidpi/main/universal-hidpi.sh -o universal-hidpi.sh
sudo bash universal-hidpi.sh --menu
```

菜单会先列出当前已连接的全部显示器及编号 `[0]`、`[1]`、`[2]`…，然后可按编号操作：
- `(1)` 一键开启全部屏幕的原生 Retina HiDPI（自动修复 HDMI-TV EDID）
- `(2)` 开启指定的一个或多个屏幕（如输入 `0` 或 `0,2`，并可选择是否保留原 EDID）
- `(3)` 一键开启全部屏幕 HiDPI，但保留原始 EDID（需保留显示器 HDMI 音频时选此项）
- `(4)` 自定义指定屏幕的 HiDPI 逻辑分辨率
- `(5)` 仅关闭指定的一个或多个屏幕的 HiDPI Override
- `(6)` 关闭并清理全部 HiDPI Override（还原默认）

> 修改完成后请**重启 macOS**，再到「系统设置 → 显示器」里选择你喜欢的缩放档位。

---

### 2. 命令行用法 / CLI Usage

```bash
# 查看当前检测到的屏幕和 HiDPI 状态（只读，无需 sudo）
bash universal-hidpi.sh

# 机器可读的 key=value 状态输出
bash universal-hidpi.sh --status

# 一键开启全部已连接屏幕（--force 会备份并覆盖旧的第三方 Override）
sudo bash universal-hidpi.sh --on --force

# 台式机多屏：只开启第 0 块屏，或同时开启第 0、2 块屏
sudo bash universal-hidpi.sh --on --head 0 --force
sudo bash universal-hidpi.sh --on --head 0,2 --force

# 笔记本：仅开启外接屏 / 仅开启内屏
sudo bash universal-hidpi.sh --on --external --force
sudo bash universal-hidpi.sh --on --internal --force

# 需要保留显示器 HDMI 音频时（不改写 EDID）
sudo bash universal-hidpi.sh --on --no-edid-patch --force

# 老款低 DVMT Intel 核显限制最大 2x 渲染缓冲尺寸
sudo bash universal-hidpi.sh --on --max-backing 3200x1800 --force

# 自定义逻辑分辨率
sudo bash universal-hidpi.sh --on --head 0 --custom "1920x1080,1706x960,1440x810,1152x648" --force

# 仅关闭指定屏幕 / 全部还原默认
sudo bash universal-hidpi.sh --off --head 2
sudo bash universal-hidpi.sh --off
```

---

## 注意事项 / Notes

- 脚本仅写入 `/Library/Displays/Contents/Resources/Overrides/` 与 `/Library/Preferences/com.apple.windowserver.plist`，**不修改 `/System` 系统分区**，支持现代 macOS（Sonoma / Sequoia / Tahoe 等）。
- 需要系统已安装可用的 `python3`（如未安装，先执行 `xcode-select --install` 或通过 Homebrew 安装 Python 3）。
- 同一型号的两台显示器具有相同的 `DisplayVendorID:DisplayProductID`，在 macOS 中共享同一份 Override 配置文件，脚本会自动识别并提示。

## License

MIT
