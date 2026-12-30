# CSV Helper

[简体中文](#简体中文) · [English](#english)

## 简体中文

CSV Helper 是一个用于 macOS 13 或更新版本的 Finder 小工具。它将 CSV 转为带 BOM 的 UTF-8 副本，再用已安装的 Microsoft Excel 打开。直接启动可查看帮助。处理结束后应用退出。

### 安装

- 从 GitHub Releases 下载 ZIP，解压后将 **CSV Helper.app** 拖到「应用程序」或 `~/Applications`。发布包适用于 Apple 芯片和 Intel Mac，使用临时签名（ad-hoc），未经 Apple 公证。如果 macOS 阻止打开，请按 Apple 的指引核实来源后处理提示。[Apple 的应用打开指引](https://support.apple.com/zh-cn/102445)
- 从源码一键安装可运行 `./scripts/install.sh`。脚本构建本机架构的应用，验证签名后复制到 `~/Applications`。如已有 CSV Helper 安装，脚本会保留旧版本的备份。构建需要 Swift 5.9 或更新版本和 macOS SDK。

### 在 Finder 中使用

1. 在 Finder 选中一个或多个 `.csv` 文件，右键选择「打开方式」→「CSV Helper」。若菜单中尚未列出应用，选择「其他…」后定位到 **CSV Helper.app**。也可以把选中的文件拖到应用图标上。
2. 如果不同编码能有效解码出不同文字，查看预览并为该文件选择编码。取消只跳过该文件。
3. 在 Excel 中编辑的是转换后的副本。请用「文件」→「另存为」或「保存副本」，选一个自己的目录。可保存为 `.xlsx`，也可选择 CSV UTF-8 格式。

支持有或无 BOM 的 UTF-8、带 BOM 的 UTF-16 LE/BE、GB18030、GBK 和 Big5。应用拒绝可检测的损坏编码和二进制内容，完整保留文字、分隔符以及 CRLF、LF 或 CR 换行。无 BOM 的数据可能同时符合多种编码。若解码结果完全相同，只显示一个候选。任何编码检测都无法单靠字节识别伪装成有效文本的二进制。

每份副本在 `~/Library/Application Support/CSV Helper Copies/` 内使用独立目录，保留原文件名。原文件只读。应用每次启动可清理已超过 7 天、尚未交给 Excel 且文件身份与元数据仍匹配的暂存副本。已交给 Excel 或无法确认状态的副本会保留。确认 Excel 已关闭并将需要的文件另存后，可以手动移除不需要的副本。

### 设置或恢复默认打开方式

在 Finder 选择一个 `.csv`，按 **⌘I** 打开「显示简介」，展开「打开方式」。选择 **CSV Helper**，点击「全部更改…」并确认，即可将同类文件默认交给 CSV Helper。恢复时在同一位置选择 **Microsoft Excel** 或先前使用的应用，再点击「全部更改…」。需要卸载时，先恢复默认打开方式，再将 **CSV Helper.app** 移到废纸篓。[Apple 的文件打开方式指引](https://support.apple.com/zh-cn/guide/mac-help/mh35597/mac)

### 构建和测试

- `swift test --disable-xctest` 使用带有 Swift 6 的 Xcode 和 Swift Testing 运行模拟数据测试。应用以 Swift 5 语言模式编译。
- `./scripts/build.sh` 在 `dist/` 生成已验证签名的应用和 ZIP。设置 `CSV_HELPER_UNIVERSAL=1` 可同时构建 Apple 芯片和 Intel 版本。
- GitHub Actions 运行测试并构建。形如 `v1.2.3` 的标签会发布相应版本的未公证 ZIP。

## English

CSV Helper is a Finder utility for macOS 13 or later. It makes UTF-8 CSV copies with a byte-order mark and opens them in Microsoft Excel. Launch the app directly to see help. It quits when it finishes handling your files.

### Install

- Download the ZIP from GitHub Releases, extract it, and move **CSV Helper.app** to Applications or `~/Applications`. The release runs on Apple silicon and Intel. It is ad-hoc signed and distributed without Apple notarization. If macOS blocks it, verify the source and follow Apple’s instructions. [Apple’s guide to opening apps](https://support.apple.com/en-us/102445)
- To install from source, run `./scripts/install.sh`. It builds and verifies a native app before copying it to `~/Applications`. It keeps a backup of any previous CSV Helper installation. Building requires Swift 5.9 or later and the macOS SDK.

### Use from Finder

1. Select one or more `.csv` files in Finder, Control-click, and choose **Open With → CSV Helper**. If needed, choose **Other…** and locate **CSV Helper.app**. You can also drop the selection on the app icon.
2. When several encodings yield different valid text, review the previews and choose an encoding. Cancel skips that file.
3. Edits in Excel are made to the converted copy. Use **File → Save As** or **Save a Copy** and save to a folder of your choice. Choose `.xlsx` or CSV UTF-8 as needed.

Supported encodings are UTF-8 with or without a BOM, UTF-16 LE/BE with a BOM, GB18030, GBK, and Big5. Detectable malformed data and binary files are rejected. Text, delimiters, and CRLF, LF or CR line endings are preserved. A file without a BOM can match multiple encodings. Identical decoded text is offered as a single result. Byte-based detection cannot identify binary data that happens to look like valid text.

Copies keep their original names in private, separate directories under `~/Library/Application Support/CSV Helper Copies/`. The app only reads the originals. On startup it can remove staging copies over seven days old if they have yet to be handed off and their identity and metadata still match. Copies passed to Excel and copies with uncertain status are kept. After closing Excel and saving any work you want to keep, you can delete copies you no longer need.

### Set or restore the default app

Select a `.csv` in Finder, press **⌘I** for **Get Info**, and expand **Open with**. Select **CSV Helper**, click **Change All…**, and confirm. To restore your previous choice, select **Microsoft Excel** or your previous app in the same menu and click **Change All…** again. To uninstall, restore the default first, then move **CSV Helper.app** to the Trash. [Apple’s Finder file association guide](https://support.apple.com/en-us/guide/mac-help/mh35597/mac)

### Build and test

- `swift test --disable-xctest` runs synthetic test fixtures using Xcode with Swift 6 and Swift Testing. The application compiles in Swift 5 language mode.
- `./scripts/build.sh` places a signature-verified app and ZIP in `dist/`. Set `CSV_HELPER_UNIVERSAL=1` for an Apple silicon and Intel build.
- GitHub Actions tests and builds the app. A tag such as `v1.2.3` publishes that version’s ZIP without Apple notarization.

MIT © 2026 sorcerer-ma
