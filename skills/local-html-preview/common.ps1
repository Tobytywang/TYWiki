# common.ps1 - 配置读取、仓库定位、nginx 定位与端口探测（由其它脚本 dot-source 调用）

function Get-PreviewConfig {
  param([string]$Config = "")
  $cfgPath = if ($Config) { $Config } else { Join-Path $PSScriptRoot "config.json" }
  if (-not (Test-Path $cfgPath)) { throw "配置文件不存在: $cfgPath" }
  $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
  return [pscustomobject]@{ Path = $cfgPath; Data = $cfg }
}

function Resolve-RepoRoot {
  param($Cfg, [string]$RepoArg = "")
  $candidates = @()
  if ($RepoArg) { $candidates += $RepoArg }
  if ($env:TYWIKI_REPO) { $candidates += $env:TYWIKI_REPO }
  if ($Cfg -and $Cfg.repoRoot) { $candidates += $Cfg.repoRoot }
  # skill 位于 <仓库>/skills/local-html-preview，向上两级即为仓库根
  $candidates += (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
  foreach ($c in $candidates) {
    if (-not $c -or -not (Test-Path $c)) { continue }
    $full = (Resolve-Path $c).Path
    if ((Test-Path (Join-Path $full ".git")) -or (Test-Path (Join-Path $full "sites"))) {
      return $full
    }
  }
  return ""
}

function Resolve-LocalWebRoot {
  param($Cfg, [string]$LocalRootArg = "", [bool]$IsWin = $true)
  if ($LocalRootArg) { return $LocalRootArg }
  if ($env:NGINX_LOCAL_ROOT) { return $env:NGINX_LOCAL_ROOT }
  $sec = if ($IsWin) { $Cfg.windows } else { $Cfg.macos }
  if ($sec -and $sec.localWebRoot) { return $sec.localWebRoot }
  $base = if ($IsWin) { $Cfg.windows.nginxDir } else { $Cfg.macos.nginxPrefix }
  if ($base) { return (Join-Path $base "html") }
  return ""
}

function Get-TreeHash {
  param([string]$Path)
  $item = Get-Item $Path
  if ($null -eq $item) { throw "路径不存在: $Path" }
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    if ($item.PSIsContainer) {
      $files = @(Get-ChildItem -Path $Path -File -Recurse |
        Where-Object { $_.Name -ne '.meta.json' } |
        Sort-Object { $_.FullName.Substring($item.FullName.Length) })
    } else {
      $files = @($item)
    }
    foreach ($f in $files) {
      $rel = $f.FullName.Substring($item.FullName.Length)
      $relBytes = [System.Text.Encoding]::UTF8.GetBytes($rel)
      $sha.TransformBlock($relBytes, 0, $relBytes.Length, $null, 0) | Out-Null
      $data = [System.IO.File]::ReadAllBytes($f.FullName)
      $sha.TransformBlock($data, 0, $data.Length, $null, 0) | Out-Null
    }
    $sha.TransformFinalBlock([byte[]]@(), 0, 0) | Out-Null
    return ([BitConverter]::ToString($sha.Hash) -replace '-', '').ToLowerInvariant()
  } finally {
    $sha.Dispose()
  }
}

function Get-PreviewPlatform {
  param($Cfg, [string]$RepoArg = "")
  $isWin = ($IsWindows -eq $true) -or ($null -ne $env:OS -and $env:OS -eq 'Windows_NT')
  $candidates = @(80, 8080, 8086)
  if ($Cfg -and $Cfg.portCandidates) { $candidates = @($Cfg.portCandidates | ForEach-Object { [int]$_ }) }
  $siteDir = if ($Cfg -and $Cfg.siteDir) { $Cfg.siteDir } else { "sites" }
  $pagesDir = if ($Cfg -and $Cfg.pagesDir) { $Cfg.pagesDir } else { "pages" }
  $repoRoot = Resolve-RepoRoot -Cfg $Cfg -RepoArg $RepoArg
  $webRoot = if ($repoRoot) { Join-Path $repoRoot $siteDir } else { "" }
  $localWebRoot = Resolve-LocalWebRoot -Cfg $Cfg -IsWin $isWin
  if ($isWin) {
    $dir = if ($env:NGINX_DIR) { $env:NGINX_DIR } elseif ($Cfg -and $Cfg.windows -and $Cfg.windows.nginxDir) { $Cfg.windows.nginxDir } else { "" }
    $exe = if ($dir) { Join-Path $dir "nginx.exe" } else { "" }
    $confDir = if ($dir) { Join-Path $dir "conf" } else { "" }
    $prefix = if ($dir) { ($dir -replace '\\', '/') + "/" } else { "" }
  } else {
    $dir = if ($env:NGINX_DIR) { $env:NGINX_DIR } elseif ($Cfg -and $Cfg.macos -and $Cfg.macos.nginxPrefix) { $Cfg.macos.nginxPrefix } else { "/opt/homebrew" }
    $exe = Join-Path $dir "bin/nginx"
    $confDir = Join-Path $dir "etc/nginx"
    $prefix = ($dir -replace '\\', '/') + "/"
  }
  return [pscustomobject]@{
    IsWindows    = $isWin
    NginxDir     = $dir
    NginxExe     = $exe
    Prefix       = $prefix
    ConfDir      = $confDir
    RepoRoot     = $repoRoot
    SiteDir      = $siteDir
    PagesDir     = $pagesDir
    WebRoot      = $webRoot
    LocalWebRoot = $localWebRoot
    PagesRoot    = if ($webRoot) { Join-Path $webRoot $pagesDir } else { "" }
    ManifestPath = if ($webRoot) { Join-Path $webRoot "manifest.json" } else { "" }
    Candidates   = $candidates
    StartupVbs   = if ($Cfg -and $Cfg.startupVbs) { $Cfg.startupVbs } else { "start-nginx_2.vbs" }
    PreviewConf  = if ($confDir) { Join-Path $confDir "preview.local.conf" } else { "" }
    MainConf     = if ($confDir) { Join-Path $confDir "nginx.conf" } else { "" }
  }
}

function Test-PreviewPort {
  param([int]$Port)
  $listener = $null
  try {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
    $listener.Start()
    return $true
  } catch {
    return $false
  } finally {
    if ($listener) { $listener.Stop() }
  }
}

function Test-PreviewHttp {
  param([int]$Port)
  try {
    $wc = New-Object System.Net.WebClient
    $null = $wc.DownloadString("http://127.0.0.1:$Port/")
    return $true
  } catch { return $false }
}

function Select-PreviewPort {
  param([int[]]$Candidates, [int]$Forced = 0)
  if ($Forced -gt 0) {
    if (-not (Test-PreviewPort $Forced) -and -not (Test-PreviewHttp $Forced)) {
      throw "指定端口 $Forced 不可用（被占用或无绑定权限）"
    }
    return $Forced
  }
  foreach ($p in $Candidates) {
    if (Test-PreviewPort $p) { return $p }
  }
  throw "候选端口均不可用：$($Candidates -join ', ')（被占用或无绑定权限，请关闭占用进程或用 -Port 指定）"
}

function Get-PreviewPortFromConf {
  param([string]$ConfPath)
  if ($ConfPath -and (Test-Path $ConfPath)) {
    $m = Select-String -Path $ConfPath -Pattern '^\s*listen\s+(\d+)\s*;' | Select-Object -First 1
    if ($m) { return [int]$m.Matches[0].Groups[1].Value }
  }
  return 0
}

function Get-PreviewBaseUrl {
  param([int]$Port)
  return "http://localhost" + $(if ($Port -ne 80) { ":$Port" } else { "" })
}
