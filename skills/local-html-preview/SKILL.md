---
name: local-html-preview
description: 将任意工作区的 HTML 文件或目录单向发布为 TYWiki 仓库中的成品快照（sites/pages/<名称>/），写来源账并刷新相对链接的静态主页；本机 nginx 与 GitHub Pages 共用同一份 sites 目录。当用户说"发布到本地预览""发布成品到TYWiki""发布网页到静态站""本地预览这个网页""做成可本地访问的网页"时使用。支持 Windows 与 macOS。
---

# 成品发布与本地预览（local-html-preview）

## 用途
把各独立工作区产出的 HTML 文件 / 目录，发布为 `TYWiki` 仓库中的只读成品快照，并生成本地与静态网站共用的相对链接门户。工作区保持各自独立，仓库汇总展示与分发。

## 核心模型：三层职责 + 五条硬约束

| 层 | 位置 | 所有权 | 可否直接编辑 |
|---|---|---|---|
| 开发层 | 各项目自己的工作区（如 `D:\Workspace\<项目>`、`D:\Repositories\<项目>`） | 该项目自己的规范、脚本、笔记 | 是，只在各自工作区内 |
| 成品层 | `<TYWIKI>/sites/pages/<名称>/` | 由 `publish.ps1` 单向写入 | 否，只读快照 |
| 分发层 | 本机 nginx + GitHub Pages（均指向 `<TYWIKI>/sites/`） | 由 `setup` 与静态托管读取 | 否 |

五条硬约束（不得违反）：
1. **单向**：工作区 → `sites/pages/`，禁止反向同步工作区，禁止在 `sites/pages/` 内直接改页面。
2. **落点唯一**：`publish.ps1` 只写 `<repo>/sites/pages/`，不再写 nginx 安装目录下的 `html/`。
3. **链接相对化**：索引链接注入 `./pages/...`，一份 `index.html` 同时供本机 nginx 与静态网站（含子路径托管）使用。
4. **来源账**：每次发布写 `.meta.json` 的 `source` / `sourceHash` 与 `sites/manifest.json`，跨机也可追溯成品来自哪个工作区。
5. **不自动 commit**：脚本只打印 `git add` / `git commit` 提示，提交内容由人决定。

## 路径与配置
- 命令均相对**本 skill 目录**执行：`./publish.ps1`、`./build_index.ps1`、`./setup.ps1`、`./setup.sh`、`./home.template.html`。
- 唯一配置源是 `./config.json`：`portCandidates`（默认 `[80, 8080, 8086]`）、`siteDir`（默认 `sites`）、`pagesDir`（默认 `pages`）、`repoRoot`、`startupVbs`，以及 `windows.nginxDir` / `windows.startupFolder` 与 `macos.nginxPrefix` / `macos.launchAgent`。
- 仓库根解析优先级：`-Repo` / `--repo` > 环境变量 `TYWIKI_REPO` > `config.json` 的 `repoRoot` > skill 目录向上两级推导（`<repo>/skills/local-html-preview` → `<repo>`）。解析结果需包含 `.git` 或 `sites`。
- nginx 路径覆盖优先级：命令行 > 环境变量 `NGINX_DIR` > `config.json`；端口覆盖优先级：命令行 > `PREVIEW_PORT` > 端口探测。`NGINX_DIR` 与仓库可在不同盘，不强行相对互指。
- `<WEB_ROOT>` = `<TYWIKI>/<siteDir>`，成品根 = `<WEB_ROOT>/<pagesDir>`；`<BASE_URL>` = 实际端口对应的 `http://localhost` 或 `http://localhost:<端口>`（仅用于本机访问与提示，索引本身不含 localhost）。

## 初始化（换机器必须先做）
- **权限原则**：全程不需要 Windows 管理员或 macOS sudo；不安装软件，不默认改主 `nginx.conf`、启动文件夹或 LaunchAgents。
- **缺少 nginx**：只提醒用户自行安装 nginx，并通过 `-NginxDir` / `--prefix`、环境变量 `NGINX_DIR` 或 `config.json` 提供路径；除非用户显式要求，不代为安装。
- **端口选择**：依次尝试 `80 -> 8080 -> 8086`，占用或无绑定权限即降级（macOS 非 root 自动跳过 `<1024`），选定端口写入独立 `preview.local.conf`，其 `root` 指向 `<WEB_ROOT>`。
- **Windows**：`.\setup.ps1 [-Repo <仓库>]` 生成独立 `conf/preview.nginx.conf` 并启动 nginx 独立实例；`-InstallStartup` / `-ApplyConfig` 为显式可选。
- **macOS 假设**：nginx 由 Homebrew 安装（Apple Silicon `/opt/homebrew`、Intel `/usr/local`），`./setup.sh` 生成独立 `preview.nginx.conf` 并启动；`--install` / `--apply` 为显式可选；`./setup.sh -h` 看完整说明。
- 静态网站托管：GitHub Pages 选 `main` 分支 `/sites`，无需构建；因索引全为相对链接，放到任意静态网站子路径同样可用。

## 使用流程
1. 确认来源：要发布的 HTML 文件或目录路径，以及源工作区路径（默认同 `-Path`，可用 `-Source` 单独指定）。
2. 调用发布脚本：
   ```
   powershell -ExecutionPolicy Bypass -File "./publish.ps1" -Path "<源路径>" -Name "<发布名>" -Source "<源工作区>" [-Title "<标题>"] [-Description "<描述>"] [-Symbol "<简称>"] [-Repo "<仓库>"] [-Open] [-Config "<配置>"]
   ```
   macOS 装 PowerShell 7 时用 `pwsh -NoProfile -File "./publish.ps1" ...`。`-Name` 默认取文件名/目录名（清洗为 `A-Za-z0-9_-`）。
3. 脚本做：计算 `sourceHash` → 清理 `<WEB_ROOT>/<pagesDir>/<名称>/` → 拷入成品与全部依赖 → 写 `.meta.json` 与 `manifest.json` → 重生成 `sites/index.html` → 输出本地访问地址、相对链接与待提交命令。
4. 按输出的提示由人执行 `git add` / `git commit` / `git push`；push 后静态网站自动更新。
5. 检查源工作区是否已变更、需要重发：`./publish.ps1 -Check`（只读，比对 `manifest.json` 中每个 `sourceHash`，输出「已变更 / 一致 / 源不存在 / 无来源记录」数量账）。跨机时源路径不存在的条目自动跳过，不影响浏览与发布。

## 主页（`sites/index.html`，由 `home.template.html` 生成）
**改样式/交互请改模板，再跑 `build_index.ps1`**，直接改 `index.html` 会被下次生成覆盖。数据来自 `sites/pages/` 各目录 `.meta.json`，`build_index.ps1` 注入 `{{TILES_JSON}}` / `{{BASE_URL}}` / `{{COUNT}}` / `{{GENERATED}}`，页面由前端 JS 渲染。
- **元素卡**：每个 `pages/<名称>/` 目录是一张卡 —— 编号（按 id 字母序）、大号项目简称、领域色、标题、描述、更新时间。简称取 `.meta.json` 的 `symbol`（发布时 `-Symbol <简称>` 指定，重发不填则沿用旧值），缺省时取标题里第一个英文词或前两个汉字；建议 ≤3 汉字 / 6 字符。
- **领域**：前端按 id + 标题关键词自动归类为 存储 / 工具 / 系统 / 应用 / 其他（规则在模板 JS 的 `CATS`，按顺序命中即停），顶部胶囊按领域筛选。
- **版本快照折叠 + 版本选择框**：目录名形如 `<主名>-vX_Y_Z` 且 `<主名>` 目录存在时，不单独成卡；主卡底部显示「N 个版本」按钮，点击整张卡片或该按钮弹出模态框，逐行列出当前页 + N 个冻结快照（版本号 / 目录名 / 日期），点整行在新标签打开。Esc / 点遮罩关闭，↑↓ 切换版本，Tab 锁焦点；Ctrl/⌘+点击卡片绕过弹框直达当前页。
- **置顶 / 排序 / 视图**：☆ 置顶（`lh_pins`）；最近 / 名称 / 编号（`lh_sort`）；卡片 / 列表（`lh_view`）。
- **搜索与键盘**：匹配标题/描述/目录名/符号/领域并高亮；`/` 或 `Ctrl+K` 聚焦、`↑↓` 移动、`Enter` 打开、`Esc` 清空。
- **主题**：右上按钮在 跟随系统 / 亮 / 暗 间循环（`lh_theme`）。

若手工增删了 `sites/pages/` 下的目录，重新生成主页：
```
powershell -ExecutionPolicy Bypass -File "./build_index.ps1" [-Repo "<仓库>"] [-Config "<配置>"]
```

## 多版本与命名规则
- **同一项目多版本必须「主目录 + 快照目录」**：当前版始终发到 `-Name <主名>`，同名覆盖即更新；历史版发到 `-Name <主名>-vX_Y_Z`，模板自动折叠进主卡。
- **禁止**用 `-2`、`-new`、`-latest` 等后缀另起入口 —— 会产生两张独立卡片，违反"同一入口"。
- 发布新版本前，先把上一版从主目录用 publish 脚本发成 `-vX_Y_Z` 快照（别手工 cp，否则缺 `.meta.json`，卡片日期/标题会出错）。版本号按语义化 `X_Y_Z` 对应 `vX.Y.Z`。
- 验证：打开主页，该项目应只有 **1 张卡**，卡片上有「N 个版本」按钮，点开能看到当前页 + 各冻结快照。
- **symbol 全局唯一**：同一主页不得与任何已发布项重名；发布前先扫现有 `.meta.json` 的 `symbol`，撞了换更具体的简称。
- **description 必须是内容摘要**：写"这是什么、包含什么、能干什么"，禁止写 BUG 修复、行高调整、版本迭代过程等开发流水内容。
- 验证：跑 `build_index.ps1`，从 `index.html` 的 `tiles-data` 提取所有 `symbol` 确认无重复，再扫 `description` 确认无"修复/空白/BUG"等过程词。

## 注意事项
- 源为**单个 HTML 文件**：复制到 `<WEB_ROOT>/<pagesDir>/<名称>/<原文件名>`，链接指向该文件。
- 源为**目录**：整目录递归复制；自带依赖（JS/CSS/字体/数据文件）一并拷入，静态网站可独立运行，不依赖源工作区。
- **重复发布同名会覆盖更新**（先删后拷），URL 与入口保持不变。
- 若 nginx 未运行（刚开机或进程被关），发布脚本会按配置自动启动；Windows 自启 VBS 由 `setup.ps1` 生成，macOS launchd plist 由 `setup.sh` 生成。
- 本机若有系统代理（如 Cloudflare WARP），命令行 `curl localhost` 可能被拐走误报 502；验证用 `curl --noproxy '*' <BASE_URL>/`，浏览器访问通常 bypass 代理。
- **编码坑（Windows PowerShell 5.1）**：三个 `.ps1` 脚本（`publish.ps1` / `build_index.ps1` / `setup.ps1`）及 `common.ps1` 含中文，均保存为 **UTF-8 BOM**，否则 5.1 按 GBK 读会报"表达式或语句中包含意外的标记 }""字符串缺少终止符"。改写脚本务必保留 BOM；`start-nginx.template.vbs` 与生成的 VBS 必须 **UTF-8 无 BOM**（WSH 不认 BOM）。`.meta.json`、`manifest.json`、`index.html` 统一 **UTF-8 无 BOM**。
- **调用建议**：PowerShell 7（`pwsh`）下直接用 `& "./publish.ps1" -参数` 或 `pwsh -NoProfile -File "./publish.ps1" ...`，无需再套一层 `powershell`（多套一层反而踩上面的 5.1 编码坑）。
- 部分环境**回显被抑制**（命令成功但拿不到 stdout）：把输出重定向到临时文件（`*> $log`），再读日志拿"访问地址"行。
- **主页 favicon**：模板 `<head>` 内嵌 SVG data-URI favicon，浏览器不再请求 `/favicon.ico`，避免 nginx `error.log` 出现 `CreateFile() "favicon.ico" failed`。
- **主页视觉约定（勿回退）**：卡片悬停只改边框色与底色，不做任何位移/抬升。
