# IEDT macOS 版

用本机的 Sony Imaging Edge Edit 在后台显影 ARW 和 JPEG。命令、参数、计划和日志字段与 Windows 版相同，参数表见[根目录 README](../README.md#显影参数)。Swift 实现，不需要额外依赖。

实测环境：macOS 27.3（Apple 芯片），中文界面的 Edit 4.1.00.03062。其他语言或版本的 Edit 会报 `Unsupported Edit …` 并停止。

## 开始使用

```bash
mac/build.sh
```

```bash
./iedt status
```

构建需要 Xcode 命令行工具，生成项目根目录下的 `iedt`。`status` 里 `accessibility` 为 false 时，在 系统设置 → 隐私与安全性 → 辅助功能 中打开运行 iedt 的程序，例如“终端”。

```bash
./iedt read photo.ARW --set look=FL --set exposure=0.50
```

```bash
./iedt batch RAW目录 输出目录 --format tif --set look=FL --set exposure=0.25 --reuse --apply
```

不加 `--apply` 只预览。AI 和脚本必须先用 `--plan` 生成计划，经批准后执行，规则见 [根目录 README](../README.md#审批计划ai-与脚本调用)。运行前先退出 Edit；iedt 不会动已经打开的 Edit。

## 版本与更新

当前 CLI 版本为 `1.0.0`，`./iedt --version` 和 `status` 的 `cliVersion` 返回同一版本。更新由可执行文件旁的共享 `creative_update.py` 处理，详见 [UPDATE.md](../UPDATE.md)；Windows 与 macOS 共用项目 ID `iedt` 和版本号。

```bash
./iedt --version
./iedt update
./iedt update --check --json
./iedt update --rollback
./iedt update --auto
```

默认动作是升级，`--check`、`--rollback`、`--auto` 三选一，`--json`、`--yes` 可组合。macOS 版通过 `/usr/bin/env python3` 启动共享脚本，可用 `IEDT_PYTHON` 指定解释器；缺失脚本、冲突选项或不可用的覆盖路径返回退出码 2。共享脚本负责下载、校验、替换和回滚，返回值与标准错误原样转发。

仅在交互终端（标准输入、标准输出均为终端）且自动开关启用时，普通命令才自动调用 `creative_update.py iedt 1.0.0 --auto`。`CREATIVE_UPDATE_IEDT` 不区分大小写：未设置、空值以及 `0`、`false`、`no`、`off` 关闭；`1`、`true`、`yes`、`on`、`enable`、`enabled` 按根配置开启；其它非空字符串是更新源覆盖，同样开启自动模式，原值由共享脚本读取，IEDT 不修改。自动检查只把标准输入和标准输出接到空设备，标准错误继承真实终端供共享脚本确认 TTY 并输出提醒；普通命令的 JSON 和退出码不变。`update`、版本和帮助不触发自动检查，重定向调用不触发。
## 后台运行

运行时 Edit 的窗口留在其他窗口后面，不抢前台，也不占用键盘和鼠标，可以照常工作。台前调度里能看到它的缩略图。
系统偶尔会在 Edit 启动后把它带到前台，iedt 会立刻切回原来的应用：普通模式只在启动后 10 秒内这样做，`--silent` 全程都做。

Edit 不能完全隐藏：没有可见窗口时，它的任何小窗口（包括下拉列表和导出进度条）一关闭，Edit 就会自动退出。

## 与 Windows 版的差别

| 项目 | macOS 版 |
|---|---|
| JPEG 输入的色调曲线 | 不支持，会直接报错。ARW 的曲线正常 |
| ARW 曲线精度 | 1/511，由 ARW 内的存储格式决定 |
| 曲线读回 | `read` 和 `preset` 会读回核对。`export`、`batch` 默认不读回，结果标 `curvesReadBack:false`；设 `IEDT_VERIFY=1` 可强制读回，每张多 4–10 秒 |
| 裁剪放不下 | 倾斜后裁剪框超出画面时报错，不自动缩小 |
| JPEG 没有任何改动 | 直接复制原文件，不重新压缩 |
| 回滚 | 移到废纸篓 |
| Adobe Flow | 需用 `IEDT_ADOBE` 指定程序。Adobe Creative CLI 已有 macOS 版，但从 `iedt` 调用它还没有在 Mac 上测过 |
| 批次日志 | 不能与 Windows 版互相续跑 |

## 实现要点

macOS 只在 Edit 位于最前时才启用文件窗口的“保存”和“打开”按钮，所以整个流程不打开文件窗口。

| 文件 | 内容 |
|---|---|
| Tags.swift | Sony 设置存在 ARW 末尾的标签表里（SR2Private 0x7241 指向它）。iedt 把参数、倾斜和裁剪写进工作副本，旋转写进方向标签，Edit 打开即生效。表里必须有“拍摄版本”和“当前版本”两套，缺少的标签按 0 处理 |
| Controls.swift | 通过辅助功能接口操作面板和菜单。先打开副本读出拍摄基准值，写入设置后重新打开，再逐项读回核对 |
| Edit.swift | 启动、重试、清理和导出。ARW 导出：在 Edit 的 `config.xml` 临时登记一个空壳接收程序，用“工具 → 将数据发送至 …”渲染。JPEG 导出：用“保存”写回工作副本（“发送”对 JPEG 只会送出原图） |
| Settings.swift、Images.swift | 参数、Sony XML、图像与 RAW 检查、磁盘估算 |
| Batch.swift、Plan.swift、Approval.swift | 批处理、计划、审批、授权目录和回滚。规则须与 [Approval.cs](../Approval.cs) 等保持一致 |

- 用户的 `config.xml` 先存到 `~/Library/Application Support/iedt/edit-config.plist`，Edit 关闭后还原。iedt 被强制结束时，由守护进程结束 Edit 并还原；两者都被结束时，下次运行还原。
- Edit 在后台时，进度窗口要收到下一个事件才关闭。`wakeEdit` 只向 Edit 进程发送鼠标移动事件，真实指针不动。
- Edit 正在渲染预览时再改预览会崩溃（2026-12-24 出现一次，选裁剪比例时）。ARW 因此不再操作裁剪窗口；JPEG 仍要操作，每步都等渲染停下。

## 验证

实机结果（2026-12-24）：

| 项目 | 结果 |
|---|---|
| TIFF16 与 Windows 参考成片（两张 7RM5，look=FL、exposure=0.25） | 平均差 78 和 134（满量程 65535，即 0.12% 和 0.21%） |
| 6 张 ARW 批量，`--reuse`，旋转 180°、倾斜 2.5°、裁剪 | 全部完成，每张 10–19 秒。7M3 没有 Creative Look，自动跳过外观 |
| 竖拍 ARW 旋转、裁剪、亮度曲线 | 尺寸和画面正确，14 秒 |
| JPEG 输入，含镜像方向，旋转 90° 加裁剪 | 两张都正确，每张约 17 秒。第一张完成后强制结束，续跑只补第二张 |
| `preset` 以 VV-5500K.xml 为模板 | 只有要求的字段变化，`EffectMode` 按 Edit 的规则归零 |
| 不完整的 ARW | 只有该张失败，其余继续 |
| 强制结束 iedt | Edit 随之退出，配置还原。输出目录旁可能留下 `iedt-随机编号` 文件夹，可以删除 |
| 前台占用 | 修正后的各次实机运行中，前台始终是用户的应用 |

未验证：Intel Mac、外接磁盘和网络磁盘、锁屏或睡眠期间运行、100 张以上的批次、`IEDT_VERIFY=1` 的导出、其他机身。
