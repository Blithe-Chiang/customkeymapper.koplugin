# CustomKeyMapper (KOReader plugin)

把外接 USB / 蓝牙 HID 设备的按键映射到 KOReader 动作。典型用途：给没有
蓝牙的 Kindle 接 USB OTG 翻页器、键盘或遥控器，实现无线翻页。

- **纯 Lua**：没有 `.so`，不需要交叉编译；
- **自动热插拔**：拔出后 1 秒级轮询，插回自动重新打开节点；
- **接收器自愈**：重枚举后自动做一次 `USBDEVFS_RESET`，修复“已枚举但
  不发按键”的 2.4G 接收器；
- **多机型**：按精确 `uname -r` 选择内核模块包，未验证机型安全降级。

多机型细节和排障见
[`docs/multi-device-usb-support.md`](docs/multi-device-usb-support.md)。

## 给 AI / 脚本的快速部署

前提：Kindle 已越狱，已安装 KOReader，设备支持 USB OTG Host。

### 1. 确认环境

```sh
KO=/mnt/us/koreader          # 按实际安装路径调整
ls "$KO/reader.lua"
ls "$KO/plugins"
```

### 2. 安装插件

```sh
# 用 release 包（文件名按实际版本调整）
tar -xzf customkeymapper-v2.2.6.tar.gz -C "$KO/plugins/"

# 或者直接拷贝插件目录（先删旧目录，避免嵌套）
rm -rf "$KO/plugins/customkeymapper.koplugin"
cp -r customkeymapper.koplugin "$KO/plugins/"
```

安装后的关键文件：

```text
$KO/plugins/customkeymapper.koplugin/main.lua
$KO/plugins/customkeymapper.koplugin/_meta.lua
$KO/plugins/customkeymapper.koplugin/lib/ckm_hotplug.lua
$KO/plugins/customkeymapper.koplugin/lib/modules/3.0.35-lab126/hid.ko
```

确认版本：

```sh
grep version "$KO/plugins/customkeymapper.koplugin/_meta.lua"
```

### 3. 重启 KOReader

优先用 KUAL 的 **Restart KOReader**；SSH 下也可以：

```sh
kill $(ps | awk '/reader.lua/ && !/awk/ {print $1}') 2>/dev/null
cd "$KO" && nohup ./koreader.sh >/tmp/koreader.log 2>&1 &
sleep 10
ps | grep reader.lua | grep -v grep
```

### 4. 确认插件加载

```sh
grep '\[CKM\]' "$KO/crash.log" | tail
```

应看到类似：

```text
[CKM] profile: Kindle 3.0.35 (legacy) / 3.0.35-lab126 / module pack
```

### 5. 在 KOReader 里配置

1. 打开一本书；
2. **⚙ 设置 → 自定义按键映射 → 设备：…**；
3. 选择外接设备（例如 `TianCP LaserPen` / `event2`）；
4. 弹出“设备已设为 … / 扫描完成”后，按一次翻页键确认动作；
5. 需要自定义时：**映射一个按键… → 按设备键 → 选动作**。

### 6. 验收

- 按键能翻页/触发动作；
- 拔掉 OTG，等 3 秒插回，约 1～2 秒后按键恢复；
- 菜单 → **USB 诊断** 能看到 `candidate` 或 `plugin-owned`；
- `crash.log` 里出现 `[CKM] USB device reset`（重插后）属正常自愈。

## 兼容性

| 机型 / 内核 | 状态 |
|---|---|
| PW3，`3.0.35-lab126` | **已验证**（USB 插拔 + 自动复位） |
| Basic 2 / KT3，`3.10.53-lab126` | 高可信，待真机 |
| PW4 / Oasis 2 / Basic 3 / Oasis 3，`4.1.15-lab126` | 高可信，待真机 |
| Oasis 1，`3.0.35-lab126` | 实验性 |
| PW5 及以后 MediaTek / USB-C | 实验性，不承诺 USB Host |

“高可信”不等于已实测。插件只扫描已存在的 `/dev/input/eventN`，不会把
不匹配的 `.ko` 硬塞进内核，也不会默认写未知 OTG 控制文件。

## 工作原理

```text
USB / BT HID
  -> usbhid -> HID core -> evdev
  -> /dev/input/eventN
  -> KOReader Input -> eventAdjustHook
  -> CustomKeyMapper -> Dispatcher action
```

插件做五件事：

1. 按 `/proc/sys/kernel/osrelease` 识别精确内核；
2. 只有存在同名 `lib/modules/<kernel>/` 时才加载缺失的 HID 模块；
3. 扫描“外部、EV_KEY、非触摸/非裸鼠标”的设备并打开；
4. 用事件 + 低频轮询维护热插拔，休眠时停止调度；
5. 所选 USB 设备重枚举后自动做一次设备级复位。

### 模块包规则

```text
lib/modules/<uname -r>/
├── manifest.lua
├── SHA256SUMS
├── hid.ko          # 必需
├── usbhid.ko       # 必需
└── mousedev.ko     # 可选
```

目录名必须等于目标 `uname -r`；内核已内置 HID 时不会加载任何 `.ko`。
添加新机型的步骤见 `docs/multi-device-usb-support.md` 第 4 节。

## 常见问题

| 现象 | 处理 |
|---|---|
| 设备菜单里没有外接设备 | 先 `cat /proc/bus/input/devices`；没有 `eventN` 就是 USB/OTG 层问题 |
| 有 `eventN`，按键无动作 | 菜单 → 设备 → **USB 复位（接收器无响应时）**，再按一次 |
| 插拔后失效 | v2.2.4 会自动复位；看 `dmesg` 是否有 `usb 1-1: reset` |
| 连着电脑时切 Host 后 USB 断开 | 这是 role 切换的正常现象，先拔数据线 |
| 外部 `evtest` 读到 0 字节 | KOReader 已占用节点，不能据此判断插件坏了 |

更完整的排查表见 `docs/multi-device-usb-support.md` 第 5 节。

## 参考项目与致谢

这个插件建立在以下项目和社区资料之上，特此致谢：

- [KOReader](https://github.com/koreader/koreader)：插件宿主。输入 hook、
  Dispatcher 动作和设置持久化都基于其公开 API，不需要修改 KOReader 源码。
- [kindle-hid-passthrough](https://github.com/zampierilucas/kindle-hid-passthrough)：
  “按键一次 → 捕获键码 → 绑定 KOReader 动作”的交互思路参考。
- [KindleLazy](https://github.com/llakssz/KindleLazy)：`3.0.35-lab126`
  内核模块包来源。模块本身是 Amazon 原厂 USB HID 模块，按 GPL 授权。
- [katadelos/linux-3.0.35-lab126](https://github.com/katadelos/linux-3.0.35-lab126)
  和 [katadelos/linux-3.10.53-lab126](https://github.com/katadelos/linux-3.10.53-lab126)：
  内核配置、USB HID 与 OTG role 行为分析参考。
- MobileRead 社区的 Kindle USB OTG 讨论：
  [i.MX6 OTG control](https://www.mobileread.com/forums/showthread.php?t=333930)、
  [OTG 兼容性](https://www.mobileread.com/forums/showthread.php?t=276501)、
  [Scribe USB-C OTG](https://www.mobileread.com/forums/showthread.php?t=353868)。

## 开发

```sh
./scripts/check-artifacts.sh    # Lua 语法、模块校验、回归测试
./scripts/package-release.sh    # 生成 dist/release/customkeymapper-vX.Y.Z.tar.gz
```

## 安全注意

- 不要写 `/sys/bus/usb/devices/*/authorized`（实测会导致内核死锁）；
- 不要加载 `vermagic` 不匹配的 `.ko`；
- 不要在未验证机型上默认写 OTG role；
- 插件只复位用户选中的设备，不会碰 Hub 或其他 USB 设备。

## 许可证

本仓库是**混合许可**，不是整包纯 MIT：

- 插件原创代码（`main.lua`、`keymap.lua`、`keynames.lua`、`lib/*.lua`、
  `scripts/`、`tests/` 和文档）采用 [MIT License](LICENSE)，
  文件头用 `SPDX-License-Identifier: MIT` 标注。
- `koreader_actions.lua` 由 KOReader 的 `frontend/dispatcher.lua` 生成，
  采用 **AGPL-3.0-or-later**；全文见
  [`LICENSES/AGPL-3.0.txt`](LICENSES/AGPL-3.0.txt)。
- `lib/modules/**/*.ko` 是 Amazon 原厂内核模块（经 KindleLazy 分发），
  采用 **GPL-2.0**，不适用 MIT；全文见
  [`LICENSES/GPL-2.0.txt`](LICENSES/GPL-2.0.txt)，来源与校验见
  `lib/modules/README.md`。

第三方组件的完整来源、许可证和对应源码入口见
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。`LICENSE` 中的 MIT
只适用于未另行标注的原创文件。
