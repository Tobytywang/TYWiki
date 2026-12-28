# publish-repo.ps1 - 将工作区成品单向发布到 TYWiki 仓库 sites/pages/，并刷新静态主页
# 用法见 -Help / -h
param(
  [string]$Path = "",
  [string]$Name = "",
  [string]$Title = "",
  [string]$Description = "",
  [string]$Symbol = "",
  [string]$Repo = "",
  [string]$Source = "",
  [string]$Config = "",
  [switch]$Check = $false,
  [switch]$ResetMeta = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo
$SCRIPT_DIR = $PSScriptRoot
$HTML_ROOT   = $plat.WebRoot
$PAGES_ROOT  = $plat.PagesRoot
$MANIFEST    = $plat.ManifestPath

function Show-Help {
  Write-Host @"
用法: publish-repo.ps1 -Path <源路径> [-Name <发布名>] [-Title <标题>] [-Description <描述>] [-Symbol <简称>] [-Repo <仓库>] [-Source <工作区>] [-Config <配置>] [-Check] [-ResetMeta] [-Help|-h]

将工作区成品单向发布到 TYWiki 仓库 <仓库>/sites/pages/<名称>/，
写 .meta.json 与 sites/manifest.json 来源账，并刷新静态主页索引。
只操作仓库文件：不启 web 服务、不探测端口、不写本机 Web 根、不自动 git commit/push；提交由人决定。
仅发布到本机的临时/私有内容请用 .\publish-local.ps1。

参数:
  -Path          必填（除 -Check / -Help）。要发布的 HTML 文件或目录路径。
  -Name          可选。发布名(URL 子路径)。默认取文件名/目录名(自动清理为安全字符)。
  -Title         可选。主页卡片标题；不填则沿用旧 .meta.json 的标题，没有旧值才用发布名。
  -Description   可选。主页卡片描述文字（内容摘要，不写开发流水）；不填则沿用旧 .meta.json 的描述。
  -Symbol        可选。卡片大号简称，全局唯一；不填则沿用旧值或由主页推断。
  -Repo          可选。TYWiki 仓库根目录；默认环境变量 TYWIKI_REPO > config.json > skill 上级目录推导（需含 .git 或 sites）。
  -Source        可选。源工作区路径，写入来源账用于 -Check 比对；默认同 -Path。
  -Config        可选。配置文件路径，默认同目录 config.json。
  -Check         只比对 manifest.json 记录的源哈希，列出「已变更/一致/源不存在」，不写文件。
  -ResetMeta     可选。不继承旧 .meta.json 的 title/description，按本次参数（或发布名/空）重写。
  -Help|-h       显示本帮助。

示例:
  .\publish-repo.ps1 -Path ".\report.html" -Name fio-bench -Source . -Title "FIO 看板"
  .\publish-repo.ps1 -Path ".\site" -Name mysite -Repo "D:\Repositories\TYWiki"
  .\publish-repo.ps1 -Check
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }
if ($Path -eq "" -and -not $Check) { Show-Help; exit 1 }
if (-not $plat.RepoRoot -or -not (Test-Path $plat.WebRoot)) {
  Write-Host "错误: 未找到 TYWiki 仓库根目录或 sites 目录。请用 -Repo <仓库路径>、环境变量 TYWIKI_REPO 或 config.json 的 repoRoot 指定。" -ForegroundColor Red
  exit 1
}

# 来源账比对模式：不写任何文件
if ($Check) {
  if (-not (Test-Path $MANIFEST)) {
    Write-Host "尚无来源账: $MANIFEST" -ForegroundColor Yellow
    exit 0
  }
  try { $man = Get-Content $MANIFEST -Raw -Encoding UTF8 | ConvertFrom-Json } catch {
    Write-Host "错误: 无法解析 $MANIFEST" -ForegroundColor Red; exit 1
  }
  $changed = 0; $same = 0; $missing = 0; $nosrc = 0
  foreach ($prop in $man.PSObject.Properties) {
    $entry = $prop.Value
    if (-not $entry.source -or -not $entry.sourceHash) { $nosrc++; continue }
    if (-not (Test-Path $entry.source)) {
      $missing++
      Write-Host ("{0,-28} 源不存在  {1}" -f $prop.Name, $entry.source) -ForegroundColor DarkGray
      continue
    }
    try { $cur = Get-TreeHash $entry.source } catch { $missing++; continue }
    if ($cur -ne $entry.sourceHash) {
      $changed++
      Write-Host ("{0,-28} 已变更    {1}" -f $prop.Name, $entry.source) -ForegroundColor Yellow
    } else {
      $same++
      Write-Host ("{0,-28} 一致      {1}" -f $prop.Name, $entry.source) -ForegroundColor Green
    }
  }
  $total = $changed + $same + $missing + $nosrc
  Write-Host "检查完成: 共 $total 项 = 已变更 $changed + 一致 $same + 源不存在 $missing + 无来源记录 $nosrc"
  exit 0
}

if (-not (Test-Path $Path)) {
  Write-Host "错误: 源路径不存在: $Path" -ForegroundColor Red
  exit 1
}
$srcAbs = (Resolve-Path $Path).Path
if ($Source -and -not (Test-Path $Source)) {
  Write-Host "错误: -Source 指定路径不存在: $Source" -ForegroundColor Red
  exit 1
}
$sourceAbs = if ($Source) { (Resolve-Path $Source).Path } else { $srcAbs }
$sourceHash = Get-TreeHash $sourceAbs

if ($Name -eq "") {
  $item0 = Get-Item $srcAbs
  $Name = if ($item0.PSIsContainer) { $item0.Name } else { $item0.BaseName }
}
$Name = $Name -replace '[^A-Za-z0-9_\-]', '_'

# 归档侧独立锁：只保护 <repo>/sites 内的写入，与 local 侧 preview.lock 完全分离
$ARCHIVE_LOCK = Join-Path $plat.WebRoot ".archive.lock"
New-PreviewLock $ARCHIVE_LOCK | Out-Null
try {
if (-not (Test-Path $PAGES_ROOT)) {
  New-Item -ItemType Directory -Path $PAGES_ROOT -Force | Out-Null
}
$destDir = Join-Path $PAGES_ROOT $Name

# 覆盖更新: 先删后拷；删除前取出旧元数据
$metaPath = Join-Path $destDir ".meta.json"
$old = $null
if (Test-Path $metaPath) {
  try { $old = Get-Content $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}
if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force }
New-Item -ItemType Directory -Path $destDir -Force | Out-Null

$item = Get-Item $srcAbs
if ($item.PSIsContainer) {
  Copy-Item -Path "$srcAbs\*" -Destination $destDir -Recurse -Force
  $relUrl = "./" + $plat.PagesDir + "/" + $Name + "/"
  if (-not (Test-Path (Join-Path $destDir "index.html"))) {
    Write-Host "提示: 目录内未发现 index.html，直接访问根路径可能 404。" -ForegroundColor Yellow
  }
} else {
  Copy-Item -Path $srcAbs -Destination $destDir -Force
  $relUrl = "./" + $plat.PagesDir + "/" + $Name + "/" + $item.Name
}

$created = (Get-Date).ToString("o")
if ($old -and $old.created) { $created = $old.created }
if (-not $Symbol -and $old -and $old.symbol) { $Symbol = $old.symbol }
$inheritedTitle = $false
$inheritedDesc = $false
if (-not $ResetMeta) {
  if (-not $Title -and $old -and $old.title) { $Title = [string]$old.title; $inheritedTitle = $true }
  if (-not $Description -and $old -and $old.description) { $Description = [string]$old.description; $inheritedDesc = $true }
}
$meta = [ordered]@{
  title       = if ($Title) { $Title } else { $Name }
  description = if ($Description) { $Description } else { "" }
  symbol      = $Symbol
  created     = $created
  updated     = (Get-Date).ToString("o")
  source      = $sourceAbs
  sourceHash  = $sourceHash
}
[System.IO.File]::WriteAllText($metaPath, ($meta | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding $false))
if ($inheritedTitle) { Write-Host "继承标题: $Title" -ForegroundColor DarkGray }
if ($inheritedDesc) {
  $preview = if ($Description.Length -gt 40) { $Description.Substring(0, 40) + "…" } else { $Description }
  Write-Host "继承描述: $preview" -ForegroundColor DarkGray
  if ($old -and $old.sourceHash -and ([string]$old.sourceHash -ne $sourceHash)) {
    Write-Host "警告: 内容已变更但沿用了旧描述；需要更新请传 -Description。" -ForegroundColor Yellow
  }
}

$entries = [ordered]@{}
if (Test-Path $MANIFEST) {
  try {
    $prev = Get-Content $MANIFEST -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($p in $prev.PSObject.Properties) { $entries[$p.Name] = $p.Value }
  } catch { }
}
$entries[$Name] = [ordered]@{
  title       = $meta.title
  source      = $sourceAbs
  sourceHash  = $sourceHash
  publishedAt = $meta.updated
  url         = $relUrl
}
[System.IO.File]::WriteAllText($MANIFEST, ($entries | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding $false))

$build = Join-Path $SCRIPT_DIR "build_index.ps1"
if (Test-Path $build) { & $build -Scope repo -Config $cfg.Path -Repo $plat.RepoRoot | Out-Null }

Write-Host "TYWiki 入库成功!" -ForegroundColor Green
Write-Host "仓库成品: $destDir"
Write-Host "相对链接: $relUrl"
Write-Host "静态主页: $($plat.WebRoot)\index.html (已自动刷新)"
Write-Host "待提交: git -C `"$($plat.RepoRoot)`" add `"$($plat.SiteDir)/`"  &&  git -C `"$($plat.RepoRoot)`" commit -m `"Publish $Name`"  &&  git -C `"$($plat.RepoRoot)`" push" -ForegroundColor Cyan
} finally {
  Remove-PreviewLock $ARCHIVE_LOCK
}
