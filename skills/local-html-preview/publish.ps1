# publish.ps1 - 将 HTML 文件/目录发布到本地 nginx 预览服务器，并刷新主页
# 用法见 -Help / -h
param(
  [string]$Path = "",
  [string]$Name = "",
  [string]$Title = "",
  [string]$Description = "",
  [string]$Symbol = "",
  [int]$Port = 0,
  [string]$Config = "",
  [switch]$Open = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data
$NGINX_DIR = $plat.NginxDir
$HTML_ROOT = $plat.WebRoot
$NGINX_EXE = $plat.NginxExe
$SCRIPT_DIR = $PSScriptRoot
$forcedPort = if ($Port -gt 0) { $Port } elseif ($env:PREVIEW_PORT) { [int]$env:PREVIEW_PORT } else { 0 }
$configuredPort = Get-PreviewPortFromConf $plat.PreviewConf
$PORT = if ($configuredPort -gt 0 -and (Test-PreviewHttp $configuredPort)) { $configuredPort }
        else { Select-PreviewPort -Candidates $plat.Candidates -Forced $forcedPort }
$BASE_URL = Get-PreviewBaseUrl $PORT

if (-not $NGINX_DIR -or -not (Test-Path $NGINX_EXE)) {
  Write-Host "错误: 未找到 nginx（$NGINX_EXE）。请自行安装 nginx 后通过环境变量 NGINX_DIR 或 -Config 提供 nginx 路径；本脚本不会自动安装软件。" -ForegroundColor Red
  exit 1
}

function Show-Help {
  Write-Host @"
用法: publish.ps1 -Path <源路径> [-Name <发布名>] [-Title <标题>] [-Description <描述>] [-Symbol <简称>] [-Port <端口>] [-Config <配置>] [-Open] [-Help|-h]

将 HTML 文件或目录发布到本地 nginx 预览服务器，并自动刷新主页索引。
不需要管理员/sudo；端口依次探测 80、8080、8086，占用或无绑定权限时自动降级。
若未找到 nginx，只提示自行安装并提供路径，不自动安装软件。

参数:
  -Path          必填。要发布的 HTML 文件或目录的路径。
  -Name          可选。发布后的访问名称(URL 子路径)。默认取文件名/目录名(自动清理为安全字符)。
  -Title         可选。在主页卡片上显示的标题，默认同发布名。
  -Description   可选。主页卡片上的描述文字。
  -Symbol        可选。卡片上的大号项目简称(如 fio / NVMe / 巡检)，不填则沿用旧值或由主页按标题推断。
  -Port          可选。强制指定端口；默认按 config.json 的 portCandidates 依次探测。
  -Config        可选。配置文件路径，默认同目录 config.json。
  -Open          可选。发布后自动打开默认浏览器访问。
  -Help|-h       显示本帮助。

示例:
  .\publish.ps1 -Path ".\report.html" -Name report -Title "季度报告" -Description "Q3 性能分析"
  .\publish.ps1 -Path ".\site" -Name mysite -Open
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help') -or $Path -eq "") {
  Show-Help
  if ($Path -eq "" -and -not $Help) { exit 1 }
  exit 0
}

if (-not (Test-Path $Path)) {
  Write-Host "错误: 源路径不存在: $Path" -ForegroundColor Red
  exit 1
}

# 确定发布名
if ($Name -eq "") {
  $item = Get-Item $Path
  $Name = if ($item.PSIsContainer) { $item.Name } else { $item.BaseName }
}
$Name = $Name -replace '[^A-Za-z0-9_\-]', '_'

$destDir = Join-Path $HTML_ROOT $Name

# 端口无服务时调用 setup 启动独立实例（不提权、不改主配置、不安装软件）
if (-not (Test-PreviewHttp $PORT)) {
  Write-Host "端口 $PORT 无预览服务，启动独立 nginx 实例..." -ForegroundColor Yellow
  $setup = Join-Path $SCRIPT_DIR "setup.ps1"
  if (Test-Path $setup) {
    & $setup -Config $cfg.Path -NginxDir $NGINX_DIR -Port $PORT | Out-Null
  } else {
    Write-Host "错误: 找不到 $setup" -ForegroundColor Red
    exit 1
  }
}

# 覆盖更新: 先删后拷，保证重新发布即更新；删除前先取出旧元数据
$metaPath = Join-Path $destDir ".meta.json"
$old = $null
if (Test-Path $metaPath) {
  try { $old = Get-Content $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
}
if (Test-Path $destDir) { Remove-Item $destDir -Recurse -Force }

$item = Get-Item $Path
if ($item.PSIsContainer) {
  New-Item -ItemType Directory -Path $destDir -Force | Out-Null
  Copy-Item -Path "$Path\*" -Destination $destDir -Recurse -Force
  $url = "$BASE_URL/$Name/"
  if (-not (Test-Path (Join-Path $destDir "index.html"))) {
    Write-Host "提示: 目录内未发现 index.html，直接访问根路径可能 404，可改为访问具体文件名。" -ForegroundColor Yellow
  }
} else {
  New-Item -ItemType Directory -Path $destDir -Force | Out-Null
  Copy-Item -Path $Path -Destination $destDir -Force
  $url = "$BASE_URL/$Name/$($item.Name)"
}

# 写入元数据(供主页卡片显示), 保留首次创建时间
$created = (Get-Date).ToString("o")
if ($old -and $old.created) { $created = $old.created }
if (-not $Symbol -and $old -and $old.symbol) { $Symbol = $old.symbol }
$meta = [ordered]@{
  title       = if ($Title) { $Title } else { $Name }
  description = if ($Description) { $Description } else { "" }
  symbol      = $Symbol
  created     = $created
  updated     = (Get-Date).ToString("o")
}
$meta | ConvertTo-Json | Out-File -FilePath $metaPath -Encoding utf8

# 刷新主页索引
$build = Join-Path $SCRIPT_DIR "build_index.ps1"
if (Test-Path $build) { & $build -Config $cfg.Path -Port $PORT | Out-Null }

Write-Host "发布成功!" -ForegroundColor Green
Write-Host "访问地址: $url"
Write-Host "主页索引: $BASE_URL/ (已自动刷新)"

if ($Open) { Start-Process $url }
