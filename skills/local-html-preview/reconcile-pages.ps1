# reconcile-pages.ps1 - 本机 Web 根与 TYWiki 归档的页面核对与收敛
# 默认只读核对；-InitBaseline / -Push / -Pull / -PullMeta 才写文件。用法见 -Help / -h
param(
  [string]$Repo = "",
  [string]$Config = "",
  [string]$LocalRoot = "",
  [switch]$InitBaseline = $false,
  [switch]$Push = $false,
  [switch]$Pull = $false,
  [switch]$PullMeta = $false,
  [ValidateSet('local', 'repo')]
  [string]$Resolve = "",
  [string]$Name = "",
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo
$LOCAL_ROOT = Resolve-LocalWebRoot -Cfg $cfg.Data -LocalRootArg $LocalRoot -IsWin $plat.IsWindows
$TEMPLATE = Join-Path $PSScriptRoot "home.template.html"

function Show-Help {
  Write-Host @"
用法: .\reconcile-pages.ps1 [-Check] [-InitBaseline] [-Push] [-Pull] [-PullMeta] [-Repo <仓库>] [-Config <配置>] [-LocalRoot <本机Web根>] [-Help|-h]

核对「本机 Web 根」与「<TYWIKI>/sites/pages」的页面差异，输出分类数量账：
  一致 / 仅元数据差异 / 本机新 / 仓库新 / 冲突 / 无基线差异 / 仅本机(未归档) / 仅仓库(本机缺失)
「本机新 / 仓库新 / 仅本机 / 仅仓库」是正常的待同步状态（类似 git 本地未推送/未拉取），不计异常；
只有「冲突」「仅元数据差异」或门户指纹过期才让返回码为 1。

动作（默认只读核对，不写任何页面）:
  -Check         只读核对（默认）。输出分类数量账、清单与两份门户指纹状态；有冲突/仅元数据差异或门户过期返回 1，否则 0。
  -InitBaseline  写机器级基线 %LOCALAPPDATA%\local-html-preview\pages-state.json（记录每页两侧内容/元数据哈希），不改页面。
  -Push          把「本机新」页面推送到仓库：仅当本机 .meta.json 的 source 存在且与 sourceHash 一致时，调用
                 publish-repo.ps1 -Path <source>；其余列入「需人工处理」。推送后刷新基线。
  -Pull          把「仓库新」页面拉回本机（拷目录、不改写 .meta.json），重建本机门户，刷新基线。
  -PullMeta      对「仅元数据差异」页面，把仓库有而本机缺的 source / sourceHash / symbol 补到本机 .meta.json
                 （不覆盖已有非空值、不改 title/description/updated），重建本机门户，刷新基线。
  -Resolve <local|repo> -Name <页面>
                 冲突处理（类似 git merge 冲突：不自动合并，逐页显式选边）：
                 local = 以本机为准，走 publish-repo（要求本机 source 可信）推送到仓库；
                 repo  = 以仓库为准，先把本机版本备份到 <本机Web根>\.conflicts\<页面>.<时间戳>\ 再拷仓库版并重建本机门户。
  -Help|-h       显示本帮助。

判定口径:
  内容指纹 = 目录树哈希（排除 .meta.json，文本类文件先把 CRLF 归一为 LF）；
  元数据差异 = title / description / symbol / source / sourceHash 任一不同（忽略 created/updated 时间戳）；
  本机新 / 仓库新 / 冲突 依据基线判断；无基线（或基线记录时两侧已分叉）时按 .meta.json 的 updated 推断较新者并标注「按 updated 推断」。
  冲突（两边都改）按 git merge 规则人工解决：不自动合并，-Check 报红并列出两侧 updated，用 -Resolve local|repo -Name <页面> 逐页选边；
  选 repo 时本机旧版备份到 <本机Web根>\.conflicts\<页面>.<时间戳>\（不进门户），选 local 时仓库旧版留在 git 历史。
  门户指纹 = index.html 首行 <!-- build-fp: ... -->，与「模板 + 配置 + 条目清单」重算值比对，判 local / repo 门户是否过期。

示例:
  .\reconcile-pages.ps1
  .\reconcile-pages.ps1 -InitBaseline
  .\reconcile-pages.ps1 -Push
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }

$actionCount = @($InitBaseline, $Push, $Pull, $PullMeta | Where-Object { $_ }).Count
if ($Resolve) { $actionCount++ }
if ($actionCount -gt 1) {
  Write-Host "错误: -InitBaseline / -Push / -Pull / -PullMeta / -Resolve 一次只能指定一个。" -ForegroundColor Red
  exit 1
}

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

$script:baseline = @{}
if (Test-Path -LiteralPath $statePath) {
  try {
    $st = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($st -and $st.pages) {
      foreach ($prop in $st.pages.PSObject.Properties) { $script:baseline[$prop.Name] = $prop.Value }
    }
  } catch { }
}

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

function Get-MetaObj {
  param([string]$Dir)
  $p = Join-Path $Dir ".meta.json"
  if (-not (Test-Path -LiteralPath $p)) { return $null }
  try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Get-MetaSig {
  param([string]$Dir)
  $m = Get-MetaObj $Dir
  if (-not $m) { return "" }
  return ("{0}|{1}|{2}|{3}|{4}" -f [string]$m.title, [string]$m.description, [string]$m.symbol, [string]$m.source, [string]$m.sourceHash)
}

function Get-MetaUpdated {
  param([string]$Dir)
  $m = Get-MetaObj $Dir
  if (-not $m -or -not $m.updated) { return "" }
  if ($m.updated -is [datetime]) { return $m.updated.ToString("yyyy-MM-dd HH:mm:ss") }
  return [string]$m.updated
}

function Get-PageState {
  param([string]$Name)
  $ld = Join-Path $LOCAL_ROOT $Name
  $rd = Join-Path $plat.PagesRoot $Name
  $hasL = Test-Path -LiteralPath $ld
  $hasR = Test-Path -LiteralPath $rd
  return [pscustomobject]@{
    Name         = $Name
    HasLocal     = $hasL
    HasRepo      = $hasR
    LocalContent = if ($hasL) { Get-ContentHash $ld } else { "" }
    RepoContent  = if ($hasR) { Get-ContentHash $rd } else { "" }
    LocalMeta    = if ($hasL) { Get-MetaHash $ld } else { "" }
    RepoMeta     = if ($hasR) { Get-MetaHash $rd } else { "" }
    LocalSig     = if ($hasL) { Get-MetaSig $ld } else { "" }
    RepoSig      = if ($hasR) { Get-MetaSig $rd } else { "" }
  }
}

function Get-AllNames {
  $ln = @(Get-ChildItem -LiteralPath $LOCAL_ROOT -Directory | Where-Object { $_.Name -notmatch '^\.' } | ForEach-Object { $_.Name })
  $rn = @(Get-ChildItem -LiteralPath $plat.PagesRoot -Directory | Where-Object { $_.Name -notmatch '^\.' } | ForEach-Object { $_.Name })
  return @($ln + $rn | Sort-Object -Unique)
}

function Get-Categories {
  $cats = @{
    same = @(); metaOnly = @(); localNew = @(); repoNew = @(); conflict = @()
    noBase = @(); onlyLocal = @(); onlyRepo = @(); inferred = @()
  }
  foreach ($name in (Get-AllNames)) {
    $s = Get-PageState $name
    if ($s.HasLocal -and -not $s.HasRepo) { $cats.onlyLocal += $name; continue }
    if ($s.HasRepo -and -not $s.HasLocal) { $cats.onlyRepo += $name; continue }
    if ($s.LocalContent -eq $s.RepoContent) {
      if ($s.LocalSig -eq $s.RepoSig) { $cats.same += $name } else { $cats.metaOnly += $name }
      continue
    }
    $base = $script:baseline[$name]
    $decided = $false
    if ($base -and $base.local -and $base.repo) {
      $lCh = ([string]$s.LocalContent -ne [string]$base.local)
      $rCh = ([string]$s.RepoContent -ne [string]$base.repo)
      if ($lCh -and -not $rCh) { $cats.localNew += $name; $decided = $true }
      elseif (-not $lCh -and $rCh) { $cats.repoNew += $name; $decided = $true }
      elseif ($lCh -and $rCh) { $cats.conflict += $name; $decided = $true }
    }
    if ($decided) { continue }
    # 无基线（或基线记录时两侧已分叉）：按 .meta.json 的 updated 推断谁新，并标注 inferred
    $luRaw = (Get-MetaObj (Join-Path $LOCAL_ROOT $name)).updated
    $ruRaw = (Get-MetaObj (Join-Path $plat.PagesRoot $name)).updated
    $lu = [datetime]::MinValue; $ru = [datetime]::MinValue
    $okL = $false; $okR = $false
    if ($luRaw) { $okL = [datetime]::TryParse([string]$luRaw, [ref]$lu) }
    if ($ruRaw) { $okR = [datetime]::TryParse([string]$ruRaw, [ref]$ru) }
    if ($okL -and $okR -and $lu -ne $ru) {
      if ($lu -gt $ru) { $cats.localNew += $name } else { $cats.repoNew += $name }
      $cats.inferred += $name
    } else {
      $luS = Get-MetaUpdated (Join-Path $LOCAL_ROOT $name)
      $ruS = Get-MetaUpdated (Join-Path $plat.PagesRoot $name)
      $cats.noBase += ("{0}（本机 updated={1} / 仓库 updated={2}）" -f $name, $(if ($luS) { $luS } else { "无" }), $(if ($ruS) { $ruS } else { "无" }))
    }
  }
  return $cats
}

function Write-Baseline {
  $pages = [ordered]@{}
  foreach ($name in (Get-AllNames)) {
    $s = Get-PageState $name
    $pages[$name] = [ordered]@{
      local     = $s.LocalContent
      repo      = $s.RepoContent
      metaLocal = $s.LocalMeta
      metaRepo  = $s.RepoMeta
    }
  }
  $obj = [ordered]@{
    repo      = $plat.RepoRoot
    updatedAt = (Get-Date).ToString("o")
    pages     = $pages
  }
  $dir = Split-Path -Parent $statePath
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
  [System.IO.File]::WriteAllText($statePath, ($obj | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding $false))
  $script:baseline = @{}
  foreach ($k in $pages.Keys) {
    $v = $pages[$k]
    $script:baseline[$k] = [pscustomobject]@{ local = $v.local; repo = $v.repo; metaLocal = $v.metaLocal; metaRepo = $v.metaRepo }
  }
  return $pages.Count
}

function Get-PortalStatus {
  param([string]$Root, [string]$PagesRoot, [string]$Label)
  $indexPath = Join-Path $Root "index.html"
  if (-not (Test-Path -LiteralPath $indexPath)) { return [pscustomobject]@{ Label = $Label; State = "缺失"; Detail = "无 index.html" } }
  $txt = [System.IO.File]::ReadAllText($indexPath)
  $m = [regex]::Match($txt, '<!--\s*build-fp:\s*([0-9a-f]{16})\s*-->')
  $actual = if ($m.Success) { $m.Groups[1].Value } else { "" }
  $items = @(Get-ChildItem -LiteralPath $PagesRoot -Directory | Where-Object { $_.Name -notmatch '^\.' } | ForEach-Object {
    $mp = Join-Path $_.FullName ".meta.json"
    $mh = if (Test-Path -LiteralPath $mp) { (Get-FileHash -LiteralPath $mp -Algorithm SHA256).Hash } else { "" }
    "{0}|{1}|{2}" -f $_.Name, (Get-TreeHash $_.FullName), $mh
  })
  $expected = Get-PortalFingerprint -TemplatePath $TEMPLATE -ConfigPath $cfg.Path -ItemFingerprints $items
  if (-not $actual) { return [pscustomobject]@{ Label = $Label; State = "过期"; Detail = "无指纹（旧版生成物，需重建）" } }
  if ($actual -eq $expected) { return [pscustomobject]@{ Label = $Label; State = "一致"; Detail = $actual } }
  return [pscustomobject]@{ Label = $Label; State = "过期"; Detail = "实际 $actual / 期望 $expected" }
}

function Show-List {
  param([string]$Title, [array]$Items, [string]$Color = "DarkGray")
  if (-not $Items -or -not $Items.Count) { return }
  Write-Host ""
  Write-Host "$Title（$($Items.Count)）" -ForegroundColor $Color
  Write-Host ("  " + ($Items -join "、")) -ForegroundColor $Color
}

$lockPath = Get-PreviewLockPath -Plat $plat -NginxDir $plat.NginxDir
$locked = $false
try { New-PreviewLock $lockPath -TimeoutSec 10 | Out-Null; $locked = $true }
catch { Write-Host "警告: 拿不到预览锁（有发布正在运行？），结果可能包含半写状态：$($_.Exception.Message)" -ForegroundColor Yellow }

try {
  # ---------- 写基线 ----------
  if ($InitBaseline) {
    $n = Write-Baseline
    Write-Host "已写入基线: $statePath（$n 个目录名）" -ForegroundColor Green
    Write-Host "说明: 基线记录当前两侧内容/元数据哈希；之后 -Check 才能判定 本机新 / 仓库新 / 冲突。"
    exit 0
  }

  # ---------- Push ----------
  if ($Push) {
    if (-not (Test-Path -LiteralPath $statePath)) {
      Write-Host "错误: 缺少基线 $statePath；请先运行 .\reconcile-pages.ps1 -InitBaseline。" -ForegroundColor Red
      exit 1
    }
    $cats = Get-Categories
    $targets = @($cats.localNew)
    if (-not $targets.Count) { Write-Host "没有「本机新」页面需要推送。" -ForegroundColor Green; exit 0 }
    $publishRepo = Join-Path $PSScriptRoot "publish-repo.ps1"
    $okCount = 0
    $manual = @()
    foreach ($name in $targets) {
      $ld = Join-Path $LOCAL_ROOT $name
      $m = Get-MetaObj $ld
      $src = if ($m -and $m.source) { [string]$m.source } else { "" }
      $srcHash = if ($m -and $m.sourceHash) { [string]$m.sourceHash } else { "" }
      if (-not $src -or -not $srcHash -or -not (Test-Path -LiteralPath $src)) {
        $manual += "$name（本机 .meta.json 无可用的 source）"
        continue
      }
      $cur = ""
      try { $cur = Get-TreeHash $src } catch { $cur = "" }
      if ($cur -ne $srcHash) {
        $manual += "$name（source 已变化，与 sourceHash 不一致，先重发本机版）"
        continue
      }
      Write-Host "推送 $name <- $src" -ForegroundColor Cyan
      $pargs = @{ Path = $src; Name = $name; Config = $cfg.Path }
      if ($m.title) { $pargs.Title = [string]$m.title }
      if ($m.description) { $pargs.Description = [string]$m.description }
      if ($m.symbol) { $pargs.Symbol = [string]$m.symbol }
      & $publishRepo @pargs | Out-Host
      if ($?) { $okCount++ } else { $manual += "$name（publish-repo 失败）" }
    }
    $null = Write-Baseline
    Write-Host ""
    Write-Host "推送完成: 成功 $okCount 项；需人工 $($manual.Count) 项。" -ForegroundColor Green
    if ($manual.Count) { Write-Host ("  需人工: " + ($manual -join "；")) -ForegroundColor Yellow }
    if ($manual.Count) { exit 1 }
    exit 0
  }

  # ---------- Pull ----------
  if ($Pull) {
    if (-not (Test-Path -LiteralPath $statePath)) {
      Write-Host "错误: 缺少基线 $statePath；请先运行 .\reconcile-pages.ps1 -InitBaseline。" -ForegroundColor Red
      exit 1
    }
    $cats = Get-Categories
    $targets = @($cats.repoNew)
    if (-not $targets.Count) { Write-Host "没有「仓库新」页面需要拉取。" -ForegroundColor Green; exit 0 }
    $n = 0
    foreach ($name in $targets) {
      $rd = Join-Path $plat.PagesRoot $name
      $ld = Join-Path $LOCAL_ROOT $name
      if (Test-Path -LiteralPath $ld) { Remove-Item -LiteralPath $ld -Recurse -Force }
      New-Item -ItemType Directory -Path $ld -Force | Out-Null
      Get-ChildItem -LiteralPath $rd -Force | Copy-Item -Destination $ld -Recurse -Force
      Write-Host "拉取 $name <- 仓库" -ForegroundColor Cyan
      $n++
    }
    $build = Join-Path $PSScriptRoot "build_index.ps1"
    if (Test-Path $build) { & $build -Scope local -LocalRoot $LOCAL_ROOT -Config $cfg.Path | Out-Null }
    $null = Write-Baseline
    Write-Host "拉取完成: $n 项；本机门户已重建，基线已刷新。" -ForegroundColor Green
    exit 0
  }

  # ---------- PullMeta ----------
  if ($PullMeta) {
    if (-not (Test-Path -LiteralPath $statePath)) {
      Write-Host "错误: 缺少基线 $statePath；请先运行 .\reconcile-pages.ps1 -InitBaseline。" -ForegroundColor Red
      exit 1
    }
    $cats = Get-Categories
    $targets = @($cats.metaOnly)
    if (-not $targets.Count) { Write-Host "没有「仅元数据差异」页面需要补全。" -ForegroundColor Green; exit 0 }
    $fixed = 0
    $manual = @()
    foreach ($name in $targets) {
      $lp = Join-Path (Join-Path $LOCAL_ROOT $name) ".meta.json"
      $rp = Join-Path (Join-Path $plat.PagesRoot $name) ".meta.json"
      if (-not (Test-Path -LiteralPath $lp) -or -not (Test-Path -LiteralPath $rp)) { $manual += "$name（缺 .meta.json）"; continue }
      try {
        $lm = Get-Content -LiteralPath $lp -Raw -Encoding UTF8 | ConvertFrom-Json
        $rm = Get-Content -LiteralPath $rp -Raw -Encoding UTF8 | ConvertFrom-Json
      } catch { $manual += "$name（.meta.json 解析失败）"; continue }
      $changed = $false
      foreach ($k in @('source', 'sourceHash', 'symbol')) {
        $lv = $lm.$k
        if ((-not $lv) -and $rm.$k) {
          $lm | Add-Member -NotePropertyName $k -NotePropertyValue $rm.$k -Force
          $changed = $true
        }
      }
      if ($changed) {
        [System.IO.File]::WriteAllText($lp, ($lm | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding $false))
        Write-Host "补全 $name（source/sourceHash/symbol 中缺失项）" -ForegroundColor Cyan
        $fixed++
      }
    }
    if ($fixed -gt 0) {
      $build = Join-Path $PSScriptRoot "build_index.ps1"
      if (Test-Path $build) { & $build -Scope local -LocalRoot $LOCAL_ROOT -Config $cfg.Path | Out-Null }
    }
    $null = Write-Baseline
    Write-Host "元数据补全完成: 修改 $fixed 项；需人工 $($manual.Count) 项。" -ForegroundColor Green
    if ($manual.Count) { Write-Host ("  需人工: " + ($manual -join "；")) -ForegroundColor Yellow; exit 1 }
    exit 0
  }

  # ---------- Resolve（冲突逐页选边，类似 git merge 冲突人工解决） ----------
  if ($Resolve) {
    if (-not $Name) {
      Write-Host "错误: -Resolve 需要同时指定 -Name <页面名>。" -ForegroundColor Red
      exit 1
    }
    if (-not (Test-Path -LiteralPath $statePath)) {
      Write-Host "错误: 缺少基线 $statePath；请先运行 .\reconcile-pages.ps1 -InitBaseline。" -ForegroundColor Red
      exit 1
    }
    $cats = Get-Categories
    if ($cats.conflict -notcontains $Name) {
      $list = if ($cats.conflict.Count) { $cats.conflict -join "、" } else { "无" }
      Write-Host "错误: $Name 当前不是冲突项（当前冲突: $list）。" -ForegroundColor Red
      exit 1
    }
    $ld = Join-Path $LOCAL_ROOT $Name
    $rd = Join-Path $plat.PagesRoot $Name
    if ($Resolve -eq 'local') {
      $m = Get-MetaObj $ld
      $src = if ($m -and $m.source) { [string]$m.source } else { "" }
      $srcHash = if ($m -and $m.sourceHash) { [string]$m.sourceHash } else { "" }
      if (-not $src -or -not $srcHash -or -not (Test-Path -LiteralPath $src)) {
        Write-Host "错误: 本机 .meta.json 无可用的 source，无法以本机为准推送到仓库；请先从源重新 publish-local，或手工 publish-repo -Path `"$ld`" -Name $Name。" -ForegroundColor Red
        exit 1
      }
      $cur = ""
      try { $cur = Get-TreeHash $src } catch { $cur = "" }
      if ($cur -ne $srcHash) {
        Write-Host "错误: source 已变化，与 sourceHash 不一致；请先从源重新 publish-local。" -ForegroundColor Red
        exit 1
      }
      $pargs = @{ Path = $src; Name = $Name; Config = $cfg.Path }
      if ($m.title) { $pargs.Title = [string]$m.title }
      if ($m.description) { $pargs.Description = [string]$m.description }
      if ($m.symbol) { $pargs.Symbol = [string]$m.symbol }
      & (Join-Path $PSScriptRoot "publish-repo.ps1") @pargs | Out-Host
      if (-not $?) { Write-Host "错误: publish-repo 失败。" -ForegroundColor Red; exit 1 }
      $null = Write-Baseline
      Write-Host "冲突已解决: $Name 以本机为准（已推送到仓库，仓库旧版可在 git 历史中找回）。" -ForegroundColor Green
      exit 0
    } else {
      # repo 为准：先备份本机版本（含 .meta.json），再覆盖
      $bakRoot = Join-Path $LOCAL_ROOT ".conflicts"
      $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
      $bak = Join-Path $bakRoot ("{0}.{1}" -f $Name, $stamp)
      if (-not (Test-Path -LiteralPath $bakRoot)) { New-Item -ItemType Directory -Path $bakRoot -Force | Out-Null }
      New-Item -ItemType Directory -Path $bak -Force | Out-Null
      Get-ChildItem -LiteralPath $ld -Force | Copy-Item -Destination $bak -Recurse -Force
      Remove-Item -LiteralPath $ld -Recurse -Force
      New-Item -ItemType Directory -Path $ld -Force | Out-Null
      Get-ChildItem -LiteralPath $rd -Force | Copy-Item -Destination $ld -Recurse -Force
      $build = Join-Path $PSScriptRoot "build_index.ps1"
      if (Test-Path $build) { & $build -Scope local -LocalRoot $LOCAL_ROOT -Config $cfg.Path | Out-Null }
      $null = Write-Baseline
      Write-Host "冲突已解决: $Name 以仓库为准（本机旧版已备份到 $bak）。" -ForegroundColor Green
      exit 0
    }
  }

  # ---------- Check（默认，只读） ----------
  $cats = Get-Categories
  $total = (Get-AllNames).Count
  $sum = $cats.same.Count + $cats.metaOnly.Count + $cats.localNew.Count + $cats.repoNew.Count + $cats.conflict.Count + $cats.noBase.Count + $cats.onlyLocal.Count + $cats.onlyRepo.Count

  Write-Host "本机 Web 根: $LOCAL_ROOT"
  Write-Host "仓库页面根 : $($plat.PagesRoot)"
  if (Test-Path -LiteralPath $statePath) { Write-Host "基线文件   : $statePath" }
  else { Write-Host "基线文件   : 无（首次核对，内容差异只进「无基线差异」；先跑 -InitBaseline）" }
  Write-Host ""
  Write-Host "共 $total 个目录名 = 一致 $($cats.same.Count) + 仅元数据 $($cats.metaOnly.Count) + 本机新 $($cats.localNew.Count) + 仓库新 $($cats.repoNew.Count) + 冲突 $($cats.conflict.Count) + 无基线差异 $($cats.noBase.Count) + 仅本机未归档 $($cats.onlyLocal.Count) + 仅仓库 $($cats.onlyRepo.Count)" -ForegroundColor Cyan
  if ($sum -ne $total) { Write-Host "内部计数不闭合: 分类合计 $sum ≠ 并集 $total" -ForegroundColor Red }

  Show-List "仅元数据差异" $cats.metaOnly "DarkGray"
  Show-List "本机新（可 -Push）" $cats.localNew "Green"
  Show-List "仓库新（可 -Pull）" $cats.repoNew "Yellow"
  Show-List "冲突（两边都改，不自动）" $cats.conflict "Red"
  if ($cats.conflict.Count) {
    Write-Host "  明细（逐页用 -Resolve local|repo -Name <页面> 解决）:" -ForegroundColor Red
    foreach ($n in $cats.conflict) {
      $lu = Get-MetaUpdated (Join-Path $LOCAL_ROOT $n)
      $ru = Get-MetaUpdated (Join-Path $plat.PagesRoot $n)
      Write-Host "    $n（本机 updated=$lu / 仓库 updated=$ru）" -ForegroundColor Red
    }
  }
  Show-List "无基线差异" $cats.noBase "Yellow"
  Show-List "仅仓库（本机缺失，可 -Pull）" $cats.onlyRepo "Yellow"
  Show-List "仅本机（未归档）" $cats.onlyLocal "DarkGray"

  if ($cats.inferred.Count) {
    Write-Host ""
    Write-Host "注: 无基线可依的差异按 .meta.json 的 updated 推断较新者（$($cats.inferred -join '、')）；首次建议先跑 -InitBaseline 固化基线。" -ForegroundColor Yellow
  }

  $pLocal = Get-PortalStatus -Root $LOCAL_ROOT -PagesRoot $LOCAL_ROOT -Label "local 门户"
  $pRepo = Get-PortalStatus -Root $plat.WebRoot -PagesRoot $plat.PagesRoot -Label "repo 门户"
  Write-Host ""
  Write-Host "门户指纹: $($pLocal.Label) $($pLocal.State)（$($pLocal.Detail)） | $($pRepo.Label) $($pRepo.State)（$($pRepo.Detail)）" -ForegroundColor $(if ($pLocal.State -eq '一致' -and $pRepo.State -eq '一致') { 'Green' } else { 'Yellow' })

  $attention = $cats.conflict.Count + $cats.metaOnly.Count
  $portalOk = ($pLocal.State -eq '一致' -and $pRepo.State -eq '一致')
  $pending = "本机新 $($cats.localNew.Count) / 仓库新 $($cats.repoNew.Count) / 仅本机 $($cats.onlyLocal.Count) / 仅仓库 $($cats.onlyRepo.Count)"
  if ($attention -eq 0 -and $portalOk) {
    Write-Host ""
    Write-Host "核对结果: 无冲突、无元数据差异，门户指纹一致。待同步状态（正常，不计异常）: $pending" -ForegroundColor Green
    exit 0
  }
  Write-Host ""
  Write-Host "核对结果: 需关注 $attention 项（冲突 $($cats.conflict.Count) + 仅元数据 $($cats.metaOnly.Count)）；门户指纹 $(if ($portalOk) { '一致' } else { '有过期' })。待同步状态（正常）: $pending（只读，未修改任何文件）" -ForegroundColor Yellow
  exit 1
} finally {
  if ($locked) { Remove-PreviewLock $lockPath }
}
