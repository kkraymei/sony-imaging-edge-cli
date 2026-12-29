# Sony Imaging Edge CLI (IEDT)

用 Sony Imaging Edge Desktop Edit 批量显影 ARW、处理 JPEG、复用原厂 XML 预设，并续跑中断的批次。需要安装 Sony Edit。静默模式仍依赖桌面应用。

Use Sony Imaging Edge Desktop Edit to develop ARW files, process JPEGs, reuse Sony XML presets and resume interrupted batches. Install Sony Edit first. Silent mode still relies on the desktop app.

**照片后期 / Photo editing** · [Adobe Creative CLI](https://github.com/kkraymei/adobe-creative-cli) · [Affinity Creative CLI](https://github.com/kkraymei/affinity-creative-cli)

**配套视频 / Companion video** · [DJI Studio CLI](https://github.com/kkraymei/dji-studio-cli)

## 选择输出 / Choose an output

| 输入 / Input | 输出 / Output | 用途 / Use |
| --- | --- | --- |
| ARW | TIFF | Lightroom Classic 调色，Photoshop 或 Affinity 精修 / Grade in Lightroom Classic and retouch in Photoshop or Affinity |
| ARW | JPEG | 快速审片或分享 / Review or sharing |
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
