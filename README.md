# RepublicIDE

**macOS · Apple silicon · 0.19.1** &nbsp; | &nbsp; [中文](#zh) · [English](#en) &nbsp; | &nbsp; [安装](#install-zh) · [Installation](#install-en) &nbsp; | &nbsp; [参与改进 / Contribute](#contribute)

> **项目仍在持续优化，欢迎一起修改。** 如果你遇到了问题、找到了更好的交互方式，或愿意补充测试和文档，欢迎[提交 Issue](https://github.com/keeppeace111/RepublicIDE/issues/new) 或发起 Pull Request。
>
> **RepublicIDE is under active development.** Bug reports, fixes, interface improvements, tests and documentation are all welcome. [Open an issue](https://github.com/keeppeace111/RepublicIDE/issues/new) or send a pull request.

<a id="zh"></a>

## 中文

RepublicIDE 是一款用 Swift 和 AppKit 编写的原生 Mac 远程开发工具。你可以在同一个窗口里编辑本地和服务器文件、打开多个 SSH 终端、传输目录、检查大表格、预览结果并使用 AI 助手。

例如，你正在把一个文件夹上传到服务器 A，又想在服务器 B 上查看任务进度。打开第二个终端后，右侧文件树和传输队列仍指向 A。你可以继续修改 A 上的文件，也可以主动切换到 B，传输目标始终由你选择。

本仓库只提供 **0.19.1 macOS 脱敏版源码**，含构建脚本、应用资源和自动化测试。示例项目使用虚构的服务请求数据。界面以中文为主，英文指南保留了常用中文菜单名。

[安装与启动](#install-zh) · [首次使用](#start-zh) · [连接与传输](#remote-zh) · [编辑与预览](#edit-zh) · [AI 助手](#ai-zh) · [快捷键](#shortcuts) · [参与改进](#contribute)

<a id="install-zh"></a>

### 1. 安装与启动

| 项目 | 要求 |
| --- | --- |
| 电脑 | Apple 芯片 Mac（arm64），macOS 14 或更新版本 |
| 编译 | Xcode Command Line Tools，包含 Swift 编译器和 macOS SDK |
| 本地编辑 | 编译后即可使用，无需连接服务器或登录 AI |
| 远程功能 | 服务器需要提供 SSH，文件管理还需要 SFTP。服务器端索引和差异保存另需可通过非交互 SSH 执行 `python3` |
| 可选功能 | Codex CLI、DeepSeek Harness、Ollama 或云端 API 按需配置。构建本身不需要安装它们 |

**第一步，检查开发工具。** 打开 Mac 的“终端”应用，执行下面两条命令。

```bash
xcode-select -p
xcrun swiftc --version
```

如果系统提示尚未安装开发工具，执行 `xcode-select --install`，按提示完成安装，再重新检查。已经能看到工具路径和 Swift 版本时，直接继续。

**第二步，取得源码。** 下面两种方法任选一种。

- **下载 ZIP**　点击仓库上方的 **Code → Download ZIP**，解压后打开“终端”，输入 `cd `（末尾留一个空格），将包含 `build.sh` 的解压目录拖入终端，按回车。
- **使用 Git**　在希望存放项目的目录下运行下面两条命令。

```bash
git clone https://github.com/keeppeace111/RepublicIDE.git
cd RepublicIDE
```

**第三步，编译并启动。** 确认当前目录内有 `Sources`、`Resources` 和 `build.sh`，依次执行以下命令。第一行用于确保从网页或 ZIP 取得的脚本可以执行。

```bash
chmod +x build.sh swift-build.sh test.sh
./build.sh
open .build/RepublicIDE.app
```

构建脚本会编译主程序和 SSH 密码辅助程序，并在本机签名、校验。产物是 `.build/RepublicIDE.app`。如需经常使用，运行 `open .build`，将 **RepublicIDE.app** 拖到“应用程序”文件夹。无需在远程服务器安装 RepublicIDE。

**更新已有安装。** 先保存文件、暂停传输并退出旧版。获取新源码后重新构建，替换“应用程序”中的旧副本。为兼容已有配置，本机数据目录仍使用 `KiteDesk` 名称。使用旧版二次 SSH 的用户请核对“仅用于登录”，个别节点可能需要重新填写独立密码或重新发起传输。请保留尚未完成的传输和恢复日志。

<a id="start-zh"></a>

### 2. 首次使用，先在本机走一遍

1. 第一次启动且没有可恢复项目时，工作台打开 `ExampleProject` 和 `scripts/summary.py`。按 **⌘1** 展开本地目录，双击 `data/requests.csv`。
2. 在底部切换“文本”和“数据”，观察同一行在两种视图中的显示方式。修改一个数值，试试撤销，再按 **⌘S** 保存。两个视图共用同一份内容。
3. 按 **⇧⌘O** 打开自己的项目。左侧显示本地目录，中间用于编辑、预览、文件传输或展开 AI 对话，右侧放置对话列表和远程目录，底部是 SSH 终端。
4. 拖动分隔线调整区域大小，双击单条分隔线将它复位。可在设置里重置布局，选择黑色、浅色或跟随系统，并分别调整界面、编辑器和终端字号及正文颜色。

<a id="remote-zh"></a>

### 3. 连接服务器、运行命令和传输文件

#### 添加服务器与节点

1. 打开 **设置 → 服务器与节点**，点加号。填写显示名称、主机名或 IP、用户名和端口。也可指定 SSH 私钥文件。首次连接时，请先向管理员核对主机指纹。
2. 如果这台主机只允许登录和跳转，勾选“仅用于登录”，再点“添加节点”。普通单机可以直接使用，无需添加节点。
3. 按服务器的实际登录流程选择连接方式。网关和目标主机可分别设置密码，也可让受信任的节点共用服务器密码。保存的密码由 macOS 钥匙串管理。

| 实际使用方式 | 应选择的设置 |
| --- | --- |
| Mac 能直接访问目标主机 | 直接连接节点，或直接连接独立服务器 |
| 通过跳板机转发 SSH 连接 | 通过登录服务器跳转 |
| 先登录网关，再在网关上运行 `ssh node01` | 登录网关后执行 SSH，目标主机名填写网关可解析的名称，如 `node01` |

自动填充仅适用于能明确识别目标的标准密码提示。验证码、私钥口令、主机指纹及无法判断目标的提示需要手动处理。

#### 多终端与独立的文件连接

- 按 **⇧⌘T** 选择服务器或节点，新建 SSH 终端。可用 `hostname`、`whoami` 和 `pwd` 核对主机、账号和工作目录。最多同时打开 10 个终端。
- 按 **⌘3** 隐藏终端时会话继续运行。按 **⇧⌘Return** 最大化或还原终端。终端会同步行列数，必要时可从“…”菜单选择“同步终端尺寸”。关闭标签或退出程序可能中断前台任务。
- 用 **⇧⌘K** 选择文件节点，或者使用“连接当前终端的节点”做一次切换。此后切换终端、执行 `ssh` 或 `cd` 都不改变文件连接。一个工作台同一时间管理一个文件站点。

#### 文件管理和断点续传

- **目录操作**　双击打开文件，右键可新建、重命名、复制、剪切、粘贴、移动或删除。远程写入前会提示确认。文件名旁显示大小和修改时间，悬停可查看完整路径及精确数值。
- **双栏传输**　按 **⌘2** 打开左本地、右远程的面板。两侧都有搜索框，可分别定位目录。在两端之间拖动文件或文件夹，或选择“上传”“下载”。跨端拖动会保留源文件。
- **断点续传**　使用 SFTP，服务器无需安装 rsync。暂停或断线后重新连接原文件站点，在队列里选择继续。应用会检查元数据和部分内容，续传未完成的部分。完成后再将临时文件改为目标名称。
- **注意**　目录传输包括隐藏文件和空目录，会跳过符号链接及传输临时文件。续传中的抽样校验无法覆盖全部变化。重要交付可另做完整校验，取消任务前请核对待清理的临时文件。

<a id="edit-zh"></a>

### 4. 编辑大文件、查看表格和预览结果

**文本与表格。** TSV、CSV、TAB 默认显示表格。TXT 等文件可从底部切换到“数据”。程序自动识别制表符、逗号、连续空格、分号和竖线，也可手动选择。支持编辑单元格、增删行、拖动行列和调整尺寸。仅切换显示格式不会改写文件。出现未保存提示时，可先撤销或另存本地副本。

**按需读取。** 对于超过 2 MiB 的 UTF-8 文本，程序按需加载当前位置附近的内容。滚动条可以快速定位，**⌘L** 按全文件行号跳转，**⌘F** 在全文件和已暂存修改中区分大小写查找。大文件模式限制整列换序。超长单行、跨区段的引号字段或极宽表格建议切回文本视图。

**服务器端索引与保存。** 当目标节点具备所需权限和 Python 3 环境时，行号索引、全文查找及大文件差异合并都可在服务器上完成。

| 操作 | 处理方式 |
| --- | --- |
| 首次远距离跳转或搜索 | 文件节点按需建立索引，返回定位结果和所需区段。首次扫描可能需要等待 |
| 再次打开未变化的文件 | 验证文件身份和时间信息后复用索引。有效索引在保存时优先增量更新 |
| `123` 改为 `124` | 对满足条件的等字节替换，先加锁、校验并写恢复日志，再原位修改和回读验证 |
| `123` 改为 `1234` | 客户端发送改动，服务器在本地合并并替换原文件，需要足够的临时磁盘空间 |
| 远程差异保存不可用 | 保留编辑并提示，可按 **⇧⌘S** 另存本地副本。程序不会自行退回整份上传 |

不要与其他写入进程同时修改同一文件。若保存中断，请保留 `.kitedesk-*.undo` 日志，使用原账号重连同一文件节点，重新打开原路径并核对内容。重要文件应有独立备份。

**图片和 PDF。** 双击本地或远程 PDF、PNG、JPG、SVG 即可在只读标签中预览。PDF 可翻页和查找文字，图片默认按比例适应窗口。远程预览会使用临时本地副本，单文件上限为 512 MiB。大图解码需要额外内存，SVG 不加载外部资源。

<a id="ai-zh"></a>

### 5. 选择并使用 AI 助手

按 **⇧⌘A** 展开 AI 区域，打开 **设置 → AI 账号与模型**。按所需入口完成配置即可。

| 入口 | 第一次使用 |
| --- | --- |
| ChatGPT 网页 | 点击“ChatGPT”，在内嵌官网登录。若验证必须使用浏览器，可关联浏览器中已有对话的地址。网页会话由官网管理 |
| 本机 Codex | 安装支持 `app-server` 的 [Codex CLI](https://developers.openai.com/codex/cli/)，选择可执行文件并点“登录 ChatGPT”。完成浏览器授权后重新检测。可用模型、推理强度和用量取决于客户端返回的信息 |
| DeepSeek Harness | 单独安装并配置 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)，选择应用或 `dsh` 可执行文件，通过 ACP 续接原生会话 |
| 云端 API 或本机模型 | 支持 OpenAI、Claude、Gemini、DeepSeek、通义千问、Ollama 和兼容接口。选择提供商、地址及模型，按需填写 API Key。DeepSeek 可刷新模型列表或手填模型 ID |

- **延续对话**　点击右侧原有对话继续，点加号另开对话。Codex 和 Harness 分别复用各自的原生会话。普通 API 按上下文预算发送最近的历史，最多 256 轮、512 KiB。网页授权和 API Key 分开管理，连接测试可能产生用量。
- **文件与命令权限**　普通对话不会自动读取服务器。手动附加远程目录时，先预览将要发送的列表，仅包含当前层可见项，最多 32 KiB。Codex Agent 默认关闭，启用后能在选定本机项目中运行命令、写文件并联网。请只授权可信目录，重启后需重新授权。
- **本机数据**　应用管理的聊天记录和草稿可在退出后恢复，历史文件没有额外加密。云端 API 密钥默认仅在本次运行中有效，可选择记入钥匙串。提交问题时请移除个人路径、凭据、私人对话和真实数据。

更详细的中文操作和故障恢复步骤见[随附使用说明](Resources/使用说明.txt)。

<a id="en"></a>

## English

RepublicIDE is a native macOS workspace built with Swift and AppKit. Edit local and remote files, open SSH terminals, transfer folders, inspect large tables, preview results and use AI assistants in one window.

Suppose you are uploading a folder to server A and need to check a job on server B. Open a second terminal on B. The file browser and transfer queue stay on A, so you can keep editing files there while the job runs elsewhere. Switching the file destination is an explicit action.

This repository contains the **sanitized macOS 0.19.1 source**, build scripts, application resources and tests. The example project uses fictional service requests. The interface is primarily in Chinese. This guide includes the labels you will see on screen.

[Install](#install-en) · [First run](#start-en) · [SSH and SFTP](#remote-en) · [Editing and previews](#edit-en) · [AI assistants](#ai-en) · [Shortcuts](#shortcuts) · [Contributing](#contribute)

<a id="install-en"></a>

### 1. Build and install

| Component | Requirements |
| --- | --- |
| Mac | Apple silicon (arm64) running macOS 14 or later |
| Build tools | Xcode Command Line Tools with the Swift compiler and macOS SDK |
| Local editing | Works without a server connection or AI account |
| Remote features | SSH for terminals, SFTP for file operations. Remote indexing and delta saves also require `python3` in a non-interactive SSH session |
| Optional integrations | Configure Codex CLI, DeepSeek Harness, Ollama or a hosted API when you need them. None is a build dependency |

**Step 1. Check the developer tools.** In the macOS Terminal app, run these commands.

```bash
xcode-select -p
xcrun swiftc --version
```

If the tools are missing, run `xcode-select --install`, complete the installer and repeat the checks. Continue when you see a developer tools path and a Swift version.

**Step 2. Get the source.** Choose one method.

- **Download a ZIP.** Click **Code → Download ZIP** on GitHub and extract it. In Terminal, type `cd ` with a trailing space, drag the extracted folder containing `build.sh` into the window, then press Return.
- **Clone with Git.** In the directory where you keep projects, run the following.

```bash
git clone https://github.com/keeppeace111/RepublicIDE.git
cd RepublicIDE
```

**Step 3. Build and launch.** From the directory containing `Sources`, `Resources` and `build.sh`, run the commands below. The first line restores executable permissions if the download did not preserve them.

```bash
chmod +x build.sh swift-build.sh test.sh
./build.sh
open .build/RepublicIDE.app
```

The script compiles the app and its SSH password helper, applies local ad hoc signatures and verifies the bundle. To keep the app in Applications, run `open .build` and drag **RepublicIDE.app** into Applications. No RepublicIDE installation is required on your server.

**Upgrading.** Save your edits, pause transfers and quit the previous version. Rebuild from the updated source and replace your installed copy. The local data directory retains the name `KiteDesk` for compatibility. If you previously used nested SSH, review the login-only setting. You may need to re-enter independent node passwords or restart pending transfers. Keep any transfer and recovery files until operations have finished.

<a id="start-en"></a>

### 2. Try it locally

1. On a fresh installation, RepublicIDE opens `ExampleProject` and `scripts/summary.py`. Press **⌘1** to show the local tree and double-click `data/requests.csv`.
2. Switch between **文本** (Text) and **数据** (Data) at the bottom. Edit a value, try Undo and press **⌘S** to save. Both views share the same edits.
3. Press **⇧⌘O** to open your own project. The left pane shows local files. The center hosts editors, previews, transfers and expanded chats. The right sidebar contains conversations and remote files. SSH terminals sit below the workspace.
4. Drag a divider to resize a pane or double-click to reset it. Settings (**设置**) lets you reset the layout, select dark, light or system appearance, and customize text colors and font sizes for the interface, editor and terminal.

<a id="remote-en"></a>

### 3. Connect, run commands and transfer files

#### Servers and nodes

1. Open **设置 → 服务器与节点** (Settings → Servers and Nodes) and click **+**. Enter a display name, hostname or IP, username and port. You can also choose an SSH private key. Verify the host fingerprint with your administrator before accepting a new host.
2. For a gateway that should only handle logins, enable **仅用于登录** (Login only), then click **添加节点** (Add node). A standalone server needs no child node.
3. Pick the connection method that matches your usual login sequence. Nodes may use separate passwords or share a trusted gateway's password. Saved passwords go into macOS Keychain.

| How you normally connect | Setting |
| --- | --- |
| Your Mac can reach the target directly | **直接连接节点** for a direct connection, or use a standalone server |
| A jump host forwards the SSH connection | **通过登录服务器跳转** |
| You log into the gateway and run `ssh node01` there | **登录网关后执行 SSH**. Enter a hostname the gateway can resolve, such as `node01` |

Automatic password entry only handles standard prompts that match the expected destination. Verify fingerprints and handle one-time codes, key passphrases and unrecognized prompts manually.

#### Terminals and file connections

- Press **⇧⌘T** and choose a target to open a remote shell. Run `hostname`, `whoami` and `pwd` to check the host, account and working directory. Up to 10 terminal sessions can run at once.
- **⌘3** hides the terminal without ending its sessions. **⇧⌘Return** maximizes or restores it. The terminal reports its size to the remote shell. If a program has not redrawn, choose **同步终端尺寸** in the “…” menu. Closing a tab or quitting may interrupt a foreground job.
- Press **⇧⌘K** to choose a file host or use **连接当前终端的节点** to match the active terminal once. Switching shells, running `ssh` or changing directories does not redirect file operations. A workspace has one active file connection.

#### File management and resumable transfers

- **Manage files.** Double-click to open. Right-click to create, rename, copy, cut, paste, move or delete. Remote changes require confirmation. File rows show size and modification time. Hover for the full path and exact values.
- **Move data between machines.** Press **⌘2** to open local files on the left and remote files on the right. Search each side independently. Drag files or directories across panes or use **上传** (Upload) and **下载** (Download). Cross-machine transfers preserve the source.
- **Resume.** Transfers use SFTP and require no rsync installation. After a pause or disconnect, reconnect to the original file host and resume from the queue. RepublicIDE checks metadata and samples portions of the file before continuing. It renames the temporary destination once the transfer finishes.
- **Check important transfers.** Directory transfers include hidden files and empty folders, skipping symbolic links and transfer scratch files. Sampling cannot detect every modification. Use a full checksum when exact verification matters.

<a id="edit-en"></a>

### 4. Large files, tables and previews

**Text and data views.** TSV, CSV and TAB files open as tables. For TXT and other supported formats, choose **数据** (Data) at the bottom. Auto-detection covers tabs, commas, runs of spaces, semicolons and pipes. Select a delimiter manually if needed. Edit cells, insert or delete rows, reorder rows and columns, or resize them. Changing the display alone leaves the saved file untouched.

**On-demand reading.** UTF-8 files larger than 2 MiB load in windows around the current position. Scroll continuously, use **⌘L** to jump to an absolute line number, or use **⌘F** for case-sensitive search across the file and staged edits. Whole-column reordering is disabled for large files. Switch to text view for very long lines, quoted fields crossing window boundaries or unusually wide tables.

**Server-side indexing and saves.** With the required access and Python 3 on the file host, the server can index lines, search the file and merge edits locally.

| Operation | What happens |
| --- | --- |
| First distant jump or search | The file host builds an index on demand and returns locations and requested windows. The initial scan can take time |
| Reopen an unchanged file | The helper checks file identity and timestamps before reusing the index. Saves update affected regions of a valid index where possible |
| Replace `123` with `124` | For eligible equal-byte edits, the helper locks the file, verifies the original bytes, writes a recovery journal, patches in place and reads back the result |
| Replace `123` with `1234` | The client sends the changes. The server builds a replacement file and swaps it in. This requires temporary disk space on the server |
| Delta saving is unavailable | The editor keeps your changes and prompts you. Use **⇧⌘S** to save a local copy. The app does not silently upload the entire file |

Avoid concurrent writers. If a save is interrupted, keep the `.kitedesk-*.undo` journal, reconnect to the same file host and account, reopen the original path and verify the result. Maintain independent backups of important data.

**Images and PDFs.** Double-click local or remote PDF, PNG, JPG and SVG files for a read-only preview. Navigate and search PDF text, or zoom an image and return to fit-to-window mode. Remote previews use temporary local copies with a 512 MiB limit per file. Large images can require substantial decoding memory. SVG previews block external resources.

<a id="ai-en"></a>

### 5. Configure an AI assistant

Press **⇧⌘A** to expand the assistant, then open **设置 → AI 账号与模型** (Settings → AI Accounts and Models). Choose the integration you want to use.

| Integration | Setup |
| --- | --- |
| ChatGPT web | Click **ChatGPT** and sign in on the embedded website. If authentication requires an external browser, you can link an existing browser conversation. The website manages its own history |
| Local Codex | Install a [Codex CLI](https://developers.openai.com/codex/cli/) that supports `app-server`. Select the executable, click **登录 ChatGPT**, authorize in the browser and refresh the status. Model choices, reasoning settings and usage depend on the client |
| DeepSeek Harness | Install and configure [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) separately. Choose the app or its `dsh` executable to resume native conversations through ACP |
| Hosted APIs and local models | Choose OpenAI, Claude, Gemini, DeepSeek, Qwen, Ollama or a compatible endpoint. Set the endpoint and model, then enter an API key if required. For DeepSeek, refresh the model list or enter an ID manually |

- **Continue a conversation.** Select an existing chat on the right or click **+** for a new one. Codex and Harness reuse their respective native sessions. Standard API chats send recent history within a budget of 256 turns and 512 KiB. Website sign-in is separate from API credentials. Connection tests may incur usage.
- **File and command access.** Ordinary chats have no automatic access to your server. You can preview and attach the visible entries of the current remote directory, capped at 32 KiB. Codex Agent starts disabled. Once enabled, it can run commands, write within a chosen local project and access the network. Only authorize trusted directories. Authorization resets on restart.
- **Local data.** App-managed chat history and drafts persist across restarts. History files have no additional encryption. API keys default to the current run, with optional Keychain storage. Remove credentials, private paths, conversations and real data from bug reports.

<a id="shortcuts"></a>

## 常用快捷键 / Keyboard shortcuts

| 快捷键 / Keys | 中文 | English |
| --- | --- | --- |
| ⌘0 | 返回编辑器 | Show editor |
| ⌘1 / ⌘2 | 本地目录 / 双栏传输 | Toggle local tree / transfers |
| ⌘3 / ⌘4 | SSH 终端 / 右侧栏 | Toggle terminal / right sidebar |
| ⇧⌘O / ⇧⌘K | 打开本地目录 / 选择文件节点 | Open local folder / choose file host |
| ⇧⌘T / ⇧⌘Return | 新建远程终端 / 最大化或还原 | New remote terminal / maximize or restore |
| ⌘P / ⌘R | 搜索目录 / 刷新目录 | Search directory / refresh directories |
| ⌘F / ⌘L | 全文查找 / 跳转到行 | Find in file / go to line |
| ⌘S / ⇧⌘S | 保存 / 另存本地副本 | Save / save a local copy |
| ⇧⌘A | 展开或收起 AI 助手 | Toggle AI assistant |

## 常见问题 / Troubleshooting

| 现象 / Symptom | 处理方法 / What to check |
| --- | --- |
| `Permission denied` when building | 在源码根目录执行 `chmod +x build.sh swift-build.sh test.sh`。Run this command in the source root, then retry `./build.sh`. |
| `swiftc` unavailable | 检查 Command Line Tools 是否安装完成。Check `xcode-select -p` and `xcrun swiftc --version` before building. |
| 终端能登录，文件树为空 / Shell works but no files appear | 用 ⇧⌘K 单独连接文件节点，确认该节点支持 SFTP。Choose a file host explicitly and check that SFTP is enabled there. |
| 远程定位较慢 / Remote navigation is slow | 首次索引可能需要扫描全文，确认文件节点可非交互运行 `python3`。The first index can require a full scan. Check that non-interactive SSH can run `python3` on the file host. |
| 登录后看不到模型 / Missing models after login | 核对所选入口、可执行文件或 API 地址，再刷新模型。Check the selected integration, executable or API endpoint and refresh the model list. |

<a id="contribute"></a>

## 一起改进 RepublicIDE / Contributing

**这个版本仍在优化。** 欢迎从一次可复现的问题、一处文档修正或一个小功能开始。特别欢迎测试不同的 SSH 网关、网络中断后的续传、大文件编辑中的内存占用、终端尺寸同步和 AI 客户端兼容性。

**This version is still evolving.** A reproducible bug, a documentation fix or a small feature is a good place to start. Useful areas include SSH gateway compatibility, recovery after network interruptions, memory use with large files, terminal resizing and AI client compatibility.

| 代码位置 / Location | 负责内容 / What to look for |
| --- | --- |
| [Sources/Workspace.swift](Sources/Workspace.swift) · [Application.swift](Sources/Application.swift) | 窗口、菜单与示例项目 / Workspace, menus and example project |
| [SFTP.swift](Sources/SFTP.swift) · [GatewayBridge.swift](Sources/GatewayBridge.swift) · [TransferJournal.swift](Sources/TransferJournal.swift) | 连接、网关与续传 / Connections, gateways and resume state |
| [TerminalView.swift](Sources/TerminalView.swift) · [SSHPTY.swift](Sources/SSHPTY.swift) | 终端绘制与远程会话 / Terminal rendering and SSH sessions |
| [PagedFile.swift](Sources/PagedFile.swift) · [DataGrid.swift](Sources/DataGrid.swift) · [PreviewPane.swift](Sources/PreviewPane.swift) | 按需读取、表格与预览 / Windowed reads, tables and previews |
| [kite_index.py](Resources/kite_index.py) · [kite_save.py](Resources/kite_save.py) | 服务器端索引、搜索与增量保存 / Server-side indexing, search and delta saves |
| [AssistantPanel.swift](Sources/AssistantPanel.swift) · [CodexServer.swift](Sources/CodexServer.swift) · [HarnessServer.swift](Sources/HarnessServer.swift) | 对话、模型与客户端集成 / Chats, models and native client integrations |
| [Tests](Tests) · [Tools](Tools) | 回归测试和构建辅助工具 / Regression tests and build helpers |

### 报告问题 / Report an issue

[新建 Issue / Open an issue](https://github.com/keeppeace111/RepublicIDE/issues/new) · [查看已有问题 / Browse issues](https://github.com/keeppeace111/RepublicIDE/issues)

请提供 macOS 和 RepublicIDE 版本、芯片型号、复现步骤、预期与实际结果。大文件问题请注明大致大小、编码、分隔符和本地或远程环境。请用虚构的最小样例，截图和日志先脱敏。

Include your macOS and RepublicIDE versions, chip, steps to reproduce, expected behavior and what actually happened. For large-file issues, include the approximate size, encoding, delimiter and whether the file is local or remote. Use a small synthetic example and redact screenshots and logs.

### 提交修改 / Send a pull request

1. Fork 仓库，在自己的分支上修改一个明确的问题。Fork the repository and create a focused branch for one change.
2. 按上面的安装步骤构建，在 macOS 桌面会话中运行测试。Build as described above and run the tests in a macOS desktop session.
3. 仅暂存相关源码与测试。请勿提交 `.build/`、密钥、真实站点、个人路径或聊天记录。Stage only relevant changes. Exclude build output, credentials, real hosts, private paths and chat history.
4. [提交 Pull Request](https://github.com/keeppeace111/RepublicIDE/compare)，说明改了什么、如何验证及尚未覆盖的场景。[Open a pull request](https://github.com/keeppeace111/RepublicIDE/compare) describing the change, how you verified it and anything left untested.

```bash
./test.sh
```

测试使用 Python 3 和 macOS 自带的 OpenSSH 工具，在隔离的本机环境模拟文件站点及 AI 服务。实际网关和模型仍需单独验证。可选的大文件测试会创建临时测试数据，运行前请确认有足够可用空间。

The suite uses Python 3 and the system OpenSSH tools with isolated local fixtures for file hosts and AI services. Test live gateways and model integrations separately. The optional large-file checks below generate temporary data, so check available disk space first.

```bash
KITE_INDEX_BIG=1 python3 -B Tests/IndexHelperTest.py
KITE_INDEX_BIG=1 python3 -B Tests/IncrementalIndexTest.py
KITE_INPLACE_BIG=1 python3 -B Tests/InPlaceTest.py
```

[返回中文](#zh) · [Back to English](#en)
