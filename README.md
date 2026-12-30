# Open CSV in Excel

<img src="Resources/AppIcon.png" alt="Open CSV in Excel app icon" width="128">

**[下载 macOS 安装包 · Download for Mac (v0.2.0 ZIP)](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/download/v0.2.0/Open-CSV-in-Excel-0.2.0.zip)** · [版本说明 / Release notes](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/tag/v0.2.0)

macOS 13+ · Apple silicon & Intel · Microsoft Excel for Mac

[简体中文](#简体中文) · [English](#english)

## 简体中文

Open CSV in Excel 是一个 Finder 小工具，仅用于在 Microsoft Excel for Mac 中打开 CSV 文件。需要 macOS 13 或更新版本及已安装的 Excel。应用默认在原路径把可写且需要转换的 CSV 转为带 BOM 的 UTF-8，再交给 Excel 打开。直接启动可查看帮助。处理结束后应用退出。

### 安装

请下载下方的应用安装包。GitHub 自动生成的 `Source code` 压缩包只含源码。

- [下载 Open-CSV-in-Excel-0.2.0.zip](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/download/v0.2.0/Open-CSV-in-Excel-0.2.0.zip)，解压后将 **Open CSV in Excel.app** 拖到「应用程序」或 `~/Applications`。发布包适用于 Apple 芯片和 Intel Mac，使用临时签名（ad-hoc），未经 Apple 公证。如果 macOS 阻止打开，请按 Apple 的指引核实来源后处理提示。[Apple 的应用打开指引](https://support.apple.com/zh-cn/102445)
- 从源码一键安装可运行 `./scripts/install.sh`。脚本构建本机架构的应用，验证签名后复制到 `~/Applications`。如已有 Open CSV in Excel 安装，脚本会保留旧版本的备份。构建需要 Swift 5.9 或更新版本和 macOS SDK。

从 CSV Helper 升级时，可在确认新版可用后手动移除旧的 `CSV Helper.app`。如有需要，可在 Finder 重新选择默认打开方式。应用沿用 bundle ID `com.sorcerer-ma.csv-helper` 和原副本目录，已有副本可继续使用。现在的内部可执行文件和 Swift 模块为 `OpenCSVInExcel` 和 `OpenCSVInExcelCore`。构建和安装脚本支持替换已验签、仍使用旧可执行文件名的 0.1.1 产物。

### 在 Finder 中使用

1. 在 Finder 选中一个或多个 `.csv` 文件，右键选择「打开方式」→「Open CSV in Excel」。若菜单中尚未列出应用，选择「其他…」后定位到 **Open CSV in Excel.app**。也可以把选中的文件拖到应用图标上。
2. 如果不同编码能有效解码出不同文字，查看预览并为该文件选择编码。取消只跳过该文件。
3. Excel 通常打开原路径。若源文件或所在目录不可写且需要转换，应用会将转换副本交给 Excel，交接成功后提示原文件位置。编辑后可用「文件」→「另存为」或「保存副本」，选择自己的目录及 `.xlsx` 或 CSV UTF-8 格式。

支持有或无 BOM 的 UTF-8、带 BOM 的 UTF-16 LE/BE、GB18030、GBK 和 Big5。应用拒绝可检测的损坏编码和二进制内容，完整保留文字、分隔符以及 CRLF、LF 或 CR 换行。无 BOM 的数据可能同时符合多种编码。若解码结果完全相同，只显示一个候选。任何编码检测都无法单靠字节识别伪装成有效文本的二进制。

已经是合法 UTF-8 BOM 的文件直接打开。无 BOM 的 UTF-8 选定后只在原字节前加 BOM。转换后的原件通过同目录原子替换写入，保留所有者、权限、创建及修改等时间、访问控制列表和扩展属性（含隔离属性）。

取消、损坏文件、Excel 无法启动时均不改写原件。在删除换出的原件前，应用通过已打开的描述符复核身份、内容、访问控制列表和扩展属性。发现可检测的并发变更时会停止或回滚。只有能核实两边的文件身份才尝试回滚。无法安全回滚时，原路径的内容可能已改变，请先不要继续保存。应用会优先报告已核实的原件位置，或标出需要手动检查的隐藏文件。隐藏文件的身份和内容未经核实。可写的多硬链接文件会被拒绝原位转换。文件系统须支持原子交换。macOS 的交换接口无法同时指定预期文件身份。文件锁只约束采用相同锁协议的程序，其他程序若在替换成功后继续通过旧描述符写入，改动不会进入新路径。Excel 拒绝打开时，已完成的原位转换会保留并在错误中标明。

只读回退副本在 `~/Library/Application Support/CSV Helper Copies/` 内使用独立目录，保留原文件名。使用回退时，应用可清理已超过 7 天、尚未交给 Excel 且文件身份与元数据仍匹配的暂存副本。已交给 Excel 或无法确认状态的副本会保留。确认 Excel 已关闭并将需要的文件另存后，可以手动移除不需要的副本。

### 设置或恢复默认打开方式

在 Finder 选择一个 `.csv`，按 **⌘I** 打开「显示简介」，展开「打开方式」。选择 **Open CSV in Excel**，点击「全部更改…」并确认，即可将同类文件默认交给 Open CSV in Excel。恢复时在同一位置选择 **Microsoft Excel** 或先前使用的应用，再点击「全部更改…」。需要卸载时，先恢复默认打开方式，再将 **Open CSV in Excel.app** 移到废纸篓。[Apple 的文件打开方式指引](https://support.apple.com/zh-cn/guide/mac-help/mh35597/mac)

### 构建和测试

- `swift test --disable-xctest` 使用带有 Swift 6 的 Xcode 和 Swift Testing 运行模拟数据测试。应用以 Swift 5 语言模式编译。
- `./scripts/build.sh` 在 `dist/` 生成已验证签名的 `Open CSV in Excel.app` 和 `Open-CSV-in-Excel-0.2.0.zip`。设置 `OPEN_CSV_IN_EXCEL_UNIVERSAL=1` 可同时构建 Apple 芯片和 Intel 版本。
- GitHub Actions 运行测试并构建。标签 `v0.2.0` 会发布对应版本的未公证 ZIP。

## English

Open CSV in Excel is a Finder utility specifically for opening CSV files in Microsoft Excel for Mac. It requires macOS 13 or later and an installed copy of Excel. By default, it converts writable CSV files that need conversion to UTF-8 with a byte-order mark at their original path before opening them in Excel. Launch the app directly to see help. It quits when it finishes handling your files.

### Install

Use the app ZIP below. GitHub’s automatic `Source code` archives only contain the source files.

- [Download Open-CSV-in-Excel-0.2.0.zip](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/download/v0.2.0/Open-CSV-in-Excel-0.2.0.zip), extract it, and move **Open CSV in Excel.app** to Applications or `~/Applications`. The release runs on Apple silicon and Intel. It is ad-hoc signed and distributed without Apple notarization. If macOS blocks it, verify the source and follow Apple’s instructions. [Apple’s guide to opening apps](https://support.apple.com/en-us/102445)
- To install from source, run `./scripts/install.sh`. It builds and verifies a native app before copying it to `~/Applications`. It keeps a backup of any previous Open CSV in Excel installation. Building requires Swift 5.9 or later and the macOS SDK.

When upgrading from CSV Helper, you can remove the old `CSV Helper.app` after confirming the new app works. Re-select the default app in Finder if needed. The bundle ID `com.sorcerer-ma.csv-helper` and copy directory stay the same so existing copies remain available. The internal executable and Swift modules now use `OpenCSVInExcel` and `OpenCSVInExcelCore`. The build and install scripts can replace verified 0.1.1 artifacts that still use the previous executable name.

### Use from Finder

1. Select one or more `.csv` files in Finder, Control-click, and choose **Open With → Open CSV in Excel**. If needed, choose **Other…** and locate **Open CSV in Excel.app**. You can also drop the selection on the app icon.
2. When several encodings yield different valid text, review the previews and choose an encoding. Cancel skips that file.
3. Excel normally opens the original path. If conversion is needed and the file or its folder is read-only, the app hands a converted copy to Excel and identifies the original after Excel accepts the request. To keep edits separately, use **File → Save As** or **Save a Copy** and choose `.xlsx` or CSV UTF-8.

Supported encodings are UTF-8 with or without a BOM, UTF-16 LE/BE with a BOM, GB18030, GBK, and Big5. Detectable malformed data and binary files are rejected. Text, delimiters, and CRLF, LF or CR line endings are preserved. A file without a BOM can match multiple encodings. Identical decoded text is offered as a single result. Byte-based detection cannot identify binary data that happens to look like valid text.

Valid UTF-8 files that already have a BOM open directly. For UTF-8 without a BOM, conversion adds the BOM ahead of the original bytes. In-place conversion uses an atomic replacement in the same folder and preserves ownership, permissions, creation and modification times, access controls, and extended attributes including quarantine.

Cancellation, invalid data, or failure to launch Excel leaves the file unchanged. Before removing the displaced original, the app uses held file descriptors to recheck identity, contents, access controls, and extended attributes. Detectable concurrent changes stop or roll back conversion. Rollback requires both file identities to be verified. If rollback cannot proceed safely, the contents at the original path may have changed. Check the files before saving again. The app reports a verified original location when available, or points to a hidden file for manual inspection whose identity and contents could not be verified. Writable files with multiple hard links are rejected for in-place conversion. The filesystem must support atomic exchanges. macOS cannot make the exchange conditional on file identity. File locks are advisory, and writes through another app’s old descriptor after a successful replacement do not reach the new path. If Excel rejects the open request, completed conversions remain in place and are identified in the error.

Read-only fallback copies keep their original names in private, separate directories under `~/Library/Application Support/CSV Helper Copies/`. When using the fallback, the app can remove staging copies over seven days old if they have yet to be handed off and their identity and metadata still match. Copies passed to Excel and copies with uncertain status are kept. After closing Excel and saving any work you want to keep, you can delete copies you no longer need.

### Set or restore the default app

Select a `.csv` in Finder, press **⌘I** for **Get Info**, and expand **Open with**. Select **Open CSV in Excel**, click **Change All…**, and confirm. To restore your previous choice, select **Microsoft Excel** or your previous app in the same menu and click **Change All…** again. To uninstall, restore the default first, then move **Open CSV in Excel.app** to the Trash. [Apple’s Finder file association guide](https://support.apple.com/en-us/guide/mac-help/mh35597/mac)

### Build and test

- `swift test --disable-xctest` runs synthetic test fixtures using Xcode with Swift 6 and Swift Testing. The application compiles in Swift 5 language mode.
- `./scripts/build.sh` places the signature-verified `Open CSV in Excel.app` and `Open-CSV-in-Excel-0.2.0.zip` in `dist/`. Set `OPEN_CSV_IN_EXCEL_UNIVERSAL=1` for an Apple silicon and Intel build.
- GitHub Actions tests and builds the app. The `v0.2.0` tag publishes that version’s ZIP without Apple notarization.

MIT © 2026 sorcerer-ma
