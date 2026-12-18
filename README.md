# AGY Clipboard · 修复 Mac 上 Antigravity 聊天框无法粘贴截图和文字

在 Mac 上给 Google Antigravity（AGY）粘贴截图或提示词时，按 **⌘V** 没有反应？AGY Clipboard 是一个轻量、零外部依赖的 macOS 菜单栏助手。点击聊天输入框，按 **⌘V** 或 **Control+V** 即可粘贴截图和纯文本——截图直接进入附件区，无需打开文件选择框，也不落盘临时图片。

**Google Antigravity copy/paste or image paste not working on Mac?** This unofficial macOS menu bar utility pastes screenshots and plain text into local and Remote SSH chats. It forwards `Shift+Insert` for images without opening a file picker or saving temporary PNG files, and types plain text asynchronously without freezing the menu bar.

## 什么时候用 / When to Use

| 遇到的情况 | 使用方式 |
| --- | --- |
| Mac 截图无法粘贴到 AGY 聊天框 | 按 `Control+Shift+⌘+4` 截图到剪贴板，点击聊天框，按 `⌘V`，确认出现图片缩略图 |
| 其他应用可以粘贴，只有 AGY 聊天框按 `⌘V` 没反应，或只能右键粘贴 | 在聊天框里点击需要插入文字的位置，按 `⌘V` 或 `Control+V` |
| 通过 Remote SSH 连接 Linux 服务器，想把 Mac 上复制的报错日志或截图发给远程 Agent | 在 Mac 本机启动助手，点击远程工作区里的聊天输入框直接粘贴，服务器端无需安装 |
| 想把聊天框里选中的一段文字复制到其他应用 | 选中文字后按 `⌘C`（需应用向 macOS 辅助功能提供选中文本） |
| 临时想在 AGY 编辑器或内置终端里用原生 `⌘C`/`⌘V`/`Control+V` | 点击菜单栏 **AGY ⌘ → 暂停快捷键助手**（图标变为 **AGY ⏸**），用完再点恢复 |

## 工作方式与边界

- **图片粘贴**：检测剪贴板类型，遇到截图或图片时向当前 AGY 进程发送一次隔离修饰键状态的 `Shift+Insert`（`kVK_Help`），由 AGY 自行读取系统剪贴板，无需实体 Insert 键，也不生成临时文件。
- **避免误判**：从 Finder 复制普通非图片文件（如 `.pdf` / `.py`）附带的图标 `.tiff` 不会被误判为截图；从 Word / Pages / Keynote 等应用复制富文本附带的 `.tiff` 预览图会优先按纯文本输入。遇到图文混合内容（含显式 PNG 等图片）时交由 AGY 决定格式。
- **异步纯文本输入**：纯文本规范化换行后按 UTF-16 边界异步分批输入，不阻塞菜单栏且不模拟回车发送消息；输入期间连按 `⌘V` 自动防重入，切换焦点或点击暂停会立即停止。
- **单实例保护**：重复启动时自动退出新实例，避免菜单栏出现双图标和热键冲突。
- **不在支持范围内**：普通文件粘贴、富文本样式、远程 Linux 终端内剪贴板同步（远程终端剪贴板排查可查看 [ssh-clipboard-doctor](https://github.com/Zhangs-11/ssh-clipboard-doctor)）。

## 安装与首次使用 / Installation

支持 **macOS 13.0+**（默认构建 Universal Binary，同时兼容 Apple Silicon 与 Intel Mac）。

### 方式一：从源码编译安装（推荐）

需安装 Xcode Command Line Tools（缺少时运行 `xcode-select --install`）：

```bash
git clone https://github.com/Zhangs-11/agy-clipboard.git
cd agy-clipboard
./install.sh
open ~/Applications/AGYClipboard.app
```

- 仅编译不安装：运行 `./build.sh`，产物位于 `build/AGYClipboard.app`（支持 `ARCHS=arm64 ./build.sh` 仅编译单架构）。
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
2. 打开 Antigravity 聊天框，复制一段纯文本或截图，点击输入框后按 `⌘V` 或 `Control+V`。
3. 核对输入框里的文字或附件预览；长文本输入期间保持焦点，助手绝不会替你发送消息。
4. 如需开机自启，可在「系统设置 → 通用 → 登录项」中手动添加 `~/Applications/AGYClipboard.app`。

## 排查与卸载 / Troubleshooting

- **快捷键没反应**：确认菜单栏显示 `AGY ⌘`（非暂停状态 `AGY ⏸`）且已开启辅助功能权限。重新编译升级后本地签名会变化，若开关已打开仍无效，请退出助手，在辅助功能列表中点击减号 `-` 移除旧条目，再重新添加新 `AGYClipboard.app` 并开启权限。
- **提示「输入框内容变化，未匹配完整文本」**：辅助功能读取值可能与界面展示存在换行或格式差异，先检查输入框内容，避免重复粘贴。
- **卸载**：从菜单栏退出助手，在辅助功能列表移除授权，再将 `~/Applications/AGYClipboard.app` 移到废纸篓即可。

## 隐私与验证范围 / Privacy & Verification

- **完全离线**：无任何网络请求，不上传剪贴板内容。
- **本地状态文件**：仅将最近状态文案写入 `~/Library/Caches/io.github.zhangs-11.AGYClipboard.status`（权限 `0600`），绝不保存剪贴板文字或图片。
- **无临时图片**：图片路径仅转发按键事件，由 Antigravity 自行读取剪贴板；粘贴到远程工作区时附件由 Antigravity 按工作区规则处理，粘贴前请确认目标窗口。
- **已验证环境**：已在 Apple Silicon、macOS 26.4 与 Antigravity 2.41.2 的本机和 Remote SSH 聊天中验证 `⌘V` / `Control+V` 粘贴纯文本与 PNG 截图；纯逻辑（剪贴板类型判定与 UTF-16 分片）及 Universal Binary 构建已通过自动化单测与 GitHub Actions macOS CI 校验。

## 搜索关键词 / Search Keywords

Google Antigravity clipboard fix, AGY copy paste not working macOS, Antigravity Cmd+V paste screenshot Mac, Antigravity Remote SSH paste image, macOS menu bar clipboard helper Swift, AGY 聊天框无法粘贴, Antigravity 无法粘贴图片截图, Mac 粘贴纯文本快捷键助手

## License

[MIT](LICENSE)
