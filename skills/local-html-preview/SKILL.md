---
name: local-html-preview
description: 将任意工作区的 HTML 成品分两个独立阶段发布：发布到本机（publish-local.ps1，写入本机 nginx Web 根，仅本机可见、不进仓库）与发布到 TYWiki（publish-repo.ps1，写入仓库 sites/pages/ 并写来源账、刷新相对链接门户，由人 git commit/push 后才上线静态站）。当用户说"发布到本机""本地预览这个网页""上线本机"用 publish-local.ps1；说"发布成品到TYWiki""入库""发布网页到静态站""做成可本地访问且要进仓库的网页"用 publish-repo.ps1。支持 Windows 与 macOS。
---

# 成品发布与本机预览（local-html-preview）

## 用途
把各独立工作区产出的 HTML 文件 / 目录，按**是否需要进仓库管理**分两条独立链路发布。工作区保持各自独立；本机私有预览与 TYWiki 成品仓库落点物理隔离，互不写入。

| 阶段 | 脚本 | 落点 | 可见范围 | 进 git |
|---|---|---|---|---|
| 发布到本机 | `./publish-local.ps1` | `<本机Web根>/<名称>/`（默认 `<nginx目录>/html`） | 仅本机 nginx | 否 |
| 发布到 TYWiki | `./publish-repo.ps1` | `<TYWIKI>/sites/pages/<名称>/` | 仓库 + 静态站（需人 push） | 是，由人提交 |

判断口径：只是本地先看、草稿、私有数据、临时验证 → **发布到本机**；要跨机共享、长期归档、上线静态网站 → **发布到 TYWiki**。两步互不依赖，同一个成品可以先发本机再决定是否入库。

## 核心模型：四层职责 + 五条硬约束

| 层 | 位置 | 所有权 | 可否直接编辑 |
|---|---|---|---|
| 开发层 | 各项目自己的工作区（如 `D:\Workspace\<项目>`、`D:\Repositories\<项目>`） | 该项目自己的规范、脚本、笔记 | 是，只在各自工作区内 |
| 本机预览层 | `<本机Web根>/<名称>/` | 由 `publish-local.ps1` 单向写入 | 否，只读快照 |
| 仓库成品层 | `<TYWIKI>/sites/pages/<名称>/` | 由 `publish-repo.ps1` 单向写入 | 否，只读快照 |
| 分发层 | 本机 nginx 服务本机预览层；GitHub Pages / 静态站服务 `<TYWIKI>/sites/` | 由 `setup` 与静态托管分别读取 | 否 |

五条硬约束（不得违反）：
1. **落点隔离**：`publish-local.ps1` 只写本机 Web 根，不碰 `<TYWIKI>`；`publish-repo.ps1` 只写 `<TYWIKI>/sites/`，不碰本机 Web 根。两份门户完全独立。唯一允许的跨向操作是 `import-repo.ps1` 从 `<TYWIKI>/sites/pages/` 单向回填 `<本机Web根>`；local 侧脚本不得以任何形式写入 `<TYWIKI>`（包括创建 `sites/pages/` 目录），禁止反向写入仓库。
2. **单向**：工作区 → 各自落点，禁止反向同步工作区，禁止直接在落点内改页面。
3. **链接相对化**：本机门户链接 `./<名称>/...`，仓库门户链接 `./pages/<名称>/...`，都不含 `localhost`，各自在任意子路径下可用。
4. **来源账**：仓库侧每次发布写 `.meta.json` 的 `source` / `sourceHash` 与 `sites/manifest.json`；本机侧只写 `.meta.json` 的 `source` / `sourceHash` 供日后决定是否入库。`publish-repo.ps1 -Check` 核对仓库来源账。
5. **只归档不提交**：`publish-repo.ps1` 只落盘成品与来源账，不启 web 服务、不探测端口、不 `git commit/push`；只打印待提交命令，提交内容由人决定。

## 路径与配置
- 命令均相对**本 skill 目录**执行：`./publish-local.ps1`、`./publish-repo.ps1`、`./import-repo.ps1`、`./reconcile-pages.ps1`、`./sync-skill.ps1`、`./build_index.ps1`、`./setup.ps1`、`./setup.sh`、`./home.template.html`。
- 唯一配置源是 `./config.json`：`portCandidates`（默认 `[80, 8080, 8086]`）、`groups`（默认组间顺序，元素为 `CATS` 的 key，未列出的 key 追加在末尾）、`siteDir`（`sites`）、`pagesDir`（`pages`）、`repoRoot`、`startupVbs`，以及 `windows.nginxDir` / `windows.localWebRoot` / `windows.startupFolder` 与 `macos.nginxPrefix` / `macos.localWebRoot` / `macos.launchAgent`。
- 本机 Web 根覆盖优先级：命令行 `-LocalRoot` / `--local-root` > 环境变量 `NGINX_LOCAL_ROOT` > `config.json` 的 `windows.localWebRoot` / `macos.localWebRoot` > `<nginx目录>/html` 推导。
- 仓库根解析优先级：`-Repo` / `--repo` > 环境变量 `TYWIKI_REPO` > `config.json` 的 `repoRoot` > skill 目录向上两级推导（`<repo>/skills/local-html-preview` → `<repo>`）。解析结果需包含 `.git` 或 `sites`。
- nginx 路径覆盖优先级：命令行 > 环境变量 `NGINX_DIR` > `config.json`；端口选择优先级：`-Port` > `PREVIEW_PORT` > 已存活同源实例（`preview.local.conf` 端口优先，再按候选顺序）> 空闲候选端口；非同源端口一律跳过，候选端口全被非同源服务占用则报错退出。`NGINX_DIR` 与仓库可在不同盘，不强行相对互指。

## 初始化（换机器必须先做）
- **权限原则**：全程不需要 Windows 管理员或 macOS sudo；不安装软件，不默认改主 `nginx.conf`、启动文件夹或 LaunchAgents。
- **缺少 nginx**：只提醒用户自行安装 nginx，并通过 `-NginxDir` / `--prefix`、环境变量 `NGINX_DIR` 或 `config.json` 提供路径；除非用户显式要求，不代为安装。
- **端口选择**：优先复用有同源身份的预览服务（`preview.local.conf` 端口优先，再按 `80 -> 8080 -> 8086` 顺序），否则取第一个空闲候选端口并启动独立 nginx；非同源端口一律跳过，全被占用则报错（macOS 非 root 自动跳过 `<1024`）。选定端口写入独立 `preview.local.conf`，其 `root` 指向本机 Web 根。
- **Windows**：`.\setup.ps1 [-LocalRoot <本机Web根>]` 生成独立 `conf/preview.nginx.conf` 并启动 nginx 独立实例；`-InstallStartup` / `-ApplyConfig` 为显式可选。生成的 `preview.local.conf` 在 `conf/preview.extra.conf` 存在时会 `include` 它（用于机器特有的额外路由，如本机 80 上的 `/api/` 反代与 `/autocamphortree/`），不写死在模板里。
- **macOS 假设**：nginx 由 Homebrew 安装（Apple Silicon `/opt/homebrew`、Intel `/usr/local`），Web 根默认 `<nginx前缀>/html`，`./setup.sh [--local-root <路径>]` 生成独立 `preview.nginx.conf` 并启动；`--install` / `--apply` 为显式可选；`./setup.sh -h` 看完整说明。与 Windows 一致：`preview.extra.conf` 存在时也会在 `preview.local.conf` 的 server 块内 `include` 它。
- **自动分派与同源保护**：`publish-local.ps1` 按平台自动调用初始化脚本——Windows 调 `setup.ps1`，macOS 调 `setup.sh`（传 `--config` / `--prefix` / `--local-root` / `-p`）。两端共用 `<日志目录>/preview.lock` 原子目录锁与 `<本机Web根>/preview-identity.json` 身份文件（含 `skill` / `webRoot` / `nginxDir` / `conf` / `port` / `instanceId` / `createdAt`）；身份校验要求 `skill` / `webRoot` / `nginxDir` / `port` 一致，非同源端口一律跳过，不复用也不覆盖。从端口选择、初始化、拷成品、写 `.meta.json` 到重生成 `<本机Web根>/index.html`，全过程持同一把锁；调用初始化脚本时分别传 `-SkipLock` / `--no-lock` 避免重入，独立运行 `setup.ps1` / `setup.sh` 时仍自行拿锁。锁只回收「持有者进程已不存在」的僵锁（按 `owner.json` 的 pid 判定），活进程的锁一律不抢，超时报错并打印持有者 pid 与获取时间。
- **首次 git clone 部署顺序**：`git clone <TYWIKI仓库>` → `setx TYWIKI_REPO <仓库路径>`（三处副本统一配置源，三份 `config.json` 的 `repoRoot` 均留空）→ `.\setup.ps1`（起服务、写身份文件）→ 可选 `.\import-repo.ps1`（把 `<repo>/sites/pages/*` 单向回填 `<本机Web根>` 并重建本机门户；不启服务、不写仓库，同名默认按 `.meta.json` 的 `updated` 保留较新者，`-Force` 才覆盖，不改写 `.meta.json`）。
- **多 agent 约定**：多个 agent 共用同一台 nginx、同一个本机 Web 根与同一套 `preview-identity.json` / `preview.lock`，靠 `-Name` 前缀区分落点（如 `workbuddy-<项目>` / `codex-<项目>`），不要为每个 agent 单独起 nginx 实例；skill 分发以 TYWiki 归档为唯一权威，唯二物理目标是 `~\.cc-switch\skills\local-html-preview`（由 cc-switch Junction 分发到 5 个 agent）与 `~\.agent\skills\local-html-preview`（`.workbuddy\skills\local-html-preview` 为指向它的 Junction）；禁止在目标内改配置或脚本，归档 commit 后运行 `./sync-skill.ps1` 单向全量镜像（不比时间戳、不做自动覆盖）。`./sync-skill.ps1 -Check` 为只读核对：输出归档 HEAD、工作区是否脏、上次同步记录（`%LOCALAPPDATA%\local-html-preview\sync-state.json`，同步成功时写入、不入库）与两个物理目标的逐文件差异；一致返回 0，有差异或 HEAD 已前进返回 1。固定收尾流程：改归档 → commit → `./sync-skill.ps1` → `./sync-skill.ps1 -Check`（返回 0 才算分发完成）。
- 静态网站托管：GitHub Pages 选 `main` 分支 `/sites`，无需构建；仓库门户全为相对链接，放到任意静态网站子路径同样可用。

## 阶段 A：发布到本机（不进仓库）
```
powershell -ExecutionPolicy Bypass -File "./publish-local.ps1" -Path "<源路径>" -Name "<发布名>" [-Source "<源工作区>"] [-Title "<标题>"] [-Description "<描述>"] [-Symbol "<简称>"] [-LocalRoot "<本机Web根>"] [-Port <端口>] [-ResetMeta] [-Open]
```
macOS 装 PowerShell 7 时用 `pwsh -NoProfile -File "./publish-local.ps1" ...`。`-Name` 默认取文件名/目录名（清洗为 `A-Za-z0-9_-`）。
脚本做：计算 `sourceHash` → 必要时探测端口并启动本机独立 nginx → 清理 `<本机Web根>/<名称>/` → 拷入成品与全部依赖 → 写 `.meta.json` → 重生成 `<本机Web根>/index.html` → 输出本机访问地址。**不写 `<TYWIKI>`，不做 git 操作**。重发时 `-Title` / `-Description` 不填会沿用旧 `.meta.json` 的值（输出打印「继承标题/继承描述」；内容变了但沿用旧描述会黄字提示），要清空重写传 `-ResetMeta`。

## 阶段 B：发布到 TYWiki（入库，由人提交）
```
powershell -ExecutionPolicy Bypass -File "./publish-repo.ps1" -Path "<源路径>" -Name "<发布名>" [-Source "<源工作区>"] [-Title "<标题>"] [-Description "<描述>"] [-Symbol "<简称>"] [-Repo "<仓库>"] [-Config "<配置>"] [-ResetMeta]
```
脚本做：计算 `sourceHash` → 持 `<repo>/sites/.archive.lock`（已在 `.gitignore`）→ 清理 `<repo>/sites/pages/<名称>/` → 拷入成品与全部依赖 → 写 `.meta.json` 与 `sites/manifest.json` → 重生成 `sites/index.html` → 输出相对链接与待提交命令。**不启 web 服务、不探测端口、不写本机 Web 根，不自动 commit/push**；`git push` 后静态网站自动更新。重发时 `-Title` / `-Description` 不填会沿用旧 `.meta.json` 的值（输出打印「继承标题/继承描述」），要清空重写传 `-ResetMeta`。

检查源工作区是否已变更、需要重发：`./publish-repo.ps1 -Check`（只读，比对 `manifest.json` 中每个 `sourceHash`，输出「已变更 / 一致 / 源不存在 / 无来源记录」数量账）。跨机时源路径不存在的条目自动跳过。

## 页面差异核对与收敛（本机 vs 仓库）
```
powershell -ExecutionPolicy Bypass -File "./reconcile-pages.ps1" [-LocalRoot "<本机Web根>"] [-Repo "<仓库>"]            # 默认只读核对
powershell -ExecutionPolicy Bypass -File "./reconcile-pages.ps1" -InitBaseline                                        # 写机器级基线
powershell -ExecutionPolicy Bypass -File "./reconcile-pages.ps1" -Push                                               # 本机新 -> 仓库
powershell -ExecutionPolicy Bypass -File "./reconcile-pages.ps1" -Pull                                               # 仓库新 -> 本机
powershell -ExecutionPolicy Bypass -File "./reconcile-pages.ps1" -PullMeta                                           # 仅元数据差异：补 source/sourceHash/symbol
```
默认只读比较 `<本机Web根>` 与 `<TYWIKI>/sites/pages` 的目录名并集，输出数量账与清单：`一致 / 仅元数据差异 / 本机新 / 仓库新 / 冲突 / 无基线差异 / 仅本机未归档 / 仅仓库`，并检查两份门户指纹（`index.html` 首行 `<!-- build-fp: ... -->` 与「模板 + 配置 + 条目清单」重算值比对）；`本机新 / 仓库新 / 仅本机未归档 / 仅仓库` 都是正常的待同步状态（类似 git 本地未推送 / 未拉取），不计异常；只有「冲突」「仅元数据差异」或门户指纹过期才返回 1，否则返回 0。口径：内容指纹 = 目录树哈希（排除 `.meta.json`，文本类文件先把 CRLF 归一为 LF，避免行尾误报）；元数据差异 = `title/description/symbol/source/sourceHash` 任一不同（忽略 `created/updated`）；`本机新/仓库新/冲突` 依据机器级基线 `%LOCALAPPDATA%\local-html-preview\pages-state.json`，无基线（或基线记录时两侧已分叉）时按 `updated` 推断较新者并标注「按 updated 推断」。`-Push` 只推 `source` 存在且与 `sourceHash` 一致的页面（内部调 `publish-repo.ps1 -Path <source>`，不污染来源账），其余列「需人工」；`-Pull` 拷目录不改写 `.meta.json` 并重建本机门户；`-PullMeta` 只补缺失字段不覆盖已有值；每次动作后刷新基线。冲突（两边都改）按 git merge 规则人工解决：不自动合并，`-Check` 报红并列出两侧 `updated`，用 `-Resolve local|repo -Name <页面>` 逐页选边——选 `repo` 先把本机旧版备份到 `<本机Web根>\.conflicts\<页面>.<时间戳>\`（点目录不进门户）再拷仓库版并重建本机门户；选 `local` 走 `publish-repo` 推送（要求本机 `source` 可信），仓库旧版留在 git 历史。核对/动作期间短暂持 `preview.lock`。

## 主页（`<本机Web根>/index.html` 与 `<TYWIKI>/sites/index.html`，均由 `home.template.html` 生成）
**改样式/交互请改模板，再跑 `build_index.ps1`**，直接改 `index.html` 会被下次生成覆盖。两份门户分别读取各自根下目录的 `.meta.json`，`build_index.ps1` 注入 `{{TILES_JSON}}` / `{{GROUPS_JSON}}` / `{{BASE_URL}}` / `{{COUNT}}` / `{{GENERATED}}`，页面由前端 JS 渲染。
- **元素卡**：每个目录是一张卡 —— 编号（按 id 字母序）、大号项目简称、领域色、标题、描述、更新时间。简称取 `.meta.json` 的 `symbol`（发布时 `-Symbol <简称>` 指定，重发不填则沿用旧值），缺省时取标题里第一个英文词或前两个汉字；建议 ≤3 汉字 / 6 字符。
- **领域**：前端按 id + 标题关键词自动归类为 存储 / 工具 / 语言 / 编程 / 系统 / 应用 / 其他（规则在模板 JS 的 `CATS`，按顺序命中即停；「语言」收汉字/法语，「编程」收编译/GPU 全栈/工具链，「系统」另收嵌入/MCU/密码学），顶部胶囊按领域筛选；正文按领域分节显示（带领域色标与数量，组内沿用当前排序，置顶独立成节在最前）。
- **顺序配置与拖动**：`config.json` 的 `groups` 定义默认组序（key 列表，未列出的 key 按 `CATS` 顺序补在末尾），改后重跑 `build_index.ps1` 生效。拖动顶部筛选胶囊调组序（克隆原胶囊含色标/名称/数量并 1:1 跟手浮起，前/后红色竖线出现时目标胶囊边框同步变深，与悬停同色，无额外外框；松手即放置），写入浏览器 `lh_groupOrder`，优先级高于配置文件；同组内卡片与胶囊用同一套触发和落点反馈：按下移动 ≥5px 即拿起（**无长按等待**），整张卡片克隆 1:1 跟随指针且始终位于最上层（`z-index:200`），源位留虚线占位，卡片链接已禁浏览器原生拖 URL；拖动中其它卡片不让位，**目标卡边框变深 + 前/后红竖线依附目标卡边缘同步出现**（并排左右竖线、列表上下横线，与顶部胶囊完全同款），松手才写入 `lh_itemOrder[组key]` 一次落位。位移 <5px 仍走正常点击/滚动。落点按**浮起卡中心**（非鼠标抓取点）判定：中心在目标卡中线左/半=插前、右/下半=插后，缝隙取两卡中线归属。结果优先级高于 `lh_sort`；落点与当前顺序相同则不动。点工具条「恢复排序」同时清除两者、回到默认；点「最近/名称/编号」只清除 `lh_itemOrder`。localStorage 按 origin 独立：本机门户与静态站各存各的，不跨机同步。
- **版本快照折叠 + 版本选择框**：目录名形如 `<主名>-vX_Y_Z` 且 `<主名>` 目录存在时，不单独成卡；主卡底部显示「N 个版本」按钮，点击整张卡片或该按钮弹出模态框，逐行列出当前页 + N 个冻结快照（版本号 / 目录名 / 日期），点整行在新标签打开。Esc / 点遮罩关闭，↑↓ 切换版本，Tab 锁焦点；Ctrl/⌘+点击卡片绕过弹框直达当前页。
- **置顶 / 排序 / 视图**：☆ 置顶（`lh_pins`）；最近 / 名称 / 编号（`lh_sort`，组内未手动排序时生效）；卡片 / 列表（`lh_view`）。
- **搜索与键盘**：匹配标题/描述/目录名/符号/领域并高亮；`/` 或 `Ctrl+K` 聚焦、`↑↓` 移动、`Enter` 打开、`Esc` 清空。
- **主题**：右上按钮在 跟随系统 / 亮 / 暗 间循环（`lh_theme`）。

手工增删目录后重新生成对应门户：
```
powershell -ExecutionPolicy Bypass -File "./build_index.ps1" -Scope local [-LocalRoot "<本机Web根>"]
powershell -ExecutionPolicy Bypass -File "./build_index.ps1" -Scope repo  [-Repo "<仓库>"]
```

## 多版本与命名规则
- **同一项目多版本必须「主目录 + 快照目录」**：当前版始终发到 `-Name <主名>`，同名覆盖即更新；历史版发到 `-Name <主名>-vX_Y_Z`，模板自动折叠进主卡。
- **禁止**用 `-2`、`-new`、`-latest` 等后缀另起入口 —— 会产生两张独立卡片，违反"同一入口"。
- 发布新版本前，先把上一版用对应发布脚本发成 `-vX_Y_Z` 快照（别手工 cp，否则缺 `.meta.json`，卡片日期/标题会出错）。版本号按语义化 `X_Y_Z` 对应 `vX.Y.Z`。
- 验证：打开对应门户，该项目应只有 **1 张卡**，卡片上有「N 个版本」按钮，点开能看到当前页 + 各冻结快照。
- **symbol 在各自门户内唯一**：同一门户不得与任何已发布项重名；发布前先扫现有 `.meta.json` 的 `symbol`，撞了换更具体的简称。
- **description 必须是内容摘要**：写"这是什么、包含什么、能干什么"，禁止写 BUG 修复、行高调整、版本迭代过程等开发流水内容。
- 验证：跑 `build_index.ps1`，从 `index.html` 的 `tiles-data` 提取所有 `symbol` 确认无重复，再扫 `description` 确认无"修复/空白/BUG"等过程词。

## 注意事项
- 源为**单个 HTML 文件**：复制到 `<落点>/<名称>/<原文件名>`，链接指向该文件。
- 源为**目录**：整目录递归复制；自带依赖（JS/CSS/字体/数据文件）一并拷入，静态托管可独立运行，不依赖源工作区。
- **重复发布同名会覆盖更新**（先删后拷），URL 与入口保持不变。
- 若本机 nginx 未运行，阶段 A 会按配置自动启动；Windows 自启 VBS 由 `setup.ps1` 生成，macOS launchd plist 由 `setup.sh` 生成。阶段 B 不依赖本机 nginx。
- 本机若有系统代理（如 Cloudflare WARP），命令行 `curl localhost` 可能被拐走误报 502；验证用 `curl --noproxy '*' <BASE_URL>/`，浏览器访问通常 bypass 代理。
- **编码坑（Windows PowerShell 5.1）**：八个 `.ps1` 脚本（`publish-local.ps1` / `publish-repo.ps1` / `import-repo.ps1` / `reconcile-pages.ps1` / `sync-skill.ps1` / `build_index.ps1` / `setup.ps1` / `common.ps1`）含中文，均保存为 **UTF-8 BOM**，否则 5.1 按 GBK 读会报"表达式或语句中包含意外的标记 }""字符串缺少终止符"。改写脚本务必保留 BOM；`start-nginx.template.vbs` 与生成的 VBS 必须 **UTF-8 无 BOM**（WSH 不认 BOM）。`.meta.json`、`manifest.json`、`index.html` 统一 **UTF-8 无 BOM**。
- **调用建议**：PowerShell 7（`pwsh`）下直接用 `& "./publish-local.ps1" -参数` 或 `pwsh -NoProfile -File "./publish-local.ps1" ...`，无需再套一层 `powershell`（多套一层反而踩上面的 5.1 编码坑）。
- 部分环境**回显被抑制**（命令成功但拿不到 stdout）：把输出重定向到临时文件（`*> $log`），再读日志拿"访问地址"行。
- **主页 favicon**：模板 `<head>` 内嵌 SVG data-URI favicon，浏览器不再请求 `/favicon.ico`，避免 nginx `error.log` 出现 `CreateFile() "favicon.ico" failed`。
- **主页视觉约定（勿回退）**：卡片悬停只改边框色与底色，不做任何位移/抬升。
