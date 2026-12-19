# AGY Clipboard · 修复 Mac 上 Antigravity 聊天框无法复制、剪切和粘贴截图/文字

在 Mac 上用 Google Antigravity（AGY）聊天框时，按 **⌘C / ⌘X / ⌘V** 没反应？AGY Clipboard 是一个轻量、零外部依赖的 macOS 菜单栏助手，完整接管聊天框内的 **复制（⌘C）、剪切（⌘X）、粘贴（⌘V / Control+V）**——截图直接进入附件区，无需文件选择框也不落盘临时图片；非输入框或无选区场景自动透传原生快捷键，尽量不干扰编辑器和终端。

**Google Antigravity copy, cut, or paste (text & screenshots) not working on Mac?** This unofficial macOS menu bar utility restores `Cmd+C`, `Cmd+X`, `Cmd+V`, and `Ctrl+V` in local and Remote SSH chats. It forwards `Shift+Insert` for screenshots without opening a file picker or saving temporary PNGs, types plain text asynchronously without freezing the menu bar, and passes native shortcuts through when focus is outside an editable chat box or no text is selected.

## 什么时候用 / When to Use

| 遇到的情况 | 使用方式 |
| --- | --- |
| Mac 截图无法粘贴到 AGY 聊天框 | 按 `Control+Shift+⌘+4` 截图到剪贴板，点击聊天框，按 `⌘V`，确认出现图片缩略图 |
| 聊天框按 `⌘V` 没反应，或只能右键粘贴 | 在聊天框里点击需要插入文字的位置，按 `⌘V` 或 `Control+V` |
| 想把聊天框里选中的文字**剪切**走或**复制**到其他应用 | 选中文字后按 `⌘X`（剪切）或 `⌘C`（复制）；剪切会先确认写入剪贴板后再删除原选区 |
| 通过 Remote SSH 连接 Linux 服务器，把 Mac 上的日志/截图发给远程 Agent | 在 Mac 本机启动助手，点击远程工作区聊天框直接粘贴，服务器端无需安装 |
| 在 AGY 代码编辑器整行复制/剪切，或在内置终端粘贴 | 未检测到文本框焦点或无文本选区时自动透传原生 `⌘C`/`⌘X`/`⌘V`；也可点击菜单栏 **AGY ⌘ → 暂停快捷键助手** 随时切换 |

## 工作方式与边界

- **复制与剪切（`⌘C` / `⌘X`）**：优先读取辅助功能 `kAXSelectedTextAttribute`，若 Electron/Chromium 未填充该属性则自动回退按 `kAXValueAttribute` + UTF-16 `kAXSelectedTextRangeAttribute` 提取选区。剪切（`⌘X`）严格保证「先成功写入剪贴板，再发送删除键删除选区」，若输入框忽略按键且选区未变则回退辅助功能清空，避免误删或丢文本；密码框（`AXSecureTextField`）始终跳过不读取。
- **图片粘贴（`⌘V` / `Control+V`）**：遇到截图或图片时向当前 AGY 进程发送一次隔离修饰键状态的 `Shift+Insert`（`kVK_Help`），由 AGY 自行读取系统剪贴板，无需实体 Insert 键，也不生成临时文件。
- **避免误判**：从 Finder 复制普通非图片文件（如 `.pdf` / `.py`）附带的图标 `.tiff` 不会被误判为截图；从 Word / Pages / Keynote 等应用复制富文本附带的 `.tiff` 预览图会优先按纯文本输入。
- **异步纯文本输入**：纯文本规范化换行后按 UTF-16 边界异步分批输入，不阻塞菜单栏且不模拟回车发送消息；输入期间连按 `⌘V` 防重入，切换焦点、按 `⌘C`/`⌘X` 或点击暂停会立即中止。
- **兼容远程桌面与休眠恢复**：底层使用会话级 `CGEventTap`（替代旧版 Carbon `RegisterEventHotKey`），本机实体键盘与 **UU 远程 / ToDesk / AnyDesk / 屏幕共享** 等远程桌面注入的快捷键都能正常接管，并在休眠唤醒或超时后自动恢复；自动吞掉按键长按连发，避免远控延迟导致重复粘贴。
- **智能透传 & 暂停开关**：通过 `eventSourceUserData` 标记实现零延迟原生透传（无需注销再重注册，彻底消除热键丢失隐患）。当焦点在内置终端、资源管理器、密码框（`⌘V`），或在代码编辑器无选区按 `⌘C`/`⌘X`（整行复制/剪切）时自动透传原生快捷键；也可通过菜单栏 **暂停 / 恢复** 一键切换。
- **不主动劫持 `⌘A` / `⌘Z`**：代码编辑器（Monaco）虚拟滚动与撤销栈依赖原生 `⌘A`/`⌘Z`，默认不接管以免误伤代码编辑。
- **不在支持范围内**：普通文件粘贴、富文本样式、远程 Linux 终端剪贴板同步（远程终端排查可查看 [ssh-clipboard-doctor](https://github.com/Zhangs-11/ssh-clipboard-doctor)）。

## 安装与首次使用 / Installation

支持 **macOS 13.0+**（默认按本机架构编译单架构原生二进制，兼容 Apple Silicon 与 Intel Mac；避免本地 ad-hoc 通用二进制的复合 `cdhash` 导致 macOS 辅助功能无法授权）。

### 方式一：从源码编译安装（推荐）

需安装 Xcode Command Line Tools（缺少时运行 `xcode-select --install`）：

```bash
git clone https://github.com/Zhangs-11/agy-clipboard.git
cd agy-clipboard
./install.sh
open ~/Applications/AGYClipboard.app
```

- 仅编译不安装：运行 `./build.sh`，产物位于 `build/AGYClipboard.app`（支持 `ARCHS=x86_64 ./build.sh` 指定目标架构）。
- 升级覆盖旧版：先从菜单栏 **退出快捷键助手**，再运行 `./install.sh --replace`（默认 `./install.sh` 遇到已有应用会拒绝覆盖以保护旧版）。
- 运行单元测试：`bash tests/run_tests.sh`。

### 方式二：下载预编译 Release

在 [Releases](https://github.com/Zhangs-11/agy-clipboard/releases) 下载 ZIP 和 `SHA256SUMS`，在同一目录校验后解压并移入 `~/Applications/`：

```bash
shasum -a 256 -c SHA256SUMS
```

> 预编译包使用本地 ad-hoc 签名，未经 Apple 公证。若 macOS 阻止首次打开，建议从源码编译。

### 首次授权步骤

1. 在「系统设置 → 隐私与安全性 → 辅助功能」中允许 `AGYClipboard`（点击菜单栏 **AGY ⌘ → 辅助功能权限…** 可直达）。
2. 打开 Antigravity 聊天框，测试 `⌘C` 复制、`⌘X` 剪切和 `⌘V` / `Control+V` 粘贴文字或截图。
3. 如需开机自启，可在「系统设置 → 通用 → 登录项」中手动添加 `~/Applications/AGYClipboard.app`。

## 排查与卸载 / Troubleshooting

- **快捷键没反应 / 升级后开关已开仍提示「需要辅助功能权限」**：确认菜单栏显示 `AGY ⌘`（非暂停状态 `AGY ⏸`）且已开启辅助功能权限。重新编译升级后本地临时签名会变化，系统设置中可能残留多条同 Bundle ID 的旧授权记录，导致仅开关或删一条重加依然无效。遇到这种情况，请先退出助手，在终端运行以下命令清空旧记录后重新打开并授权：

  ```bash
  tccutil reset Accessibility io.github.zhangs-11.AGYClipboard
  open ~/Applications/AGYClipboard.app
  ```
- **剪切提示「已复制到剪贴板，但未能删除原文本」**：说明文字已安全写入剪贴板，但当前控件拒绝了删除操作，可手动按一次 Backspace 删除。
- **提示「输入框内容变化，未匹配完整文本」**：辅助功能读取值可能与界面展示存在换行或格式差异，先检查输入框内容，避免重复粘贴。
- **卸载**：从菜单栏退出助手，在辅助功能列表移除授权，再将 `~/Applications/AGYClipboard.app` 移到废纸篓即可。

## 隐私与验证范围 / Privacy & Verification

- **完全离线**：无任何网络请求，不上传剪贴板内容。
- **本地状态文件**：仅将最近状态文案写入 `~/Library/Caches/io.github.zhangs-11.AGYClipboard.status`（权限 `0600`），绝不保存剪贴板文字或图片。
- **无临时图片**：图片路径仅转发按键事件，由 Antigravity 自行读取剪贴板；粘贴到远程工作区时附件由 Antigravity 按工作区规则处理，粘贴前请确认目标窗口。
- **已验证环境**：已在 Apple Silicon、macOS 26.4 与 Antigravity 2.41.2 的本机和 Remote SSH 聊天中验证 `⌘V` / `Control+V` 粘贴纯文本与 PNG 截图；剪贴板类型判定、UTF-16 选区提取、UTF-16 分片逻辑及 Universal Binary 构建已通过自动化单测与 GitHub Actions macOS CI 校验。

## 搜索关键词 / Search Keywords

Google Antigravity clipboard fix, AGY copy cut paste not working macOS, Antigravity Cmd+X Cmd+C Cmd+V paste screenshot Mac, Antigravity Remote SSH paste image, macOS menu bar clipboard helper Swift, AGY 聊天框无法粘贴剪切复制, Antigravity 无法粘贴图片截图, Mac 剪切粘贴快捷键助手

## License

[MIT](LICENSE)
