# build_index.ps1 - 生成本机私有门户或仓库静态门户（相对链接）
# 用法: build_index.ps1 [-Scope local|repo] [-LocalRoot <本机Web根>] [-HtmlRoot <仓库Web根>] [-Repo <仓库>] [-Config <配置>]
param(
  [ValidateSet('local', 'repo')]
  [string]$Scope = "repo",
  [string]$LocalRoot = "",
  [string]$HtmlRoot = "",
  [string]$Repo = "",
  [int]$Port = 0,
  [string]$Config = ""
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data -RepoArg $Repo
if ($Scope -eq 'local') {
  $HtmlRoot = if ($LocalRoot) { $LocalRoot } elseif ($env:NGINX_LOCAL_ROOT) { $env:NGINX_LOCAL_ROOT } else { $plat.LocalWebRoot }
  if (-not $HtmlRoot) { throw "未找到本机 Web 根目录；请用 -LocalRoot、环境变量 NGINX_LOCAL_ROOT 或 config.json 的 windows/macos.localWebRoot 指定" }
  $PAGES_ROOT = $HtmlRoot
  $LINK_PREFIX = "./"
} else {
  if (-not $HtmlRoot) {
    $HtmlRoot = if ($env:NGINX_HTML_ROOT) { $env:NGINX_HTML_ROOT } else { $plat.WebRoot }
  }
  if (-not $HtmlRoot) { throw "未找到仓库 Web 根目录；请用 -Repo <仓库路径>、环境变量 TYWIKI_REPO 或 config.json 的 repoRoot 指定" }
  $PAGES_ROOT = Join-Path $HtmlRoot $plat.PagesDir
  $LINK_PREFIX = "./" + $plat.PagesDir + "/"
}
if (-not (Test-Path $PAGES_ROOT)) {
  New-Item -ItemType Directory -Path $PAGES_ROOT -Force | Out-Null
}

$template = Join-Path $PSScriptRoot "home.template.html"
if (-not (Test-Path $template)) {
  Write-Host "错误: 模板缺失: $template" -ForegroundColor Red
  exit 1
}

# 仅取 pages/ 下的子目录（排除隐藏目录），按最后写入时间倒序（最新发布排前面）
$dirs = Get-ChildItem -Path $PAGES_ROOT -Directory |
  Where-Object { $_.Name -notmatch '^\.' } |
  Sort-Object LastWriteTime -Descending

$tiles = @()
$itemFps = @()
foreach ($d in $dirs) {
  $metaPath = Join-Path $d.FullName ".meta.json"
  $metaHash = if (Test-Path $metaPath) { (Get-FileHash -LiteralPath $metaPath -Algorithm SHA256).Hash } else { "" }
  $itemFps += ("{0}|{1}|{2}" -f $d.Name, (Get-TreeHash $d.FullName), $metaHash)
  $title = $d.Name
  $desc  = ""
  $symbol = ""
  $updated = $d.LastWriteTime
  $source = ""
  if (Test-Path $metaPath) {
    try {
      $m = Get-Content $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($m.title)       { $title = $m.title }
      if ($m.description) { $desc  = $m.description }
      if ($m.symbol)      { $symbol = $m.symbol }
      if ($m.updated)     { $updated = [datetime]$m.updated }
      if ($m.source)      { $source = $m.source }
    } catch { }
  }

  # 相对链接：本机门户与仓库静态门户各自可用，不依赖端口与域名
  $link = $LINK_PREFIX + $d.Name + "/"
  $idx  = Join-Path $d.FullName "index.html"
  if (-not (Test-Path $idx)) {
    $firstHtml = Get-ChildItem -Path $d.FullName -Filter *.html | Select-Object -First 1
    if ($firstHtml) { $link = $LINK_PREFIX + $d.Name + "/" + $firstHtml.Name }
  }

  $dateStr = $updated.ToString("yyyy-MM-dd HH:mm")
  $tiles += [ordered]@{
    id      = $d.Name
    title   = $title
    desc    = $desc
    symbol  = $symbol
    url     = $link
    date    = $dateStr
    source  = $source
  }
}

$tilesJson = if ($tiles.Count -eq 0) { '[]' } else { $tiles | ConvertTo-Json -Compress -Depth 3 }
$groups    = @()
if ($cfg.Data.PSObject.Properties['groups'] -and $cfg.Data.groups) {
  $groups = @($cfg.Data.groups | ForEach-Object { [string]$_ })
}
$groupsJson = if ($groups.Count -eq 0) { '[]' } else { $groups | ConvertTo-Json -Compress }
$count     = $tiles.Count
$generated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")

$tpl = Get-Content $template -Raw -Encoding UTF8
$tpl = $tpl.Replace('{{TILES_JSON}}', $tilesJson)
$tpl = $tpl.Replace('{{GROUPS_JSON}}', $groupsJson)
$tpl = $tpl.Replace('{{BASE_URL}}', './')
$tpl = $tpl.Replace('{{COUNT}}', [string]$count)
$tpl = $tpl.Replace('{{GENERATED}}', $generated)
$fp = Get-PortalFingerprint -TemplatePath $template -ConfigPath $cfg.Path -ItemFingerprints $itemFps
$tpl = "<!-- build-fp: $fp -->`n" + $tpl

$out = Join-Path $HtmlRoot "index.html"
[System.IO.File]::WriteAllText($out, $tpl, (New-Object System.Text.UTF8Encoding $false))
Write-Host "主页已生成: $out (范围: $Scope，共 $count 个发布项，fp $fp)"
