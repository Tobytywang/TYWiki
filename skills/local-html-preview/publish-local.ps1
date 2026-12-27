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
用法: publish-local.ps1 -Path <源路径> [-Name <发布名>] [-Title <标题>] [-Description <描述>] [-Symbol <简称>] [-Source <工作区>] [-LocalRoot <本机Web根>] [-Port <端口>] [-Config <配置>] [-Open] [-Help|-h]

将工作区成品发布到本机 Web 根（默认 <nginx目录>/html），刷新本机门户索引。
仅本机可见，不写入 TYWiki 仓库，不与 publish-repo.ps1 共享落点。
不需要管理员/sudo；端口依次探测 80、8080、8086；缺 nginx 时只提示自行安装，不代装。

参数:
  -Path          必填。要发布的 HTML 文件或目录路径。
  -Name          可选。发布名(URL 子路径)。默认取文件名/目录名(自动清理为安全字符)。
  -Title         可选。本机门户卡片标题，默认同发布名。
  -Description   可选。本机门户卡片描述文字。
  -Symbol        可选。卡片大号简称，本机门户内唯一；不填则沿用旧值或由主页推断。
  -Source        可选。源工作区路径，写入 .meta.json 便于后续决定是否入库；默认同 -Path。
  -LocalRoot     可选。本机 Web 根目录；默认环境变量 NGINX_LOCAL_ROOT > config.json 的 windows/macos.localWebRoot。
  -Port          可选。强制指定端口；默认按 config.json 的 portCandidates 依次探测。
  -Config        可选。配置文件路径，默认同目录 config.json。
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

$forcedPort = if ($Port -gt 0) { $Port } elseif ($env:PREVIEW_PORT) { [int]$env:PREVIEW_PORT } else { 0 }
$configuredPort = Get-PreviewPortFromConf $plat.PreviewConf
$PORT = if ($configuredPort -gt 0 -and (Test-PreviewHttp $configuredPort)) { $configuredPort }
        else { Select-PreviewPort -Candidates $plat.Candidates -Forced $forcedPort }
$BASE_URL = Get-PreviewBaseUrl $PORT

if (-not (Test-PreviewHttp $PORT)) {
  Write-Host "端口 $PORT 无预览服务，启动独立 nginx 实例..." -ForegroundColor Yellow
  $setup = Join-Path $SCRIPT_DIR "setup.ps1"
  if (-not (Test-Path $setup)) {
    Write-Host "错误: 找不到 $setup" -ForegroundColor Red
    exit 1
  }
  & $setup -Config $cfg.Path -LocalRoot $LOCAL_ROOT -NginxDir $NGINX_DIR -Port $PORT | Out-Null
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

$build = Join-Path $SCRIPT_DIR "build_index.ps1"
if (Test-Path $build) { & $build -Scope local -LocalRoot $LOCAL_ROOT -Config $cfg.Path | Out-Null }

Write-Host "本机发布成功!" -ForegroundColor Green
Write-Host "本机成品: $destDir"
Write-Host "本地访问: $localUrl"
Write-Host "本机门户: $BASE_URL/"
Write-Host "说明: 仅本机可见，未写入 TYWiki 仓库；需要入库请运行 .\publish-repo.ps1" -ForegroundColor DarkGray

if ($Open) { Start-Process $localUrl }
