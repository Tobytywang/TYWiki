# TYWiki

成品汇总展示仓库。各项目在自己的工作区独立开发，成品按**是否需要进仓库管理**分两个独立阶段发布：仅本机可见的草稿/私有内容用「发布到本机」，要跨机共享与上线静态站的用「发布到 TYWiki」。两套落点物理隔离。

## 四层职责

| 层 | 位置 | 所有权 |
|---|---|---|
| 开发层 | 各项目自己的工作区（`D:\Workspace\*`、`D:\Repositories\*`） | 各自的开发规范、脚本、笔记，不进本仓库 |
| 本机预览层 | `<本机Web根>/<名称>/`（默认 `<nginx目录>/html`） | 由 `publish-local.ps1` 单向写入，不进 git |
| 仓库成品层 | `sites/pages/<名称>/` | 由 `publish-repo.ps1` 单向写入，只读快照 |
| 分发层 | 本机 nginx 服务本机预览层；GitHub Pages 服务 `sites/` | 只读 |

五条硬约束：
1. 落点隔离：`publish-local.ps1` 只写本机 Web 根、不碰本仓库；`publish-repo.ps1` 只写 `sites/`、不碰本机 Web 根。两份门户完全独立。
2. 单向：工作区 → 各自落点，禁止反向同步工作区，禁止直接编辑落点内的页面。
3. 链接相对化：本机门户 `./<名称>/...`，仓库门户 `./pages/<名称>/...`，一份门户可在任意静态子路径下使用。
4. 来源账：仓库侧每次发布写 `.meta.json` 与 `sites/manifest.json` 的 `source` / `sourceHash` / `publishedAt`；本机侧只写 `.meta.json` 供日后决定是否入库。
5. 不自动 commit：`publish-repo.ps1` 只给 `git add` / `commit` / `push` 提示，提交由人决定。

## 目录结构

```
sites/                       # GitHub Pages 源目录（Settings > Pages > main /sites）
  index.html                # 仓库门户，相对链接 ./pages/...，由 home.template.html 生成
  manifest.json             # 成品 → 源工作区映射与发布时哈希
  pages/<名称>/             # 入库成品：HTML + 自带依赖 + .meta.json
skills/local-html-preview/  # 发布与预览 skill（见其 SKILL.md）
.gitignore                  # 排除 .workbuddy/memory/
```

`manifest.json` 以发布名为键，每项字段：`title`、`source`（源工作区绝对路径）、`sourceHash`（发布时源目录/文件的 SHA-256）、`publishedAt`、`url`（相对链接）。跨机时 `source` 路径可能不存在，不影响浏览与发布；用 `publish-repo.ps1 -Check` 可在本机比对出「源已变更、待重发」的清单。

## 两阶段开发流程

```powershell
# 阶段 0：任一台机器 clone 后初始化本机预览（免管理员 / sudo，端口 80→8080→8086 探测）
# 本机 nginx 的 root 指向本机 Web 根，与仓库 sites/ 完全隔离
powershell -ExecutionPolicy Bypass -File "./skills/local-html-preview/setup.ps1"

# 阶段 A：发布到本机（草稿、私有数据、临时验证；不进仓库）
.\skills\local-html-preview\publish-local.ps1 -Path "<工作区成品>" -Name "<名称>" -Source "<工作区>"

# 阶段 B：确认要入库后，发布到 TYWiki（只写仓库文件，不依赖本机 nginx）
.\skills\local-html-preview\publish-repo.ps1 -Path "<工作区成品>" -Name "<名称>" -Source "<工作区>"

# 人工确认并提交；push 后静态网站自动更新
git -C "<仓库>" add sites/ && git -C "<仓库>" commit -m "Publish <名称>" && git -C "<仓库>" push
```

工作流与规范固化在 `skills/local-html-preview/SKILL.md`，不需要单独的 AGENT.md 或新 skill。

## 入库范围口径

`sites/pages/` 为成品唯一入库位置，按确认清单分批迁移；16 个历史封板快照（`*-vX_Y_Z`）与 `demo` 测试页不入库，版本由 git 管理。

已入库 **13** 项：首批 12 项（compiler-knowledge-map、cryptography-tree、embedded-comm、git-guide、lang-tool-matrix、linux-knowledge-map、linux-trio、llm-tech-guide、mcu-graph、package-managers、hanzi-atlas、gpu-unified-stack ← 工作区 `WebGL`）+ 先期试发的 francais-atlas。

数量账：原 nginx 发布目录 56 个 = 16 快照 + `demo` 1 + 当前版 39；当前版已迁入 12 个，剩余 27 个未迁入（含 OPN 3、Samanea/测试工程 12 等内部数据，公开前需确认敏感度）。
