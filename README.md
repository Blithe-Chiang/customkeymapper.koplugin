# CustomKeyMapper (KOReader plugin)

把外接 USB / 蓝牙 HID 设备的按键绑定到 KOReader 动作。典型用途是给没有蓝牙的
Kindle 接 USB OTG 翻页器、键盘、遥控器或手柄，实现无线/远程翻页。

插件现在是**纯 Lua**，不再携带 `ckm_input.so`，也不再依赖 Zig 交叉编译链。
内核 `.ko` 仍然必须匹配设备内核；通用 release 通过“多个精确 kernel profile
目录”解决，而不是把不同内核的模块强行合并。

多机型证据、OTG 差异和分阶段路线见
[`docs/multi-device-usb-support.md`](docs/multi-device-usb-support.md)。

## 当前兼容状态

| 设备/内核 | HID | USB Host / OTG | 状态 |
|---|---|---|---|
| PW3，`3.0.35-lab126` | 插件加载 `hid.ko`/`usbhid.ko` | 固件内建 `otg_switch` 自动 Host | **已验证**；USB 插拔和按键动作均实测 |
| PW4 / Oasis 2 / Basic 3 / Oasis 3，`4.1.15` | 内核内置（高可信） | 可选 Chipidea debugfs Host 切换 | **高可信，待真机** |
| Basic 2 / KT3，`3.10.53` | 内核内置（高可信） | 源码显示 ID pin 自动 Host，插件不写 role | **高可信，待真机** |
| Oasis 1，`3.0.35` | 可使用 3.0.35 模块包 | 无内建 `otg_switch` 时可接 `/proc/usb_otg` 辅助模块 | **实验性** |
| PW5 及以后 MediaTek / USB-C | 内核内置 | USB-C Host 未可靠证实 | **实验性，不自动写 role** |

“高可信”不等于已实测。插件会对未验证机型安全降级：只扫描已经存在的
`/dev/input/eventN`，不会把不匹配的 `.ko` 硬塞进内核，也不会默认写未知 OTG
控制文件。

## 功能

- **设备选择**：列出 `/proc/bus/input/devices` 中的输入设备，标出 USB /
  蓝牙、EV_KEY 能力和候选状态。
- **按键捕获**：打开菜单后按一次外接设备按键，自动记录键码并选择动作。
- **常用键名直选**：翻页、方向、媒体和手柄按键排在最前；未知键仍可用
  捕获得到的数字键码绑定。
- **Dispatcher 动作**：翻页、刷新、灯光、阅读器/文件管理器动作等，均通过
  KOReader Dispatcher 执行，不改 KOReader 源码。
- **持久化**：配置保存在 KOReader 设置的 `custom_key_mapper` 中。
- **热插拔**：监听 `EvdevInputInsert/Remove`；另用低频 `/proc` 扫描兜底。
- **可选 USB Host 模式**：4.1 检测到 Chipidea role 文件，或 3.0 已加载
  `/proc/usb_otg` 辅助模块时，菜单提供显式开关；默认关闭，退出/休眠恢复。
- **省电策略**：启动/插入/唤醒后 30 秒快速扫描，之后有设备 10 秒、空闲
  30 秒；休眠时停止全部轮询。
- **诊断页**：显示内核、profile、模块状态、OTG 状态、输入设备、
  插件实际打开的节点和最近错误。
- **手动重扫**：设置菜单里可以直接重新探测模块和设备，不必重启 KOReader。

## 工作原理

```text
USB / BT HID
    -> usbhid -> HID core -> evdev
    -> /dev/input/eventN
    -> KOReader Input -> eventAdjustHook
    -> CustomKeyMapper -> Dispatcher action
```

插件负责四件事：

1. 用 `uname -r`（实际读 `/proc/sys/kernel/osrelease`）识别精确内核。
2. 只有存在同名 `lib/modules/<kernel>/` 模块包时才加载缺失的 HID 模块。
3. 扫描“外部、EV_KEY、非触摸/非裸鼠标”的设备并打开未被 KOReader 打开的节点。
4. 只用事件和低频轮询维护热插拔，休眠时停止调度。

OTG 是独立的可选步骤。PW3 由固件内核线程 `otg_switch` 在检测到 OTG 后
自动切 Host；3.10 预计由 ID pin 自动切换。只有 4.1 的 Chipidea role 文件
或 3.0 的 `/proc/usb_otg` 可用时，菜单才显示 **USB Host 模式（实验性）**，
且必须由用户显式开启。如果 USB 线还连着电脑，切换会中断数据连接，
因此插件不会默认写 role。

### 模块包规则

```text
lib/modules/
└── 3.0.35-lab126/
    ├── manifest.lua
    ├── SHA256SUMS
    ├── hid.ko
    ├── usbhid.ko
    └── mousedev.ko
```

- `hid.ko`、`usbhid.ko` 必需；`mousedev.ko` 可选。
- 目录名必须等于目标的 `uname -r`。
- 内核已内置 HID 时不加载任何 `.ko`。
- 加载失败后 60 秒内不重复 `insmod`，诊断页会显示失败原因和输出。
- 退出时**不** `rmmod`，避免拔掉其他仍在使用的内核功能。

3.0.35 模块的来源、vermagic 和添加新 profile 的步骤见
[`lib/modules/README.md`](lib/modules/README.md)。

## 仓库结构

```text
customkeymapper.koplugin/
├── main.lua                 # 插件入口、配置、输入 hook
├── _meta.lua
├── keymap.lua               # 首次运行的默认映射
├── keynames.lua
├── koreader_actions.lua
├── lib/
│   ├── ckm_system.lua       # 安全读文件/执行命令/内核信息
│   ├── ckm_profile.lua      # 精确内核 profile 检测
│   ├── ckm_modules.lua      # 纯 Lua insmod + 状态/退避
│   ├── ckm_otg.lua          # Chipidea role / proc usb_otg（默认关闭）
│   ├── ckm_helpers.lua      # /proc 输入设备解析与候选判断
│   ├── ckm_hotplug.lua      # 打开设备、热插拔、休眠/唤醒
│   ├── ckm_diagnostics.lua  # 诊断报告
│   ├── ckm_ui.lua           # 设置面板
│   ├── customkeymapper_i18n.lua
│   └── modules/             # 按内核 release 分目录的模块包
├── docs/
├── locale/
├── tests/
└── scripts/
    ├── check-artifacts.sh
    └── package-release.sh
```

## 安装

```sh
cp -r customkeymapper.koplugin /mnt/us/koreader/plugins/
```

或解压 release：

```sh
tar -xzf customkeymapper-v2.2.2.tar.gz -C /mnt/us/koreader/plugins/
```

重启 KOReader 后打开 **⚙ 设置 → Custom key mapper**。建议先点
**USB 诊断** 确认：

- `HID ready` 是否为 `yes`；
- 目标设备是否被标为 `candidate`；
- 目标节点是否显示 `already-open` 或 `plugin-owned`；
- 未验证机型是否有可用的 OTG role 文件。

## 热插拔与省电

| 场景 | 行为 |
|---|---|
| 启动 | 0.9s / 1.5s 两次扫描，30 秒快速窗口 |
| 插入事件 | 0.75s / 1.25s 扫描，重置快速窗口 |
| 拔出事件 | 0.25s 扫描，确认节点消失后只关闭插件自己打开的 fd |
| 稳定有设备 | 10 秒兜底扫描 |
| 稳定无设备 | 30 秒兜底扫描 |
| `onSuspend` | 增加 generation，取消定时器，停止轮询 |
| `onResume` | 0.85s / 1.35s 重新扫描并开启 30 秒快速窗口 |
| `onExit` | 停止轮询，只关闭 `plugin-owned` 节点 |

`Input.opened_devices` 里已有、但不是插件打开的节点不会被关闭；这避免退出时
误伤触摸屏、电源键或 `externalkeyboard` 已经打开的键盘。

KOReader 的 FFI `Input:close(path)` 不会清空 Lua 侧的 `opened_devices`。
插件在拔除事件后的扫描中会主动清理已消失路径，否则 `externalkeyboard`
下一次 `fdopen()` 会被旧缓存挡住，表现为“USB 已重新枚举但按键失效”。

## 诊断与日志

设置菜单里的 **USB 诊断** 会显示：

- 设备型号、内核 release、profile 和置信度；
- `hid` / `usbhid` / `mousedev` 是 loaded、built-in 还是 missing；
- 模块包路径、加载尝试次数、最近 `insmod` 输出；
- 内建 `otg_switch`、Chipidea role 或 `/proc/usb_otg` 状态；
- `/dev/input` 设备、EV_KEY、候选/已打开状态；
- 当前轮询状态、扫描次数、插件打开的设备和最近错误。

报告也会在存在错误时写入 KOReader `crash.log`，方便非 PW3 用户反馈。

## 发布

```sh
./scripts/check-artifacts.sh
./scripts/package-release.sh
```

产物：

```text
dist/release/customkeymapper-v2.2.2.tar.gz
dist/release/customkeymapper-v2.2.2.tar.gz.sha256
```

通用包：

- 文件名不带 target；
- 不含 `.so`、`src/`、`scripts/`、`librime_koreader/` 或 VCS 元数据；
- 携带所有 `lib/modules/<kernel>/` profile；
- 带 `MANIFEST.sha256`；
- `CKM_VERSION=...` 可覆盖版本号。

`check-artifacts.sh` 会校验所有 Lua 语法、每个模块包的 `SHA256SUMS`、运行
纯 Lua 回归测试，并拒绝 `lib/*.so` 回流。

## 已知限制

- **映射是全局键码，不是按物理设备隔离**。KOReader 的 adjust hook 只提供
  `input_event`，没有源设备路径/fd。同一键码来自不同设备时会触发同一动作。
- **USB Host 本身耗电**。软件可以减少轮询，但不能消除 OTG/VBUS 供电功耗。
- **不是所有 Kindle 都能稳定给外设供电**。需要 OTG 线/供电 HUB 的机型仍受
  硬件限制。
- **`.ko` 必须精确匹配内核**。同一机型的不同固件可能仍是同一个
  `uname -r`，但 build 日期/编号会变化；不要拿别的 kernel release 的模块硬塞。
- **未验证机型不自动切 OTG role**。4.1 和 3.0 辅助路径都必须显式开启。
- **Host 模式是实验性的**：3.10 不写 role；4.1 写 Chipidea role 可能让当前
  USB 数据连接断开，需先拔掉电脑数据线。
- `MediaTek` / USB-C 机型目前只做只读探测，不能承诺 USB Host。

## 真机回归清单

PW3 基线：

1. 插好翻页器再启动 KOReader，能直接翻页。**已通过。**
2. 启动后拔出再插回，无需重启即恢复。**已通过一次。**
3. 连续拔插 5 次；确认没有旧 fd 误触发。
4. 休眠/唤醒后拔插，仍能恢复。
5. 退出 KOReader 后，触摸屏和电源键不受影响。
6. 非 PW3 机型提供诊断页截图和 `crash.log`，再决定是否把 profile 标为
   “已验证”。
