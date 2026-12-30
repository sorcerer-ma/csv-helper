# Open CSV in Excel

<img src="Resources/AppIcon.png" alt="Open CSV in Excel app icon" width="128">

**[下载 macOS 安装包 · Download for Mac (v0.2.2 ZIP)](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/download/v0.2.2/Open-CSV-in-Excel-0.2.2.zip)** · [版本说明 / Release notes](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/tag/v0.2.2)

macOS 13+ · Apple silicon & Intel · Microsoft Excel for Mac

[简体中文](#简体中文) · [English](#english)

## 简体中文

Open CSV in Excel 是一个 Finder 小工具，仅用于在 Microsoft Excel for Mac 中打开 CSV 文件。需要 macOS 13 或更新版本及已安装的 Excel。需要转换的 CSV 会优先在原路径转为带 BOM 的 UTF-8，再交给 Excel 打开。直接启动可查看帮助。处理结束后应用退出。

### 安装

0.2.2 修复了首次打开 Finder 复制的 CSV 时，由 macOS 更新来源属性或最近使用时间引起的文件变更误报。GitHub 自动生成的 `Source code` 压缩包只含源码。

- [下载 Open-CSV-in-Excel-0.2.2.zip](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/download/v0.2.2/Open-CSV-in-Excel-0.2.2.zip)，解压后将 **Open CSV in Excel.app** 拖到「应用程序」或 `~/Applications`。发布包适用于 Apple 芯片和 Intel Mac，使用临时签名（ad-hoc），未经 Apple 公证。如果 macOS 阻止打开，请按 Apple 的指引核实来源后处理提示。[Apple 的应用打开指引](https://support.apple.com/zh-cn/102445)
- 从源码一键安装可运行 `./scripts/install.sh`。脚本构建本机架构的应用，验证签名后复制到 `~/Applications`。如已有 Open CSV in Excel 安装，脚本会保留旧版本的备份。构建需要 Swift 5.9 或更新版本和 macOS SDK。

从 CSV Helper 升级时，可在确认新版可用后手动移除旧的 `CSV Helper.app`。如有需要，可在 Finder 重新选择默认打开方式。应用沿用 bundle ID `com.sorcerer-ma.csv-helper` 和原副本目录，已有副本可继续使用。现在的内部可执行文件和 Swift 模块为 `OpenCSVInExcel` 和 `OpenCSVInExcelCore`。构建和安装脚本支持替换已验签、仍使用旧可执行文件名的 0.1.1 产物。

### 在 Finder 中使用

1. 在 Finder 选中一个或多个 `.csv` 文件，右键选择「打开方式」→「Open CSV in Excel」。若菜单中尚未列出应用，选择「其他…」后定位到 **Open CSV in Excel.app**。也可以把选中的文件拖到应用图标上。
2. 如果不同编码能有效解码出不同文字，查看预览并为该文件选择编码。取消只跳过该文件。
3. Excel 通常打开原路径。需要转换时，如果源文件或目录不可写，应用会将转换副本交给 Excel，交接成功后提示原文件位置。编辑后可用「文件」→「另存为」或「保存副本」，选择自己的目录及 `.xlsx` 或 CSV UTF-8 格式。

支持有或无 BOM 的 UTF-8、带 BOM 的 UTF-16 LE/BE、GB18030、GBK 和 Big5。应用拒绝可检测的损坏编码和二进制内容，完整保留文字、分隔符以及 CRLF、LF 或 CR 换行。无 BOM 的数据可能同时符合多种编码。若解码结果完全相同，只显示一个候选。任何编码检测都无法单靠字节识别伪装成有效文本的二进制。

已经是合法 UTF-8 BOM 的文件直接打开。无 BOM 的 UTF-8 选定后只在原字节前加 BOM。应用通过已核实的文件描述符将转换结果直接写回同一个普通文件，保留文件身份，沿用原件上的所有者、权限、访问控制列表和扩展属性。修改时间随写入更新，macOS 管理的属性由系统处理。

取消、损坏文件或 Excel 不可用时不改写原件。写入前，应用锁定文件并复核身份和内容，在同目录的私有隐藏文件夹中同步并校验原始字节备份。备份失败会停止写入。写入成功后同步并逐字节校验，再清理备份。写入失败时，只有确认原路径仍指向同一文件，且当前内容与应用已写入的状态一致，才尝试恢复。检测到冲突或无法确认恢复时，应用保留备份，能核实位置时会显示完整路径。请先检查原件和备份，再继续保存。可写的多硬链接文件会被拒绝转换。直接写入并非原子操作，其他程序若忽略文件锁，仍可能在转换期间读取或写入。中断后可在原件旁的 `.open-csv-in-excel-…` 隐藏文件夹内查找 `original.csv.bak`。Excel 拒绝打开时，已完成的转换会保留并在错误中标明。

回退副本在 `~/Library/Application Support/CSV Helper Copies/` 内使用独立目录，保留原文件名及原件的隔离属性（如有）。原件的权限和扩展属性留在原件上。I/O 错误或检测到并发改动时会报错。使用回退时，应用可清理已超过 7 天、尚未交给 Excel 且文件身份与元数据仍匹配的暂存副本。已交给 Excel 或无法确认状态的副本会保留。确认 Excel 已关闭并将需要的文件另存后，可以手动移除不需要的副本。

### 设置或恢复默认打开方式

在 Finder 选择一个 `.csv`，按 **⌘I** 打开「显示简介」，展开「打开方式」。选择 **Open CSV in Excel**，点击「全部更改…」并确认，即可将同类文件默认交给 Open CSV in Excel。恢复时在同一位置选择 **Microsoft Excel** 或先前使用的应用，再点击「全部更改…」。需要卸载时，先恢复默认打开方式，再将 **Open CSV in Excel.app** 移到废纸篓。[Apple 的文件打开方式指引](https://support.apple.com/zh-cn/guide/mac-help/mh35597/mac)

### 构建和测试

- `swift test --disable-xctest` 使用带有 Swift 6 的 Xcode 和 Swift Testing 运行模拟数据测试。应用以 Swift 5 语言模式编译。
- `./scripts/build.sh` 在 `dist/` 生成已验证签名的 `Open CSV in Excel.app` 和 `Open-CSV-in-Excel-0.2.2.zip`。设置 `OPEN_CSV_IN_EXCEL_UNIVERSAL=1` 可同时构建 Apple 芯片和 Intel 版本。
- GitHub Actions 运行测试并构建。发布标签对应的 ZIP 未经 Apple 公证。

## English

Open CSV in Excel is a Finder utility specifically for opening CSV files in Microsoft Excel for Mac. It requires macOS 13 or later and an installed copy of Excel. It tries to convert CSV files that need conversion to UTF-8 with a byte-order mark at their original path before opening them in Excel. Launch the app directly to see help. It quits when it finishes handling your files.

### Install

Version 0.2.2 fixes false file-change warnings when macOS updates provenance or the last-used date on the first open of a CSV copied in Finder. GitHub’s automatic `Source code` archives contain the source files.

- [Download Open-CSV-in-Excel-0.2.2.zip](https://github.com/sorcerer-ma/open-csv-in-excel-mac/releases/download/v0.2.2/Open-CSV-in-Excel-0.2.2.zip), extract it, and move **Open CSV in Excel.app** to Applications or `~/Applications`. The release runs on Apple silicon and Intel. It is ad-hoc signed and distributed without Apple notarization. If macOS blocks it, verify the source and follow Apple’s instructions. [Apple’s guide to opening apps](https://support.apple.com/en-us/102445)
- To install from source, run `./scripts/install.sh`. It builds and verifies a native app before copying it to `~/Applications`. It keeps a backup of any previous Open CSV in Excel installation. Building requires Swift 5.9 or later and the macOS SDK.

When upgrading from CSV Helper, you can remove the old `CSV Helper.app` after confirming the new app works. Re-select the default app in Finder if needed. The bundle ID `com.sorcerer-ma.csv-helper` and copy directory stay the same so existing copies remain available. The internal executable and Swift modules now use `OpenCSVInExcel` and `OpenCSVInExcelCore`. The build and install scripts can replace verified 0.1.1 artifacts that still use the previous executable name.

### Use from Finder

1. Select one or more `.csv` files in Finder, Control-click, and choose **Open With → Open CSV in Excel**. If needed, choose **Other…** and locate **Open CSV in Excel.app**. You can also drop the selection on the app icon.
2. When several encodings yield different valid text, review the previews and choose an encoding. Cancel skips that file.
3. Excel normally opens the original path. When conversion is needed, the app uses a copy if the file or its folder is read-only. It identifies the original after Excel accepts the request. To keep edits separately, use **File → Save As** or **Save a Copy** and choose `.xlsx` or CSV UTF-8.

Supported encodings are UTF-8 with or without a BOM, UTF-16 LE/BE with a BOM, GB18030, GBK, and Big5. Detectable malformed data and binary files are rejected. Text, delimiters, and CRLF, LF or CR line endings are preserved. A file without a BOM can match multiple encodings. Identical decoded text is offered as a single result. Byte-based detection cannot identify binary data that happens to look like valid text.

Valid UTF-8 files that already have a BOM open directly. For UTF-8 without a BOM, conversion adds the BOM ahead of the original bytes. The app writes directly to the same regular file through a verified file descriptor. The file keeps its identity and existing ownership, permissions, access controls, and extended attributes. Writing updates the modification time. macOS manages its own attributes.

Cancellation, invalid data, or an unavailable Excel leaves the file unchanged. Before writing, the app locks the file, verifies its identity and contents, and syncs and verifies a byte-for-byte backup in a private hidden folder beside the original. If the backup fails, writing stops. After writing, the app syncs and verifies every byte before cleaning up the backup. On failure it attempts recovery only if the original path still identifies the same file and the current contents match what the app wrote. If the app detects a conflict or cannot verify recovery, it keeps the backup and shows its full path when it can verify the location. Check the original and backup before saving again. Writable files with multiple hard links are rejected. Direct writes are non-atomic, and other apps that ignore the lock can still read or write during conversion. After an interruption, look for `original.csv.bak` in a hidden `.open-csv-in-excel-…` folder beside the original. If Excel rejects the open request, completed conversions remain in place and are identified in the error.

Fallback copies keep their original names and any quarantine attribute in private, separate directories under `~/Library/Application Support/CSV Helper Copies/`. The original retains its permissions and extended attributes. I/O errors and detected concurrent changes are reported as errors. When using the fallback, the app can remove staging copies over seven days old if they have yet to be handed off and their identity and metadata still match. Copies passed to Excel and copies with uncertain status are kept. After closing Excel and saving any work you want to keep, you can delete copies you no longer need.

### Set or restore the default app

Select a `.csv` in Finder, press **⌘I** for **Get Info**, and expand **Open with**. Select **Open CSV in Excel**, click **Change All…**, and confirm. To restore your previous choice, select **Microsoft Excel** or your previous app in the same menu and click **Change All…** again. To uninstall, restore the default first, then move **Open CSV in Excel.app** to the Trash. [Apple’s Finder file association guide](https://support.apple.com/en-us/guide/mac-help/mh35597/mac)

### Build and test

- `swift test --disable-xctest` runs synthetic test fixtures using Xcode with Swift 6 and Swift Testing. The application compiles in Swift 5 language mode.
- `./scripts/build.sh` places the signature-verified `Open CSV in Excel.app` and `Open-CSV-in-Excel-0.2.2.zip` in `dist/`. Set `OPEN_CSV_IN_EXCEL_UNIVERSAL=1` for an Apple silicon and Intel build.
- GitHub Actions tests and builds the app. Tagged releases include a ZIP without Apple notarization.

MIT © 2026 sorcerer-ma
