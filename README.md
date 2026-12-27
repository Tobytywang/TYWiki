# TYWiki

成品汇总展示仓库。各项目在自己的工作区独立开发，完成后把**成品快照**单向发布到本仓库，由本机 nginx 与静态网站共用同一份 `sites/` 展示。

## 三层职责

| 层 | 位置 | 所有权 |
|---|---|---|
| 开发层 | 各项目自己的工作区（`D:\Workspace\*`、`D:\Repositories\*`） | 各自的开发规范、脚本、笔记，不进本仓库 |
| 成品层 | `sites/pages/<名称>/` | 由 `publish.ps1` 单向写入，只读快照 |
| 分发层 | 本机 nginx + GitHub Pages，均指向 `sites/` | 只读 |

五条硬约束：
1. 单向：工作区 → `sites/pages/`，禁止反向同步工作区，禁止直接编辑 `sites/pages/` 内的页面。
2. 落点唯一：发布脚本只写 `sites/pages/`，不写 nginx 安装目录下的 `html/`。
3. 链接相对化：`sites/index.html` 全部使用 `./pages/...`，本地与静态站共用一份。
4. 来源账：每次发布写 `.meta.json` 与 `sites/manifest.json` 的 `source` / `sourceHash` / `publishedAt`。
5. 不自动 commit：脚本只给 `git add` 提示，提交由人决定。

## 目录结构

```
sites/                       # GitHub Pages 源目录（Settings > Pages > main /sites）
  index.html                # 相对链接门户，由 home.template.html 生成
  manifest.json             # 成品 → 源工作区映射与发布时哈希
  pages/<名称>/             # 成品：HTML + 自带依赖 + .meta.json
skills/local-html-preview/  # 发布与预览 skill（见其 SKILL.md）
.gitignore                  # 排除 .workbuddy/memory/
```

`manifest.json` 以发布名为键，每项字段：`title`、`source`（源工作区绝对路径）、`sourceHash`（发布时源目录/文件的 SHA-256）、`publishedAt`、`url`（相对链接）。跨机时 `source` 路径可能不存在，不影响浏览与发布；用 `publish.ps1 -Check` 可在本机比对出「源已变更、待重发」的清单。

## 跨机开发流程

```powershell
# 1. 任一台机器 clone 后初始化本地预览（免管理员 / sudo，端口 80→8080→8086 探测）
powershell -ExecutionPolicy Bypass -File "./skills/local-html-preview/setup.ps1"

# 2. 在各自独立工作区开发，发布成品到本仓库
.\skills\local-html-preview\publish.ps1 -Path "<工作区成品>" -Name "<名称>" -Source "<工作区>"

# 3. 人工确认并提交
git -C "<仓库>" add sites/ && git -C "<仓库>" commit -m "Publish <名称>" && git -C "<仓库>" push

# 4. 其它机器 git pull 即得最新成品；静态网站随 push 自动更新
```

工作流与规范固化在 `skills/local-html-preview/SKILL.md`，不需要单独的 AGENT.md 或新 skill。

## 入库范围口径

`sites/pages/` 为成品唯一入库位置，按确认清单分批迁移；16 个历史封板快照（`*-vX_Y_Z`）与 `demo` 测试页不入库，版本由 git 管理。

已入库 **13** 项：首批 12 项（compiler-knowledge-map、cryptography-tree、embedded-comm、git-guide、lang-tool-matrix、linux-knowledge-map、linux-trio、llm-tech-guide、mcu-graph、package-managers、hanzi-atlas、gpu-unified-stack ← 工作区 `WebGL`）+ 先期试发的 francais-atlas。

数量账：原 nginx 发布目录 56 个 = 16 快照 + `demo` 1 + 当前版 39；当前版已迁入 12 个，剩余 27 个未迁入（含 OPN 3、Samanea/测试工程 12 等内部数据，公开前需确认敏感度）。
