# reconcile-pages.ps1 - 本机 Web 根与 TYWiki 归档的页面差异核对（只读，不写任何文件）
# 用法见 -Help / -h
param(
  [string]$Repo = "",
  [string]$Config = "",
  [string]$LocalRoot = "",
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo
$LOCAL_ROOT = Resolve-LocalWebRoot -Cfg $cfg.Data -LocalRootArg $LocalRoot -IsWin $plat.IsWindows

function Show-Help {
  Write-Host @"
用法: .\reconcile-pages.ps1 [-Repo <仓库>] [-Config <配置>] [-LocalRoot <本机Web根>] [-Help|-h]

只读核对「本机 Web 根目录」与「<TYWIKI>/sites/pages」的页面差异，输出分类数量账：
  一致 / 仅元数据差异 / 本机新 / 仓库新 / 冲突 / 无基线差异 / 仅本机(未归档) / 仅仓库(本机缺失)
不写任何文件、不启服务、不做 git 操作。全部一致返回 0，否则返回 1。

判定口径：
  内容指纹 = 目录树哈希（不含 .meta.json）；元数据指纹 = .meta.json 的 SHA256。
  本机新/仓库新/冲突 依据机器级基线 %LOCALAPPDATA%\local-html-preview\pages-state.json；
  没有基线时只归入「无基线差异」并给出两侧 updated，不自动判定谁新。

参数:
  -Repo        可选。TYWiki 仓库根目录；默认 TYWIKI_REPO > config.json > 上级目录推导。
  -Config      可选。配置文件路径，默认同目录 config.json。
  -LocalRoot   可选。本机 Web 根；默认 NGINX_LOCAL_ROOT > config.json 的 localWebRoot。
  -Help|-h     显示本帮助。

示例:
  .\reconcile-pages.ps1
  .\reconcile-pages.ps1 -LocalRoot "D:\Apps\nginx-1.28.3\html"
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }

if (-not $plat.RepoRoot -or -not (Test-Path $plat.PagesRoot)) {
  Write-Host "错误: 未找到仓库页面目录（$($plat.PagesRoot)）。请用 -Repo 或环境变量 TYWIKI_REPO 指定。" -ForegroundColor Red
  exit 1
}
if (-not $LOCAL_ROOT -or -not (Test-Path $LOCAL_ROOT)) {
  Write-Host "错误: 未找到本机 Web 根（$LOCAL_ROOT）。请用 -LocalRoot、环境变量 NGINX_LOCAL_ROOT 或 config.json 指定。" -ForegroundColor Red
  exit 1
}

$statePath = if ($env:LOCALAPPDATA) {
  Join-Path $env:LOCALAPPDATA "local-html-preview\pages-state.json"
} else {
  Join-Path ([Environment]::GetFolderPath('UserProfile')) ".local-html-preview\pages-state.json"
}
$baseline = @{}
if (Test-Path -LiteralPath $statePath) {
  try {
    $st = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($st -and $st.pages) {
      foreach ($prop in $st.pages.PSObject.Properties) { $baseline[$prop.Name] = $prop.Value }
    }
  } catch { }
}

$lockPath = Get-PreviewLockPath -Plat $plat -NginxDir $plat.NginxDir
$locked = $false
try { New-PreviewLock $lockPath -TimeoutSec 10 | Out-Null; $locked = $true }
catch { Write-Host "警告: 拿不到预览锁（有发布正在运行？），结果可能包含半写状态：$($_.Exception.Message)" -ForegroundColor Yellow }

try {
  function Get-ContentHash {
    param([string]$Dir)
    if (-not (Test-Path -LiteralPath $Dir)) { return "" }
    # 目录树哈希（排除 .meta.json）；文本类文件先把 CRLF 归一为 LF，避免行尾差异误报
    $textExt = @('.html', '.htm', '.css', '.js', '.mjs', '.json', '.md', '.txt', '.svg', '.xml')
    $root = (Get-Item -LiteralPath $Dir).FullName
    $files = @(Get-ChildItem -LiteralPath $Dir -File -Recurse | Where-Object { $_.Name -ne '.meta.json' } | Sort-Object { $_.FullName.Substring($root.Length) })
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      foreach ($f in $files) {
        $rel = $f.FullName.Substring($root.Length)
        $relBytes = [System.Text.Encoding]::UTF8.GetBytes($rel)
        $sha.TransformBlock($relBytes, 0, $relBytes.Length, $null, 0) | Out-Null
        $data = [System.IO.File]::ReadAllBytes($f.FullName)
        if ($textExt -contains $f.Extension.ToLowerInvariant()) {
          $s = [System.Text.Encoding]::UTF8.GetString($data) -replace "`r`n", "`n"
          $data = [System.Text.Encoding]::UTF8.GetBytes($s)
        }
        $sha.TransformBlock($data, 0, $data.Length, $null, 0) | Out-Null
      }
      $sha.TransformFinalBlock([byte[]]@(), 0, 0) | Out-Null
      return ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
    } finally {
      $sha.Dispose()
    }
  }
  function Get-MetaHash {
    param([string]$Dir)
    $p = Join-Path $Dir ".meta.json"
    if (-not (Test-Path -LiteralPath $p)) { return "" }
    return (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
  }
  function Get-MetaUpdated {
    param([string]$Dir)
    $p = Join-Path $Dir ".meta.json"
    if (-not (Test-Path -LiteralPath $p)) { return "" }
    try {
      $u = (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json).updated
      if ($u -is [datetime]) { return $u.ToString("yyyy-MM-dd HH:mm:ss") }
      return [string]$u
    } catch { return "" }
  }

  $localDirs = @(Get-ChildItem -LiteralPath $LOCAL_ROOT -Directory | Where-Object { $_.Name -notmatch '^\.' } | Sort-Object Name)
  $repoDirs = @(Get-ChildItem -LiteralPath $plat.PagesRoot -Directory | Where-Object { $_.Name -notmatch '^\.' } | Sort-Object Name)
  $localNames = @($localDirs | ForEach-Object { $_.Name })
  $repoNames = @($repoDirs | ForEach-Object { $_.Name })
  $union = @($localNames + $repoNames | Sort-Object -Unique)

  $cats = @{
    same = @(); metaOnly = @(); localNew = @(); repoNew = @(); conflict = @()
    noBase = @(); onlyLocal = @(); onlyRepo = @()
  }

  foreach ($name in $union) {
    $ld = Join-Path $LOCAL_ROOT $name
    $rd = Join-Path $plat.PagesRoot $name
    $hasL = Test-Path -LiteralPath $ld
    $hasR = Test-Path -LiteralPath $rd
    if ($hasL -and -not $hasR) { $cats.onlyLocal += $name; continue }
    if ($hasR -and -not $hasL) { $cats.onlyRepo += $name; continue }

    $lc = Get-ContentHash $ld; $rc = Get-ContentHash $rd
    $lm = Get-MetaHash $ld; $rm = Get-MetaHash $rd
    if ($lc -eq $rc) {
      if ($lm -eq $rm) { $cats.same += $name } else { $cats.metaOnly += $name }
      continue
    }
    $base = $baseline[$name]
    if ($base -and $base.local -and $base.repo) {
      $lCh = ([string]$lc -ne [string]$base.local)
      $rCh = ([string]$rc -ne [string]$base.repo)
      if ($lCh -and -not $rCh) { $cats.localNew += $name }
      elseif (-not $lCh -and $rCh) { $cats.repoNew += $name }
      elseif ($lCh -and $rCh) { $cats.conflict += $name }
      else { $cats.noBase += $name }
    } else {
      $lu = Get-MetaUpdated $ld; $ru = Get-MetaUpdated $rd
      $cats.noBase += ("{0}（本机 updated={1} / 仓库 updated={2}）" -f $name, $(if ($lu) { $lu } else { "无" }), $(if ($ru) { $ru } else { "无" }))
    }
  }

  $total = $union.Count
  $sum = $cats.same.Count + $cats.metaOnly.Count + $cats.localNew.Count + $cats.repoNew.Count + $cats.conflict.Count + $cats.noBase.Count + $cats.onlyLocal.Count + $cats.onlyRepo.Count

  Write-Host "本机 Web 根: $LOCAL_ROOT"
  Write-Host "仓库页面根 : $($plat.PagesRoot)"
  if ($locked) { Write-Host "基线文件   : $(if (Test-Path -LiteralPath $statePath) { $statePath } else { "无（首次核对，所有内容差异只进「无基线差异」）" })" }
  Write-Host ""
  Write-Host "共 $total 个目录名 = 一致 $($cats.same.Count) + 仅元数据 $($cats.metaOnly.Count) + 本机新 $($cats.localNew.Count) + 仓库新 $($cats.repoNew.Count) + 冲突 $($cats.conflict.Count) + 无基线差异 $($cats.noBase.Count) + 仅本机未归档 $($cats.onlyLocal.Count) + 仅仓库 $($cats.onlyRepo.Count)" -ForegroundColor Cyan
  if ($sum -ne $total) { Write-Host "内部计数不闭合: 分类合计 $sum ≠ 并集 $total" -ForegroundColor Red }

  function Show-List {
    param([string]$Title, [array]$Items, [string]$Color = "DarkGray")
    if (-not $Items.Count) { return }
    Write-Host ""
    Write-Host "$Title（$($Items.Count)）" -ForegroundColor $Color
    Write-Host ("  " + ($Items -join "、")) -ForegroundColor $Color
  }

  Show-List "仅元数据差异" $cats.metaOnly "DarkGray"
  Show-List "本机新（可 Push）" $cats.localNew "Green"
  Show-List "仓库新（可 Pull）" $cats.repoNew "Yellow"
  Show-List "冲突（两边都改）" $cats.conflict "Red"
  Show-List "无基线差异" $cats.noBase "Yellow"
  Show-List "仅仓库（本机缺失）" $cats.onlyRepo "Yellow"
  Show-List "仅本机（未归档）" $cats.onlyLocal "DarkGray"

  $diffCount = $total - $cats.same.Count
  if ($diffCount -eq 0) {
    Write-Host ""
    Write-Host "核对结果: 全部一致。" -ForegroundColor Green
    exit 0
  }
  Write-Host ""
  Write-Host "核对结果: $diffCount 个目录名存在差异（只读核对，未修改任何文件）。" -ForegroundColor Yellow
  exit 1
} finally {
  if ($locked) { Remove-PreviewLock $lockPath }
}
