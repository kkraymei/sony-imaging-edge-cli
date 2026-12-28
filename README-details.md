# Sony Imaging Edge CLI（IEDT）　Windows x64

**macOS 用户请看 [mac/README.md](mac/README.md)。** 以下内容针对 Windows 版；参数表两边通用。

IEDT CLI 调用本机 Sony Imaging Edge Edit 的原生界面完成 ARW 显影，并提供参数读写、Sony 原厂设置 XML、批量作业和 Adobe Flow 联动。实测环境是 Edit 4.1.01.06121 中文界面、AdobeCLI 2.3.3。实现使用 .NET Framework 4.x 自带的 csc，构建与显影不需要 Python，只有 update 子命令依赖本机 Python 3。

`iedt.exe` 的显影命令仍使用 GUI。需要自行安装 Sony Imaging Edge Desktop，本项目不含 Sony 程序。

## 快速开始

推荐使用 PowerShell 7（pwsh）。先在项目根目录运行 `.\build.ps1` 生成 `iedt.exe`，再把一张 ARW 副本放到 `.test\source.ARW`，下文示例都用它。

先关闭 Edit，在交互式 Windows 桌面登录后运行。首次试机建议复制一张 ARW。

~~~powershell
.\build.ps1
.\iedt.exe status
.\iedt.exe read .test\source.ARW --set look=FL --set exposure=0.50 --set wb=4800 --set dro=60

# 读取原厂 XML 作为模板，修改后保存为新的原厂 XML
.\iedt.exe preset .test\source.ARW .test\look.xml --preset .\VV-5500K.xml --set look=FL --set contrast=15 --apply

# 显影成片，预览默认不写文件
.\iedt.exe export .test\source.ARW .test\film.jpg --set look=FL --set exposure=0.50 --set wb=4800 --set dro=60 --apply
.\iedt.exe inspect .test\film.jpg

# 原厂预设加上高级参数，导出实际成片
.\iedt.exe export .test\source.ARW .test\grade.tif --preset .\VV-5500K.xml --set sharpness=30 --set nr=manual --set nr-gain=60 --set nr-edge=60 --set nr-chroma=7 --set 'curve-y=0:0,0.5:0.56,1:1' --apply
~~~

export、preset、read 和 batch 都支持 --set 重复出现。export 和 batch 默认只预演，--apply 才写入。输出文件已存在或目录无效会报错。普通 JPEG 为 8 位，TIFF 为 16 位。本机样本成片为 9504×6336，JPEG 约 22 到 32 MB，TIFF 约 361 MB。色彩空间等导出偏好沿用 Edit 当前设置。

运行时不操作其他 Edit 窗口。export 会复制 ARW 到目标目录下的独立临时文件夹，再由 Edit 打开副本，校验成片后移动至目标路径。原 ARW 的字节不变，但 Edit 自身的最近文件、导出目录等偏好可能更新。导出失败时，IEDT 结束自己启动的 Edit，删除本次输入副本和未完成的临时成片，再按“静默模式与失败处理”一节的规则决定是否重试。只有清理失败或设置 `IEDT_KEEP_TEMP=1` 时，错误才附带临时目录路径。若输出目录不可写，先在 Edit 手动导出一次到本地固定磁盘。

## 版本与更新

Windows 与 macOS 版 CLI 的版本统一为 `1.0.0`。运行 `.\iedt.exe --version` 输出单独的版本号；`status` 的 `cliVersion` 也返回同一版本。

更新由安装根目录中的共享脚本 `creative_update.py` 处理，详细说明见 [UPDATE.md](UPDATE.md)。`update` 把项目 ID、当前版本和选项交给该脚本，继承标准输入、原样转发标准输出与标准错误，并返回脚本的退出码。共享脚本不存在、选项冲突或解释器不可用时返回退出码 2。

~~~powershell
.\iedt.exe update                         # 默认升级
.\iedt.exe update --check                 # 只检查
.\iedt.exe update --check --json          # 脚本的 JSON 输出
.\iedt.exe update --rollback              # 回滚上一版本
.\iedt.exe update --yes                   # 跳过确认
.\iedt.exe update --auto                  # 静默检查，仅在标准错误输出提醒
~~~

等价调用为 `python creative_update.py iedt 1.0.0 [--check|--rollback|--auto] [--json] [--yes]`。默认动作是升级；`--check`、`--rollback`、`--auto` 三选一，`--json` 与 `--yes` 可组合。选项顺序会统一为上面接口的顺序。

Windows 版运行更新时先找真实的 PATH Python，并跳过 WindowsApps 下的占位程序；随后检查 Conda 环境和常见的 Python 安装目录。可用环境变量 `IEDT_PYTHON` 指定 `python.exe` 的完整路径，指定后不会回退到其他解释器。更新脚本可以在 `iedt.exe` 正等待子进程时重命名并替换该文件；替换完成前不要并发启动另一次更新。macOS 版使用 `/usr/bin/env python3`，也可用 `IEDT_PYTHON` 指定路径。

自动检查仅在普通命令由交互终端启动（标准输入和标准输出都未重定向）且自动开关启用时运行。`CREATIVE_UPDATE_IEDT` 不区分大小写：未设置、空值以及 `0`、`false`、`no`、`off` 关闭自动检查；`1`、`true`、`yes`、`on`、`enable`、`enabled` 按根配置开启；其它非空字符串是更新源覆盖，同样开启自动模式，原值由共享脚本读取，IEDT 不修改。IEDT 在普通命令前调用 `creative_update.py iedt 1.0.0 --auto` 并等待完成。子进程的标准输入关闭、标准输出被静默丢弃，标准错误直接继承外层的真实终端，由共享脚本确认 TTY 后仅通过标准错误提醒；普通命令的标准输出 JSON 和退出码不变。`update`、`--version` 和帮助命令不触发自动检查；脚本不存在或 Python 不可用时静默跳过。重定向输出的脚本、AI 代理和 Flow 子进程不会触发自动检查。
## 显影参数

参数名大小写不敏感，整数范围按下列规则检查。写完后由 Sony 使用原生保存菜单重新导出设置，IEDT 将结果与请求逐项比较，不一致时以错误停止。返回中的 settings.raw 是 Sony 原始整数，look、exposure、wb、dro 是便于阅读的值。

| 参数 | 取值 | Sony XML 字段或实际行为 |
|---|---|---|
| look | ST PT NT VV VV2 FL IN SH BW SE | ColorModeByNum，按当前 RAW 可用外观检查 |
| exposure | -2 到 +2 EV，0.01 EV 步进 | Exposure＝EV×300 |
| wb | auto 或 2100 到 9900 K 整数 | 手动为 WhiteBalanceMode=2 与 ColorTemperature，auto 为 13 |
| dro | off、auto、0 到 150 | enableDRO 与手动 DROAnkle |
| contrast whites blacks highlights shadows hue saturation tint | -100 到 100 | Contrast、WhiteLevel、BlackLevel、HighlightLevel、ShadowLevel、Hue、Saturation、ColorRendering |
| fade fineness clarity | 0 到 100 | Fade、Fineness、Clarity |
| temperature-adjust | -500 到 500 | TemperatureAdjust，配合 wb 的手动色温使用 |
| sharpness overshoot undershoot threshold | -100 到 100 | ApConGain、OverShoot、UnderShoot、Threshold |
| radius center periphery | 0 到 100 | PeripheralIllumination 中的 CentralRadius、CentralStrength、PeripheralStrength |
| rotate tilt crop-width crop-height | 同 JPEG 表 | 原生旋转命令与修剪窗口，不进入 Sony XML，见“ARW 旋转、裁剪和倾斜” |
| distortion ca | on 或 off | DistortionCorrection、ColorAberrationCorrection，由 Edit 原生开关设置，开为 1 关为 2 |
| nr | off、auto、manual | off 保存 enableNR=0、NrOption=0，auto 保存 enableNR=1、NrOption=1，manual 保存 enableNR=1、NrOption=2 |
| nr-gain nr-edge | 0 到 100 的整数 | 分别写 nrGain、nrEdge，原始值＝2×(输入−50)，范围 -100 到 100 |
| nr-chroma | 0 到 10 的整数 | 写 nrChroma，原始值＝20×(输入−5)，范围 -100 到 100，步长 20 |

降噪滑块隐含手动模式。只给 nr-gain、nr-edge 或 nr-chroma 时自动选 manual。写 nr=auto 或 nr=off 时不能再带滑块。若显式写 nr=manual，可只切模式让 Sony 使用其默认滑块位置。上表换算是通过原生控件逐值设置后从 XML 回读得到的。例如 nr-gain=62 保存 nrGain=24，nr-chroma=8 保存 nrChroma=60。

曲线使用 curve-y、curve-r、curve-g、curve-b。每个参数以逗号分隔控制点，点内用冒号分隔 x:y。坐标须在 0 到 1，x 严格递增，IEDT 接受 2 到 16 个点。未指定的通道沿用模板或当前状态的曲线。

~~~powershell
.\iedt.exe export .test\source.ARW .test\curves.jpg --set look=FL --set 'curve-y=0:0,0.25:0.22,0.5:0.56,0.75:0.8,1:1' --set 'curve-r=0:0,0.5:0.53,1:1' --set 'curve-g=0:0,0.5:0.48,1:1' --set 'curve-b=0:0.02,0.5:0.54,1:1' --apply
~~~

普通基本调节仍走原生外观、白平衡、DRO 和曝光控件。出现以下任一情况时改走 Sony 原生 XML 路径：带 --preset 模板，或使用 tint、温度补偿、锐化、周边光量、降噪、曲线、镜头校正等高级字段。Sony 加载 XML 后，IEDT 再设置降噪模式、滑块和镜头校正开关，最后从 Edit 回存结果校验。镜头畸变与色差开关由原生控件写入，因为 Sony 会在 XML 载入时把这两项归一化。Sony 也会归一化 EffectMode 等内部字段，返回值 extra.normalized 记录已允许的非请求归一化。

read 返回 settings.extra.curves、normalized 和 noise，以及全部 raw 整数。camera 表示沿用相机设置，无法从显影参数判断具体拍摄外观。原厂预设只是起点，不同 RAW、镜头和机型可用外观及效果可能不同。整数范围限制仍是 IEDT 的输入校验。曲线最大 16 点是本实现的边界，没有穷举 Sony 的真实控制点上限。复杂曲线、极端组合和其他机型应在首次生产使用前用一张副本核验成片。

## ARW 旋转、裁剪和倾斜

ARW 的 export、read 和 batch `--format jpg|tif` 接受与 JPEG 相同的 rotate、tilt、crop-width、crop-height。IEDT 在 Look、XML 模板、降噪和镜头校正之后，使用同一套原生旋转命令及“修剪和倾斜纠正”窗口设置几何，再保存 Sony 设置并核对其余参数。成片的像素按原始方向存储，旋转写入 EXIF orientation；IEDT 从 ARW 文件头读取相机方向，按 `原方向 + 顺时针角度` 核对成片 orientation，并按显示尺寸核对裁剪宽高。裁剪框居中，不支持 x/y 偏移。

~~~powershell
.\iedt.exe export .test\source.ARW .test\portrait.jpg --set look=FL --set rotate=90 --set tilt=25 --set crop-width=3000 --set crop-height=4500 --apply --silent
.\iedt.exe batch D:\Photos\RAW D:\Photos\Rotated --format tif --set rotate=180 --apply
~~~

Sony 设置 XML 不记录几何参数。带几何参数的 `preset` 与 `batch --format xml` 会报错退出，避免生成看似包含几何、实际没有的 XML。ARW `read` 额外返回 `geometry.requested=true` 及请求值，不代表从 Sony 回读。倾斜只校验滑条读数，没有单独做像素核对。

## JPEG 输入

中文 Edit 4.1.01.06121 打开由 source.ARW 导出的 JPEG 时，原生提示只允许图像旋转、周边光量、显示控制、色调曲线、修剪和倾斜纠正。Creative Look 列表为空且禁用，降噪滑条禁用，锐化面板隐藏。这三类参数仅对 ARW 开放。JPEG 的保存设置和 RAW 输出命令未打开对应对话框。

IEDT 接受 .jpg 和 .jpeg。单张支持 open、read、export 到新 JPEG。批处理用 --input jpeg --format jpg，输出到独立目录，默认仍只选 ARW。JPEG 批处理加 `--reuse` 可在同一 Edit 进程内连续处理整批，显著减少第二张起的启动开销。先关闭 Edit，确保其保存目录是已有本地文件夹。JPEG 会重新压缩，不能用 Sony XML、preset 或输出 TIFF。

| --set 参数 | JPEG 行为 |
|---|---|
| radius、center、periphery | 周边光量，0 到 100 整数，原生滑条回读 |
| curve-y、curve-r、curve-g、curve-b | 亮度及三色通道。2 到 16 点，首尾固定 0:0 和 1:1，横坐标间隔至少 0.05，各坐标在 0 到 1 之间 |
| rotate | 顺时针 0、90、180、270 度。按 EXIF 方向验证；支持方向 1–8，其中镜像方向 2/4/5/7 会先归一化临时副本 |
| tilt | -100 到 100 整数，单位 0.1°，25 表示 2.5° |
| crop-width、crop-height | 同时指定旋转后的裁剪框宽高，单位像素。位置沿用 Sony 默认，不支持 x/y 偏移 |
| display-highlights、display-shadows、display-gamut | 仅 JPEG read 可设 on/off，临时显示高光、阴影、超色域警示约 5 秒后恢复。不会写入成片 |

Sony Edit 4.1.01.06121 会按非镜像 EXIF 方向 3/6/8 正确显示和叠加旋转，但会把镜像方向 2/4/5/7 当作方向 1 处理。IEDT 因此只在渲染临时副本时识别这四种镜像方向，按 EXIF 显示语义翻转或转置像素、把 orientation 写为 1，再交给 Edit。该归一化使用 GDI+ 质量 100 额外编码一次，属于有损重编码；普通方向 1/3/6/8 不经过这一步。`read`、`export` 和 `batch` 共用此路径，`open --apply` 仍直接打开指定原件。

先调周边光量和曲线，再旋转、纠偏、裁剪。曲线使用 Edit 的原生面板，起始必须是恒等曲线。本机已实测主屏 250%（240 DPI）和副屏 150%（144 DPI）；Edit 为 system-DPI-aware，曲线注入坐标会按曲线面板所在显示器的有效 DPI 缩放，须让整个 Edit 窗口位于同一显示器内。其他缩放组合及跨显示器窗口尚未验证。保持面板展开，不要在执行中操作 Edit。只校验屏幕曲线经过请求点附近，存在像素量化误差。read 返回临时副本的滑条和菜单状态，曲线与几何值表示请求，无法还原 JPEG 之前的编辑历史。inspect 的 Width/Height 为存储尺寸，displayWidth/displayHeight 为应用 orientation 后的尺寸。

~~~powershell
.\iedt.exe read .test\input.jpg --set display-highlights=on --set display-gamut=on
.\iedt.exe export .test\input.jpg .test\new.jpg --set 'curve-y=0:0,0.5:0.6,1:1' --set rotate=90 --set tilt=25 --set crop-width=3200 --set crop-height=4800 --apply
.\iedt.exe batch D:\Photos\JPEG D:\Photos\Processed --input jpeg --format jpg --set center=30
.\batch.ps1 -Source D:\Photos\JPEG -Destination D:\Photos\Processed -JpegInput -Format jpg -Settings center=30
~~~

只需要 Sony 输出时，直接运行 batch 并加 --apply。

## 原厂预设

~~~powershell
# 保存当前或试调后的原厂 XML
.\iedt.exe preset .test\source.ARW .test\film.xml --set look=FL --set exposure=0.25 --set wb=4800 --set dro=60 --apply

# 在原厂 XML 基础上只改锐化与 Y 曲线，再存成新的 XML
.\iedt.exe preset .test\source.ARW .test\film-sharp.xml --preset .\.test\film.xml --set sharpness=25 --set 'curve-y=0:0,0.5:0.53,1:1' --apply

# 把 XML 作为模板实际显影
.\iedt.exe export .test\source.ARW .test\from-film.jpg --preset .\.test\film.xml --apply

# 不传任何 --preset，直接读取该 RAW 当前的原厂显影状态
.\iedt.exe read .test\source.ARW
~~~

preset 成功返回的 output 与 outputs 是保存的 XML 路径。该文件可由 Edit 的“编辑 → 图像处理设置 → 加载并应用设置”读取。IEDT 只写文件，不安装或修改 Sony 全局预设库。--preset FILE 只读入一次，文件须小于 1 MiB，XML 解析禁用 DTD 和外部实体。模板应从可信 Sony 导出文件取得。

## 原生批量作业

~~~powershell
.\iedt.exe batch 'D:\Photos\RAW' 'D:\Photos\Developed' --format jpg --preset .\VV-5500K.xml --set look=FL --set exposure=0.25 --set wb=4800 --set dro=60 --set nr=manual --set nr-gain=60 --set nr-edge=60 --set nr-chroma=7 --set 'curve-y=0:0,0.5:0.56,1:1'

# 加 --apply 正式执行。失败并修复占用后用同一条命令加 --resume 再执行
.\iedt.exe batch 'D:\Photos\RAW' 'D:\Photos\Developed' --format jpg --preset .\VV-5500K.xml --set look=FL --set exposure=0.25 --set wb=4800 --set dro=60 --set nr=manual --set nr-gain=60 --set nr-edge=60 --set nr-chroma=7 --set 'curve-y=0:0,0.5:0.56,1:1' --apply
.\iedt.exe batch 'D:\Photos\RAW' 'D:\Photos\Developed' --format jpg --preset .\VV-5500K.xml --set look=FL --set exposure=0.25 --set wb=4800 --set dro=60 --set nr=manual --set nr-gain=60 --set nr-edge=60 --set nr-chroma=7 --set 'curve-y=0:0,0.5:0.56,1:1' --apply --resume
~~~

batch 默认只取源目录当前层的 .ARW，按文件名不区分大小写排序，不递归子目录。目标名是原主文件名加所选扩展名。jpg 输出 8 位 JPEG，tif 输出 16 位 TIFF，xml 输出每张 RAW 经过校验的原厂设置。--preset 与 --set 对所有源图套用同一配方。xml 模式不渲染大图，仍会在 Edit 中逐张读取和应用。

作业状态保存在目标目录的 .iedt-batch.json。预览读取已有日志并列出稳定顺序的计划 outputs，不创建目录、日志或成片。新作业的 --apply 先核对全部输入、设置、目标和已有日志，再启动第一张。每张成功后立即写入完成状态、SHA-256、字节数、尺寸和位深。全部完成后才把作业标为 completed。终稿路径由 Edit 写入独立临时位置，校验后再移动到最终路径。日志采用写临时文件、刷新到磁盘、原子替换。批处理 --apply 持有按输出目录隔离的 `Local\IEDTJob_*` 作业锁（按联接点背后的真实目录计算）；默认模式每张只在调用 Edit 期间取得排队门禁 `Local\IEDTExport`，使用独立临时目录和退出即关闭的 Edit 进程。

### 不支持 Creative Look 的机身

ARW 批处理带 `--set look=...` 时，若某张 RAW 的外观下拉框（1302）只有 Creative Style 名称、没有任何 Creative Look 代码（如 ILCE-7M3 的“照相机设置、标准、生动……”），该张跳过 look，其余参数照常应用并回读校验（不校验 ColorModeByNum）。结果 JSON 顶层 `lookSkipped` 列出这些文件，对应项带 `lookSkipped: true`；无论是否设 `IEDT_TIMING`，标准错误都会写一行 `iedt-look-skip`（含下拉框选项）。下拉框含 Creative Look 但没有所选代码时，该张记为失败。加 `--strict-look` 恢复遇到即停的旧行为。带 `--preset` 模板的批次不跳过 look，该张记为失败并继续下一张，因为模板自带 ColorModeByNum，跳过 look 会写入未经核对的外观值。单张 read、export、preset 不跳过，报错会附带下拉框选项。允许跳过的批次指纹因此加入 `look-skip-unsupported-v1`，旧版生成的带 look 未完成批次需换新输出目录，不能直接 `--resume`。

ARW（TIFF16 或 JPEG 输出）和 JPEG 批处理都可显式加 `--reuse`，XML 模板批处理不支持，让整批复用同一个 Edit PID。主进程通过原生 57602 关闭当前文档并保留进程，下一张由新的启动存根转发进同一主窗。该模式在整批渲染期间持有一次导出锁，因此会放弃默认模式允许单张任务插入批次两张之间的机会；其它提交仍会排队，等整批退出后继续。任一张调参、渲染或关闭失败时，IEDT 会结束自己启动的原进程和转发存根，下一张在新进程中继续；不会保留带残留参数的会话供下一张使用。

~~~powershell
.\iedt.exe batch D:\Photos\JPEG D:\Photos\Reused --input jpeg --format jpg --reuse --set center=30 --apply
~~~

单张失败不会停掉整批。该张按 `IEDT_RETRIES` 重试后仍失败时记为 failed，标准错误写一行 `iedt-batch`，然后继续下一张。全部处理完后仍退出 2，`error` 给出失败数量和文件名，`failed` 列出全部失败文件，修好原因后用 `--resume` 只补做这些。以下情况立即停止，剩余保持 pending：连续 3 张失败；Edit 被占用、导出目录不在本地、菜单版本不符等影响所有照片的错误；加了 `--strict-look` 且机身没有所选外观；磁盘空间不足。

不完整的 ARW（例如从存储卡复制时中断）会被 Edit 导成全黑图片且不报错。IEDT 因此在启动 Edit 前核对文件里登记的图像数据是否都在，缺失时该张失败，计划和预览在 `damaged` 中提前列出。文件长度完整但内容损坏的情况查不出来。

不完整的 JPEG 会直接报错 `Incomplete JPEG`。批处理在开始前检查全部 JPEG 输入，有一张不完整就整批拒绝，移走或重新复制后再运行。批处理会跳过 `._` 开头的文件，它们是 Mac 在 U 盘等磁盘上留下的附属文件，不是照片。

预览和计划会返回 `disk`，含预计需要、可用字节数和 `ok`。估算包括全部未完成成片、一份输入副本和 512 MB 余量：TIFF16 按 ARW 记录的成片尺寸计算，JPEG 按每像素 0.75 字节估计（实测样本最高约 0.53）。空间不足时 `apply` 在占用计划前就拒绝，腾出空间后同一份计划仍可执行。开始后每张之前还会再查一次。批次日志被杀毒、索引等程序短暂占用时，最多重试约 10 秒。Edit 的导出目录在另一个盘时也会检查那个盘。

发生失败时退出非零，标准输出仍是单个 JSON，包含 partial=true、error、已提交的 outputs 以及每张状态。失败或运行中项目不会列入已提交 outputs。已完成的成片保持原样。--resume 只重试未完成项，不带 --apply 时仅预览，已完成项通过文件 SHA-256、尺寸、位深及格式重新校验，不再次渲染。相同命令对已完成作业再执行 --apply 或 --resume 也先校验全部产物，核验成功直接返回相同 outputs，不启动 Edit。同一次运行里刚核验过的成片，收尾时只比较大小和修改时间，有变化才重新读取；审批回执沿用批次日志里的哈希，条件相同。

作业身份绑定源文件名称和内容 SHA-256、规范化设置、模板语义、输出格式、本机 Edit 版本和 Edit.exe 哈希。源图内容改变、增加删除源图、更换设置或升级 Edit 后不能接到旧日志。当前指纹尚未绑定 iedt.exe 自身的哈希；若 JPEG 批次含镜像 EXIF，指纹会额外加入 `jpeg-normalize-mirrored-v1`，因此旧版对这类输入生成的日志不会被复用，需换新输出目录。不含镜像输入的已有 JPEG 批次保持原指纹。已完成或被外部修改的产物会被哈希校验发现并报告。若运行中断后最终路径突然出现日志中未记录的文件，IEDT 保留该文件并停止，需要人工检查或移走。恢复中断作业时，若目标属于不同配置或缺少日志，会拒绝合并。需要新配方时换一个空目标目录。源目录和输出目录的位置不参与比对：整个文件夹改名或经联接点访问后仍可续跑和复核，已完成的成片按哈希在新位置核验。

~~~powershell
# PowerShell 包装器转发同一原生批处理，并支持可选的后处理 Flow
$job = @{
    Source = 'D:\Photos\RAW'
    Destination = 'D:\Photos\Developed'
    Format = 'jpg'
    Preset = '.\VV-5500K.xml'
    Settings = 'look=FL','exposure=0.25','nr=manual','nr-gain=60','curve-y=0:0,0.5:0.56,1:1'
}
.\batch.ps1 @job -Apply
# 仅在中断后使用同一配方恢复
# .\batch.ps1 @job -Apply -Resume
# JPEG 吞吐优先：同一批复用 Edit 进程
# .\batch.ps1 @job -JpegInput -Format jpg -Reuse -Apply
~~~

batch.ps1 的 -Flow 可把每张成片交给 Adobe Flow 后处理，见“Adobe Flow 联动”。

## 审批计划（AI 与脚本调用）

export、preset、batch 的写入分三步：AI 先生成计划，由你批准，然后执行。批准有两种方式：你本人在终端运行 `approve` 并输入摘要前 6 位；或者你在对话里批准后，AI 运行 `approve 计划.json --code 摘要前6位` 记录（批准记录带 `"via":"chat"`）。两种方式都只批准这一份计划，执行一次即作废。stdin 被重定向的调用方（AI 代理、脚本、Flow 子进程）如果直接加 `--apply` 会被拒绝，退出码 2，什么都不执行。你在终端里直接输入的命令不受影响。

~~~powershell
# 1. AI 或你生成计划：只做预演，记录输入哈希，不启动 Edit
.\iedt.exe batch D:\Photos\RAW D:\Photos\Out --format jpg --set look=FL --set exposure=0.25 --silent --plan D:\plans\b1.json
# 2. 你本人在终端核对命令、参数、输入和输出列表，输入摘要前 6 位（或在对话里批准，由 AI 加 --code 记录）
.\iedt.exe approve D:\plans\b1.json
# 3. AI 或你执行：只能执行一次。不带 --apply 只预览批准状态，Flow 预览不会真的执行
.\iedt.exe apply D:\plans\b1.json --apply
~~~

- 计划文件只写一次，从不覆盖。它记录：完整命令和工作目录；预演结果；每个输入的 SHA-256；`--preset` 模板的哈希；Edit.exe 的版本和哈希；iedt.exe 的哈希。有效期 24 小时。
- `approve` 不带 `--code` 时只在交互控制台中运行（stdin 和 stdout 都不能重定向）。它先显示差异，再要求输入摘要前 6 位，然后写 `计划.json.approved`。
- `apply` 依次检查以下各项，任一项不符都会拒绝，并且不占用这份计划：
  - 计划文件的哈希与批准记录一致；
  - 计划未过期，也没有执行过；
  - 输入、模板、Edit 和 iedt.exe 与计划时一致。

  全部通过后，`apply` 用 CreateNew 写 `计划.json.applied` 占用这份计划，再在计划的工作目录中执行原命令加 `--apply`；`--silent` 照常生效。结束后回执写入状态和退出码。失败后不能重复执行同一份计划；批处理请用原命令加 `--resume --plan 新文件.json` 生成续跑计划，再单独批准。
- IEDT 只写新文件，从不改原片。`apply` 在回执 `计划.json.applied` 的 `created` 中记录本次新建的文件及其 SHA-256（执行前已存在的文件不计入；批处理还包括 `.iedt-batch.json`）。`iedt rollback 计划.json` 预览，加 `--apply` 把这些文件移到回收站，可从回收站还原；之后被改过的文件保留不动并在结果中列出。每份计划只能回滚一次，结果写入 `计划.json.rolledback`。
- `--flow`、`open`、`read` 不能生成计划。`IEDT_DIRECT_APPLY=1` 可以让可信脚本绕过门禁。你在终端里启动的 `adobe flow` 会把这个变量传给子进程；AI 启动的 Flow 不会。
- 这道门禁用来防止误操作和越权，不是安全边界：同一 Windows 用户下的任何程序都能伪造这些文件。没有你在对话里对该计划的明确批准，AI 代理不得运行 `approve`；不得手写 `.approved` 文件，也不得设置 `IEDT_DIRECT_APPLY`。

### 测试目录长期授权

只用于 iedt.exe 旁边的 `.test` 目录，其他目录不能授权。由本人在终端运行一次，输入屏幕上的随机码：

```powershell
.\iedt.exe trust
.\iedt.exe trust status
.\iedt.exe trust remove
```

授权记录写在 iedt.exe 旁边的 `iedt-trust.json`（已加入 .gitignore）。之后生成计划时，若计划文件、输入、输出路径、计划输出和模板全部位于 `.test` 内，且路径上没有联接点或符号链接，`--plan` 返回 `status: trusted`，`apply` 直接写入带 `"via":"trust"` 的批准记录再执行。哈希、漂移、过期和只执行一次的检查照常进行。任一路径在 `.test` 外，仍需 `approve`。`trust status` 和 `trust remove` 不要求交互终端。

## 静默模式与失败处理

read、export、preset 和 batch 可加 `--silent`，也可设置环境变量 `IEDT_SILENT=1`。经 `adobe iedt` 调用时适配器总是设为 1，想看到 Edit 界面时直接运行 `iedt.exe`。IEDT 会在当前窗口站下的私有桌面 `IEDT-Silent` 上重新启动自身，Edit 及其所有对话框都只出现在该桌面，不会显示在用户桌面上，也不会抢占焦点。标准输出、标准错误和退出码原样转发。status、inspect 和预览可以加该参数，结果与不加相同。open 会把 Edit 交给用户操作，`--flow` 会启动 Adobe 应用，两者都拒绝 `--silent`；如需联动，先静默导出，再单独运行 Flow。

~~~powershell
.\iedt.exe export .test\source.ARW .test\silent.jpg --set look=FL --set exposure=0.50 --apply --silent
$env:IEDT_SILENT = '1'
.\iedt.exe batch D:\Photos\JPEG D:\Photos\Out --input jpeg --format jpg --reuse --set center=30 --apply
$env:IEDT_SILENT = $null
~~~

静默运行仍需已登录的交互式会话，与可见模式一样逐张串行。Edit 是会话内单实例：静默任务运行时，用户双击打开的照片会被转交给隐藏的 Edit，用户看不到；同样，用户已打开 Edit 时任务会以 `Please close Sony Edit first` 失败。锁屏、远程桌面断开及 Windows 服务环境尚未验证。

两种模式都把 IEDT 启动的 Edit 放入“关闭即结束”的作业对象。静默模式下子 CLI 也在同一作业内。IEDT 因适配器超时、Ctrl+C 或被结束而退出时，Windows 会随之结束对应的 Edit，不会留下占用会话或看不见的进程。被强制结束的 IEDT 来不及清理，可能在输出目录旁留下 `iedt-随机编号` 输入副本，可以安全删除。

单张的调参、渲染或关闭失败后，IEDT 会清理本次临时文件，并在新 Edit 进程中自动重试。环境变量 `IEDT_RETRIES` 可设 0 到 3 次，默认 1。每次重试会在标准错误写一行 `iedt-retry`。以下情况不重试：Edit 已被其他会话占用、Edit 导出目录不在本地、菜单版本不符、当前 RAW 不支持所请求的外观，以及目标文件已经写出。批处理的每一张图共用这套规则，失败后仍可用 `--resume` 继续。

Creative Look 切换会最多尝试三次。每次都在 Sony 的同步调用返回前持续处理确认框，重新查找控件并回读选中项，最后仍以 XML 快照中的 ColorModeByNum 验收。`IEDT_TIMING=1` 时，标准错误的 `iedt-look` 记录每次尝试的选中值、确认次数和耗时。

## 多链路排队与并发

Sony Edit 4.1.01.06121 是单实例应用；实测重复启动安装版、保留同名的完整副本，或复制完整安装树及 Sony 的 `Roaming/Local/ProgramData` 运行状态并隔离 `APPDATA/LOCALAPPDATA/USERPROFILE` 后启动，都无法得到第二个并发 Edit。完整副本单独能进入真实主窗；但与另一实例并存时，无论安装版还是副本先启动，后启动者都只成为约 17–20 MB、无主窗的转发存根。通过 WSL2 透传启动或放到独立 Windows Desktop 也一样；Docker Linux 引擎、Windows Sandbox、Hyper-V VM 资产及第二账户凭据在当前环境不可用。IEDT 因此把并发放在提交、准备和作业调度层：

- 多条单张导出、批处理作业可以同时启动。所有实际编辑仍由一个排队门禁串行执行，避免两个进程操作同一个原生应用。
- 批处理的不同输出目录各有作业锁，可以并行校验输入、准备指纹、记录 Journal 和计算成片哈希；只有单张 `RunEdit` 占用 Edit 门禁。一个长批次执行中提交的单张导出，可在该批次两张之间得到执行，不必等整批结束。
- `--reuse` 是吞吐优先选项：整批持有一次 Edit 门禁并复用进程，不再允许中途插入。它不改变输出语义或批次指纹；已完成批次重放仍不占门禁、不启动 Edit。
- 同一输出目录的两个相同批次由作业锁串行。后到的进程等前一个完成后读取已提交 Journal，直接核验并幂等返回，不会重复渲染或覆盖成片。已完成批次的纯核验不占 Edit 门禁，可与其它渲染同时进行。
- 只读的 JPEG 输入校验允许共享读；成片完成检查与产物核验仍为独占读取。

排队默认上限为 1 小时。环境变量 `IEDT_QUEUE_TIMEOUT_MS` 可设 0 到 86400000 毫秒；设为 0 时恢复原有立即失败，返回 `{"error":"Busy"}`，正数超时会在错误中给出等待毫秒数。该变量只控制等待原生 Edit/作业锁的时间；Adobe 适配器的子进程总超时仍由 `IEDT_TIMEOUT_MS` 控制。

~~~powershell
# 两条独立导出可以同时提交；第二条自动等待并由 Edit 门禁串行渲染
Start-Process .\iedt.exe -ArgumentList @('export','D:\Photos\001.ARW','D:\Photos\001.jpg','--set','look=FL','--apply') -WindowStyle Hidden
Start-Process .\iedt.exe -ArgumentList @('export','D:\Photos\002.ARW','D:\Photos\002.jpg','--set','look=FL','--apply') -WindowStyle Hidden

# 希望竞争失败立即返回 Busy 而不是排队 1 小时
$env:IEDT_QUEUE_TIMEOUT_MS = '0'
~~~

## Adobe Flow 联动

可选功能，需要另行安装 Adobe Creative CLI。它的 `adobe-creative-cli` 文件夹与本项目并列时自动找到，其他位置用环境变量 `IEDT_ADOBE` 指定 `adobe.exe`。`export` 加 `--flow 计划.json` 后，IEDT 在导出成功时调用 `adobe.exe flow 计划.json --set input=成片完整路径`，计划需在 `vars` 中声明 `input`。不使用 Flow 时无需安装。

## 性能计时

设置环境变量 `IEDT_TIMING=1`（其他非空值除 `0` 外也启用，`0` 或未设置关闭）后，每次由 `RunEdit` 启动 Edit 都会在结束时向标准错误写一行分段耗时，标准输出仍只有原来的 JSON，批量则每张一行。默认不输出计时，也不写日志文件。

~~~powershell
$env:IEDT_TIMING = '1'
.\iedt.exe export .test\source.ARW .test\timed.jpg --set look=FL --set exposure=0.50 --set wb=4800 --set dro=60 --apply 2> .test\timed.stderr.log
Get-Content .test\timed.stderr.log
$env:IEDT_TIMING = $null
~~~

日志前缀是 `iedt-timing `，后接 JSON，含 `command`、`pid`、`ok`、`totalMs`、`phases` 和失败时的 `error`。`phases` 按顺序记录 `prepare`、`launch`、`settle`、`tune`、`saveOpen`、`saveFill`、`render`、`close`；只读命令和 `preset` 没有另存阶段。该开关只用于观察耗时，不影响批处理指纹或输出内容。

## 验证范围与限制

实测机身是 ILCE-7RM5 和 ILCE-7M3，其他机身和镜头未验证。

此实现依赖中文 Edit 4.1.01.06121 的窗口、菜单和控件编号。换版本或语言后可能需要更新。Sony 的 JPEG 编码含非确定性字节，同一 RAW 两次导出可能大小不同或哈希不同，因此批量幂等采用记录成片哈希而非要求重渲染字节一致。参数组合的全量像素对照覆盖整套高级显影，不代表为每个滑块单独做统计意义上的画质测试。镜头校正的可用性依镜头档案和相机元数据变化。首次使用新机型、镜头或极端设置时，先保留原厂模板，用一张副本检查成片和 settings.raw。

## 锁屏运行

导出期间 IEDT 会阻止电脑因闲置而睡眠，屏幕仍可关闭或锁定，进程结束后恢复系统设置。插电锁屏实测通过，屏幕关闭后 6 张批次照常完成；电池供电未测。`read`、`preset`、Lightroom 和 Adobe Flow 没有这项保护。手动睡眠、合盖和重启不受影响。
