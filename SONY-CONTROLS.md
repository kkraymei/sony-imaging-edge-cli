# Sony Edit 原生参数与控件参考

适用于本机中文 Edit 4.1.01.06121 的 ARW 显影。维护入口见 [HANDOFF.md](HANDOFF.md)，用户参数见 [README.md](README.md)。JPEG 的曲线与几何操作走独立控件路径，详见 [Jpeg.cs](Jpeg.cs)。

## 高级字段表

这些映射来自 Edit 原生滑条、按钮和实际 XML 回存。除 temperature-adjust 为 -500 到 500 外，一般有符号字段 -100 到 100，正值字段 0 到 100。实现中的字典在 Advanced.cs。

| CLI 键 | Sony XML 字段 | 输入范围与位置 |
|---|---|---|
| contrast | Contrast | -100..100，Adjuster |
| whites | WhiteLevel | -100..100，Adjuster |
| blacks | BlackLevel | -100..100，Adjuster |
| highlights | HighlightLevel | -100..100，Adjuster |
| shadows | ShadowLevel | -100..100，Adjuster |
| fade | Fade | 0..100，Adjuster |
| hue | Hue | -100..100，Adjuster |
| saturation | Saturation | -100..100，Adjuster |
| tint | ColorRendering | -100..100，Adjuster，实测原生 1907 设 25 回读 25 |
| temperature-adjust | TemperatureAdjust | -500..500，Adjuster，实测与手动 4800 K 同用得到 100 |
| sharpness | ApConGain | -100..100，Adjuster |
| overshoot | OverShoot | -100..100，Adjuster |
| undershoot | UnderShoot | -100..100，Adjuster |
| threshold | Threshold | -100..100，Adjuster |
| fineness | Fineness | 0..100，Adjuster |
| clarity | Clarity | 0..100，Adjuster |
| radius | CentralRadius | 0..100，PeripheralIllumination |
| center | CentralStrength | 0..100，PeripheralIllumination |
| periphery | PeripheralStrength | 0..100，PeripheralIllumination |
| distortion | DistortionCorrection | on=1，off=2，原生开关写入 |
| ca | ColorAberrationCorrection | on=1，off=2，原生开关写入 |

一个全量组合实际写入并回读成功的关键值：

~~~text
look=VV -> ColorModeByNum=4
exposure=-0.50 -> Exposure=-150
wb=4800 -> WhiteBalanceMode=2, ColorTemperature=4800
dro=60 -> enableDRO=2, DROAnkle=60
contrast=17, whites=10, blacks=-8, highlights=-10, shadows=20, fade=15, hue=12, saturation=14, tint=25, temperature-adjust=100
sharpness=35, overshoot=-12, undershoot=20, threshold=8, fineness=70, clarity=34
radius=65, center=30, periphery=15, distortion=off, ca=off
nr=manual, nr-gain=62, nr-edge=53, nr-chroma=7
~~~

## Creative Look 代码

looks 字典位于 Develop.cs。XML 路径写 ColorModeByNum，原生路径按界面代码动态匹配。

| 代码 | ColorModeByNum |
|---|---:|
| ST | 2 |
| PT | 8 |
| NT | 7 |
| VV | 4 |
| VV2 | 19 |
| FL | 18 |
| IN | 20 |
| SH | 21 |
| BW | 16 |
| SE | 17 |

此前实机验证过 FL、BW、VV。其他代码来自本机动态列表，仍以当前 RAW 的可用性校验为准。BW 成片的等通道检测和 FL 彩色成片在早期阶段验证。当前批量 Flow 再用 FL 真实渲染成功。

## 曲线

CLI 键为 curve-y、curve-r、curve-g、curve-b。值是逗号分隔的 x:y，内部解析为 double[][]。坐标均在 0..1，x 必须严格递增，IEDT 检查 2 到 16 点。y 单调性没有额外检查，也没有固定端点必须为 0 或 1。

XML 结构在 DevelopmentParameters 下：

- ToneCurve_Y、ToneCurve_R、ToneCurve_G、ToneCurve_B 各为 dict，内含 ToneCurve dict。
- 键 ControlPoint0 到 ControlPointN-1，每点 dict 有 X 和 Y 的 real。
- 最后是 ControlPointCount integer。
- Patch 会清空指定通道内层 ToneCurve，按固定顺序重建，坐标用 InvariantCulture 的 F15 写 real。
- 未指定通道保持原模板或 Snapshot 的值，回读也核对未指定通道。
- 返回 settings.extra.curves 是二进制 double，如 0.479999999999999 与写入的 0.48 等值，比较容差 1e-5。

真实全参数模板测试用了 Y 五点 (0,0)(0.25,0.22)(0.5,0.56)(0.75,0.8)(1,1)，R 三点中点 0.53，G 三点中点 0.48，B 三点起点 (0,0.02) 中点 (0.5,0.54)。Sony 全部接受并回存。更早还验证了 Y 三点 0.5:0.56，其余恒等两点。16 只是 IEDT 的输入上限，没有证明 Sony 上限恰为 16。

## 降噪模式与量化

Sony XML 中字段位于 Adjuster 和 CustomParameters。IEDT 先 XML 加载模板，再用原生 NR 按钮和滑条设置。滑块操作要求手动模式，解析器拒绝把滑块与 nr=auto/off 混用。不给 nr 而只给滑块时默认 manual。

| CLI | 原生动作 | 实际回存 |
|---|---|---|
| nr=off | 点 NR 组按钮 1726 | enableNR=0, NrOption=0，三个滑块 0 |
| nr=auto | 点 1727 | enableNR=1, NrOption=1，三个滑块 0 |
| nr=manual | 点 1728 | enableNR=1, NrOption=2 |
| nr-gain=v | 滑条 1912，v=0..100 整数 | nrGain=2×(v−50)，-100..100 |
| nr-edge=v | 滑条 1913，v=0..100 整数 | nrEdge=2×(v−50)，-100..100 |
| nr-chroma=v | 滑条 1918，v=0..10 整数 | nrChroma=20×(v−5)，-100..100，步长 20 |

NR 按钮在 GetParent(trackbar 1912) 的子窗口中查找，避免与界面上另一组同 ID 按钮混用。写入滑块后检查 TBM_GETPOS 等于请求。ReadSettings 再核对 NrOption、enableNR，以及三个原始字段的精确量化值。

2026-12-20，VV 模板加载后在两张中间焦段副本上各出现一次 `Timeout: enable 1912`，其中一次等待 20 秒仍未启用。后续诊断中，两次首次点击后超过 2 秒仍禁用，重选后约 183 ms 启用，按钮和滑块句柄均未变化。另一次进入手动降噪后 12 秒内没有发出点击。以上现象无法单独确认 Sony 内部原因。按钮 1728 的 BM_GETCHECK 在成功试调时也曾返回 0，不作为就绪判据。

带滑块参数的手动模式从 1912 的父窗口定位 1728，要求主窗口、面板和同一按钮连续两次轮询可用。检查 BM_CLICK 投递结果，至少等到下一轮轮询看到 1912 启用才继续。总等待上限 12 秒，最多重选两次，点击间隔至少 2 秒。开始写值后不再重选。预设文件名在提交前回读，临时 apply.xml 保留到 Sony 回存设置后再删除。

设置 `IEDT_TIMING=1` 时，stderr 的 `iedt-nr` 按进程记录 click、blocked、retry、ready 和 failed 事件。检查 clicks、mainEnabled、panelEnabled、buttonEnabled、enabled 和可见对话框标题，区分未能点击与点击后滑块仍禁用。日志不自动确认额外弹窗。

实际扫描结果：

- nr-gain 原生输入 0→raw -100，1→-98，49→-2，50→0，51→2，55→10，60→20，62→24，70→40，75→50，100→100。
- nr-edge 输入 0→-100，1→-98，50→0，51→2，60→20，100→100。
- nr-chroma 输入 0→-100，1→-80，5→0，7→40，8→60，10→100。

由此确认 nr-gain=62 保存 nrGain=24，nr-edge=53 保存 nrEdge=6，nr-chroma=7 保存 nrChroma=40。早期样本 saved.xml 里 nrChroma=42 是直接构造 XML 的未量化值，不是原生整数滑块步进，不要把 42 当成 CLI 输入 7 的预期结果。

当前代码采用上表实测公式，尤其 nrChroma 是步长 20 的特殊尺度。

## 镜头校正

全量研究时曾直接 Patch XML 的 DistortionCorrection=2、ColorAberrationCorrection=2，Sony 在回读时归一为 1，因此 XML 直写不可靠。高级 Prepare 的 Patch 明确跳过这两个字段，XML 加载后由 Optics 点原生按钮。

原生“其他调节”按钮控件 ID 2143。实际可见按钮映射：

- DistortionCorrection：开按钮 ID 2301 得 raw 1，关按钮 ID 2302 得 raw 2。
- ColorAberrationCorrection：开按钮 ID 2304 得 raw 1，关按钮 ID 2305 得 raw 2。

打开“其他调节”后 baseline 为两项 raw 1。点 2302 后 DistortionCorrection=2 而色差仍 1。点 2305 后两项都为 2。窗口句柄每次进程会变，代码按控件 ID 查找，不保存 HWND。Optics 执行顺序在 Noise 后，组合测试证明 NR、曲线、锐化等不受影响。校正可用性可能受机身和镜头档案限制，控件不可用会报错。

2026-12-19 补测 `ILCE-7RM5`：v3.00 + FE 70-200mm F2.8 GM OSS II（200mm）、v4.00 + FE 24-70mm F2.8 GM II（70mm）、v4.00 + FE 70-200mm（200mm）三组样本经原生按钮打开畸变与色差校正，回存均为 raw 1，且与降噪、曲线、锐化同批真实导出成功。原件仅作只读访问，验证前后哈希一致；该结果不覆盖其它机身型号、其它镜头或增距镜。

## 其它观察到的原生控件

Advanced 不依赖这些 ID 写所有字段，因为 XML Patch 对普通整数和曲线更可靠。它们对后续研究有价值：

| 界面项 | trackbar ID | 范围 |
|---|---:|---|
| 曝光 | 1910 | -600..600 |
| 色温 | 1908 | 2100..9900 |
| 色彩校正/ColorRendering | 1907 | -100..100 |
| 白平衡补正/温度补偿 | 1915 | -500..500 |
| 对比度 | 1909 | -100..100 |
| 白色 | 2700 | -100..100 |
| 黑色 | 2701 | -100..100 |
| 高光 | 2702 | -100..100 |
| 阴影 | 2704 | -100..100 |
| 褪色 | 2705 | 0..100 |
| DRO 手动 | 1917 | 0..150 |
| 色相 | 1911 | -100..100 |
| 饱和度 | 1914 | -100..100 |
| 锐度量 | 1901 | -100..100 |
| 过冲 | 1902 | -100..100 |
| 下冲 | 1906 | -100..100 |
| 锐度阈值 | 1903 | -100..100 |
| 锐度范围 | 1904 | 50 为默认，0..100 |
| 清晰度 | 1905 | 10 为默认，0..100 |
| NR edge 对应滑条 | 1913 | 0..100 |
| NR gain 对应滑条 | 1912 | 0..100 |
| NR chroma 对应滑条 | 1918 | 0..10 |
| 周边光量中央半径 | 1919 | 默认 80，0..100 |
| 周边光量中央强度 | 1920 | 0..100 |
| 周边光量周边强度 | 1921 | 0..100 |

滑条 1915 在相机白平衡或某些模式下可能禁用。实测直接发消息可改变 raw，但可能同时使 WhiteBalanceMode 变成 13，因此高级温度补偿当前经 XML Patch 写入并与手动色温一起验证。没有把这种禁用控件的偶然响应当成稳定 UI 路径。

界面 raw 中还可出现 GrayPointX0/Y0/WbR、FlagHueTurnBlock、DROShoulder、PSMS 等内部字段。当前没有把它们包装成用户参数。ColorRendering 在早期 off.xml 中变 20 是当时 1907 调到 20 的结果，后续已实测证明不是镜头校正重置。

## JPEG 面板与菜单

- 曲线 ComboBox 1314 的父面板由 PrintWindow 读取。240 DPI 逻辑下图区为 (40,130) 至 (499,589)。拖动前切换线程 DPI 上下文，等恒等线出现，逐点扫描和拖动，完成后恢复 DPI。面板尚未绘制时立即读图会误报。
- Edit 4.1.01.06121 是 system-DPI-aware。主屏 240 DPI 下直接注入逻辑坐标即可；窗口完整位于 144 DPI 副屏时，`GetDpiForWindow` 仍返回 240、`PrintWindow` 仍得到 510×600 的 240 DPI 逻辑图，但鼠标消息坐标须乘 `实际监视器 DPI / 240`（144 DPI 取整为 0.6 倍）。`MonitorFromWindow(panel)` 的 `GetDpiForMonitor` 提供实际 DPI。未缩放时 144 DPI 下目标点不移动并报 `Timeout: curve point Y`；缩放后单通道与四通道完整配方均通过。跨显示器或未实测缩放的行为不能由此推断。
- 逆时针与顺时针旋转命令分别为 37380 和 37381。270° 用一次 37380，输出 EXIF orientation=8；180° 用两次 37381，输出 orientation=3。两者均经 EXIF 与解码像素方向核对。37382 打开裁剪，1050 选自定义，1090 和 1091 输入宽高，1053 控制倾斜，8 关闭面板。枚举裁剪窗口全部子控件只见宽高 Edit、倾斜轨道/数值框、下拉与按钮，没有位置 x/y 字段。
- 文件菜单的打开、关闭当前文档、另存为、退出分别为 57601、57602、57604、57665。对已载入 JPEG 发送 57602 后，保存询问中的“否”为控件 ID 7；确认后当前文档约 0.2 秒关闭，但主窗和 Edit PID 继续存活。随后启动新的 `Edit.exe` 只产生转发存根，约 0.9 秒由原 PID 载入下一张，存根自行退出。空主窗收到 WM_CLOSE 后应退出；IEDT 的 `--reuse` 只结束自己创建的 PID。
- Exif orientation 1/3/6/8 会被 Sony 正确保留，并按旋转命令合成；镜像方向 2/4/5/7 会被当成未镜像，0°/90°/180°/270° 只写出 1/6/3/8，方向 5/7 也不转置存储尺寸。IEDT 因此在临时副本上用 GDI+ 对应 `RotateNoneFlipX`、`Rotate180FlipX`、`Rotate90FlipX`、`Rotate270FlipX` 归一化为方向 1，再走原生旋转；详见交接快照第 11 节。
- 高光、阴影、超色域对应菜单 37426、37425、37427。刷新菜单后读取选中位，按钮 32815 等的 BM_GETCHECK 在本机不能反映实际状态。
- JPEG 另存为使用 57604。ARW 导出使用 41217，设置保存和载入使用 37395、37396。窗口搜索须限定测试进程和可见对话框，避免命中隐藏窗口。JPEG 首次功能提示异步出现，固定等待可能在慢启动时提前结束；应轮询提示窗口并在关闭后确认主窗重新启用。只改周边光量时，滑条位置回读后 Edit 还要约 2.3–3.7 秒渲染预览。2026-12-21 实测此时发 57604，约 17% 概率使 UI 线程永久卡死（IsHungAppWindow，CPU 为 0），并不是忽略命令。IEDT 现在先等进程 CPU 静默再发送，见 HANDOFF“另存超时根因”。
