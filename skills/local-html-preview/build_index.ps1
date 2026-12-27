# build_index.ps1 - 扫描 Web 根下的发布目录，生成主页 index.html
# 用法: build_index.ps1 [-HtmlRoot <路径>] [-Port <端口>] [-Config <配置>]
param(
  [string]$HtmlRoot = "",
  [int]$Port = 0,
  [string]$Config = ""
)

. (Join-Path $PSScriptRoot "common.ps1")
$cfg = Get-PreviewConfig -Config $Config
$plat = Get-PreviewPlatform $cfg.Data
if (-not $HtmlRoot) {
  $HtmlRoot = if ($env:NGINX_HTML_ROOT) { $env:NGINX_HTML_ROOT } else { $plat.WebRoot }
}
if (-not $HtmlRoot) { throw "未找到 nginx Web 根目录；请自行安装 nginx 并通过 NGINX_DIR 或 -Config 提供路径" }
$forcedPort = if ($Port -gt 0) { $Port } elseif ($env:PREVIEW_PORT) { [int]$env:PREVIEW_PORT } else { 0 }
$port = if ($forcedPort -gt 0) { $forcedPort } else {
  $fromConf = Get-PreviewPortFromConf $plat.PreviewConf
  if ($fromConf -gt 0) { $fromConf } else { Select-PreviewPort -Candidates $plat.Candidates }
}
$BASE_URL = Get-PreviewBaseUrl $port

$template = Join-Path $PSScriptRoot "home.template.html"
if (-not (Test-Path $template)) {
  Write-Host "错误: 模板缺失: $template" -ForegroundColor Red
  exit 1
}

# 仅取子目录（排除隐藏目录），按最后写入时间倒序（最新发布排前面）
$dirs = Get-ChildItem -Path $HtmlRoot -Directory |
  Where-Object { $_.Name -notmatch '^\.' } |
  Sort-Object LastWriteTime -Descending

$tiles = @()
foreach ($d in $dirs) {
  $metaPath = Join-Path $d.FullName ".meta.json"
  $title = $d.Name
  $desc  = ""
  $symbol = ""
  $updated = $d.LastWriteTime
  if (Test-Path $metaPath) {
    try {
      $m = Get-Content $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($m.title)       { $title = $m.title }
      if ($m.description) { $desc  = $m.description }
      if ($m.symbol)      { $symbol = $m.symbol }
      if ($m.updated)     { $updated = [datetime]$m.updated }
    } catch { }
  }

  # 计算访问链接：有 index.html 则指向目录根，否则指向首个 html 文件
  $link = "/" + $d.Name + "/"
  $idx  = Join-Path $d.FullName "index.html"
  if (-not (Test-Path $idx)) {
    $firstHtml = Get-ChildItem -Path $d.FullName -Filter *.html | Select-Object -First 1
    if ($firstHtml) { $link = "/" + $d.Name + "/" + $firstHtml.Name }
  }

  $dateStr = $updated.ToString("yyyy-MM-dd HH:mm")
  $tiles += [ordered]@{
    id      = $d.Name
    title   = $title
    desc    = $desc
    symbol  = $symbol
    url     = $BASE_URL + $link
    date    = $dateStr
  }
}

$tilesJson = $tiles | ConvertTo-Json -Compress -Depth 3
$count     = $tiles.Count
$generated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")

$tpl = Get-Content $template -Raw -Encoding UTF8
$tpl = $tpl -replace '\{\{TILES_JSON\}\}', $tilesJson
$tpl = $tpl -replace '\{\{BASE_URL\}\}', $BASE_URL
$tpl = $tpl -replace '\{\{COUNT\}\}', $count
$tpl = $tpl -replace '\{\{GENERATED\}\}', $generated

$out = Join-Path $HtmlRoot "index.html"
$tpl | Out-File -FilePath $out -Encoding utf8
Write-Host "主页已生成: $out (共 $count 个发布项)"
