# sync-skill.ps1 - 将 TYWiki 归档的 local-html-preview 单向镜像到两个物理目标
# 用法见 -Help / -h
param(
  [string]$Repo = "",
  [string]$Config = "",
  [switch]$Prune = $false,
  [switch]$AllowDirty = $false,
  [switch]$Check = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo

function Show-Help {
  Write-Host @"
用法: .\sync-skill.ps1 [-Repo <仓库>] [-Config <配置>] [-Prune] [-AllowDirty] [-Check] [-Help|-h]

把 <TYWIKI>/skills/local-html-preview/ 单向全量镜像到两个物理目标：
  1. ~\.cc-switch\skills\local-html-preview   （由 cc-switch Junction 分发到 5 个 agent）
  2. ~\.agent\skills\local-html-preview       （由 Junction 分发给 WorkBuddy 等）
不比时间戳、不做 merge：以归档为唯一权威，逐文件覆盖并做 SHA256 校验。

安全闸: 默认检查归档 skill 目录 git 工作区是否干净；有未提交改动则拒绝同步，
需显式 -AllowDirty。目标中归档不存在的文件默认只报告，需 -Prune 才删除。

同步成功后写机器级记录（不入库）: %LOCALAPPDATA%\local-html-preview\sync-state.json，
记录 commit、时间与 12 文件哈希；下次 -Check 用它判断「HEAD 是否已前进」。

参数:
  -Repo        可选。TYWiki 仓库根目录；默认 TYWIKI_REPO > config.json > 上级目录推导。
  -Config      可选。配置文件路径，默认同目录 config.json。
  -Prune       可选。删除目标中归档不存在的多余文件。
  -AllowDirty  可选。允许同步含未提交改动的归档工作区。
  -Check       可选。只检查不写文件：输出归档 HEAD/工作区状态/上次同步记录/两目标逐文件差异；
               一致返回 0，有差异或归档已前进返回 1。
  -Help|-h     显示本帮助。

示例:
  .\sync-skill.ps1
  .\sync-skill.ps1 -Check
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

$dirty = @(git -C $plat.RepoRoot status --porcelain -- "skills/local-html-preview" 2>$null)
if (-not $AllowDirty -and -not $Check) {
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

$statePath = if ($env:LOCALAPPDATA) {
  Join-Path $env:LOCALAPPDATA "local-html-preview\sync-state.json"
} else {
  Join-Path ([Environment]::GetFolderPath('UserProfile')) ".local-html-preview\sync-state.json"
}
$head = ""
$headTime = ""
$headSubject = ""
try { $head = [string](git -C $plat.RepoRoot rev-parse --short HEAD 2>$null) } catch { }
try { $headTime = [string](git -C $plat.RepoRoot log -1 --format="%ci" 2>$null) } catch { }
try { $headSubject = [string](git -C $plat.RepoRoot log -1 --format="%s" 2>$null) } catch { }

if ($Check) {
  Write-Host "归档: $SRC"
  if ($head) { Write-Host "HEAD: $head  $headTime  $headSubject" } else { Write-Host "HEAD: 未知（非 git 仓库或 git 不可用）" }
  if ($dirty.Count -gt 0) {
    Write-Host "工作区: 脏（skills/local-html-preview 有 $($dirty.Count) 项未提交改动）" -ForegroundColor Yellow
    $dirty | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
  } else {
    Write-Host "工作区: 干净"
  }
  $st = $null
  if (Test-Path -LiteralPath $statePath) {
    try { $st = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
  }
  $headMoved = $false
  if ($st) {
    $note = ""
    if ($head -and $st.commit -and ([string]$st.commit -ne $head)) {
      $ahead = 0
      try { $ahead = [int](git -C $plat.RepoRoot rev-list --count "$($st.commit)..HEAD" 2>$null) } catch { }
      if ($ahead -gt 0) { $note = "；HEAD 比上次同步多 $ahead 个提交"; $headMoved = $true }
      else { $note = "；HEAD 与上次同步不同（可能回退或已 rebase）"; $headMoved = $true }
    }
    Write-Host "上次同步: $($st.syncedAt)  commit=$($st.commit)  ($($st.files) 文件)$note"
  } else {
    Write-Host "上次同步: 无记录（$statePath）"
  }
  $drift = 0
  foreach ($dst in $TARGETS) {
    if (-not (Test-Path -LiteralPath $dst)) {
      Write-Host "目标: $dst 不存在（缺 $($srcFiles.Count) 文件）" -ForegroundColor Yellow
      $drift += $srcFiles.Count
      continue
    }
    $same = 0; $diff = 0; $miss = 0
    foreach ($name in $srcMap.Keys | Sort-Object) {
      $destFile = Join-Path $dst $name
      if (-not (Test-Path -LiteralPath $destFile)) { $miss++ }
      elseif ((Get-FileHash $destFile -Algorithm SHA256).Hash -eq $srcHash[$name]) { $same++ }
      else { $diff++ }
    }
    $extra = @(Get-ChildItem -LiteralPath $dst -File | Where-Object { -not $srcMap.ContainsKey($_.Name) }).Count
    $drift += $diff + $miss + $extra
    Write-Host ("目标: {0} = 一致 {1} + 内容不同 {2} + 缺失 {3} + 多余 {4}" -f $dst, $same, $diff, $miss, $extra)
  }
  if ($drift -eq 0 -and $dirty.Count -eq 0 -and -not $headMoved) {
    Write-Host "检查结果: 一致，无需同步。" -ForegroundColor Green
    exit 0
  }
  if ($drift -eq 0 -and $dirty.Count -eq 0 -and $headMoved) {
    Write-Host "检查结果: 内容一致，但归档 HEAD 已变化，建议重新同步。" -ForegroundColor Yellow
    exit 1
  }
  if ($drift -eq 0 -and $dirty.Count -gt 0) {
    Write-Host "检查结果: 目标已一致，但归档工作区有 $($dirty.Count) 项未提交改动；提交后重跑 .\sync-skill.ps1。" -ForegroundColor Yellow
    exit 1
  }
  Write-Host "检查结果: 存在差异 $drift 项（工作区脏 $($dirty.Count) 项），建议运行 .\sync-skill.ps1。" -ForegroundColor Yellow
  exit 1
}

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

$state = [ordered]@{
  repo     = $plat.RepoRoot
  commit   = $head
  dirty    = ($dirty.Count -gt 0)
  syncedAt = (Get-Date).ToString("o")
  files    = $srcFiles.Count
  hashes   = $srcHash
}
$stateDir = Split-Path -Parent $statePath
if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
[System.IO.File]::WriteAllText($statePath, ($state | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding $false))
Write-Host "同步记录: $statePath (commit $head, $($srcFiles.Count) 文件)" -ForegroundColor DarkGray
