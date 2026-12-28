# publish-local.ps1 - 将工作区成品发布到本机 Web 根（仅本机可见，不写入 TYWiki 仓库）
# 用法见 -Help / -h
param(
  [string]$Path = "",
  [string]$Name = "",
  [string]$Title = "",
  [string]$Description = "",
  [string]$Symbol = "",
  [string]$Source = "",
  [string]$LocalRoot = "",
  [int]$Port = 0,
  [string]$Config = "",
  [switch]$ResetMeta = $false,
  [switch]$Open = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data
$SCRIPT_DIR = $PSScriptRoot
$LOCAL_ROOT = Resolve-LocalWebRoot -Cfg $cfg.Data -LocalRootArg $LocalRoot -IsWin $plat.IsWindows
$NGINX_DIR = $plat.NginxDir
$NGINX_EXE = $plat.NginxExe

function Show-Help {
  Write-Host @"
用法: publish-local.ps1 -Path <源路径> [-Name <发布名>] [-Title <标题>] [-Description <描述>] [-Symbol <简称>] [-Source <工作区>] [-LocalRoot <本机Web根>] [-Port <端口>] [-Config <配置>] [-ResetMeta] [-Open] [-Help|-h]

将工作区成品发布到本机 Web 根（默认 <nginx目录>/html），刷新本机门户索引。
仅本机可见，不写入 TYWiki 仓库，不与 publish-repo.ps1 共享落点。
不需要管理员/sudo；只复用有同源身份的预览服务，否则按 80、8080、8086 顺序选空闲端口；缺 nginx 时只提示自行安装，不代装。

参数:
  -Path          必填。要发布的 HTML 文件或目录路径。
  -Name          可选。发布名(URL 子路径)。默认取文件名/目录名(自动清理为安全字符)。
  -Title         可选。本机门户卡片标题；不填则沿用旧 .meta.json 的标题，没有旧值才用发布名。
  -Description   可选。本机门户卡片描述文字；不填则沿用旧 .meta.json 的描述。
  -Symbol        可选。卡片大号简称，本机门户内唯一；不填则沿用旧值或由主页推断。
  -Source        可选。源工作区路径，写入 .meta.json 便于后续决定是否入库；默认同 -Path。
  -LocalRoot     可选。本机 Web 根目录；默认环境变量 NGINX_LOCAL_ROOT > config.json 的 windows/macos.localWebRoot。
  -Port          可选。最高优先级端口；已有非同源服务时报错。默认优先复用同源服务，否则按 config.json 的 portCandidates 依次探测空闲端口。
  -Config        可选。配置文件路径，默认同目录 config.json。
  -ResetMeta     可选。不继承旧 .meta.json 的 title/description，按本次参数（或发布名/空）重写。
  -Open          可选。发布后自动打开默认浏览器访问。
  -Help|-h       显示本帮助。

示例:
  .\publish-local.ps1 -Path ".\draft.html" -Name draft -Title "临时草稿"
  .\publish-local.ps1 -Path ".\site" -Name mysite -Source . -Open
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }
if ($Path -eq "") { Show-Help; exit 1 }
if (-not $LOCAL_ROOT) {
  Write-Host "错误: 未确定本机 Web 根目录。请用 -LocalRoot、环境变量 NGINX_LOCAL_ROOT 或 config.json 的 windows/macos.localWebRoot 指定。" -ForegroundColor Red
  exit 1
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

if (-not $NGINX_DIR -or -not (Test-Path $NGINX_EXE)) {
  Write-Host "错误: 未找到 nginx（$NGINX_EXE）。请自行安装 nginx 后通过环境变量 NGINX_DIR 或 -Config 提供路径；本脚本不会自动安装软件。" -ForegroundColor Red
  exit 1
}

$LOCK_PATH = Get-PreviewLockPath -Plat $plat -NginxDir $NGINX_DIR
$forcedPort = if ($Port -gt 0) { $Port } elseif ($env:PREVIEW_PORT) { [int]$env:PREVIEW_PORT } else { 0 }
$configuredPort = Get-PreviewPortFromConf $plat.PreviewConf

New-PreviewLock $LOCK_PATH | Out-Null
try {
  # 端口选择：-Port > PREVIEW_PORT > 同源 conf 端口 > 同源候选端口 > 空闲候选端口；非同源一律跳过
  $PORT = 0
  $needSetup = $false
  if ($forcedPort -gt 0) {
    if (Test-PreviewIdentity -Port $forcedPort -ExpectedWebRoot $LOCAL_ROOT -ExpectedNginxDir $NGINX_DIR) {
      $PORT = $forcedPort
    } elseif (Test-PreviewPort $forcedPort) {
      $PORT = $forcedPort
      $needSetup = $true
    } else {
      throw "指定端口 $forcedPort 被占用且不是本 skill 的预览服务（身份校验未通过）；请关闭占用进程或换端口。"
    }
  } elseif ($configuredPort -gt 0 -and (Test-PreviewIdentity -Port $configuredPort -ExpectedWebRoot $LOCAL_ROOT -ExpectedNginxDir $NGINX_DIR)) {
    $PORT = $configuredPort
  } else {
    $firstFree = 0
    foreach ($p in $plat.Candidates) {
      if (Test-PreviewIdentity -Port $p -ExpectedWebRoot $LOCAL_ROOT -ExpectedNginxDir $NGINX_DIR) { $PORT = $p; break }
      if (-not $firstFree -and (Test-PreviewPort $p)) { $firstFree = $p }
    }
    if ($PORT -eq 0 -and $firstFree -gt 0) { $PORT = $firstFree; $needSetup = $true }
    if ($PORT -eq 0) { throw "候选端口 $($plat.Candidates -join ', ') 均被非本 skill 服务占用或不可用；请关闭占用进程或用 -Port 指定。" }
  }
  $BASE_URL = Get-PreviewBaseUrl $PORT

  if ($needSetup) {
    Write-Host "端口 $PORT 无同源预览服务，启动独立 nginx 实例..." -ForegroundColor Yellow
    if ($plat.IsWindows) {
      $setup = Join-Path $SCRIPT_DIR "setup.ps1"
      if (-not (Test-Path $setup)) { throw "找不到 $setup" }
      & $setup -Config $cfg.Path -LocalRoot $LOCAL_ROOT -NginxDir $NGINX_DIR -Port $PORT -SkipLock | Out-Null
    } else {
      $setup = Join-Path $SCRIPT_DIR "setup.sh"
      if (-not (Test-Path $setup)) { throw "找不到 $setup" }
      $prefix = if ($env:NGINX_DIR) { $env:NGINX_DIR } elseif ($cfg.Data.macos -and $cfg.Data.macos.nginxPrefix) { $cfg.Data.macos.nginxPrefix } else { "/opt/homebrew" }
      & bash $setup --config "$($cfg.Path)" --prefix "$prefix" --local-root "$LOCAL_ROOT" -p "$PORT" --no-lock | Out-Null
      if ($LASTEXITCODE -ne 0) { throw "setup.sh 启动失败（退出码 $LASTEXITCODE）" }
    }
  }

  if (-not (Test-Path $LOCAL_ROOT)) {
    New-Item -ItemType Directory -Path $LOCAL_ROOT -Force | Out-Null
  }
  $destDir = Join-Path $LOCAL_ROOT $Name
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
    $relUrl = "./" + $Name + "/"
    if (-not (Test-Path (Join-Path $destDir "index.html"))) {
      Write-Host "提示: 目录内未发现 index.html，直接访问根路径可能 404。" -ForegroundColor Yellow
    }
  } else {
    Copy-Item -Path $srcAbs -Destination $destDir -Force
    $relUrl = "./" + $Name + "/" + $item.Name
  }
  $localUrl = $BASE_URL + $relUrl.Substring(1)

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

  $build = Join-Path $SCRIPT_DIR "build_index.ps1"
  if (Test-Path $build) { & $build -Scope local -LocalRoot $LOCAL_ROOT -Config $cfg.Path | Out-Null }
} finally {
  Remove-PreviewLock $LOCK_PATH
}

Write-Host "本机发布成功!" -ForegroundColor Green
Write-Host "本机成品: $destDir"
Write-Host "本地访问: $localUrl"
Write-Host "本机门户: $BASE_URL/"
Write-Host "说明: 仅本机可见，未写入 TYWiki 仓库；需要入库请运行 .\publish-repo.ps1" -ForegroundColor DarkGray

if ($Open) { Start-Process $localUrl }
