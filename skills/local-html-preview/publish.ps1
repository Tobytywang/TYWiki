# publish.ps1 - 将工作区成品单向发布到 TYWiki 仓库 sites/pages/，并刷新静态主页
# 用法见 -Help / -h
param(
  [string]$Path = "",
  [string]$Name = "",
  [string]$Title = "",
  [string]$Description = "",
  [string]$Symbol = "",
  [string]$Repo = "",
  [string]$Source = "",
  [int]$Port = 0,
  [string]$Config = "",
  [switch]$Check = $false,
  [switch]$Open = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo
$SCRIPT_DIR = $PSScriptRoot
$HTML_ROOT   = $plat.WebRoot
$PAGES_ROOT  = $plat.PagesRoot
$MANIFEST    = $plat.ManifestPath
$NGINX_DIR   = $plat.NginxDir
$NGINX_EXE   = $plat.NginxExe

function Show-Help {
  Write-Host @"
用法: publish.ps1 -Path <源路径> [-Name <发布名>] [-Title <标题>] [-Description <描述>] [-Symbol <简称>] [-Repo <仓库>] [-Source <工作区>] [-Port <端口>] [-Config <配置>] [-Check] [-Open] [-Help|-h]

将工作区成品单向发布到 TYWiki 仓库 <仓库>/sites/<pagesDir>/<名称>/，
写 .meta.json 与 manifest.json 来源账，并刷新静态主页索引。
仓库是只读成品快照，不修改源工作区，也不自动 git commit。
不需要管理员/sudo；端口依次探测 80、8080、8086，占用或无绑定权限时自动降级。
若未找到 nginx，只提示自行安装并提供路径，不自动安装软件。

参数:
  -Path          必填（除 -Check / -Help）。要发布的 HTML 文件或目录路径。
  -Name          可选。发布名(URL 子路径)。默认取文件名/目录名(自动清理为安全字符)。
  -Title         可选。主页卡片标题，默认同发布名。
  -Description   可选。主页卡片描述文字。
  -Symbol        可选。卡片大号简称，全局唯一；不填则沿用旧值或由主页推断。
  -Repo          可选。TYWiki 仓库根目录；默认环境变量 TYWIKI_REPO > config.json > skill 上级目录推导（需含 .git 或 sites）。
  -Source        可选。源工作区路径，写入来源账用于 -Check 比对；默认同 -Path。
  -Port          可选。强制指定端口；默认按 config.json 的 portCandidates 依次探测。
  -Config        可选。配置文件路径，默认同目录 config.json。
  -Check         只比对 manifest.json 记录的源哈希，列出「源已变更/一致/源不存在」，不写文件。
  -Open          可选。发布后自动打开默认浏览器访问。
  -Help|-h       显示本帮助。

示例:
  .\publish.ps1 -Path ".\report.html" -Name fio-bench -Source . -Title "FIO 看板"
  .\publish.ps1 -Path ".\site" -Name mysite -Repo "D:\Repositories\TYWiki" -Open
  .\publish.ps1 -Check
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }
if ($Path -eq "" -and -not $Check) { Show-Help; exit 1 }
if (-not $plat.RepoRoot) {
  Write-Host "错误: 未找到 TYWiki 仓库根目录。请用 -Repo <仓库路径>、环境变量 TYWIKI_REPO 或 config.json 的 repoRoot 指定。" -ForegroundColor Red
  exit 1
}

# 来源账比对模式：不依赖 nginx，不写任何文件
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

# 确定发布名
if ($Name -eq "") {
  $item0 = Get-Item $srcAbs
  $Name = if ($item0.PSIsContainer) { $item0.Name } else { $item0.BaseName }
}
$Name = $Name -replace '[^A-Za-z0-9_\-]', '_'

$forcedPort = if ($Port -gt 0) { $Port } elseif ($env:PREVIEW_PORT) { [int]$env:PREVIEW_PORT } else { 0 }
$configuredPort = Get-PreviewPortFromConf $plat.PreviewConf
$PORT = if ($configuredPort -gt 0 -and (Test-PreviewHttp $configuredPort)) { $configuredPort }
        else { Select-PreviewPort -Candidates $plat.Candidates -Forced $forcedPort }
$BASE_URL = Get-PreviewBaseUrl $PORT

if (-not $NGINX_DIR -or -not (Test-Path $NGINX_EXE)) {
  Write-Host "错误: 未找到 nginx（$NGINX_EXE）。请自行安装 nginx 后通过环境变量 NGINX_DIR 或 -Config 提供 nginx 路径；本脚本不会自动安装软件。" -ForegroundColor Red
  exit 1
}

# 端口无服务时调用 setup 启动独立实例（Web 根指向仓库 sites，不提权、不改主配置）
if (-not (Test-PreviewHttp $PORT)) {
  Write-Host "端口 $PORT 无预览服务，启动独立 nginx 实例..." -ForegroundColor Yellow
  $setup = Join-Path $SCRIPT_DIR "setup.ps1"
  if (Test-Path $setup) {
    & $setup -Config $cfg.Path -Repo $plat.RepoRoot -NginxDir $NGINX_DIR -Port $PORT | Out-Null
  } else {
    Write-Host "错误: 找不到 $setup" -ForegroundColor Red
    exit 1
  }
}

if (-not (Test-Path $PAGES_ROOT)) {
  New-Item -ItemType Directory -Path $PAGES_ROOT -Force | Out-Null
}
$destDir = Join-Path $PAGES_ROOT $Name

# 覆盖更新: 先删后拷，保证重新发布即更新；删除前先取出旧元数据
$metaPath = Join-Path $destDir ".meta.json"
$old = $null
if (Test-Path $metaPath) {
  try { $old = Get-Content $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}
if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force }

$item = Get-Item $srcAbs
if ($item.PSIsContainer) {
  New-Item -ItemType Directory -Path $destDir -Force | Out-Null
  Copy-Item -Path "$srcAbs\*" -Destination $destDir -Recurse -Force
  $relUrl = "./" + $plat.PagesDir + "/" + $Name + "/"
  if (-not (Test-Path (Join-Path $destDir "index.html"))) {
    Write-Host "提示: 目录内未发现 index.html，直接访问根路径可能 404，可改为访问具体文件名。" -ForegroundColor Yellow
  }
} else {
  New-Item -ItemType Directory -Path $destDir -Force | Out-Null
  Copy-Item -Path $srcAbs -Destination $destDir -Force
  $relUrl = "./" + $plat.PagesDir + "/" + $Name + "/" + $item.Name
}
$localUrl = $BASE_URL + $relUrl.Substring(1)

# 写入元数据(供主页卡片显示), 保留首次创建时间与旧 symbol
$created = (Get-Date).ToString("o")
if ($old -and $old.created) { $created = $old.created }
if (-not $Symbol -and $old -and $old.symbol) { $Symbol = $old.symbol }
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

# 更新来源账 manifest.json（以发布名为键，保留其它条目）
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

# 刷新静态主页索引
$build = Join-Path $SCRIPT_DIR "build_index.ps1"
if (Test-Path $build) { & $build -Config $cfg.Path -Repo $plat.RepoRoot -Port $PORT | Out-Null }

Write-Host "发布成功!" -ForegroundColor Green
Write-Host "仓库成品: $destDir"
Write-Host "本地访问: $localUrl"
Write-Host "相对链接: $relUrl"
Write-Host "主页索引: $BASE_URL/ (已自动刷新)"
Write-Host "待提交: git -C `"$($plat.RepoRoot)`" add `"$($plat.SiteDir)/`"  &&  git -C `"$($plat.RepoRoot)`" commit -m `"Publish $Name`""

if ($Open) { Start-Process $localUrl }
