---
name: local-html-preview
description: 将任意 workspace 生成的 HTML 文件或目录发布到本地常驻的 nginx 预览服务器，返回稳定的访问地址（默认 http://localhost/，端口由配置决定）。支持 Windows 与 macOS。当用户说"发布到本地预览""本地预览这个网页""发布 html 到本地服务器""做成可本地访问的网页"时使用。
---

# 本地 HTML 预览发布

## 用途
把当前（或任意）workspace 生成的 HTML 文件 / 目录，发布到用户机器上**常驻运行**的 nginx 本地预览服务器，得到一个稳定、可重复访问的本地 URL（`<BASE_URL>/<名称>/`，默认 `http://localhost/`）。适合把交互式报告、可视化、原型页面做成可本地稳定访问的网页。

## 路径约定
- 以下命令均相对**本 skill 目录**执行：`./publish.ps1`、`./build_index.ps1`、`./home.template.html`、`./setup.ps1`、`./setup.sh`。
- 唯一配置源是 `./config.json`：`portCandidates`（默认 `[80, 8080, 8086]`）、`webRoot`、`startupVbs`，以及 `windows.nginxDir` / `windows.startupFolder` 与 `macos.nginxPrefix` / `macos.launchAgent`。
- 覆盖优先级：命令行参数 > 环境变量 `NGINX_DIR` / `PREVIEW_PORT` > `config.json` > 内置默认值。nginx 安装目录与 skill 目录通常不在同一目录树，故以配置值指代。
- `<BASE_URL>` = 实际选定端口对应的 `http://localhost` 或 `http://localhost:<端口>`；`<NGINX_DIR>` 为 Windows 安装目录或 macOS Homebrew 前缀，Web 根目录为 `<NGINX_DIR>/<webRoot>`（默认 `html`）。

## 初始化（换机器必须先做）
- **权限原则**：全程不需要 Windows 管理员或 macOS sudo；不安装任何软件，不默认改动主 `nginx.conf`、启动文件夹或 LaunchAgents。
- **缺少 nginx**：只提醒用户自行安装 nginx，并通过 `-NginxDir` / `--prefix`、环境变量 `NGINX_DIR` 或 `config.json` 提供 nginx 路径；除非用户显式要求，不代为安装。
- **端口选择**：调用时依次尝试 `80 -> 8080 -> 8086`；80 被占用或无绑定权限（macOS 非 root 自动跳过 `<1024`）即降级，选定端口写入独立 `preview.local.conf`。
- **Windows**：`.\setup.ps1` 生成独立 `conf/preview.nginx.conf` 并启动 nginx 独立实例；`-InstallStartup` / `-ApplyConfig` 为显式可选。
- **macOS 假设**：nginx 由 Homebrew 安装（Apple Silicon `/opt/homebrew`、Intel `/usr/local`），Web 根目录 `<前缀>/html`；`./setup.sh` 生成独立 `preview.nginx.conf` 并启动，`--install` / `--apply` 为显式可选；`./setup.sh -h` 看完整说明。
- 初始化脚本创建 Web 根目录、加 `location ~ /\. { deny all; return 404; }` 保护 `.meta.json`、启动并冒烟主页。

## 使用流程
1. 向用户确认两件事：
   - **来源路径**：要发布的 HTML 文件或所在目录的绝对路径。
   - **发布名称**（可选）：作为 URL 子路径的名字；不给则默认用文件名/目录名（自动清理为安全字符）。
2. 调用发布脚本（路径用双引号包裹）：
   ```
   powershell -ExecutionPolicy Bypass -File "./publish.ps1" -Path "<源路径>" -Name "<发布名>" [-Title "<标题>"] [-Description "<描述>"] [-Open] [-Config "<配置>"]
   ```
   （macOS 装了 PowerShell 7 时改用 `pwsh -NoProfile -File "./publish.ps1" ...`。可选 `-Title` / `-Description` 用于在主页卡片上显示更友好的标题与描述；加 `-Open` 可在发布后自动打开浏览器；`-Config` 指向自定义配置文件，默认同目录 `config.json`。）
3. 脚本依次探测 80 → 8080 → 8086（占用或无绑定权限自动降级），读取打印的 `访问地址:` 行，把 URL 反馈给用户。

## 主页 (<BASE_URL>/)
发布后访问根路径 `<BASE_URL>/` 会看到「本地资料馆」索引页（由 `home.template.html` 生成 —— **改样式/交互请改模板，再跑 `build_index.ps1`**，直接改 `index.html` 会被下次生成覆盖）：
- **元素卡**：每个 `html/<名称>/` 目录是一张卡，像元素周期表的一格 —— 编号（按 id 字母序）、大号项目简称、领域色、标题、描述、更新时间。简称取 `.meta.json` 的 `symbol` 字段（发布时 `-Symbol <简称>` 指定，重发不填则沿用旧值）；缺省时取标题里第一个英文词，否则取标题前两个汉字。字号按简称宽度自动缩放（汉字计 2），建议控制在 6 个字符 / 3 个汉字以内。
- **领域**：前端按 id + 标题关键词自动归类为 存储 / 工具 / 系统 / 应用 / 其他（规则在模板 JS 的 `CATS`，按顺序命中即停），顶部胶囊按领域筛选。
- **版本快照折叠 + 版本选择框**：目录名形如 `<主名>-vX_Y_Z` 且 `<主名>` 目录存在时，不单独成卡；主卡底部只显示一个「N 个版本」按钮，点击整张卡片或该按钮弹出模态框，框内逐行列出 1 个当前页 + N 个冻结快照（版本号 / 目录名 / 日期），点整行在新标签打开。Esc / 点遮罩关闭，↑↓ 切换版本，Tab 锁焦点；Ctrl/⌘+点击卡片可绕过弹框直达当前页。无快照的卡片点击仍直接打开页面。
- **置顶**：卡片上的 ☆ 置顶，置顶项单独显示在最上方（`localStorage` 的 `lh_pins`）。
- **排序 / 视图**：最近 / 名称 / 编号（`lh_sort`）；卡片 / 列表（`lh_view`）。
- **搜索与键盘**：搜索匹配标题/描述/目录名/符号/领域并高亮；`/` 或 `Ctrl+K` 聚焦、`↑↓` 在结果间移动、`Enter` 打开（多版本卡片为弹出版本框）、`Esc` 清空；版本框内 `↑↓` 切换版本、`Esc` 关闭。
- **主题**：右上按钮在 跟随系统 / 亮 / 暗 间循环（`lh_theme`）。
- 数据来自各目录 `.meta.json`，`build_index.ps1` 注入 `{{TILES_JSON}}` / `{{BASE_URL}}` / `{{COUNT}}` / `{{GENERATED}}`，页面由前端 JS 渲染。

若手动删除 / 新增了 Web 根下的目录，可运行以下命令重新生成主页：
```
powershell -ExecutionPolicy Bypass -File "./build_index.ps1" [-Port <端口>] [-Config "<配置>"]
```

## 行为约定
- 源为**单个 HTML 文件**：复制到 `<WEB_ROOT>/<名称>/<原文件名>`，URL 指向该文件。
- 源为**目录**：整目录递归复制到 `<WEB_ROOT>/<名称>/`；若内含 `index.html`，URL 为该目录根。
- **重复发布同名会覆盖更新**（先删后拷），URL 保持不变 —— 这正是"稳定本地访问"的含义。
- 发布时先检查 80 端口能否绑定，被占用或无权限则依次尝试 8080、8086，再用独立配置启动 nginx；不请求管理员/sudo，不自动安装软件。

## 同一项目多版本：必须用「主目录 + 快照目录」（用户明确要求，2026-12-09）
用户要求**同一入口、多版本记录**，不是每个版本各起一个入口。规则：
- **当前版**：始终发布到 `-Name <主名>`（如 `handbook`），同名覆盖即更新，入口 URL 不变。
- **历史版**：发布为 `-Name <主名>-vX_Y_Z`（如 `handbook-v1_0_0`）。模板会自动把它折叠进主卡，点击主卡弹出版本选择框，列出「当前页 + N 个冻结快照」。
- **禁止**用 `-2`、`-new`、`-latest` 等后缀另起入口 —— 那会产生两张独立卡片，违反"同一入口"。
- 发布新版本前，先把上一版从主目录复制成 `-vX_Y_Z` 快照目录（用 publish 脚本发布，别手工 cp，否则没有 `.meta.json`，主页卡片日期/标题会出错）。
- 版本号按语义化 `X_Y_Z` 对应 `vX.Y.Z`（如 `1_0_0` → `v1.0.0`）；首次发布也可直接标 `v1_0_0`，不必等有更新才建快照。
- 验证：打开 `<BASE_URL>/`，该项目应只有 **1 张卡**，卡片上有「N 个版本」按钮，点开能看到当前页 + 各冻结快照。若出现多张同名卡，说明命名违规，需删掉违规目录并重建索引。

## 命名与描述规则（用户明确要求，2026-12-09）
用户看到主页上 4 张卡都顶着 `OPN` 简称，要求纠正。规则：
- **symbol 必须全局唯一**，在同一主页不得与任何已发布服务重名 —— 发布前先扫一遍现有 `.meta.json` 的 `symbol`，撞了就换一个更具体的简称（例：`DOC` 留给主手册，专题分析用 `专题`，改动指南用 `指南`，初版快照用 `初版`）。简称建议 ≤3 汉字 / 6 字符。
- **description 必须是内容摘要**，写"这是什么、包含什么、能干什么"，禁止写 BUG 修复、行高调整、版本迭代过程等开发流水内容（例：不要写"修复表格行底部 80px 空白；57 款…"，要写"57 款产品硬件/软件配置、7 组编码规则、10 条工程注释，支持双向联动与全局搜索"）。
- 快照卡的标题/描述同样遵守：标题带版本号区分，描述写其内容摘要，不写"初始版本"这类无信息前缀。
- 发布后验证：跑 `build_index.ps1`，从 `index.html` 的 `tiles-data` 提取所有 `symbol`，确认无重复；再扫一遍 `description` 确认无"修复/空白/BUG"等过程词。

## 注意事项
- 发布名只支持 `A-Za-z0-9_-`，其它字符会被替换为下划线。
- 若 nginx 未运行（如刚开机或进程被关），发布脚本会按配置自动启动；Windows 登录自启由 `setup.ps1` 从 `start-nginx.template.vbs` 生成，macOS 由 `setup.sh` 生成 launchd plist。也可在 `<NGINX_DIR>` 手动运行 nginx。
- 本机若有系统代理（如 Cloudflare WARP），命令行 `curl localhost` 可能被拐走误报 502；验证用 `curl --noproxy '*' <BASE_URL>/`，浏览器访问通常 bypass 代理。
- **编码坑（Windows PowerShell 5.1）**：三个 `.ps1` 脚本（`publish.ps1` / `build_index.ps1` / `setup.ps1`）含中文且均保存为 **UTF-8 BOM**，否则 5.1 按 GBK 读会报"表达式或语句中包含意外的标记 }""字符串缺少终止符"。改写脚本务必保留 BOM；`start-nginx.template.vbs` 与生成的 VBS 则必须 **UTF-8 无 BOM**（WSH 不认 BOM）。
- **调用建议**：PowerShell 7（`pwsh`）下直接用 `& "./publish.ps1" -参数` 或 `pwsh -NoProfile -File "./publish.ps1" ...`，无需再套一层 `powershell`（多套一层反而踩上面的 5.1 编码坑）。
- 部分环境**回显被抑制**（命令成功但拿不到 stdout）：把脚本输出重定向到临时文件（`*> $log`），再读日志拿"访问地址"行。
- **主页 favicon**：模板 `<head>` 内嵌 SVG data-URI favicon，浏览器不再请求 `/favicon.ico`，避免 nginx `error.log` 反复出现 `CreateFile() "html/favicon.ico" failed`。
- **改主页样式的正确姿势**：只改 `home.template.html`，然后跑 `build_index.ps1` 重新生成 `<WEB_ROOT>/index.html`。模板与 `.meta.json` 均按 UTF-8 读取（`-Encoding UTF8`）。
- **主页视觉约定（勿回退）**：卡片悬停只改边框色与底色，不做任何位移/抬升。
