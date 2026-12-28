# import-repo.ps1 - 首次部署时把 TYWiki 仓库已归档页面单向回填本机 Web 根
# 用法见 -Help / -h
param(
  [string]$Repo = "",
  [string]$Config = "",
  [string]$LocalRoot = "",
  [switch]$Force = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo
$LOCAL_ROOT = Resolve-LocalWebRoot -Cfg $cfg.Data -LocalRootArg $LocalRoot -IsWin $plat.IsWindows

function Show-Help {
  Write-Host @"
用法: .\import-repo.ps1 [-Repo <仓库>] [-Config <配置>] [-LocalRoot <本机Web根>] [-Force] [-Help|-h]

把 <TYWIKI>/sites/pages/ 下的已归档成品单向拷贝到本地 Web 根 <本机Web根>/<名称>/，
再用 build_index.ps1 -Scope local 重生成 <本机Web根>/index.html。用于首次 git clone 后
让本机门户立即看到仓库已有卡片。

行为边界:
  - 只读仓库，只写本机 Web 根；不启 nginx、不探测端口、不写 preview.local.conf。
  - 走 local 侧锁 <nginx目录>/logs/preview.lock，与 publish-local.ps1 互斥。
  - 不改写 .meta.json，保持与仓库来源账 sourceHash 一致。
  - 同名目录默认按 .meta.json 的 updated 保留较新者；-Force 才用仓库版覆盖。

参数:
  -Repo       可选。TYWiki 仓库根目录；默认 TYWIKI_REPO > config.json > 上级目录推导。
  -Config     可选。配置文件路径，默认同目录 config.json。
  -LocalRoot  可选。本机 Web 根目录；默认 NGINX_LOCAL_ROOT > config.json。
  -Force      可选。同名冲突时强制用仓库版覆盖本机目录。
  -Help|-h    显示本帮助。

示例:
  .\import-repo.ps1
  .\import-repo.ps1 -Repo "D:\Repositories\TYWiki" -Force
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }

if (-not $plat.RepoRoot -or -not (Test-Path $plat.PagesRoot)) {
  Write-Host "错误: 未找到 TYWiki 仓库或归档目录 $($plat.PagesRoot)；请用 -Repo 或环境变量 TYWIKI_REPO 指定。" -ForegroundColor Red
  exit 1
}
if (-not $LOCAL_ROOT) {
  Write-Host "错误: 未确定本机 Web 根目录。请用 -LocalRoot、环境变量 NGINX_LOCAL_ROOT 或 config.json 指定。" -ForegroundColor Red
  exit 1
}
if ($Force) {
  Write-Host "提示: -Force 会用仓库版覆盖同名本机目录（含本机私有草稿）。" -ForegroundColor Yellow
}

$LOCK_PATH = Get-PreviewLockPath -Plat $plat -NginxDir $plat.NginxDir
$imported = 0
$skipNewer = @()
$skipOlder = @()
$skipNoMeta = @()

New-PreviewLock $LOCK_PATH | Out-Null
try {
  if (-not (Test-Path $LOCAL_ROOT)) {
    New-Item -ItemType Directory -Path $LOCAL_ROOT -Force | Out-Null
  }
  $sources = @(Get-ChildItem -LiteralPath $plat.PagesRoot -Directory | Sort-Object Name)
  foreach ($src in $sources) {
    $name = $src.Name
    $dest = Join-Path $LOCAL_ROOT $name
    $srcMeta = Join-Path $src.FullName ".meta.json"
    $destMeta = Join-Path $dest ".meta.json"
    if (Test-Path $dest) {
      if (-not $Force) {
        $srcUpdated = ""
        $destUpdated = ""
        if (Test-Path $srcMeta) {
          try { $srcUpdated = [string]((Get-Content $srcMeta -Raw -Encoding UTF8 | ConvertFrom-Json).updated) } catch { }
        }
        if (Test-Path $destMeta) {
          try { $destUpdated = [string]((Get-Content $destMeta -Raw -Encoding UTF8 | ConvertFrom-Json).updated) } catch { }
        }
        try { $srcTime = [datetime]::Parse($srcUpdated) } catch { $srcTime = $null }
        try { $destTime = [datetime]::Parse($destUpdated) } catch { $destTime = $null }
        if (-not $srcTime -or -not $destTime) {
          $skipNoMeta += $name
          continue
        }
        if ($destTime -ge $srcTime) {
          $skipNewer += $name
          continue
        }
        $skipOlder += $name
      }
      Remove-Item $dest -Recurse -Force
    }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    Copy-Item -Path "$($src.FullName)\*" -Destination $dest -Recurse -Force
    $imported++
    Write-Host "已回填: $name"
  }
  if ($imported -gt 0) {
    $build = Join-Path $PSScriptRoot "build_index.ps1"
    if (Test-Path $build) { & $build -Scope local -LocalRoot $LOCAL_ROOT -Config $cfg.Path | Out-Null }
  }
} finally {
  Remove-PreviewLock $LOCK_PATH
}

Write-Host "导入完成: 源目录 $($sources.Count) 项 = 回填 $imported 项（其中仓库较新覆盖 $($skipOlder.Count) 项）+ 保留本机 $($skipNewer.Count) 项 + 跳过无来源账 $($skipNoMeta.Count) 项。" -ForegroundColor Green
if ($skipNewer.Count -gt 0) { Write-Host "  保留本机（不旧于仓库）: $($skipNewer -join ', ')" -ForegroundColor DarkGray }
if ($skipOlder.Count -gt 0) { Write-Host "  仓库较新: $($skipOlder -join ', ')" -ForegroundColor DarkGray }
if ($skipNoMeta.Count -gt 0) { Write-Host "  无来源账(需 -Force 覆盖): $($skipNoMeta -join ', ')" -ForegroundColor DarkGray }
Write-Host "说明: 仅从仓库回填本机，未写仓库、未启 web 服务。" -ForegroundColor DarkGray
