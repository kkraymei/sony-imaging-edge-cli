# Sony Imaging Edge CLI (IEDT)

**在 Sony Edit 里调好一张，再把同一套原厂 XML 预设用于整批 ARW。** 可先预览输入、参数和输出路径，导出 JPEG 或 16 位 TIFF，中断后按批次记录续跑。

Batch-develop Sony ARW files with Sony Imaging Edge Desktop Edit. Reuse XML presets, preview adjustments and resume interrupted exports. Silent mode still requires the installed desktop app.

[Windows x64 下载 / Release](https://github.com/kkraymei/sony-imaging-edge-cli/releases/latest) · [macOS 构建](mac/README.md) · [命令与参数 / Commands](README-details.md) · [Sony 控件](SONY-CONTROLS.md)

**关联项目 / Related CLIs** · [Adobe Creative CLI](https://github.com/kkraymei/adobe-creative-cli) · [DJI Studio CLI](https://github.com/kkraymei/dji-studio-cli) · [Affinity Creative CLI](https://github.com/kkraymei/affinity-creative-cli)

![两种输出示意，16 位 TIFF 用于精修，8 位 JPEG 用于审片。Two Sony Edit export paths.](docs/overview.svg)

## 第一次显影 / First batch

Windows 用户下载并完整解压 ZIP，安装 Sony Imaging Edge Desktop Edit，关闭已打开的 Edit 窗口。建议在交互式桌面上先用一张 ARW 副本测试。macOS 提供独立的[源码构建说明](mac/README.md)。

On Windows, extract the ZIP, install Sony Edit and close existing Edit windows. Test a copy of one ARW first. The Windows implementation was tested with Chinese-language Edit `4.1.01.06121` and files from the ILCE-7RM5 and ILCE-7M3. Other versions, languages or cameras require verification.

| 需求 / Task | 对应功能 / Tools |
| --- | --- |
| 延续之前的色调 | `--preset` 复用原厂 XML，`--set` 调整曝光、白平衡、创意外观、降噪和曲线等参数 |
| 先检查再显影 | `read` 检查参数，`batch` 默认预演。批处理默认只读源目录当前层的 ARW |
| 在脚本里执行 | `--plan` 记录输入与配方，`approve` 核对，`apply` 执行。计划有效期 24 小时，只能使用一次 |
| 批次中断 | 先核对已有成片并处理文件占用，用 `--resume` 预演剩余项目 |
| 交给后期 | [Adobe Flow 示例](sony.flow.json) · [批处理示例](batch.flow.json) · [配套视频工具](https://github.com/kkraymei/dji-studio-cli) |

## 选择输出 / Choose an output

| 输入 / Input | 输出 / Output | 用途 / Use |
| --- | --- | --- |
| ARW | 16-bit TIFF | Lightroom Classic 调色，Photoshop 或 Affinity 精修 / Grade in Lightroom Classic and retouch in Photoshop or Affinity |
| ARW | 8-bit JPEG | 快速审片或分享 / Review or sharing |
| ARW | XML | 保留显影参数 / Save development settings |
| JPEG | JPEG | 批量调整，会再次压缩 / Batch adjustments with recompression |

## 先预览一批照片 / Preview a batch

Windows 示例。将路径换成已有的源目录和独立的空输出目录。第二条命令省略了 `--apply`，只预览批次。

Windows example. Substitute an existing source folder and a separate, empty destination. The second command previews the batch without `--apply`.

```powershell
.\iedt.exe status
.\iedt.exe batch "D:\Harbour\RAW" "D:\Harbour\TIFF" --format tif --silent
```

## 联动工作流 / From camera to catalog

1. **Sony Edit** · 要执行批次，在预览命令后加 `--plan "D:\Harbour\develop.json"` 生成计划，核对输入、预设和输出。批准后执行。遇到中断，先检查已完成项，再用 `--resume` 规划续跑。
2. **Adobe Flow** · 可用 `adobe iedt status` 检查联动。将 IEDT 返回的 `outputs` 与预期数量对照。批次完整后，按 [Adobe Creative CLI](https://github.com/kkraymei/adobe-creative-cli) 中的示例另建 Lightroom 导入计划，导入后保留 TIFF 原位。
3. **Affinity（Windows）** · 若要在 Affinity 中精修，先用下方命令预览打开 TIFF 或 JPEG 的计划。核对文件路径和目标应用后，按 Affinity CLI 的提示批准。
4. **DJI Studio** · 同一次拍摄还有视频时，可用 [DJI Studio CLI](https://github.com/kkraymei/dji-studio-cli) 制作粗剪。将选定照片和视频时间线分别导入 Premiere，制作图文片头或插入静帧。

**English**

1. **Sony Edit** · Append `--plan "D:\Harbour\develop.json"` to the preview command. Review the inputs, preset and destination before approving and applying the plan. If interrupted, check completed files before planning a retry with `--resume`.
2. **Adobe Flow** · Check the integration with `adobe iedt status`. Compare the returned `outputs` with the expected count. Once the batch is complete, follow the Lightroom import example in [Adobe Creative CLI](https://github.com/kkraymei/adobe-creative-cli). Keep the TIFF files in place after import.
3. **Affinity (Windows)** · To retouch an exported TIFF or JPEG in Affinity, preview the request with the command below. Check the file path and target app before approving it in Affinity CLI.
4. **DJI Studio** · For video from the same shoot, prepare a rough cut with [DJI Studio CLI](https://github.com/kkraymei/dji-studio-cli). Import the selected stills and the video timeline separately into Premiere to build a title sequence or add cutaways.

### Affinity 打开预览 / Preview opening a file in Affinity

在 `affinity.exe` 所在目录运行，将示例路径换成已导出的文件。此命令只生成计划，不会打开图片。

Run this from the folder containing `affinity.exe` and substitute an exported file. The command only previews the request.

```powershell
.\affinity.exe open --product unified --file "D:\Harbour\TIFF\DSC0001.tif"
```

---

[第三方许可声明 / Third-party notices](THIRD_PARTY_NOTICES.md)

## Version 1.0.0 / v1.0.0

- Windows and macOS CLI sources, build scripts, version reporting and the optional verified update-helper integration.
- Windows: build with PowerShell 7 and the .NET Framework C# compiler: `./build.ps1`; check `./iedt.exe --version`.
- macOS: see [macOS instructions](mac/README.md).
- [Detailed command reference](README-details.md), [offline testing](DEVELOPMENT.md), [update configuration](UPDATE.md).

Native Sony RAW rendering still requires an installed Sony Edit desktop application; headless native RAW development is not claimed. Host-dependent operations and macOS live behavior require platform-specific verification.
