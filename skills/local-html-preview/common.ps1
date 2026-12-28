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
  if (Test-PreviewHttp $Port) { return $false }
  try {
    # Windows 上仅试绑 Any 可能与既有监听共存，需再验证 Loopback 可绑定
    foreach ($addr in @([System.Net.IPAddress]::Any, [System.Net.IPAddress]::Loopback)) {
      $listener = [System.Net.Sockets.TcpListener]::new($addr, $Port)
      try { $listener.Start() } finally { $listener.Stop() }
    }
    return $true
  } catch {
    return $false
  }
}

function Test-PreviewHttp {
  param([int]$Port)
  try {
    $wc = New-Object System.Net.WebClient
    $wc.Proxy = $null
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

function New-PreviewLock {
  param([string]$LockPath, [int]$TimeoutSec = 10)
  if (-not $LockPath) { throw "锁路径为空" }
  $parent = Split-Path -Parent $LockPath
  if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  $ownerInfo = ""
  while ($true) {
    $got = New-Item -ItemType Directory -Path $LockPath -ErrorAction SilentlyContinue
    if ($got) {
      $owner = @{ pid = $PID; createdAt = (Get-Date).ToString("o") } | ConvertTo-Json -Compress
      [System.IO.File]::WriteAllText((Join-Path $LockPath "owner.json"), $owner, (New-Object System.Text.UTF8Encoding $false))
      return $true
    }
    # 只回收「持有者进程已不存在」的僵锁；活进程的锁一律不抢
    try {
      $ownerPath = Join-Path $LockPath "owner.json"
      if (Test-Path $ownerPath) {
        $owner = Get-Content $ownerPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $ownerPid = 0
        [void][int]::TryParse([string]$owner.pid, [ref]$ownerPid)
        $ownerInfo = "pid=$($owner.pid) since=$($owner.createdAt)"
        if ($ownerPid -gt 0) {
          $alive = $false
          try { $null = Get-Process -Id $ownerPid -ErrorAction Stop; $alive = $true }
          catch {
            if ($_.Exception.Message -match 'Access is denied|拒绝访问') { $alive = $true } else { $alive = $false }
          }
          if (-not $alive) { Remove-Item $LockPath -Recurse -Force -ErrorAction SilentlyContinue }
        }
      } elseif ((Get-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue) -and
                (((Get-Date) - (Get-Item -LiteralPath $LockPath -Force).LastWriteTime).TotalSeconds -gt 60)) {
        # 锁目录存在但 owner.json 缺失（崩溃在写入前），超过 60s 视为僵锁
        Remove-Item $LockPath -Recurse -Force -ErrorAction SilentlyContinue
      }
    } catch { }
    if ((Get-Date) -ge $deadline) {
      $msg = "获取预览锁超时: $LockPath"
      if ($ownerInfo) { $msg += "（持有者 $ownerInfo；确认其已卡死可手动删除该目录）" }
      throw $msg
    }
    Start-Sleep -Milliseconds 200
  }
}

function Remove-PreviewLock {
  param([string]$LockPath)
  if ($LockPath -and (Test-Path $LockPath)) { Remove-Item $LockPath -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-PreviewLockPath {
  param($Plat, [string]$NginxDir = "")
  $base = if ($NginxDir) {
    if ($Plat.IsWindows) { Join-Path $NginxDir "logs" } else { Join-Path ($NginxDir -replace '\\', '/').TrimEnd('/') "var/log" }
  } elseif ($Plat.IsWindows) {
    Join-Path $Plat.NginxDir "logs"
  } else {
    Join-Path ($Plat.Prefix.TrimEnd('/')) "var/log"
  }
  return Join-Path $base "preview.lock"
}

function Normalize-PreviewPath {
  param([string]$Path)
  if (-not $Path) { return "" }
  try { $full = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path } catch { $full = $Path }
  return ($full -replace '\\', '/').TrimEnd('/')
}

function Write-PreviewIdentity {
  param([string]$WebRoot, [string]$NginxDir, [string]$ConfPath, [int]$Port)
  if (-not $WebRoot) { return "" }
  if (-not (Test-Path $WebRoot)) { New-Item -ItemType Directory -Path $WebRoot -Force | Out-Null }
  $identPath = Join-Path $WebRoot "preview-identity.json"
  $prev = $null
  if (Test-Path $identPath) {
    try { $prev = Get-Content $identPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
  }
  $instanceId = if ($prev -and $prev.instanceId) { $prev.instanceId } else { [guid]::NewGuid().ToString("N") }
  $createdAt = if ($prev -and $prev.createdAt) { $prev.createdAt } else { (Get-Date).ToString("o") }
  $obj = [ordered]@{
    skill      = "local-html-preview"
    webRoot    = Normalize-PreviewPath $WebRoot
    nginxDir   = Normalize-PreviewPath $NginxDir
    conf       = Normalize-PreviewPath $ConfPath
    port       = $Port
    instanceId = $instanceId
    createdAt  = $createdAt
  }
  [System.IO.File]::WriteAllText($identPath, ($obj | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding $false))
  return $identPath
}

function Test-PreviewIdentity {
  param([int]$Port, [string]$ExpectedWebRoot, [string]$ExpectedNginxDir = "")
  if ($Port -le 0 -or -not $ExpectedWebRoot) { return $false }
  try {
    $wc = New-Object System.Net.WebClient
    $wc.Proxy = $null
    $wc.CachePolicy = New-Object System.Net.Cache.RequestCachePolicy([System.Net.Cache.RequestCacheLevel]::NoCacheNoStore)
    $raw = $wc.DownloadString("http://127.0.0.1:$Port/preview-identity.json?t=$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())")
    $id = $raw | ConvertFrom-Json
    if ($id.skill -ne "local-html-preview") { return $false }
    if ($id.port -and [int]$id.port -ne $Port) { return $false }
    if ([string]::Compare((Normalize-PreviewPath $id.webRoot), (Normalize-PreviewPath $ExpectedWebRoot), $true) -ne 0) { return $false }
    if ($ExpectedNginxDir -and $id.nginxDir) {
      if ([string]::Compare((Normalize-PreviewPath $id.nginxDir), (Normalize-PreviewPath $ExpectedNginxDir), $true) -ne 0) { return $false }
    }
    return $true
  } catch { return $false }
}

function Get-PortalFingerprint {
  # 门户指纹：模板 + 配置 + 条目清单（name|内容哈希|meta哈希）的 SHA256 前 16 位
  param([string]$TemplatePath, [string]$ConfigPath, [string[]]$ItemFingerprints)
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $parts = @()
    if ($TemplatePath -and (Test-Path -LiteralPath $TemplatePath)) { $parts += [System.IO.File]::ReadAllText($TemplatePath) }
    if ($ConfigPath -and (Test-Path -LiteralPath $ConfigPath)) { $parts += [System.IO.File]::ReadAllText($ConfigPath) }
    $parts += ((@($ItemFingerprints) | Sort-Object) -join "`n")
    $bytes = [System.Text.Encoding]::UTF8.GetBytes(($parts -join "`n"))
    $h = $sha.ComputeHash($bytes)
    return ([BitConverter]::ToString($h) -replace '-', '').ToLowerInvariant().Substring(0, 16)
  } finally {
    $sha.Dispose()
  }
}
