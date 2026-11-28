# CustomKeyMapper 多机型 USB HID 支持调研

调研日期：2026-11-25；PW3 真机更新：2026-11-28  
调研对象：`customkeymapper.koplugin` v1.1.0  
目标：让 2015 年之后、主要没有蓝牙或不想用蓝牙的 Kindle，通过 USB OTG
连接 HID 键盘、翻页器、遥控器、手柄等，并由本插件完成按键映射。

本文把结论分成四类：

- **已验证**：源码或现有真机行为直接支持。
- **高可信**：内核源码、板级配置或其他用户报告支持，但没有本机实测。
- **待验证**：技术上可行，必须由对应机型用户提供日志。
- **实验性**：目前没有足够的 USB Host 证据，不能承诺可用。

### 实现状态（2026-11-28）

Phase 1 已落地：

- `lib/ckm_input.so`、C 源码、`ckm.map` 和 Zig/librime 构建链已移除；
- 新增纯 Lua 的 `ckm_system.lua`、`ckm_profile.lua`、`ckm_modules.lua`、
  `ckm_diagnostics.lua`；
- 模块包改为 `lib/modules/<exact-kernel>/`，当前为
  `lib/modules/3.0.35-lab126/`；
- 设备识别改为“外部 + EV_KEY + 排除触摸/裸鼠标”，支持只有 `eventN`
  handler 的遥控器；
- 热插拔改为事件优先、快速窗口 + 10s/30s 自适应兜底、generation 取消、
  suspend 停止；
- 设置菜单新增“重新扫描”和“USB 诊断”；
- 新增 `ckm_otg.lua` 和“USB Host 模式（实验性）”开关：只在检测到
  Chipidea role 文件时出现，默认关闭，记录原 role，退出/休眠恢复；
- release 改为无 target 后缀的 universal 包，已确认包内无 `.so`。

Phase 1 已完成 PW3 真机回归；Phase 2 的代码已完成，但仍缺 4.1/3.10/3.0
真机日志。

### PW3 真机实测（2026-11-28）

- 系统：`031-juno_160201_muscat_wario-406464`，2023-06-10；
- 内核：`3.0.35-lab126 #8 PREEMPT Sat Jun 10 02:35:08 UTC 2023`；
- 固件存在内核线程 `otg_switch`，不是 KindleLazy/KUAL 启动的脚本；
- 插入 TianCP LaserPen（`4e01:2311`）后自动进入 Host，出现
  `/dev/input/event2` 和 `event3`；
- 插件成功加载 `hid.ko`、`usbhid.ko`、`mousedev.ko`，并打开两个节点；
- 用户在菜单中绑定的 `screenshot`、`invert_rotation`、翻页和刷新动作均被
  实际触发，证明“USB 枚举 → evdev → KOReader hook → Dispatcher”链路已打通；
- 拔出再插回一次后，插件重新打开 `event2/event3`，动作继续可用。

#### 连续拔插实测：失败发生在 USB 层，不在插件层

2026-11-28 对同一台 PW3 做了连续拔插复现，结论必须写清楚，否则很容易
误判成插件 bug：

| 现象 | 内核日志 | 含义 |
| --- | --- | --- |
| 拔出瞬间 | `usb 1-1: input irq status -75 received` | EOVERFLOW，设备在断开前狂发数据 |
| 重新枚举后无输入节点 | `config index 0 descriptor too short (expected 59, got 9)` | 配置描述符被截断，接口数变 0 |
| HID 探测失败 | `generic-usb: probe of 0003:4E01:2311.xxxx failed with error -71` | `-EPROTO`，描述符/协议错误 |
| 只有一个接口成功 | `probe of ... failed with error -110` | `ETIMEDOUT`，另一个接口 20 秒后超时 |
| 完全无法枚举 | `new low speed USB device` + `unable to enumerate` | 本应是 full speed 的设备被误判成 low speed |

关键对照：

- 把 **micro-USB 那头重新推到底**之后，立刻恢复成 `full speed`，两个接口
  都正常建立（`input2/input3`），按键可用；
- 同一个转接头、同一个口插 **U 盘**：`high speed 480Mbps`，零错误——
  说明 Kindle 的 OTG 供电和转接头本身没有问题；
- 接收器单独拔插（转接头留在 Kindle 上）会稳定复现描述符截断，说明这颗
  `4e01:2311` 接收器**无法在“总线复位但不掉电”的情况下重新初始化**，
  必须真正断一次 VBUS（拔整个 OTG 转接头）。
- 还有一类失败是**接收器在 USB 上活着但完全不发数据**（没有 disconnect、
  没有输入节点变化、`dd if=/dev/input/eventN` 读到 0 字节），按键多次
  也不恢复。这类只能是笔端无线链路/电量问题，软件层无法处理。

因此，v2.2.x 的定位是：**把能修的修好，把不能修的准确报出来**。

- 修：v1 语义的 close（拔出必关、必清缓存）、inode 变更检测（同名节点
  被替换时强制重开）、`open()` 失败不再泄漏 fd；
- 报：诊断页显示“USB 设备已连接”“N 个接口没有驱动”“已连接但没有输入
  节点”，直接指向线材/接触问题。

仍需完成：休眠/唤醒回归；换一体式 OTG 线或普通 USB 键盘复测；4.1 内核
机型（Chipidea）真机验证。

---

## 0. 结论摘要

### 0.1 可行性

**可行，而且值得做；但不是“一份二进制适配所有 Kindle”。**

真正要解决的是四层问题：

1. USB 口必须有 Host 能力，并能给外设供电。
2. SoC 的 OTG 控制器必须切到 Host role。
3. 内核必须有 HID core 和 USB HID transport。
4. 新出现的 `/dev/input/eventN` 必须被 KOReader 打开并映射。

这四层里，只有第 4 层是当前插件已经做得比较完整的。第 1～3 层在不同
Kindle 世代上差异很大，不能用 Go、不能用单个 `.so`、也不能用单个 `.ko`
抹平。

按当前证据，最现实的覆盖顺序是：

| 优先级 | 机型 | 结论 |
|---|---|---|
| P0 | PW3（已有设备） | 已验证可用，作为回归基线 |
| P1 | PW4 / Oasis 2 / Basic 3 / Oasis 3（4.1.15） | 高可信；HID 很可能内置，主要缺 Host role 切换 |
| P2 | Basic 2 / KT3（3.10.53） | 高可信；HID 已内置，DTS 默认 OTG，预计 ID pin 自动 Host |
| P3 | Oasis 1（3.0.35） | 可行但更难；需要 HID `.ko` 和 max77696 OTG 模块 |
| P4 | PW5 及以后 MediaTek / USB-C | 实验性；USB-C Host 没有被可靠证实 |

因此，**“支持大部分 2015 年之后的非蓝牙 Kindle”可以做到**，但应把
PW3、4.1 世代、3.10 世代、3.0 世代拆成不同 profile，而不是宣称
“全机型无差别支持”。

### 0.2 Go 重写

**不建议。**

这个插件的 UI、配置、Dispatcher 动作和输入 hook 都运行在 KOReader 的
Lua 环境里。Go 最多只能替代现在的 186 行 C helper，仍然需要 Lua 插件
通过 IPC 或命令行去调用它，结果是：

- 多一个运行时和一份 ARM 二进制；
- 多一套启动、退出、崩溃恢复和日志路径；
- 仍然不能加载或替代内核 `.ko`；
- 仍然不能解决 OTG role、VBUS 和 USB-C 问题；
- 发布矩阵从“Lua + 模块包”变成“Lua + 多个 Go 二进制 + 模块包”。

Go 唯一明显的收益是“单文件静态二进制”，但本插件根本没有这个需求。
**用纯 Lua 替换 `.so` 才是正确的简化方向。**

### 0.3 `.so` 和 `.ko`

- `lib/ckm_input.so` 不是 HID 驱动，也不是协议解析器。它只做两件事：
  查 `/proc/modules`，然后 `fork/exec insmod` 或 `rmmod`。
- 这部分完全可以由 Lua 的 `os.execute`/`io.popen` 加绝对路径完成。
- `hid.ko`、`usbhid.ko`、`mousedev.ko` 才是内核模块，必须匹配目标内核。
- 一个 `.ko` 不可能同时适配 3.0.35、3.10.53、4.1.15 和 MediaTek。
- 但一个**通用插件 tar 包**可以同时携带多个模块 profile；这是发布层面
  的正确做法，不是把模块合并成一个。

### 0.4 发布

推荐：

- 删除 `lib/ckm_input.so`、`src/ckm_input.c`、`ckm.map`、Zig 构建链和
  `librime_koreader` 构建依赖（Phase 1 已完成）。
- 插件本体改为纯 Lua。
- 发布一个不带机型后缀的 `customkeymapper-v2.x.y.tar.gz`，内部按
  `profile` 存放可选 `.ko`。
- 每个模块包带 `kernel`、`build`、`codename`、`sha256`、源码/GPL 出处。
- 运行时不按“机型名字”猜，而按 `uname -r + /etc/version.txt + codename`
  精确解析，失败时安全降级为“只扫描已存在的输入设备”。

### 0.5 “零操作”具体指什么

本文里的“零操作”不是“插件能凭空让没有 USB Host 的接口变成 Host”，
而是指下面这条用户路径：

```text
把接收器插进 OTG 线
  → 把 OTG 线插进 Kindle
  → 打开 KOReader
  → 直接按键，已经能翻页/执行动作
```

用户不需要：

- 先打开 KUAL 手动启动 KindleLazy；
- SSH 进去 `insmod`；
- 手工改 `device.lua` 或 `event_map_keyboard.lua`；
- 为了识别设备而重启 Kindle；
- 每次拔插后重新配置插件。

插件内部仍然要做这些事，只是对用户隐藏：

1. 识别机型和内核；
2. 判断当前 USB role；
3. 必要时切 Host、加载缺失模块；
4. 等待设备枚举；
5. 打开 `eventN`；
6. 注册输入 hook。

“零操作”只能在硬件层和内核层都满足条件时成立。对于需要用户插入
OTG 线、且首次使用要授权/重启的机型，必须如实标注，而不是用同一个
口号覆盖所有设备。

---

## 1. 当前插件到底在做什么

### 1.1 数据流

```text
USB 翻页器 / 键盘 / 遥控器
        │
        ▼
USB 接收器或 HID 设备
        │
        ▼
Kindle USB 控制器（EHCI / Chipidea / MediaTek）
        │
        ▼
usbcore → usbhid → HID core → evdev
        │
        ▼
/dev/input/eventN
        │
        ▼
KOReader Input → eventAdjustHook → CustomKeyMapper
        │
        ▼
KOReader Dispatcher 动作
```

当前插件负责的是最后两段：打开 `eventN`，以及在 KOReader 的输入 hook 中
把键码翻译成动作。

### 1.2 当前代码结构（v2.2.x）

- `main.lua`：插件类、配置持久化、`registerEventAdjustHook`、生命周期。
- `lib/ckm_system.lua`：安全读文件、执行命令、内核/build 信息。
- `lib/ckm_profile.lua`：按精确 kernel release 选择 profile 和模块包。
- `lib/ckm_modules.lua`：纯 Lua 检查/加载 `hid`、`usbhid`、`mousedev`。
- `lib/ckm_otg.lua`：可选 Chipidea role 或 `/proc/usb_otg` 切换与恢复。
- `lib/ckm_hotplug.lua`：扫描设备、打开节点、事件/轮询热插拔、休眠生命周期。
- `lib/ckm_helpers.lua`：解析 `/proc/bus/input/devices` 和候选设备判断。
- `lib/ckm_diagnostics.lua`：模块、OTG、输入设备和最近错误报告。
- `lib/ckm_ui.lua`：设备选择、按键捕获、动作选择。
- `lib/modules/3.0.35-lab126/`：PW3 的 HID 模块包。

### 1.3 v1.1 为什么只支持 PW3（这些硬编码已移除）

不是 UI 或映射逻辑绑死了 PW3，而是下面几个硬编码共同造成的；Phase 1
已经分别处理：

1. 随包携带的 `.ko` 的 vermagic 是
   `3.0.35-lab126 preempt mod_unload ARMv7 p2v8`。现在按 profile 目录携带。
2. `lib/ckm_input.so` 按 `kindlepw2`、softfp、Cortex-A9 构建。
   已删除，不再有用户态 ABI。
3. `scripts/build-ckm.sh` 只接受 `kindlepw2`。
   已删除。
4. `scripts/package-release.sh` 固定 `TARGET=kindlepw2`。
   已改成 universal release。
5. 没有 OTG role 管理；默认假设 USB 口已经能工作。
   Phase 1 完成只读诊断；Phase 2 增加 4.1 Chipidea 和 3.0 `/proc/usb_otg`
   的显式开关；3.10 仍按 ID pin 自动 Host。
6. `is_button_device()` 依赖 USB bus、`kbd`/`sysrq` handler，并且排除
   所有带 `mouse` 的节点，容易漏掉只暴露 BTN_* 的遥控器。已改为 EV_KEY
   能力判断。
7. 模块加载只尝试一次；失败后不会按退避策略重试。
   已改为失败后 60 秒退避，并保留诊断信息。
8. 每 2 秒永久轮询 `/proc/bus/input/devices`，对省电不友好。
   已改为 30 秒快速窗口、10s/30s 兜底、suspend 停止。

### 1.4 一个容易误判的点：hook 不会覆盖其他插件

KOReader 的 `Input:registerEventAdjustHook()` 本身是链式注册：

```lua
function Input:registerEventAdjustHook(hook, hook_params)
    if self.eventAdjustHook == Input.eventAdjustHook then
        self.eventAdjustHook = function(this, ev)
            hook(this, ev, hook_params)
        end
    else
        local old = self.eventAdjustHook
        self.eventAdjustHook = function(this, ev)
            old(this, ev)
            hook(this, ev, hook_params)
        end
    end
end
```

所以它不会简单覆盖 `externalkeyboard` 或 Kindle 自己的 hook。真正的问题是：
hook 回调只拿到一个 `input_event`，**没有源设备路径/fd**。因此当前映射是
“按全局键码映射”，不是“只映射某个 USB 设备”。这个限制应写进文档，后续
再决定是否为多设备场景做 fd 级拆分。

---

## 2. `.so`、`.ko`、Go：分别是什么，能不能替换

### 2.1 `.so` 只是模块管理 wrapper

v1.1 的 `src/ckm_input.c` 公开接口只有：

```c
int ckm_abi_version(void);
int ckm_load_hid(const char *ko_dir);
int ckm_unload_hid(void);
```

v1.1 的 `lib/ckm_input.so` 约 5.4 KB，只依赖 libc，导出符号由 `ckm.map`
限制为 `ckm_*`；它是用 `librime_koreader` 里的 Zig 工具链按
`kindlepw2` ABI 交叉编译后提交到仓库的，不是 Amazon 官方文件。

核心逻辑是：

```text
检查 /proc/modules
  → 按 hid.ko、usbhid.ko、mousedev.ko 顺序
  → fork/exec /sbin/insmod 或 /bin/insmod
  → waitpid
```

它没有：

- evdev ioctl；
- HID report descriptor 解析；
- USB 控制传输；
- OTG role 切换；
- 任何机型相关逻辑。

所以“用 Go 重写这个 `.so`”只是把几十行 `insmod` 包装换成一个大二进制，
没有架构收益。更简单的方案是纯 Lua：

```lua
local function module_loaded(name)
    for line in io.lines("/proc/modules") do
        if line:match("^" .. name .. "%s") then return true end
    end
    return false
end

local function run_insmod(path)
    -- path 来自插件内部 manifest，不接受用户输入拼接
    local ok = os.execute("/sbin/insmod " .. string.format("%q", path))
    return ok == 0 or ok == true
end
```

实际实现还需要：

- 依次尝试 `/sbin`、`/bin`、`/usr/sbin` 的 `insmod`；
- 捕获 stderr 到 `crash.log` 或独立日志；
- 每次 `insmod` 后再次读 `/proc/modules` 验证；
- 模块不存在、vermagic 不匹配、`unknown symbol` 分别记录不同错误；
- 退出时不要盲目 `rmmod` 仍在使用的模块。

结论：**删除 `.so` 是确定可行的，且应优先于任何 Go 重写。**

### 2.2 `.ko` 是内核模块，不是普通 asset

用户态 `.so` 和内核 `.ko` 的 ABI 完全不同：

| 项目 | `.so`（用户态） | `.ko`（内核态） |
|---|---|---|
| 依赖 | CPU/浮点 ABI、glibc、符号版本 | 内核版本、vermagic、配置、symbol CRC |
| 当前例子 | `kindlepw2`、softfp、Cortex-A9 | `3.0.35-lab126 ... ARMv7 p2v8` |
| 错误表现 | `ffi.load` 失败或 `undefined symbol` | `insmod: invalid module format` / `unknown symbol` |
| 能否一个文件通用 | 可为多机型静态编译，但仍受 ABI 限制 | 基本不能 |

这也是为什么：

- 换成 Go 不能解决 `.ko` 问题；
- `.so` 可以删；
- `.ko` 必须按 kernel/build/profile 分包。

### 2.3 现有 `.ko` 从哪来

当前三个模块来自 `llakssz/KindleLazy` 的 `bin/`，是 PW3 内核对应的
stock Amazon 模块，许可证为 GPL。它们不是插件作者写的驱动，也不是
“Kindle 通用驱动”。

可选来源按可靠性排序：

1. 目标设备 `/lib/modules/` 里已有的 stock 模块；
2. 对应固件的 Amazon GPL source tarball，使用该机型的 defconfig 重新编译；
3. 同内核、同 codename 的其他用户提供的已构建模块；
4. KindleLazy 等社区项目里已经验证过 vermagic 的模块。

### 2.4 是否存在“不要 `.ko`”的替代方案

有，而且优先级不同：

#### 方案 A：使用内核内置 HID

这是最好的方案。

- 3.10.53 的 `imx_heisenberg_defconfig` 明确有：
  `CONFIG_HID=y`、`CONFIG_HID_GENERIC=y`、`CONFIG_USB_HID=y`。
- 4.1.15 的 `imx_rex_defconfig` 没有显式写 HID，但内核 Kconfig 中
  `CONFIG_HID` 和 `CONFIG_USB_HID` 的默认值是 `y`，且 PW4 用户报告
  HID 已内置。
- 这两代如果 Host role 能打开，根本不需要 HID `.ko`。

#### 方案 B：从 Amazon GPL 源码编译目标 `.ko`

适用于 3.0.35 / Oasis 1 这类 `CONFIG_HID_SUPPORT` 被关掉的机型。

必须使用：

- 对应 kernel release 的源码；
- 对应机型的 defconfig；
- 相同编译器/ABI；
- 必要时匹配 `CONFIG_MODVERSIONS` 的 symbol CRC。

#### 方案 C：用户态 USB HID + `/dev/uinput`

理论上可以完全绕过 `usbhid`：

```text
libusb 读 HID interrupt IN
  → 自己解析 report descriptor
  → 通过 /dev/uinput 注入 EV_KEY
```

但不推荐作为第一阶段：

- 需要 USB Host 已经工作；
- 要处理 report descriptor、boot protocol、复合设备、多个 interface；
- 3.10 的 `CONFIG_INPUT_UINPUT` 是关闭的，还要补 `uinput.ko`；
- 多一层用户态轮询，功耗和稳定性都更差；
- 对普通 HID 键盘/翻页器没有收益。

它只适合未来支持“非标准 HID”或“内核没有 HID 但 uinput 可用”的特殊设备。

### 2.5 为什么 Go 重写不划算

| 维度 | 纯 Lua 重构 | Go daemon |
|---|---|---|
| 解决 OTG role | 不能直接解决，但能统一管理 sysfs | 同样不能直接解决 |
| 解决 `.ko` ABI | 不能 | 不能 |
| 发布复杂度 | 低，一份 Lua + 模块包 | 高，多架构二进制 + IPC |
| 内存/启动开销 | 极低 | 明显更高 |
| 与 KOReader UI 集成 | 原生 | 需要 IPC/命令行 |
| 热插拔生命周期 | 与 KOReader 同生命周期 | 需要守护进程管理 |
| 跨 Kindle 用户态 ABI | 无 `.so` 后基本无关 | 需要 armv7/arm64、静态链接 |

**结论：Go 可以作为独立研究项目，但不应该成为这个插件的下一版主线。**

---

## 3. 四个必须分开的层次

### 3.1 电气层：USB 口能不能当 Host 并供电

USB OTG 不只是“数据线换一下”：

- Micro-USB OTG 转接头的 ID 脚必须接地，设备才会进入 Host 方向；
- 设备必须在 Host 模式下向外提供 5V VBUS；
- Kindle 的 PMIC/charger 必须允许 OTG boost；
- USB-C 机型还要经过 Type-C/CC/PD 或 extcon 角色协商。

如果这一层不成立，后面加载多少 `.ko` 都没有用。

### 3.2 SoC role 层：Host / Gadget 切换

不同世代用不同控制器：

- 3.0.35：Freescale EHCI ARC + max77696 PMIC；
- 3.10.53：Chipidea dual-role；
- 4.1.15：Chipidea dual-role，带 debugfs `role`；
- MediaTek：Type-C/PHY 角色控制，不能套用 Chipidea 方案。

### 3.3 内核 HID 层：HID core + usbhid

只有 HID 层存在，USB 设备才会变成 evdev 节点。

### 3.4 KOReader 层：打开 eventN + 映射

这是当前插件最擅长的部分，但需要更宽的设备识别和更稳的热插拔。

---

## 4. 2015+ Kindle 兼容性矩阵

> 说明：2016 年起很多 Kindle 已经带蓝牙；本表仍然关注 USB OTG，因为
> USB HID 在延迟、配对、续航和通用性上仍有价值。所有非 PW3 结论都需要
> 对应机型真机日志确认。

| 机型 | 年份 | 内核 | HID 状态 | OTG / Host 状态 | 结论级别 |
|---|---:|---|---|---|---|
| PW3 | 2015 | 3.0.35-lab126 | 需要 `hid.ko`/`usbhid.ko` | 固件内核线程 `otg_switch` 自动 Host；无需 KindleLazy | 已验证 |
| Voyage | 2014 | 3.0.35 系列 | 预计同 PW3，需要模块 | 预计同 i.MX6，需实测 | 待验证（超出 2015 边界） |
| Basic 2 / KT3 | 2016 | 3.10.53-lab126 | 内核内置 `HID=y`、`USB_HID=y` | DTS 无 `dr_mode`，Chipidea 默认按 OTG 初始化；ID 引脚 + VBUS LDO 齐备 | 高可信，待实测 |
| Oasis 1 | 2016 | 3.0.35-lab126 | `HID_SUPPORT` 关闭，需要模块 | 需要 max77696 OTG 控制 | 可行但更难 |
| Oasis 2 | 2017 | 4.1.15-lab126 | Kconfig 默认内置；需运行时确认 | Chipidea debugfs `role` 很可能可用 | 高可信，待实测 |
| PW4 | 2018 | 4.1.15-lab126 | PW4 用户报告 `hid`/`usbhid` 内置 | Chipidea debugfs `role` 很可能可用 | 高可信，待实测 |
| Basic 3 | 2019 | 4.1.15-lab126 | 预计同 PW4 | 预计同 PW4 | 高可信，待实测 |
| Oasis 3 | 2019 | 4.1.15-lab126 | 预计同 PW4 | 预计同 PW4 | 高可信，待实测 |
| PW5 / Basic 4 / Scribe / PW6 / 2025+ | 2021+ | MediaTek | 不能假定有 USB HID host | USB-C Host 未被可靠证实 | 实验性 |

### 4.1 关于“2015 年之后”的现实边界

- 真正没有蓝牙的核心群体是 PW3、Voyage、更早的 Kindle；
- 2016 年后的很多机型有蓝牙，但 USB OTG 仍可作为低延迟、免配对方案；
- Oasis 1 虽然是 2016 年，但内核是 3.0.35 且 HID 被裁掉，难度反而高于
  2018 年的 PW4；
- MediaTek 机型即使有 USB-C，也不等于有 USB Host；目前社区证据主要是
  蓝牙 UHID，不是 USB HID Host。

因此，“支持大部分不支持蓝牙的 2015+ 设备”这个目标，实际应拆成：

```text
PW3 基线
  + 4.1 i.MX 世代（最大增量）
  + 3.10 i.MX 世代（较容易）
  + 3.0 i.MX 世代（Oasis 1 等，较难）
  + MediaTek（实验性，不纳入承诺）
```

---

## 5. 各世代技术细节

### 5.1 4.1.15：最有希望的一代

#### 内核证据

`imx_rex_defconfig` 中可以看到：

```text
CONFIG_MODVERSIONS=y
CONFIG_DEBUG_FS=y
CONFIG_USB=y
CONFIG_USB_EHCI_HCD=y
CONFIG_USB_EHCI_MXC=y
CONFIG_USB_CHIPIDEA=y
CONFIG_USB_CHIPIDEA_UDC=y
CONFIG_USB_CHIPIDEA_HOST=y
CONFIG_USB_GADGET=y
CONFIG_USB_REX=y
```

没有显式 HID 行并不等于没有 HID：

- `drivers/hid/Kconfig` 的 `CONFIG_HID` 默认 `y`；
- `drivers/hid/usbhid/Kconfig` 的 `CONFIG_USB_HID` 默认 `y`；
- PW4 用户报告 HID 内置，和这个默认值一致。

#### debugfs 的 `role`

4.1 的 `drivers/usb/chipidea/Makefile` 无条件编译 `debug.o`：

```make
ci_hdrc-y := core.o otg.o debug.o
```

`debug.c` 会创建：

```text
/sys/kernel/debug/ci_hdrc.0/role
/sys/kernel/debug/ci_hdrc.0/phy_vcc   # CONFIG_USB_REX=y 时
```

`role` 可读可写。写 `host` 会执行：

```text
disable_irq
ci_role_stop()
ci_role_start(host)
enable_irq
```

这是目前最有价值的 4.1 入口：不需要自定义 OTG 模块，也不需要重新编译内核。

#### `phy_vcc` 不是 5V VBUS

必须特别说明：

- `phy_vcc` 控制的是 `phy-3p0` regulator，即 USB PHY 的 3.0V 电源；
- 真正给外设的 5V 是 DTS 里的 `reg_usb_otg_vbus`；
- Rex DTS 中 `usbotg` 的 `vbus-supply` 是 5V 固定 regulator，GPIO 为
  `GPIO3_IO22`；
- 进入 host role 时，Chipidea host start 会启用 `vbus` regulator。

所以正确顺序是：

1. 先切 `role=host`；
2. 观察 dmesg 和 USB 枚举；
3. 只有在 PHY 明显没上电、且确认 `phy-3p0` 存在时，才把 `phy_vcc`
   作为诊断项，而不是默认操作。

#### 安全测试顺序

不要在 USB 连接电脑、正在使用 mass storage/MTP 时切 role。

```sh
# 只读探测
uname -a
cat /etc/version.txt
mount | grep debugfs
ls -l /sys/kernel/debug/ci_hdrc.* 2>/dev/null
cat /sys/kernel/debug/ci_hdrc.*/role 2>/dev/null
cat /sys/kernel/debug/ci_hdrc.*/phy_vcc 2>/dev/null

# 如果没有挂载 debugfs
mount -t debugfs none /sys/kernel/debug

# 拔掉电脑 USB，插 OTG + HID 接收器，然后：
echo host > /sys/kernel/debug/ci_hdrc.0/role
dmesg | tail -50

# 观察是否出现新的 /dev/input/eventN
cat /proc/bus/input/devices

# 退出/实验结束，恢复 gadget（具体名称以实际 role 文件为准）
echo gadget > /sys/kernel/debug/ci_hdrc.0/role
```

如果 `role` 文件不存在，不要猜测路径；把 `ls -l /sys/kernel/debug` 和
`dmesg` 发给维护者。

### 5.2 3.10.53：HID 内置，但 role 需要确认

`imx_heisenberg_defconfig` 明确有：

```text
CONFIG_HID=y
CONFIG_HID_GENERIC=y
CONFIG_USB_HID=y
CONFIG_USB_EHCI_HCD=y
CONFIG_USB_CHIPIDEA=y
CONFIG_USB_CHIPIDEA_UDC=y
CONFIG_USB_CHIPIDEA_HOST=y
CONFIG_DEBUG_FS=y
CONFIG_DEVTMPFS=y
CONFIG_INPUT_EVDEV=y
# CONFIG_MODVERSIONS is not set
# CONFIG_USB_OTG is not set
# CONFIG_USB_CHIPIDEA_DEBUG is not set
# CONFIG_INPUT_UINPUT is not set
```

板级 DTS 里可以看到：

```text
&usbotg1 {
    vbus-supply = <&ldo3_reg>;
    pinctrl-0 = <&pinctrl_usbotg1_1>;
    disable-over-current;
    status = "okay";
};
```

而 `pinctrl_usbotg1_1` 路由的是 `USB_OTG1_ID`。这说明硬件层面具备
ID 检测和 VBUS 供电条件。

但注意：

- `CONFIG_USB_CHIPIDEA_DEBUG` 是关闭的，所以 **3.10 默认没有 debugfs
  `role` 文件**；
- `CONFIG_USB_OTG` 是旧的 OTG framework，不是 Chipidea dual-role 的开关；
  Chipidea 在 `dr_mode` 未指定且 DTS 没有覆盖时，`core.c` 会回退到
  `USB_DR_MODE_OTG`；
- DTS 的 `USB_OTG1_ID` 路由和 `ldo3` VBUS 说明硬件具备 ID 检测和供电条件；
- 因此 **源码层面的最可能结论是：插入 ID 接地的 OTG 线后自动进 Host，
  插件只需要扫描新出现的 eventN，不需要写 role 或加载 `.ko`**。

但这仍然不是实测结论：板级可能把 ID 固定、PMIC 可能不启用 LDO3，或者
量产固件与 GPL 源码有差异。因此 Basic 2 仍需只读真机测试，不能直接
照搬 PW3 的 `.ko` 方案。

如果实测停在 Gadget，而不是自动 Host，优先级建议：

1. 先检查 `/sys/kernel/debug` 是否其实有 `ci_hdrc.*/role`；
2. 如果没有，评估把 4.1 的 `debug.c` role 逻辑做一个小模块；
3. 或者沿用 3.0 的 PMIC OTG 思路，针对 3.10 的 LDO3/charger 做板级开关；
4. 不要盲目 `insmod` PW3 的 `otg_control.ko`，它的 max77696 符号不保证存在。

### 5.3 3.0.35：Oasis 1 等机型最麻烦

`imx60_wario_defconfig` / `imx60_duet_defconfig` 的关键项：

```text
# CONFIG_HID_SUPPORT is not set
CONFIG_USB_EHCI_HCD=m
CONFIG_USB_EHCI_ARC=y
# CONFIG_USB_EHCI_ARC_OTG is not set
# CONFIG_USB_OTG is not set
# CONFIG_MODVERSIONS is not set
# CONFIG_DEVTMPFS is not set
```

这意味着：

- HID 核心和 usbhid 不在内核里，需要模块；
- EHCI ARC host 驱动是模块；
- OTG host 功能默认关闭；
- 需要 max77696 PMIC 的 OTG enable；
- 没有 `DEVTMPFS`，设备节点可能依赖静态 `/dev` 或启动脚本，不能假设
  一 `insmod` 就自动出现新的 `eventN`。

社区模块 `otg_control` 的核心逻辑是：

```c
audio_enumerated = 1;
asession_enable(false);
max77696_charger_set_otg(0);
msleep(3000);
max77696_charger_set_otg(1);
asession_enable(true);
```

它通过 `/proc/usb_otg` 写入 `1` 开启，写入 `0` 关闭。MobileRead 帖子
报告已在 KT2、PW3 测试，预计 KOA/PW2/KV 类似，但这不是“所有 3.0.35
机型通用”的保证。

Oasis 1 的路线应是：

1. 先确认 USB Host 和 VBUS 能打开；
2. 再加载 HID 模块；
3. 最后处理 `DEVTMPFS` 缺失导致的节点发现问题。

这比 4.1 困难一个量级，不适合作为第一版多机型支持的门槛。

### 5.4 MediaTek / USB-C：不要让“有 USB-C”误导判断

目前能确认的是：

- MediaTek 机型有蓝牙 UHID 能力；
- 这不等于 USB-C 口具备 USB Host；
- 社区报告里 USB-C Hub 常触发 “Moisture Warning”；
- USB 音频适配器在部分机型上也没有可靠工作；
- 没有足够证据证明普通 USB HID 接收器能稳定枚举。

因此：

- 不要根据 SoC 名字或 USB-C 接口推断 Host；
- 需要 `dmesg`、`/sys/bus/usb/devices`、`/sys/class/typec`、
  `/sys/class/usb_role` 的真机证据；
- 在拿到证据前，MediaTek 只做“如果系统已经枚举出 eventN，就打开并映射”，
  不做 role 切换承诺。

---

## 6. 推荐的新架构

### 6.1 总体原则

1. **纯 Lua 插件**，不再有用户态 `.so`。
2. **profile 驱动**，不在代码里写死机型。
3. **默认只读探测**，确认 profile 后才写 sysfs 或加载模块。
4. **先保证 PW3 回归**，再逐代开启新路径。
5. **任何失败都降级为“扫描已存在输入设备”**，不能让插件启动失败。
6. **OTG 和 HID 模块分开管理**，因为它们的失败模式完全不同。

### 6.2 建议的文件拆分

```text
customkeymapper.koplugin/
├── main.lua
├── lib/
│   ├── ckm_profile.lua       # 机型/内核识别、profile 表
│   ├── ckm_system.lua        # 只读探测：uname、version、usid、sysfs
│   ├── ckm_modules.lua       # 纯 Lua insmod/rmmod + 模块包解析
│   ├── ckm_otg.lua           # Chipidea debugfs / proc usb_otg / no-op
│   ├── ckm_input_scan.lua    # EV_KEY 能力检测、eventN 打开/关闭
│   ├── ckm_hotplug.lua       # 自适应调度、uevent、generation
│   ├── ckm_diagnostics.lua   # 诊断报告
│   ├── ckm_sysfs.lua         # 安全读写、原子操作、路径校验
│   ├── ckm_ui.lua
│   └── customkeymapper_i18n.lua
└── packs/
    ├── manifest.lua
    ├── pw3-3.0.35-lab126/
    ├── heisenberg-3.10.53-lab126/
    ├── rex-4.1.15-lab126/<build>/
    └── zelda-4.1.15-lab126/<build>/
```

### 6.3 profile 示例

不要把 profile 写成“机型名 if/else”，而应写成数据：

```lua
return {
    id = "rex-4.1.15",
    match = {
        kernel = "4.1.15-lab126",
        codenames = { "rex" },
        usid_codes = { 0x2F7, 0x361, 0x362, 0x363, 0x364 },
    },
    hid = "builtin",
    otg = {
        kind = "chipidea_debugfs",
        role_glob = "/sys/kernel/debug/ci_hdrc.*/role",
        vcc_glob  = "/sys/kernel/debug/ci_hdrc.*/phy_vcc",
        default_role = "gadget",
        host_role = "host",
    },
    modules = {},
    confidence = "community-tested",
}
```

匹配键建议至少包含：

- `kernel`：`uname -r`；
- `build`：`/etc/version.txt` 尾部 build 号；
- `codename`：由 `/proc/usid` 解码，或 `/proc/device-tree`/board id 回退；
- `hid`：`builtin` / `modules` / `unknown`；
- `otg`：`none` / `chipidea_debugfs` / `proc_usb_otg` / `mediaTek`；
- `modules`：每个模块的路径、依赖顺序、sha256、源码出处。

### 6.4 运行时状态机

```text
插件 init
  │
  ├─ 读取 profile（只读失败 → generic profile）
  │
  ├─ 检查现有 USB 设备/eventN
  │     └─ 已有按键设备 → 直接打开，不碰 OTG
  │
  ├─ 检查 HID 是否可用
  │     ├─ builtin → 跳过模块
  │     └─ modules → 按依赖顺序加载，失败则记录并降级
  │
  ├─ 如果 OTG 关闭且 profile 允许
  │     ├─ 4.1: 写 debugfs role=host
  │     ├─ 3.0: insmod otg_control + echo 1 > /proc/usb_otg
  │     └─ 3.10/MediaTek: 先不写，等待测试结果
  │
  ├─ 扫描 EV_KEY 设备并打开
  │
  └─ 注册 uevent + 自适应 fallback poll
```

退出时：

```text
停止调度器
  → 关闭本插件打开的 fd
  → 如果本插件开启过 OTG：恢复 gadget / echo 0 > /proc/usb_otg
  → 不删除系统原本就存在的模块
  → 记录最终状态
```

### 6.5 设备识别：不要只靠 `kbd`/`sysrq`

当前 `is_button_device()` 的条件是：

```lua
usb and handlers:find("kbd") or handlers:find("sysrq")
and not handlers:find("mouse")
```

这个策略对“键盘型翻页器”有效，但会漏掉：

- 只暴露 BTN_* 的遥控器；
- 只有 gamepad 键的设备；
- 同时带鼠标接口的复合 HID；
- Bus 不是 `0003` 但仍是 USB 的桥接设备。

建议改成：

1. 用 FBInk 的 `INPUT_KEY` 能力匹配，而不是只看 handler 字符串；
2. 用 `/proc/bus/input/devices` 的 `B: EV=` 位图确认有 `EV_KEY`；
3. 明确区分 `Bus=0003`（USB）、`Bus=0005`（Bluetooth）和内置设备；
4. 默认排除触摸屏、电磁笔、加速度计、旋转、Kindle frame tap、电源键、
   休眠盖；
5. 对“只有鼠标键”的设备提供显式开关，不要默认打开所有鼠标接口；
6. 允许用户在 UI 中选“自动 / 指定设备 / 仅已打开设备”。

示意：

```lua
local match = C.INPUT_KEY
local exclude = bit.bor(
    C.INPUT_TOUCHSCREEN,
    C.INPUT_TABLET,
    C.INPUT_SCALED_TABLET,
    C.INPUT_ACCELEROMETER,
    C.INPUT_ROTATION_EVENT,
    C.INPUT_KINDLE_FRAME_TAP,
    C.INPUT_POWER_BUTTON,
    C.INPUT_SLEEP_COVER
)
local dev = FBInkInput.fbink_input_check(path, match, exclude, 0)
```

### 6.6 模块解析器

不要这样做：

```text
if model == "pw3" then insmod pw3/hid.ko
```

建议：

```text
key = kernel .. "|" .. build .. "|" .. codename
按 key 精确匹配
  → 找不到则尝试同 kernel + codename 的其他 build
  → 仍找不到则记录“缺少哪个 .ko”，不要尝试错误 ABI
```

模块加载顺序：

```text
hid
  → usbhid
  → mousedev（可选）
```

每一步后：

1. 检查 `/proc/modules`；
2. 检查 `dmesg` 最新错误；
3. 如果模块已由系统加载，跳过；
4. 如果失败，记录 `insmod` 的 stderr、模块路径、vermagic、
   `/proc/version`，并在 UI 显示可复制的诊断报告。

### 6.7 OTG 抽象层

建议统一接口：

```lua
Otg.probe(profile)      -- 只读，返回 current_role / paths / capabilities
Otg.ensure_host(profile) -- 幂等，返回 ok, how, err
Otg.restore(profile)    -- 恢复 gadget 或关闭 proc usb_otg
Otg.is_host(profile)    -- 读取并解析当前状态
```

不同实现：

| kind | 行为 |
|---|---|
| `none` | 不碰 OTG，只扫描已有设备 |
| `chipidea_debugfs` | 找 `ci_hdrc.*/role`，写 `host`/`gadget` |
| `proc_usb_otg` | 加载 `otg_control.ko`，写 `/proc/usb_otg` 1/0 |
| `mediatek` | 只读探测；没有验证前不写 role |

安全规则：

- 写 role 前确认没有通过 USB 连接电脑；
- 写 role 前记录原值；
- 写 role 后等待 1～3 秒，检查 USB 枚举和 dmesg；
- 失败时恢复原值；
- 退出、休眠、切换书库时按策略恢复；
- 不把 `phy_vcc` 当默认步骤；
- 不在每 2 秒轮询中反复写 role。

### 6.8 按键表

当前 `keynames.lua` 只有 55 行、约 100 个键名，远少于 Linux
`input-event-codes.h` 的 EV_KEY 全集。建议：

- 在打包时从目标内核头文件生成完整 0～0x2ff 表；
- 保留常用键优先显示；
- 捕获到未知 code 时仍显示数字，不静默失败；
- 对 `KEY_PAGEUP/PAGEDOWN`、方向键、媒体键、BTN_* 做别名；
- 不要依赖 KOReader 的 `event_map_keyboard.lua` 只有 30 行这一事实。

---

## 7. 热插拔与省电：比“多支持几个机型”更重要

### 7.1 旧轮询的问题（v2.0.0 已替换）

v1.1 每 2 秒读一次 `/proc/bus/input/devices`，直到插件退出。问题：

- 插着接收器时也在永久唤醒；
- 没有设备时也在永久唤醒；
- KOReader 休眠/恢复后仍可能保留旧调度；
- `scheduleIn` 回调没有 generation 保护，退出后可能继续执行；
- `hid_attempted` 一次性，模块瞬时失败后不会重试；
- 以路径为 key，eventN 被复用时可能误判为同一个设备。

v2.0.0 已经采用下面的调度，并把所有定时任务纳入 generation：

| 场景 | v2.0.0 行为 |
|---|---|
| 启动 | 0.15s / 0.9s 扫描，30 秒快速窗口 |
| 插入事件 | 0.35s / 1.1s 扫描，重置快速窗口 |
| 拔出事件 | 0.25s 扫描，节点消失才关闭 |
| 稳定有设备 | 10 秒兜底 |
| 稳定无设备 | 30 秒兜底 |
| 休眠 | 取消定时器，停止轮询 |
| 恢复 | 0.3s / 1.0s 扫描，重新开 30 秒窗口 |
| 退出 | 停止调度，只关闭插件自己打开的节点 |

### 7.2 推荐策略（已实现）

优先级：

1. **KOReader 的 `EvdevInputInsert` / `EvdevInputRemove` 事件**；
2. **USB uevent / `/sys` 变化**（如果目标内核提供）；
3. **自适应低频轮询**作为兜底，而不是固定 2 秒。

建议间隔：

| 状态 | 间隔 |
|---|---|
| 插件启动后 0～30 秒 | 1 秒 |
| 设备稳定连接 | 只依赖事件；无事件时 15～30 秒 |
| 无设备且已稳定 5 分钟 | 60 秒，或停止轮询 |
| 用户打开“诊断/重新扫描” | 立即扫描 |
| 休眠 | 停止调度 |
| 恢复 | 重新快速扫描 30 秒 |

如果目标是“零操作”，可以保留 30 秒兜底；如果目标是“省电优先”，
则提供“插入后手动重扫”或“只在打开菜单时扫描”的选项。

### 7.3 generation 与 fd 生命周期

建议每个调度回调带 generation：

```lua
shared.generation = (shared.generation or 0) + 1
local gen = shared.generation

local function later(delay, fn)
    UIManager:scheduleIn(delay, function()
        if gen ~= shared.generation then return end
        fn()
    end)
end
```

设备移除：

1. 先标记 path 为 closing；
2. `Device.input:close(path)`；
3. 清除 `Input.opened_devices[path]`；
4. 如果路径很快以新 inode 出现，重新打开；
5. 用 `stat` 的 inode/ctime 或 `EVIOCGNAME` 校验，不要只看路径存在。

### 7.4 省电与休眠

- USB Host 本身会耗电，软件无法消除硬件 VBUS 的功耗；
- 设备插着时，接收器也会持续耗电；
- 建议在 KOReader 退出/休眠时关闭本插件开启的 OTG；
- 唤醒后按 profile 重新开启；
- 不建议为了“秒醒”长期维持 host role；
- 不建议在没有设备时持续 1 秒轮询；
- 不建议用固定 CPU latency 上限来“提高响应”，那会增加待机功耗。

### 7.5 推荐验收测试

热插拔：

- 冷启动前插好接收器；
- KOReader 运行中插入；
- 连续拔插 50～100 次；
- 快速拔插（<1 秒）；
- 休眠/唤醒后拔插；
- eventN 被系统复用；
- 同时存在触摸屏、内置按键、USB 键盘、蓝牙键盘；
- 模块加载失败后恢复。

省电：

- 无设备、Host 开、KOReader 空闲 1 小时；
- 有接收器、无按键 1 小时；
- 连续翻页 1000 次；
- 休眠 8 小时后唤醒；
- 记录电池百分比、`dmesg` 是否有 USB 重枚举、是否有 `-71/-75/-110`。

---

## 8. 发布方案

### 8.1 推荐发布物

```text
customkeymapper-v2.2.2.tar.gz
customkeymapper-v2.2.2.tar.gz.sha256
```

包内：

```text
customkeymapper.koplugin/
├── main.lua
├── lib/
├── packs/
│   ├── manifest.lua
│   ├── pw3-3.0.35-lab126/
│   │   ├── hid.ko
│   │   ├── usbhid.ko
│   │   └── mousedev.ko
│   ├── heisenberg-3.10.53-lab126/
│   │   └── ...（仅当确实需要）
│   ├── rex-4.1.15-lab126/<build>/
│   └── zelda-4.1.15-lab126/<build>/
├── docs/
└── LICENSES/
```

`manifest.lua` 至少包含：

```lua
{
    id = "pw3-3.0.35-lab126",
    kernel = "3.0.35-lab126",
    build = "*",
    codename = "pw3",
    modules = {
        { name = "hid", file = "hid.ko", sha256 = "..." },
        { name = "usbhid", file = "usbhid.ko", sha256 = "...", depends = { "hid" } },
        { name = "mousedev", file = "mousedev.ko", sha256 = "...", optional = true },
    },
    hid = "modules",
    otg = "none",
    source = "https://github.com/llakssz/KindleLazy",
}
```

### 8.2 发布脚本要改什么

删除：

- `TARGET=kindlepw2`；
- `CKM_LIBRARY` 和 `.so` 校验；
- `librime_koreader` 依赖；
- Zig/LLVM 构建步骤；
- `kindlepw2` 后缀。

增加：

- 所有 profile 的 manifest 校验；
- 所有 `.ko` 的 sha256；
- 每个模块的 `vermagic` 检查；
- GPL 来源和源码链接；
- `lua` 语法检查；
- 确认包内没有 `.so`、`.git`、构建目录；
- 确认 `main.lua` 能在没有 `.so` 的情况下加载。

### 8.3 GPL 合规

`.ko` 是 GPL 内核模块。发布时至少要做到：

- 保留原模块版权和 license 信息；
- 标明来源、对应内核、源码版本；
- 提供 GPL 文本；
- 提供源码获取方式（URL 或书面 offer）；
- 如果修改了模块代码，提供对应修改后的源码。

不要把“从固件里拷出来的二进制”当成无版权资产。

### 8.4 为什么“一个 tar 带所有模块”仍然方便

- 用户只需解压一次，不需要判断自己机型；
- 插件运行时自动选 profile；
- 模块总量不大，通常远小于 KOReader 本体；
- 比“按机型发多个 tar”更容易做文档和更新；
- 仍然保留“精确匹配失败就安全降级”的能力。

---

## 9. 分阶段实现建议

### Phase 0：PW3 回归基线（已完成真机）

目标：不改行为，只加观测。

- 保留当前 `.so` 路径作为临时 fallback；
- 在 `crash.log` 中打印：
  - `uname -r`；
  - `/etc/version.txt`；
  - `/proc/usid`（脱敏）；
  - 模块状态；
  - `eventN` 列表；
  - 当前 OTG 相关 sysfs；
- 记录一次完整的“插入 → 翻页 → 拔出 → 再插入”。

验收：v2.0.0 已保留 PW3 模块包路径并增加诊断页；2026-11-28 真机确认
USB 枚举、模块加载、节点打开、按键动作和一次拔插恢复均正常。

### Phase 1：纯 Lua + 更稳的热插拔（代码已完成）

- [x] 删除 `.so`、C 源码、Zig 构建链；
- [x] 用 Lua `insmod`（不再自动 `rmmod`）；
- [x] 用 EV_KEY + 排除规则扫描；
- [x] 自适应轮询 + generation；
- [x] 诊断菜单和手动重扫；
- [ ] 完整 EV_KEY 键名表（当前仍是约 100 个常用键，Phase 1.5）；
- [x] universal release 脚本。

代码验收已通过：Lua 语法、模块 SHA256、universal 包内容、helper 回归测试
均校验成功。PW3 已通过一次完整插拔；连续拔插和休眠唤醒仍待验收。

### Phase 2：4.1 世代 Host role（代码已实现，待真机）

- [x] 增加 Chipidea debugfs role 探测；
- [x] 只对 `otg_write_allowed=true` 的 4.1/3.0 profile 显示开关；
- [x] 默认关闭，必须显式开启；
- [x] 记录原 role，退出/休眠恢复，恢复失败保留诊断信息；
- [x] 开关后重新扫描新 `eventN`；
- [x] 3.10 不写 role，只扫描 ID pin 自动 Host 后的 `eventN`；
- 收集 PW4、Oasis 2/3、Basic 3 的测试报告。

验收：至少一台 4.1 真机出现新 `eventN` 并能翻页；失败时能恢复 gadget。

### Phase 3：3.10 世代

- 先验证 Basic 2 在 OTG 转接头下是否自动 Host；
- 如果自动 Host，直接加入 profile，无需任何 `.ko`；
- 如果停在 Gadget，做一个最小 role helper；
- 不把 PW3 的 `otg_control.ko` 直接套用。

验收：Basic 2 真机可用；模块加载失败时有明确诊断。

### Phase 4：3.0 世代（Oasis 1 等）

- [x] 准备匹配 3.0.35 的 HID 模块；
- [x] 支持已加载模块暴露的 `/proc/usb_otg`，显式开启/关闭 Host；
- [ ] 决定是否随包携带 katadelos `otg_control.ko`（当前未随包发布，避免把
  未验证的 max77696 符号集当成通用资产）；
- 处理无 `DEVTMPFS` 的节点发现问题；
- 作为“实验性 profile”发布，不进入默认自动开启。

验收：至少一台 3.0 真机可枚举 HID，且退出后恢复原状。

### Phase 5：MediaTek

- 只做只读探测和已有 eventN 映射；
- 收集 `/sys/class/typec`、`/sys/class/usb_role`、`dmesg`；
- 没有证据前不写 role、不承诺支持。

---

## 10. 给社区测试者的采集清单

请对应机型用户提供以下只读信息（先不要执行任何写 sysfs 的命令）：

```sh
uname -a
cat /proc/version
cat /etc/version.txt
cat /proc/usid

cat /proc/modules | grep -E 'hid|usbhid|mousedev|chipidea|ci_hdrc|otg'
cat /proc/bus/input/devices
ls -l /dev/input

ls -l /sys/bus/usb/devices
ls -l /sys/class/udc 2>/dev/null
ls -l /sys/class/usb_role 2>/dev/null
ls -l /sys/class/typec 2>/dev/null

mount | grep debugfs
ls -l /sys/kernel/debug 2>/dev/null
ls -l /sys/kernel/debug/ci_hdrc.* 2>/dev/null
cat /sys/kernel/debug/ci_hdrc.*/role 2>/dev/null
cat /sys/kernel/debug/ci_hdrc.*/phy_vcc 2>/dev/null

dmesg | tail -100
```

然后记录：

1. 不插任何 USB 设备时的 `eventN`；
2. 插 OTG 转接头（不接设备）后是否有变化；
3. 插 HID 接收器后是否新增 `eventN`；
4. 新增节点的完整 `/proc/bus/input/devices` 段落；
5. `evtest /dev/input/eventN` 是否能打印 `EV_KEY`（如果设备上有 evtest）；
6. 拔掉后节点是否消失；
7. 休眠/唤醒后是否仍在；
8. 是否出现 `-71`、`-75`、`-110` 等 USB 错误。

只有在维护者确认后，才执行 4.1 的：

```sh
echo host > /sys/kernel/debug/ci_hdrc.0/role
```

并且必须确保没有通过 USB 连接电脑。

---

## 11. 风险与未决问题

1. **VBUS 供电能力未知**：Host role 成功不等于接收器一定能稳定工作；
   低质量 OTG 线、接收器峰值电流都可能导致枚举失败。
2. **USB-C 角色控制不统一**：MediaTek 不能照搬 Chipidea。
3. **3.10 的 role 行为未实测**：DTS 看起来支持，但 `CONFIG_USB_OTG`
   关闭，最终可能仍需 helper。
4. **3.0 的节点发现问题**：没有 `DEVTMPFS`，加载模块后不一定自动出现
   `/dev/input/eventN`。
5. **全局键码映射**：当前 hook 无源设备信息；同一键码可能影响内置按键。
6. **休眠后 role 状态**：需要真机验证是否保持 Host，是否需要恢复。
7. **模块许可与来源**：发布多个 `.ko` 必须做好 GPL 合规。
8. **“零操作”与省电冲突**：要即时发现设备就得保持 Host/轮询；
   要省电就得接受更长的重连时间或手动重扫。

---

## 12. 最终建议

### 应该做

1. 先把 `.so` 换成纯 Lua，删掉 Zig/librime 构建链。
2. 把设备识别从“USB + kbd/sysrq + 非 mouse”改成“EV_KEY + 排除内置设备”。
3. 把 2 秒永久轮询改成事件驱动 + 自适应兜底 + generation。
4. 加诊断页，先让非 PW3 用户能提供可行动日志。
5. 用 4.1 的 `ci_hdrc.*/role` 做第一个多机型突破口。
6. 发布一个 universal tar，内部按 profile 带模块包。

### 不应该做

1. 不要用 Go 重写整个插件。
2. 不要试图做一个“通用 `.ko`”。
3. 不要把 `.so` 的 ABI 当成主要兼容性障碍；它可以直接删除。
4. 不要在未验证的机型上默认写 OTG sysfs。
5. 不要把 MediaTek 的蓝牙 UHID 能力误当成 USB Host 能力。
6. 不要在没有真机日志的情况下宣称“支持所有 2015+ Kindle”。

### 当前可交付版本

**v2.2.2：纯 Lua、universal 包、PW3 真机验证、v1 语义热插拔 + inode 检测、
诊断页，以及默认关闭的 4.1 Chipidea / 3.0 proc OTG 切换。**

这个版本不追求一次覆盖所有机型，而是把“模块加载、设备发现、热插拔、
诊断、OTG 状态”这些基础设施做对。PW3 已完成回归；下一阶段需要一台 4.1
设备验证 `ci_hdrc.*/role`，以及 Basic 2 / Oasis 1 的只读真机日志。

---

## 13. 参考资料

### 本地代码

- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/main.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/ckm_hotplug.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/ckm_helpers.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/ckm_system.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/ckm_profile.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/ckm_modules.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/ckm_diagnostics.lua`
- `/Users/blithe/work/kindle/kinput-tools/customkeymapper.koplugin/lib/modules/README.md`
- `/Users/blithe/work/kindle/koreader/frontend/device/input.lua`
- `/Users/blithe/work/kindle/koreader/frontend/device/kindle/device.lua`

### 内核与 GPL 源码

- Amazon Kindle GPL source notice:
  <https://www.amazon.com/gp/help/customer/display.html?nodeId=200203720>
- 4.1 源码（本次下载的 PW4 包）：
  `https://fireos-eink-src.s3.amazonaws.com/AFJWpSEPTFCYbfsozSptQLxEJH/Kindle_src_5.12.4_3602780042.tar.gz`
  - 注意：压缩包内部标识为 `Kindle_src_5.12.3_3581490036`，与文件名 build
    不完全一致；只能用于架构分析，不能据此假定与设备 build 完全一致。
- 3.10.53 社区内核树：
  <https://github.com/katadelos/linux-3.10.53-lab126>
- 3.0.35 社区内核树：
  <https://github.com/katadelos/linux-3.0.35-lab126>
- OTG control 分支：
  <https://github.com/katadelos/linux-3.0.35-lab126/tree/usb-otg-control>

### 社区讨论

- Kindle USB OTG Control for iMX6:
  <https://www.mobileread.com/forums/showthread.php?t=333930>
- Kindle USB OTG 兼容性讨论:
  <https://www.mobileread.com/forums/showthread.php?t=276501>
- Scribe USB-C OTG 讨论:
  <https://www.mobileread.com/forums/showthread.php?t=353868>

### 可复用实现

- Kindle HID Passthrough:
  <https://github.com/zampierilucas/kindle-hid-passthrough>
- KindleLazy:
  <https://github.com/llakssz/KindleLazy>
- KOReader input hook:
  `/Users/blithe/work/kindle/koreader/frontend/device/input.lua`
- Kindle 默认输入扫描:
  `/Users/blithe/work/kindle/koreader/frontend/device/kindle/device.lua`

