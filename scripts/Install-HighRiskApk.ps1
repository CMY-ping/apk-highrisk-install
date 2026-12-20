param(
    [Parameter(Mandatory = $true)]
    [string]$ApkPath,                      # PC 路径，或手机上的路径（以 / 开头，如 /sdcard/Download/QQ/x.apk）

    [string]$Serial = "",                 # 多设备时指定序列号
    [string]$ToolsDir = "$env:LOCALAPPDATA\ChatboxApkTools",
    [switch]$SkipResign,                  # 不重签名，直接用原 APK 安装
    [switch]$KeepAirplane,                # 安装后不恢复飞行模式
    [switch]$Uninstall                    # 已安装版本签名不一致时，先卸载旧版再装（会丢失应用数据）
)

$ErrorActionPreference = 'Continue'   # 不能用 Stop：adb/uiautomator 的 stderr 警告会被当成终止错误
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Write-Step([string]$msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Write-Info([string]$msg) { Write-Host "    $msg" }
function Fail([string]$msg) { Write-Host "`n[失败] $msg" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- tools
$script:adbExe = Join-Path $ToolsDir "platform-tools\adb.exe"
$script:signerJar = Join-Path $ToolsDir "uber-apk-signer.jar"
$script:keystore = Join-Path $ToolsDir "debug.keystore"   # 固定使用的调试密钥（从 uber-apk-signer 内置密钥提取）
$script:ksAlias = "androiddebugkey"
$script:ksPass = "android"

function Find-Java {
    if (Test-Path (Join-Path $ToolsDir "jre")) {
        $j = Get-ChildItem (Join-Path $ToolsDir "jre") -Recurse -Filter "java.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($j) { return $j.FullName }
    }
    return $null
}

function Ensure-Tools {
    New-Item -ItemType Directory -Path $ToolsDir -Force | Out-Null

    if (-not (Test-Path $script:adbExe)) {
        Write-Step "下载 adb (platform-tools)"
        $zip = Join-Path $ToolsDir "platform-tools.zip"
        & curl.exe -s -L -o $zip "https://dl.google.com/android/repository/platform-tools-latest-windows.zip"
        if (-not (Test-Path $zip) -or (Get-Item $zip).Length -lt 1000000) { Fail "platform-tools 下载失败" }
        Expand-Archive -Path $zip -DestinationPath $ToolsDir -Force
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
    }

    if (-not (Find-Java)) {
        Write-Step "下载便携版 Java (JRE 17)"
        $zip = Join-Path $ToolsDir "jre.zip"
        & curl.exe -s -L -o $zip "https://api.adoptium.net/v3/binary/latest/17/ga/windows/x64/jre/hotspot/normal/eclipse"
        if (-not (Test-Path $zip) -or (Get-Item $zip).Length -lt 10000000) { Fail "JRE 下载失败" }
        Expand-Archive -Path $zip -DestinationPath (Join-Path $ToolsDir "jre") -Force
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
    }

    if (-not (Test-Path $script:signerJar)) {
        Write-Step "下载签名工具 (uber-apk-signer)"
        & curl.exe -s -L -o $script:signerJar "https://github.com/patrickfav/uber-apk-signer/releases/download/v1.3.0/uber-apk-signer-1.3.0.jar"
        if (-not (Test-Path $script:signerJar) -or (Get-Item $script:signerJar).Length -lt 1000000) { Fail "uber-apk-signer 下载失败" }
    }

    # 固定签名密钥：从 uber-apk-signer 内置 debug.keystore 提取到工具目录，
    # 之后每次签名都用它 —— 同一把密钥 = 后续更新可以覆盖安装（数据保留）。
    if (-not (Test-Path $script:keystore)) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [System.IO.Compression.ZipFile]::OpenRead($script:signerJar)
        try {
            $e = $z.GetEntry('debug.keystore')
            if ($e) { [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $script:keystore, $true) }
        } finally { $z.Dispose() }
        if (-not (Test-Path $script:keystore)) { Fail "无法从 uber-apk-signer 提取 debug.keystore" }
    }
}

# ---------------------------------------------------------------- adb helpers
function Invoke-Adb {
    param([string[]]$AdbArgs)
    $all = @()
    if ($Serial) { $all += @('-s', $Serial) }
    $all += $AdbArgs
    $out = & $script:adbExe @all 2>&1 | ForEach-Object { "$_" }
    return ($out -join "`n").Trim()
}

function Get-TopActivity { return Invoke-Adb @('shell', 'dumpsys', 'activity', 'activities 2>/dev/null | grep topResumedActivity | head -1') }

# 在手机当前界面里找「继续安装」类按钮并点击，返回是否点了
function Invoke-AcceptDialog {
    $dump = Invoke-Adb @('shell', 'uiautomator', 'dump', '/sdcard/_chatbox_ui.xml')
    if ($dump -notmatch 'dumped to') { return $false }
    $local = Join-Path $env:TEMP "_chatbox_ui_$PID.xml"
    Invoke-Adb @('pull', '/sdcard/_chatbox_ui.xml', $local) | Out-Null
    if (-not (Test-Path $local)) { return $false }
    $xml = [System.IO.File]::ReadAllText($local, [System.Text.Encoding]::UTF8)
    Remove-Item $local -Force -ErrorAction SilentlyContinue

    $acceptTexts = @('继续安装', '仍要安装', '仍然安装', '继续', '忽略风险安装', '确定安装', '安装')
    foreach ($tag in [regex]::Matches($xml, '<node[^>]*>')) {
        $t = $tag.Value
        $tm = [regex]::Match($t, 'text="([^"]*)"')
        if (-not $tm.Success) { continue }
        $text = $tm.Groups[1].Value
        if ($acceptTexts -notcontains $text) { continue }
        $bm = [regex]::Match($t, 'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"')
        if (-not $bm.Success) { continue }
        $x = [int](([int]$bm.Groups[1].Value + [int]$bm.Groups[3].Value) / 2)
        $y = [int](([int]$bm.Groups[2].Value + [int]$bm.Groups[4].Value) / 2)
        Invoke-Adb @('shell', 'input', 'tap', "$x", "$y") | Out-Null
        Write-Info "已点击「$text」($x,$y)"
        return $true
    }
    return $false
}

# 执行一次 adb install（后台运行 + 轮询点击确认框），返回 adb 输出文本
function Invoke-InstallFlow {
    param([string]$apkFile)
    $tmpOut = [IO.Path]::GetTempFileName()
    $tmpErr = [IO.Path]::GetTempFileName()
    $argList = @()
    if ($Serial) { $argList += @('-s', $Serial) }
    $argList += @('install', '-r', '-d', ('"' + $apkFile + '"'))
    $proc = Start-Process -FilePath $script:adbExe -ArgumentList $argList -PassThru -WindowStyle Hidden -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr

    $deadline = (Get-Date).AddSeconds(150)
    $script:taps = 0
    while ((Get-Date) -lt $deadline) {
        if ($proc.HasExited) { break }
        if (Invoke-AcceptDialog) { $script:taps++; Start-Sleep -Seconds 2; continue }
        Start-Sleep -Milliseconds 1200
    }
    if (-not $proc.HasExited) { $proc.WaitForExit(15000) | Out-Null }
    if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }

    $out = ""
    if (Test-Path $tmpOut) { $out += (Get-Content $tmpOut -Raw -Encoding UTF8) }
    if (Test-Path $tmpErr) { $out += "`n" + (Get-Content $tmpErr -Raw -Encoding UTF8) }
    Remove-Item $tmpOut, $tmpErr -Force -ErrorAction SilentlyContinue
    Invoke-Adb @('shell', 'rm', '-f', '/sdcard/_chatbox_ui.xml') | Out-Null
    return $out
}

# ---------------------------------------------------------------- main
Ensure-Tools

Write-Step "检查手机连接"
$devs = Invoke-Adb @('devices')
Write-Info $devs
if ($devs -notmatch '(?m)^\S+\s+device\b') {
    if ($devs -match 'unauthorized') { Fail "手机未授权 USB 调试：请在手机上点「允许 USB 调试」后重试" }
    Fail "没有检测到已连接的手机（请检查数据线和 USB 调试）"
}

# 1. 拿到本地 APK
$localApk = $ApkPath
if ($ApkPath -match '^/') {
    Write-Step "从手机拉取 APK: $ApkPath"
    $localApk = Join-Path $env:TEMP ([IO.Path]::GetFileName($ApkPath))
    Invoke-Adb @('pull', $ApkPath, $localApk) | Out-Null
}
if (-not (Test-Path $localApk)) { Fail "找不到 APK 文件: $localApk" }
$localApk = (Resolve-Path $localApk).Path
Write-Info ("APK: {0} ({1:N1} MB)" -f $localApk, ((Get-Item $localApk).Length / 1MB))

# 2. 重签名（固定调试密钥：新装可绕过缓存判定，后续更新同签名可覆盖安装）
$installApk = $localApk
if (-not $SkipResign) {
    Write-Step "用固定调试密钥重签名 APK（同一把密钥，后续更新可覆盖安装）"
    $outDir = Join-Path $env:TEMP ("apk_resign_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $java = Find-Java
    $log = & $java -jar $script:signerJar -a $localApk -o $outDir --allowResign --ks $script:keystore --ksAlias $script:ksAlias --ksPass $script:ksPass --ksKeyPass $script:ksPass 2>&1 | Out-String
    $signed = Get-ChildItem $outDir -Filter "*.apk" -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'signed\.apk$' } | Select-Object -First 1
    if (-not $signed) { Write-Host $log; Fail "重签名失败" }
    $installApk = $signed.FullName
    Write-Info ("已签名: {0}" -f $signed.Name)
    $cert = [regex]::Match($log, 'SHA256:\s*([0-9a-fA-F]{64})')
    if ($cert.Success) { Write-Info ("签名证书 SHA256: {0}" -f $cert.Groups[1].Value) }
}

# 3. 飞行模式
Write-Step "开启飞行模式（让系统联网检测失败，走『继续安装』分支）"
$prevAirplane = Invoke-Adb @('shell', 'settings', 'get', 'global', 'airplane_mode_on')
if ($prevAirplane -ne '1') {
    Invoke-Adb @('shell', 'cmd', 'connectivity', 'airplane-mode', 'enable') | Out-Null
    Start-Sleep -Seconds 2
    $now = Invoke-Adb @('shell', 'settings', 'get', 'global', 'airplane_mode_on')
    if ($now -ne '1') {
        Write-Host "    无法通过 adb 打开飞行模式，请手动打开飞行模式后按回车继续..." -ForegroundColor Yellow
        Read-Host | Out-Null
    }
} else {
    Write-Info "飞行模式已经是开启状态"
}

# 4. 安装（自动点击「继续安装」）
Write-Step "安装中（自动点击手机上的『继续安装』按钮）"
$out = Invoke-InstallFlow $installApk
$mismatch = ($out -match 'signatures do not match|INSTALL_FAILED_UPDATE_INCOMPATIBLE')

# 4b. 签名不一致（已安装的是官方原签名版本）：按需卸载后重装
if ($mismatch -and $Uninstall) {
    $pkg = [regex]::Match($out, '([A-Za-z][A-Za-z0-9_.]+)\s+signatures do not match').Groups[1].Value
    if ($pkg) {
        Write-Step "签名不一致，按 -Uninstall 卸载旧版 $pkg 后重装（应用数据将丢失）"
        $un = Invoke-Adb @('uninstall', $pkg)
        Write-Info $un
        Start-Sleep -Seconds 1
        $out = Invoke-InstallFlow $installApk
        $mismatch = ($out -match 'signatures do not match|INSTALL_FAILED_UPDATE_INCOMPATIBLE')
    }
}

# 5. 恢复飞行模式
if ($prevAirplane -ne '1' -and -not $KeepAirplane) {
    Write-Step "恢复网络（关闭飞行模式）"
    Invoke-Adb @('shell', 'cmd', 'connectivity', 'airplane-mode', 'disable') | Out-Null
}

Write-Host "`n--- adb install 输出 ---" -ForegroundColor DarkGray
Write-Host ($out.Trim())
if ($out -match 'Success') {
    Write-Host "`n[成功] 安装完成（自动点击按钮 $script:taps 次）" -ForegroundColor Green
    exit 0
}
if ($mismatch) {
    Write-Host "`n[失败] 已安装的是不同签名的版本（通常是官方原签名版），无法覆盖安装。" -ForegroundColor Red
    Write-Host "  方案1：加 -Uninstall 重新运行（会卸载旧版，丢失应用数据）"
    Write-Host "  方案2：在手机上手动卸载旧版后重新运行本脚本"
    exit 1
}
Write-Host "`n[失败] 安装未成功，请查看上面的输出或手机当前界面" -ForegroundColor Red
Write-Host ("当前界面: " + (Get-TopActivity))
exit 1
