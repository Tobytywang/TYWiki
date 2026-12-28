# setup.ps1 - 初始化本机 nginx 预览服务器（Windows，Web 根为本机私有目录，与 TYWiki 仓库隔离）
# 用法见 -Help / -h
param(
  [string]$Config = "",
  [string]$LocalRoot = "",
  [string]$NginxDir = "",
  [int]$Port = 0,
  [switch]$InstallStartup = $false,
  [switch]$ApplyConfig = $false,
  [switch]$SkipLock = $false,
  [switch]$Help = $false
)

. (Join-Path $PSScriptRoot "common.ps1")

function Show-Help {
  Write-Host @"
用法: .\setup.ps1 [-Config <配置>] [-LocalRoot <本机Web根>] [-NginxDir <nginx目录>] [-Port <端口>] [-InstallStartup] [-ApplyConfig] [-SkipLock] [-h|-Help]

在 Windows 上初始化本机私有 HTML 预览服务：依次探测端口 80 -> 8080 -> 8086（占用或
无权限自动降级），生成独立 preview.nginx.conf 并把 root 指向本机 Web 根目录（默认
<nginx目录>/html），与 TYWiki 仓库完全隔离，不需要管理员权限。
若未找到 nginx，只提示自行安装并提供路径，不会自动安装软件。

参数:
  -Config          可选。配置文件路径，默认同目录 config.json。
  -LocalRoot       可选。本机 Web 根目录；默认环境变量 NGINX_LOCAL_ROOT > config.json 的 windows.localWebRoot。
  -NginxDir        可选。覆盖配置中的 nginx 安装目录（也可用环境变量 NGINX_DIR）。
  -Port            可选。覆盖端口（也可用环境变量 PREVIEW_PORT）。
  -InstallStartup  可选。把生成的自启 VBS 安装到登录启动文件夹。
  -ApplyConfig     可选。把 server 片段 include 进 conf/nginx.conf（先备份原文件）。
  -SkipLock        内部用：由 publish-local.ps1 已持 preview.lock 时传入；独立运行勿加。
  -h|-Help         显示本帮助。

默认用独立配置启动，不改动主 conf/nginx.conf 与启动文件夹；
仅在显式带 -InstallStartup / -ApplyConfig 时写入。

示例:
  .\setup.ps1
  .\setup.ps1 -Repo "D:\Repositories\TYWiki" -Port 8080
"@
}

if ($Help -or $PSBoundParameters.ContainsKey('Help')) { Show-Help; exit 0 }

$cfgPath = if ($Config) { $Config } else { Join-Path $PSScriptRoot "config.json" }
$cfg = Get-PreviewConfig -Config $cfgPath
$plat = Get-PreviewPlatform $cfg.Data
$NGINX_DIR = if ($NginxDir) { $NginxDir } elseif ($env:NGINX_DIR) { $env:NGINX_DIR } else { $plat.NginxDir }
$HTML_ROOT = Resolve-LocalWebRoot -Cfg $cfg.Data -LocalRootArg $LocalRoot -IsWin $true
if (-not $HTML_ROOT) {
  Write-Host "错误: 未确定本机 Web 根目录。请用 -LocalRoot、环境变量 NGINX_LOCAL_ROOT 或 config.json 的 windows.localWebRoot 指定。" -ForegroundColor Red
  exit 1
}
if (-not (Test-Path $HTML_ROOT)) {
  New-Item -ItemType Directory -Path $HTML_ROOT -Force | Out-Null
  Write-Host "已创建 Web 根目录: $HTML_ROOT"
}
$forcedPort = if ($Port -gt 0) { $Port } elseif ($env:PREVIEW_PORT) { [int]$env:PREVIEW_PORT } else { 0 }
$PORT = Select-PreviewPort -Candidates $plat.Candidates -Forced $forcedPort
$STARTUP_VBS = $plat.StartupVbs
$cfgWin = if ($cfg.Data -and $cfg.Data.windows) { $cfg.Data.windows } else { $null }
$STARTUP_FOLDER = if ($cfgWin -and $cfgWin.startupFolder) { [Environment]::ExpandEnvironmentVariables($cfgWin.startupFolder) } else { [Environment]::GetFolderPath('Startup') }
$NGINX_EXE = if ($NGINX_DIR) { Join-Path $NGINX_DIR "nginx.exe" } else { "" }
$NGINX_PREFIX = if ($NGINX_DIR) { ($NGINX_DIR -replace '\\', '/') + "/" } else { "" }
$NGINX_CONF = if ($NGINX_DIR) { Join-Path $NGINX_DIR "conf\nginx.conf" } else { "" }
$PREVIEW_CONF = $plat.PreviewConf
$LOG_PATH = if ($NGINX_DIR) { Join-Path $NGINX_DIR "logs\startup_1.log" } else { "" }
$VBS_PATH = if ($NGINX_DIR) { Join-Path $NGINX_DIR $STARTUP_VBS } else { "" }
$BASE_URL = Get-PreviewBaseUrl $PORT
$SCRIPT_DIR = $PSScriptRoot

if (-not $NGINX_EXE -or -not (Test-Path $NGINX_EXE)) {
  Write-Host "错误: 找不到 nginx.exe: $NGINX_EXE" -ForegroundColor Red
  Write-Host "请自行安装 nginx 后用 -NginxDir、环境变量 NGINX_DIR 或 config.json 的 windows.nginxDir 提供路径；本脚本不会自动安装软件。" -ForegroundColor Yellow
  exit 1
}

$listeners = Get-NetTCPConnection -LocalPort $PORT -State Listen -ErrorAction SilentlyContinue
if ($listeners) {
  Write-Host "提示: 端口 $PORT 已被监听，若非本预览服务，请用 -Port 换端口。" -ForegroundColor Yellow
}

$LOCK_PATH = Get-PreviewLockPath -Plat $plat -NginxDir $NGINX_DIR
if (Test-PreviewHttp $PORT) {
  if (-not (Test-PreviewIdentity -Port $PORT -ExpectedWebRoot $HTML_ROOT -ExpectedNginxDir $NGINX_DIR)) {
    throw "端口 $PORT 已有非本 skill 的 HTTP 服务，已停止以免覆盖其配置；请换端口或关闭占用进程。"
  }
  Write-Host "端口 $PORT 已存在同源预览服务，跳过重写配置。" -ForegroundColor Green
  Write-PreviewIdentity -WebRoot $HTML_ROOT -NginxDir $NGINX_DIR -ConfPath $PREVIEW_CONF -Port $PORT | Out-Null
  exit 0
}
if (-not $SkipLock) { New-PreviewLock $LOCK_PATH | Out-Null }
try {
# 拿锁后复查，防止等待期间其他 agent 已启动服务
if (Test-PreviewHttp $PORT) {
  if (-not (Test-PreviewIdentity -Port $PORT -ExpectedWebRoot $HTML_ROOT -ExpectedNginxDir $NGINX_DIR)) {
    throw "端口 $PORT 已有非本 skill 的 HTTP 服务，已停止以免覆盖其配置。"
  }
  Write-Host "端口 $PORT 已存在同源预览服务，跳过重写配置。" -ForegroundColor Green
  Write-PreviewIdentity -WebRoot $HTML_ROOT -NginxDir $NGINX_DIR -ConfPath $PREVIEW_CONF -Port $PORT | Out-Null
  exit 0
}

# 生成独立 server 片段，root 指向本机 Web 根（不改动主 nginx.conf）
$rootUnix = ($HTML_ROOT -replace '\\', '/')
# 可选站点扩展：conf/preview.extra.conf 存在时 include 进 server 块（机器特有路由，不写死进本模板）
$extraConf = Join-Path $NGINX_DIR "conf\preview.extra.conf"
$extraLine = if (Test-Path $extraConf) { "    include $(($extraConf -replace '\\', '/'));`n" } else { "" }
$confText = @"
server {
    listen $PORT;
    server_name localhost;
    root $rootUnix;
    index index.html;
$extraLine    location ~ /\. { deny all; return 404; }
}
"@
[System.IO.File]::WriteAllText($PREVIEW_CONF, $confText, (New-Object System.Text.UTF8Encoding $false))
Write-Host "已生成 server 片段: $PREVIEW_CONF (root: $HTML_ROOT)"

# 独立完整配置：用 -c 启动，避免改动主 nginx.conf（免管理员权限）
$PREVIEW_FULL = Join-Path $NGINX_DIR "conf\preview.nginx.conf"
$mimeLine = if (Test-Path (Join-Path $NGINX_DIR "conf\mime.types")) { "    include $($NGINX_PREFIX)conf/mime.types;`r`n" } else { "" }
$previewUnix = $PREVIEW_CONF -replace '\\', '/'
$fullText = @"
worker_processes 1;
error_log $($NGINX_PREFIX)logs/preview.error.log;
pid $($NGINX_PREFIX)logs/preview.pid;
events { worker_connections 128; }
http {
$mimeLine    default_type application/octet-stream;
    access_log $($NGINX_PREFIX)logs/preview.access.log;
    include $previewUnix;
}
"@
[System.IO.File]::WriteAllText($PREVIEW_FULL, $fullText, (New-Object System.Text.UTF8Encoding $false))
Write-Host "已生成独立配置: $PREVIEW_FULL"

if ($ApplyConfig) {
  if (-not (Test-Path $NGINX_CONF)) {
    Write-Host "错误: 找不到 $NGINX_CONF，无法写入 include。" -ForegroundColor Red
    exit 1
  }
  $backup = "$NGINX_CONF.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
  Copy-Item $NGINX_CONF $backup -Force
  $raw = Get-Content $NGINX_CONF -Raw -Encoding UTF8
  if ($raw -notmatch 'include\s+preview\.local\.conf') {
    Add-Content -Path $NGINX_CONF -Value "`r`ninclude preview.local.conf;`r`n" -Encoding UTF8
    Write-Host "已备份原配置到 $backup，并追加 include preview.local.conf;"
  } else {
    Write-Host "conf/nginx.conf 已包含 include preview.local.conf，跳过追加。"
  }
} else {
  Write-Host "未改 conf/nginx.conf。确认片段后可在 http 块内加一行: include preview.local.conf;"
}

# 从模板生成带绝对路径的隐藏自启 VBS（VBS 必须写 UTF-8 无 BOM）
$tplVbs = Join-Path $SCRIPT_DIR "start-nginx.template.vbs"
if (Test-Path $tplVbs) {
  $vbs = Get-Content $tplVbs -Raw -Encoding UTF8
  $vbs = $vbs.Replace('{{NGINX_EXE}}', $NGINX_EXE).Replace('{{NGINX_PREFIX}}', $NGINX_PREFIX).Replace('{{NGINX_DIR}}', $NGINX_DIR).Replace('{{LOG_PATH}}', $LOG_PATH)
  [System.IO.File]::WriteAllText($VBS_PATH, $vbs, (New-Object System.Text.UTF8Encoding $false))
  Write-Host "已生成启动脚本: $VBS_PATH"
  if ($InstallStartup) {
    if (-not (Test-Path $STARTUP_FOLDER)) { New-Item -ItemType Directory -Path $STARTUP_FOLDER -Force | Out-Null }
    Copy-Item $VBS_PATH (Join-Path $STARTUP_FOLDER $STARTUP_VBS) -Force
    Write-Host "已安装登录自启: $(Join-Path $STARTUP_FOLDER $STARTUP_VBS)"
  } else {
    Write-Host "未安装登录自启。确认后加 -InstallStartup 复制到: $STARTUP_FOLDER"
  }
} else {
  Write-Host "警告: 模板缺失 $tplVbs，跳过 VBS 生成。" -ForegroundColor Yellow
}

if ($ApplyConfig) {
  & $NGINX_EXE -t -p "$NGINX_PREFIX" -c "conf/preview.nginx.conf" 2>&1 | Write-Host
}

$ok = $false
try {
  $wc = New-Object System.Net.WebClient
  $wc.DownloadString("http://127.0.0.1:$PORT/") | Out-Null
  $ok = $true
} catch { $ok = $false }
if (-not $ok) {
  Start-Process -FilePath $NGINX_EXE -ArgumentList @("-p", $NGINX_PREFIX, "-c", "conf/preview.nginx.conf") -WindowStyle Hidden
  Start-Sleep -Seconds 2
}
Write-PreviewIdentity -WebRoot $HTML_ROOT -NginxDir $NGINX_DIR -ConfPath $PREVIEW_CONF -Port $PORT | Out-Null

$build = Join-Path $SCRIPT_DIR "build_index.ps1"
if (Test-Path $build) { & $build -Scope local -LocalRoot $HTML_ROOT -Config $cfgPath -Port $PORT | Out-Null }
} finally {
  if (-not $SkipLock) { Remove-PreviewLock $LOCK_PATH }
}

try {
  $wc = New-Object System.Net.WebClient
  $wc.DownloadString("http://127.0.0.1:$PORT/") | Out-Null
  Write-Host "初始化完成！主页: $BASE_URL/" -ForegroundColor Green
} catch {
  Write-Host "警告: 主页暂不可访问 ($BASE_URL/)，请检查 nginx 配置与日志。" -ForegroundColor Yellow
}
