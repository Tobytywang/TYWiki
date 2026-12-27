# common.ps1 - 配置读取、nginx 定位与端口探测（由其它脚本 dot-source 调用）

function Get-PreviewConfig {
  param([string]$Config = "")
  $cfgPath = if ($Config) { $Config } else { Join-Path $PSScriptRoot "config.json" }
  if (-not (Test-Path $cfgPath)) { throw "配置文件不存在: $cfgPath" }
  $cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
  return [pscustomobject]@{ Path = $cfgPath; Data = $cfg }
}

function Get-PreviewPlatform {
  param($Cfg)
  $isWin = ($IsWindows -eq $true) -or ($null -ne $env:OS -and $env:OS -eq 'Windows_NT')
  $candidates = @(80, 8080, 8086)
  if ($Cfg.portCandidates) { $candidates = @($Cfg.portCandidates | ForEach-Object { [int]$_ }) }
  $webDir = if ($Cfg.webRoot) { $Cfg.webRoot } else { "html" }
  if ($isWin) {
    $dir = if ($env:NGINX_DIR) { $env:NGINX_DIR } elseif ($Cfg.windows -and $Cfg.windows.nginxDir) { $Cfg.windows.nginxDir } else { "" }
    $exe = if ($dir) { Join-Path $dir "nginx.exe" } else { "" }
    $confDir = if ($dir) { Join-Path $dir "conf" } else { "" }
    $prefix = if ($dir) { ($dir -replace '\\', '/') + "/" } else { "" }
  } else {
    $dir = if ($env:NGINX_DIR) { $env:NGINX_DIR } elseif ($Cfg.macos -and $Cfg.macos.nginxPrefix) { $Cfg.macos.nginxPrefix } else { "/opt/homebrew" }
    $exe = Join-Path $dir "bin/nginx"
    $confDir = Join-Path $dir "etc/nginx"
    $prefix = ($dir -replace '\\', '/') + "/"
  }
  return [pscustomobject]@{
    IsWindows   = $isWin
    NginxDir    = $dir
    NginxExe    = $exe
    Prefix      = $prefix
    ConfDir     = $confDir
    WebRoot     = if ($dir) { Join-Path $dir $webDir } else { "" }
    WebDirName  = $webDir
    Candidates  = $candidates
    StartupVbs  = if ($Cfg.startupVbs) { $Cfg.startupVbs } else { "start-nginx_2.vbs" }
    PreviewConf = if ($confDir) { Join-Path $confDir "preview.local.conf" } else { "" }
    MainConf    = if ($confDir) { Join-Path $confDir "nginx.conf" } else { "" }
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
