# sync-skill.ps1 - 将 TYWiki 归档的 local-html-preview 单向镜像到两个物理目标
# 用法见 -Help / -h
param(
  [string]$Repo = "",
  [string]$Config = "",
  [switch]$Prune = $false,
  [switch]$AllowDirty = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo

function Show-Help {
  Write-Host @"
用法: .\sync-skill.ps1 [-Repo <仓库>] [-Config <配置>] [-Prune] [-AllowDirty] [-Help|-h]

把 <TYWIKI>/skills/local-html-preview/ 单向全量镜像到两个物理目标：
  1. ~\.cc-switch\skills\local-html-preview   （由 cc-switch Junction 分发到 5 个 agent）
  2. ~\.agent\skills\local-html-preview       （由 Junction 分发给 WorkBuddy 等）
不比时间戳、不做 merge：以归档为唯一权威，逐文件覆盖并做 SHA256 校验。

安全闸: 默认检查归档 skill 目录 git 工作区是否干净；有未提交改动则拒绝同步，
需显式 -AllowDirty。目标中归档不存在的文件默认只报告，需 -Prune 才删除。

参数:
  -Repo        可选。TYWiki 仓库根目录；默认 TYWIKI_REPO > config.json > 上级目录推导。
  -Config      可选。配置文件路径，默认同目录 config.json。
  -Prune       可选。删除目标中归档不存在的多余文件。
  -AllowDirty  可选。允许同步含未提交改动的归档工作区。
  -Help|-h     显示本帮助。

示例:
  .\sync-skill.ps1
  .\sync-skill.ps1 -AllowDirty -Prune
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }

if (-not $plat.RepoRoot) {
  Write-Host "错误: 未找到 TYWiki 仓库根目录。请用 -Repo 或环境变量 TYWIKI_REPO 指定。" -ForegroundColor Red
  exit 1
}
$SRC = Join-Path $plat.RepoRoot (Join-Path "skills" "local-html-preview")
if (-not (Test-Path $SRC)) {
  Write-Host "错误: 归档 skill 目录不存在: $SRC" -ForegroundColor Red
  exit 1
}

if (-not $AllowDirty) {
  $dirty = @(git -C $plat.RepoRoot status --porcelain -- "skills/local-html-preview" 2>$null)
  if ($dirty.Count -gt 0) {
    Write-Host "错误: 归档 skill 目录有 $($dirty.Count) 项未提交改动，拒绝分发。提交后重跑，或显式加 -AllowDirty。" -ForegroundColor Red
    $dirty | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
    exit 1
  }
}

$homeDir = [Environment]::GetFolderPath('UserProfile')
$TARGETS = @(
  (Join-Path $homeDir ".cc-switch\skills\local-html-preview"),
  (Join-Path $homeDir ".agent\skills\local-html-preview")
)

$srcFiles = @(Get-ChildItem -LiteralPath $SRC -File | Sort-Object Name)
$srcMap = @{}
$srcHash = @{}
foreach ($f in $srcFiles) { $srcMap[$f.Name] = $f.FullName; $srcHash[$f.Name] = (Get-FileHash $f.FullName -Algorithm SHA256).Hash }

$updated = 0; $same = 0; $pruned = 0; $extra = 0
foreach ($dst in $TARGETS) {
  if (-not (Test-Path -LiteralPath $dst)) {
    New-Item -ItemType Directory -Path $dst -Force | Out-Null
    Write-Host "已创建物理目标: $dst" -ForegroundColor Yellow
  }
  foreach ($name in $srcMap.Keys | Sort-Object) {
    $destFile = Join-Path $dst $name
    $needCopy = $true
    if (Test-Path -LiteralPath $destFile) {
      if ((Get-FileHash $destFile -Algorithm SHA256).Hash -eq $srcHash[$name]) { $needCopy = $false; $same++ }
    }
    if ($needCopy) {
      Copy-Item -LiteralPath $srcMap[$name] -Destination $destFile -Force
      $updated++
      Write-Host "  更新: $dst\$name"
    }
  }
  foreach ($f in @(Get-ChildItem -LiteralPath $dst -File)) {
    if (-not $srcMap.ContainsKey($f.Name)) {
      if ($Prune) { Remove-Item -LiteralPath $f.FullName -Force -Confirm:$false; $pruned++; Write-Host "  清理: $dst\$($f.Name)" }
      else { $extra++; Write-Host "  多余(未删，需 -Prune): $dst\$($f.Name)" -ForegroundColor Yellow }
    }
  }
}

$total = $srcFiles.Count * $TARGETS.Count
Write-Host "同步完成: 源 $($srcFiles.Count) 文件 × $($TARGETS.Count) 物理目标 = $total 文件位 = 更新 $updated + 一致 $same + 清理 $pruned；另有目标多余 $extra 项。" -ForegroundColor Green
Write-Host "说明: 仅镜像到 .cc-switch 与 .agent；其余 agent 目录由 Junction 自动跟随。未启服务、未做 git 操作。" -ForegroundColor DarkGray
