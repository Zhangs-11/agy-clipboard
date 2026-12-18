# AGY Clipboard · 修复 Mac 上 Antigravity 聊天框无法粘贴截图和文字

在 Mac 上给 Google Antigravity（AGY）粘贴截图或提示词时，按 **⌘V** 没有反应？AGY Clipboard 是独立的 macOS 菜单栏助手。点击聊天输入框，按 **⌘V** 或 **Control+V** 即可粘贴。截图直接出现在附件区，无需打开文件选择框。

**Google Antigravity image paste not working on Mac?** This unofficial menu bar utility pastes screenshots and plain text into local and Remote SSH chats. It sends Shift+Insert for images without opening a file picker or saving a temporary PNG.

## 什么时候用

| 遇到的情况 | 使用方式 |
| --- | --- |
| Mac 截图无法粘贴到 AGY 聊天框 | 按 Control+Shift+⌘+4 截图到剪贴板，点击聊天框，按 ⌘V，确认出现图片缩略图 |
| 其他应用可以粘贴，只有 AGY 聊天框按 Command+V 没反应，或只能右键粘贴 | 在聊天框里点击需要插入文字的位置，按 ⌘V 或 Control+V |
| 通过 Remote SSH 连接 Linux 服务器，想把 Mac 上复制的错误日志发给远程工作区的 Agent | 在 Mac 上启动助手，点击远程工作区里的聊天输入框，再粘贴。服务器端无需安装 |
| 想把聊天框里选中的一段文字复制到其他应用 | 选中文字后按 ⌘C。应用需要向 macOS 辅助功能提供所选文字 |

v1.1 检查剪贴板声明的格式。遇到图片时，助手只向当前 AGY 进程发送一次 Shift+Insert，由 AGY 读取剪贴板。你无需使用带 Insert 键的键盘。遇到图文混合内容时，AGY 决定实际粘贴的格式。纯文本仍分批以 Unicode 键盘输入。助手不会替你发送消息。

助手在 Antigravity 位于前台时接管这三个快捷键，可能影响同一应用中的编辑器和终端。普通文件、富文本格式和远程终端剪贴板同步不在支持范围内。需要原生快捷键时，点击菜单栏的 **AGY ⌘ → 退出快捷键助手**。

## 安装与首次使用

**从源码安装（推荐）**。在装有 Xcode Command Line Tools 的 Mac 上运行以下命令。缺少编译工具时，先运行 `xcode-select --install` 并完成安装。

```bash
git clone https://github.com/Zhangs-11/agy-clipboard.git
cd agy-clipboard
./install.sh
open ~/Applications/AGYClipboard.app
```

只想编译时运行 `./build.sh`，生成的应用位于 `build/AGYClipboard.app`。安装脚本遇到同名应用会停止，更新前请先退出助手并备份旧版。

**下载编译好的应用**。在 [Releases](https://github.com/Zhangs-11/agy-clipboard/releases) 下载 v1.1 的 ZIP 和 SHA256SUMS，放在同一目录并运行 `shasum -a 256 -c SHA256SUMS`。确认显示 OK 后解压，将应用移到个人应用程序目录并打开。下载包面向 Apple Silicon 和 macOS 26.0 及以上版本。应用采用本地临时签名，未经 Apple 公证。若 macOS 阻止启动，建议从源码编译。

1. 在「系统设置 → 隐私与安全性 → 辅助功能」中允许 AGYClipboard。此权限允许应用控制界面，请先确认你信任该程序。
2. 打开 Antigravity 空白聊天，复制一句普通文字，点击聊天输入框，按 ⌘V 或 Control+V。
3. 核对输入框里的实际文字。长文本输入期间请保持焦点，切换窗口可能中断输入。助手不会替你按回车发送。

## 排查与卸载

- **快捷键没反应**。确认菜单栏有 AGY ⌘，并检查辅助功能权限。重新编译后签名可能改变。若开关已打开仍无效，请退出助手，从辅助功能列表移除旧的 AGYClipboard，再添加新应用并开启权限。
- **提示未匹配完整文本**。辅助功能读到的内容可能与界面显示不同。先检查输入框，避免重复粘贴。
- **重启后失效**。助手默认不随系统登录启动，重新打开 AGYClipboard 即可。
- **卸载**。从菜单栏退出助手，在辅助功能列表移除授权，再将 AGYClipboard.app 移到废纸篓。

## 隐私和验证范围

助手在本机读取选中文字、剪贴板文本及当前输入框内容，用于复制、粘贴和检查输入结果。程序没有网络请求。它只将最近的操作状态写入 `~/Library/Caches/io.github.zhangs-11.AGYClipboard.status`，不在该文件保存文本。粘贴到聊天框的内容仍由 Antigravity 处理。

图片路径只检查格式并发送按键，不创建临时图片文件。粘贴内容会交给当前工作区，远程工作区可能传输附件。请在粘贴前确认目标窗口。

已在 Apple Silicon、macOS 26.4 和 Antigravity 2.41.2 的本机与 Remote SSH 空白聊天中验证 ⌘V 和 Control+V 粘贴 PNG。每次应只出现一个图片附件，且没有文件选择框。复制其他格式或使用不同版本时，请在发送前检查预览。菜单栏显示已发送按键只表示助手已转发操作。
