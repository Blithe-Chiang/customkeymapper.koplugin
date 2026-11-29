# 多机型适配指南

这份文档只回答三件事：

1. 你的 Kindle 属于哪一类，需要额外做什么；
2. 插上设备但没反应时，问题在哪一层；
3. 想贡献一个新机型时，需要提供什么。

早期关于 Go 重写、`.so` 历史、内核源码裁剪的长篇调研已移除；需要时查
git 历史。部署步骤见仓库根目录的 `README.md`。

## 1. 支持矩阵

| 机型 / 世代 | 内核 | HID | USB Host | 状态 |
|---|---|---|---|---|
| PW3（2015） | `3.0.35-lab126` | 需要 `hid.ko`/`usbhid.ko` | 固件 `otg_switch` 自动 Host | **已验证** |
| Oasis 1（2016） | `3.0.35-lab126` | 需要模块包 | 需 max77696 OTG 控制；可选 `/proc/usb_otg` | 实验性 |
| Basic 2 / KT3（2016） | `3.10.53-lab126` | 内核内置 | ID 引脚自动 Host，插件不写 role | 高可信，待真机 |
| PW4 / Oasis 2 / Basic 3 / Oasis 3 | `4.1.15-lab126` | 内核内置 | Chipidea debugfs `role` | 高可信，待真机 |
| PW5 / Basic 4 / Scribe / 2025+ | MediaTek | 不能假定有 USB HID Host | USB-C Host 未可靠证实 | 实验性 |

状态含义：

- **已验证**：真机完成冷启动、插拔、按键动作；
- **高可信**：内核源码/板级配置/社区报告支持，但没有本机日志；
- **实验性**：不承诺可用，插件只做只读探测或安全降级。

## 2. 先判断设备

在 Kindle 上执行：

```sh
uname -r
cat /proc/version
ls /sys/module | grep -E 'hid|usbhid|mousedev'
ls /proc/bus/input/devices
cat /proc/usb_otg 2>/dev/null
ls /sys/kernel/debug/ci_hdrc.*/role 2>/dev/null
```

判读：

- `/sys/module/hid` 和 `/sys/module/usbhid` 存在 → HID 已内置，不需要 `.ko`；
- 内核线程 `otg_switch` 存在 → 3.0.35 会自动切 Host；
- `/proc/usb_otg` 存在 → 已加载社区 `otg_control.ko`，菜单会出现 Host 开关；
- `ci_hdrc.*/role` 存在 → 4.1 可用 Chipidea 切换 Host；
- `/proc/bus/input/devices` 里出现外部设备 → 插件可以直接映射。

## 3. 按世代部署

### 3.0.35（PW3 已验证）

- 内核没有内置 HID，必须用匹配 `uname -r` 的模块包；
- 仓库已带 `lib/modules/3.0.35-lab126/`（`hid.ko`、`usbhid.ko`、
  `mousedev.ko`），插件启动时自动 `insmod` 缺失项；
- PW3 由固件线程 `otg_switch` 自动切 Host，不需要写任何 sysfs；
- 若设备没有 `otg_switch`（如 Oasis 1），只有已加载 `/proc/usb_otg`
  辅助模块时，菜单才会显示“USB Host 模式（实验性）”。

检查点：

```sh
lsmod | grep -E 'hid|usbhid|mousedev'
dmesg | grep -iE 'usb 1-1|generic-usb|input:'
```

### 3.10.53

- HID 内置，不需要模块包；
- OTG 由 ID 引脚自动切换，插件不写 role；
- 插上 OTG 后应直接出现新的 `/dev/input/eventN`；
- 没有节点时优先查线材、转接头和 `dmesg`，不要改 role。

### 4.1.15

- HID 内置，不需要模块包；
- 只有检测到 `ci_hdrc.*/role` 时，菜单才显示“USB Host 模式（实验性）”；
- 该开关默认关闭；开启会写 debugfs role，可能中断当前 USB 数据连接，
  所以要先拔掉连电脑的线；
- 开启后重新插一次 OTG，再看是否出现 `eventN`；
- 退出 KOReader 或休眠时，插件会尝试恢复原 role。

### MediaTek / USB-C

- 插件只做只读探测，不自动写 role；
- “有 USB-C”不等于“有 USB Host”，目前不能承诺；
- 欢迎提供 `uname -r`、`dmesg` 和 `/proc/bus/input/devices` 日志。

## 4. 添加新机型

### 4.1 先确认 HID 是否内置

```sh
ls /sys/module/hid /sys/module/usbhid
```

两个都存在就不需要模块包，直接测试 OTG 和按键；不存在才需要 `.ko`。

### 4.2 需要模块包时

1. 记录 `uname -r`、`cat /proc/version`、`vermagic`；
2. 从目标固件或可信项目取得 `hid.ko`、`usbhid.ko`（`mousedev.ko` 可选）；
3. 新建 `lib/modules/<uname -r>/`，放入模块和 `manifest.lua`；
4. 生成校验和：

```sh
(cd lib/modules/<uname -r> && shasum -a 256 *.ko > SHA256SUMS)
./scripts/check-artifacts.sh
```

`manifest.lua` 至少包含：

```lua
return {
    kernel = "<uname -r>",
    vermagic = "<modinfo 里的完整 vermagic>",
    models = { "机型名" },
    required = { "hid.ko", "usbhid.ko" },
    optional = { "mousedev.ko" },
    hid_builtin = false,
    provenance = "来源 URL + 许可证",
}
```

不要复制其他内核的模块：`vermagic` 不匹配时内核会拒绝加载。

### 4.3 真机验收

一个 profile 只有跑完下面几项才能标“已验证”：

1. 冷启动前插好设备，打开书能直接翻页；
2. 运行中拔出再插回，约 1～2 秒恢复；
3. 连续拔插 5 次，无旧 fd 误触发；
4. 休眠/唤醒后仍能恢复；
5. 退出 KOReader 后触摸屏、电源键不受影响。

## 5. 故障排查

| 现象 | 先检查 | 处理 |
|---|---|---|
| 设备菜单里没有外接设备 | `cat /proc/bus/input/devices` | 没有 `eventN` 就是 USB 层问题，继续看下一行 |
| 有 USB 设备但没有输入节点 | `dmesg \| grep -i usb` | `-71/-110` 或描述符截断：拔掉整个 OTG 3 秒再插 |
| 有 `eventN`，按键无动作 | 菜单 → USB 诊断 | 确认 `candidate`/`already-open`，再试“USB 复位” |
| 复位后仍无动作 | `dmesg` 是否有 `usb 1-1: reset` | 没有就手动“USB 复位”；仍失败则整根 OTG 断电重插 |
| 插拔后偶尔失效 | `crash.log` 是否有 `[CKM] USB device reset` | v2.2.4 会自动复位；没有触发就用菜单手动复位 |
| 按键触发了错误动作 | 键码是否与其他设备冲突 | 映射是全局键码，不按物理设备隔离 |

说明：

- `USBDEVFS_RESET` 只复位当前选中的 USB 设备，不重新枚举、不销毁
  `eventN`，通常 1 秒内恢复；
- 描述符截断（`expected 59, got 9`）属于另一种故障，必须断 VBUS；
- KOReader 运行时外部 `evtest`/`cat /dev/input/eventN` 可能读到 0 字节，
  不能据此判断插件没收到按键。

## 6. 提交问题时附上

```sh
uname -r
cat /proc/version
ls /sys/module | grep -E 'hid|usbhid|mousedev'
cat /proc/bus/input/devices
dmesg | grep -iE 'usb 1-1|generic-usb|input:' | tail -50
grep -E '\[CKM\]' /mnt/us/koreader/crash.log | tail -50
```

再加一张“USB 诊断”页截图，基本就能定位到层。

## 7. 安全边界

- 不要写 `/sys/bus/usb/devices/*/authorized`：实测会导致内核死锁；
- 不要加载 `vermagic` 不匹配的 `.ko`；
- 不要在未验证机型上默认写 OTG role；
- 插件只复位用户选中的设备，不会碰 Hub 或其他 USB 设备。
