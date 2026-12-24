# =================================================================
# BỘ CÀI ĐẶT PHICOMM R1 - Windows (PowerShell)
# APK cố định: app-release.apk tại https://vdt34.github.io/r1-ai-v2/
# Cơ chế: Local -> Cache -> GitHub (không dò version.json)
# =================================================================

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$USER_IP        = ""
$ASSUME_YES     = ""
$R1_DRYRUN      = if ($env:R1_DRYRUN) { $env:R1_DRYRUN } else { "0" }
$RUN_WIFI_CLI   = ""
$RUN_SCAN_CLI   = ""
$RUN_AIONLY_CLI = ""
$RUN_CLEAN_CLI  = ""

if ($env:R1_BAT_DIR -and (Test-Path $env:R1_BAT_DIR)) {
    $SCRIPT_DIR = (Resolve-Path $env:R1_BAT_DIR).Path
} else {
    $SCRIPT_DIR = Split-Path -Parent $MyInvocation.MyCommand.Definition
    if (-not $SCRIPT_DIR) { $SCRIPT_DIR = "." }
}

$CACHE_DIR   = Join-Path $env:TEMP "r1_cache"
$BASE_URL    = if ($env:NABU_R1_BASE) { $env:NABU_R1_BASE } else { "https://vdt34.github.io/r1-ai-v2" }
$APK_NAME    = "app-release.apk"
$PKG_NAME    = "com.vdt.r1ai"
$REMOTE_APK  = "/data/local/tmp/r1-ai-v2.apk"
$REMOTE_LOG  = "/data/local/tmp/install.log"
$OTA_STAGES  = @("3119","3166","3174","3318","3331","3415")
$R1_PROGRESS_ACTIVE = $false
$TOTAL_FOUND = 0
$SERIAL      = ""
$TARGET_IP   = ""
$scan_tmp    = ""

# ---------------- CLI parsing ----------------
$argsList = @($args)
$i = 0
while ($i -lt $argsList.Count) {
    $a = $argsList[$i]
    switch -Regex ($a) {
        '^192\.168\.43\.1(:.*)?$'              { $USER_IP = "192.168.43.1" }
        '^(-Ip|--ip|-ip)$'                     { $i++; if ($i -lt $argsList.Count) { $USER_IP = $argsList[$i] } }
        '^\d{1,3}(\.\d{1,3}){3}(:\d+)?$'       { $USER_IP = $a }
        '^(-Yes|-y|--yes|-yes)$'               { $ASSUME_YES = "1" }
        '^(-DryRun|--dry-run|-dryrun)$'        { $R1_DRYRUN = "1" }
        '^(-Wifi|--wifi|-wifi)$'               { $RUN_WIFI_CLI = "1" }
        '^(-Scan|--scan|-scan)$'               { $RUN_SCAN_CLI = "1" }
        '^(-Clean|--clean|-clean)$'            { $RUN_CLEAN_CLI = "1" }
        '^(-Update|--update|-update|-AiOnly|--ai-only|-aionly|-ai)$' { $RUN_AIONLY_CLI = "1" }
        '^(-LocalDir|--local-dir)$'            { $i++; if ($i -lt $argsList.Count) { $SCRIPT_DIR = $argsList[$i] } }
        '^(-ApkBase|--apk-base)$'              { $i++; if ($i -lt $argsList.Count) { $BASE_URL = $argsList[$i] } }
    }
    $i++
}

# ---------------- UI colors ----------------
function Write-UiLine {
    param([string]$Tag, [string]$Color, [string]$Msg)
    Complete-R1Progress
    Write-Host ("{0}: {1}" -f $Tag, $Msg) -ForegroundColor $Color
}
function Ui-Guide { param([string]$m) Write-UiLine "HD"   "Cyan"    $m }
function Ui-Ok    { param([string]$m) Write-UiLine "OK"   "Green"   $m }
function Ui-Warn  { param([string]$m) Write-UiLine "WARN" "Yellow"  $m }
function Ui-Err   { param([string]$m) Write-UiLine "ERR"  "Red"     $m }

function Set-R1Progress {
    param([int]$Percent, [string]$Status)
    if ($Percent -lt 0)   { $Percent = 0 }
    if ($Percent -gt 100) { $Percent = 100 }
    $filled = [int]($Percent / 5)
    $empty  = 20 - $filled
    $bar = ("#" * $filled) + ("." * $empty)
    if ([Console]::IsOutputRedirected) {
        Write-Host ("~ {0} {1,3}%" -f $Status, $Percent)
    } else {
        $line = "~ {0} [{1}] {2,3}%" -f $Status, $bar, $Percent
        Write-Host -NoNewline ("`r" + $line.PadRight(90))
    }
    $script:R1_PROGRESS_ACTIVE = $true
}
function Complete-R1Progress {
    if ($script:R1_PROGRESS_ACTIVE) {
        if (-not [Console]::IsOutputRedirected) {
            Write-Host ("`r" + (" " * 90) + "`r") -NoNewline
        }
        $script:R1_PROGRESS_ACTIVE = $false
    }
}
function Clear-RunScreen {
    Complete-R1Progress
    if (-not [Console]::IsOutputRedirected) { Clear-Host }
}

function Read-R1Input {
    param([string]$Prompt, [string]$Default = "")
    Complete-R1Progress
    if ($ASSUME_YES -eq "1" -or $R1_DRYRUN -eq "1") { return $Default }
    Write-Host -NoNewline $Prompt
    $val = Read-Host
    if ($null -eq $val) { $val = "" }
    $val = $val.Trim()
    if ([string]::IsNullOrEmpty($val)) { $val = $Default }
    return $val
}

# ---------------- Tool detection ----------------
function Find-Python {
    foreach ($c in @("python","python3","py")) {
        $p = Get-Command $c -ErrorAction SilentlyContinue
        if ($p) {
            & $p.Source -c "import socket" 2>$null
            if ($LASTEXITCODE -eq 0) { return $p.Source }
        }
    }
    return ""
}
$PY_BIN = Find-Python

function Test-R1TcpPort {
    param([string]$HostName, [int]$Port, [double]$TimeoutSec = 1.0)
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        $ok = $iar.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds($TimeoutSec))
        if (-not $ok) { $client.Close(); return $false }
        $client.EndConnect($iar)
        $client.Close()
        return $true
    } catch { return $false }
}

function Ensure-Dir { param([string]$Path) if (-not (Test-Path $Path)) { New-Item -ItemType Directory -Path $Path -Force | Out-Null } }

# ---------------- 1. Tools ----------------
function Setup-Tools {
    Ensure-Dir (Join-Path $env:USERPROFILE ".android")
    Ensure-Dir $CACHE_DIR
    if ($R1_DRYRUN -eq "1") { return }
    # adb: check PATH; nếu thiếu, cố gắng tải platform-tools
    $adbCmd = Get-Command adb -ErrorAction SilentlyContinue
    if (-not $adbCmd) {
        $adbLocal = Join-Path $SCRIPT_DIR "platform-tools\adb.exe"
        if (Test-Path $adbLocal) {
            $env:PATH = (Join-Path $SCRIPT_DIR "platform-tools") + ";" + $env:PATH
        } else {
            Ui-Warn "Không tìm thấy adb trong PATH. Tải platform-tools về $SCRIPT_DIR ..."
            Set-R1Progress 10 "Tải platform-tools (Windows)"
            $zip = Join-Path $CACHE_DIR "platform-tools.zip"
            try {
                Invoke-WebRequest -Uri "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $zip -UseBasicParsing -TimeoutSec 180
                Expand-Archive -Path $zip -DestinationPath $SCRIPT_DIR -Force
                $env:PATH = (Join-Path $SCRIPT_DIR "platform-tools") + ";" + $env:PATH
            } catch { Ui-Warn "Tải platform-tools thất bại; bạn cần tự cài adb." }
        }
    }
    Complete-R1Progress
}

function Ensure-Adb {
    if ($R1_DRYRUN -eq "1") { return $true }
    if (Get-Command adb -ErrorAction SilentlyContinue) { return $true }
    Setup-Tools
    if (Get-Command adb -ErrorAction SilentlyContinue) { return $true }
    Ui-Err "Không tìm thấy adb trên Windows."
    return $false
}

# ---------------- 2. Revive speaker via WebSocket 8080 ----------------
function Revive-Speaker {
    param([string]$Tip)
    if ([string]::IsNullOrEmpty($Tip)) { return $false }
    if ($R1_DRYRUN -eq "1") { return $true }
    if (-not $PY_BIN) { return $false }
    $pyCode = @'
import sys, socket, base64, os, time
ip = sys.argv[1]
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(1.2)
    if s.connect_ex((ip, 8080)) == 0:
        key = base64.b64encode(os.urandom(16)).decode()
        req = (f"GET / HTTP/1.1\r\nHost: {ip}:8080\r\n"
               f"Upgrade: websocket\r\nConnection: Upgrade\r\n"
               f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n")
        s.sendall(req.encode())
        resp = s.recv(1024)
        if b"101" in resp:
            payload = b'{"type":"shell","type_id":"myshell","shell":"setprop service.adb.tcp.port 5555; stop adbd; start adbd"}'
            mask = os.urandom(4)
            header = bytearray([0x81, 0x80 | len(payload)]) + mask
            masked = bytearray(payload[i] ^ mask[i % 4] for i in range(len(payload)))
            s.sendall(header + masked)
            time.sleep(0.2)
    s.close()
except Exception:
    pass
'@
    try {
        $tmpPy = Join-Path $CACHE_DIR "revive_ws.py"
        Set-Content -Path $tmpPy -Value $pyCode -Encoding UTF8
        & $PY_BIN $tmpPy $Tip 2>$null | Out-Null
    } catch {}
    return $true
}

function Safe-AdbReboot {
    param([string]$Serial)
    if ([string]::IsNullOrEmpty($Serial) -or $R1_DRYRUN -eq "1") { return }
    try {
        $p = Start-Process -FilePath "adb" -ArgumentList @("-s", $Serial, "reboot") -NoNewWindow -PassThru -RedirectStandardInput "NUL" -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
        if ($p -and -not $p.HasExited) { try { $p.Kill() } catch {} }
    } catch {}
    Start-Sleep -Seconds 1
    try { & adb disconnect $Serial 2>$null | Out-Null } catch {}
}

# ---------------- 3. WiFi config ----------------
function Send-WifiConfig {
    param([string]$TargetIp, [string]$Ssid, [string]$Pass, [string]$Secure = "WPA")
    if ($R1_DRYRUN -eq "1") { return $true }
    $payloadObj = @{ ssid = $Ssid; secure = $Secure; password = $Pass; mac = "" }
    $payload = ($payloadObj | ConvertTo-Json -Compress)
    $ports = @()
    foreach ($p in @(8081, 8989, 8089)) { if (Test-R1TcpPort $TargetIp $p 2) { $ports += $p } }
    if ($ports.Count -eq 0) { $ports = @(8081, 8989, 8089) }
    foreach ($p in $ports) {
        try {
            $r = Invoke-WebRequest -Uri "http://${TargetIp}:${p}/api/configwifi" -Method POST -ContentType "application/json" -Body $payload -TimeoutSec 6 -UseBasicParsing
            if ($r.Content -match 'success.*true') { return $true }
        } catch {}
    }
    return $true
}

function Run-WifiConfig {
    param([int]$FromApInstall = 0)
    if ($FromApInstall -ne 1) {
        Read-R1Input "Nhấn Enter khi đã kết nối WiFi 'Phicomm_R1_xxxx': " "" | Out-Null
    }
    if ($ASSUME_YES -eq "1" -or $R1_DRYRUN -eq "1") {
        $ssid = "MyWiFi"; $pass = "12345678"; $secure = "WPA"
    } else {
        $ssid = ""
        while ([string]::IsNullOrEmpty($ssid)) { $ssid = Read-R1Input "Tên WiFi nhà (SSID, 2.4GHz): " "" }
        $pass = Read-R1Input "Mật khẩu WiFi (Enter nếu không có): " ""
        $secure = if ([string]::IsNullOrEmpty($pass)) { "INSECURE" } else { "WPA" }
    }
    Clear-RunScreen
    Ui-Guide "Giữ loa bật AP 192.168.43.1 trong lúc gửi WiFi."
    Set-R1Progress 20 "Kiểm tra API 192.168.43.1"
    $apOpen = (Test-R1TcpPort "192.168.43.1" 8081 2) -or (Test-R1TcpPort "192.168.43.1" 8989 2) -or (Test-R1TcpPort "192.168.43.1" 8089 2)
    if (-not $apOpen -and $R1_DRYRUN -ne "1" -and $ASSUME_YES -ne "1") {
        $cont = Read-R1Input "Chưa thấy cổng 8081/8989, vẫn gửi? [Y/n]: " "y"
        if ($cont.ToLower() -in @("n","no")) { Ui-Warn "Đã hủy cấu hình WiFi."; return $false }
    }
    Set-R1Progress 65 "Gửi cấu hình WiFi -> $ssid"
    Send-WifiConfig "192.168.43.1" $ssid $pass $secure | Out-Null
    Set-R1Progress 100 "Hoàn tất"
    Ui-Ok "Đã gửi WiFi '$ssid' tới loa."
    if ($ASSUME_YES -eq "1" -or $R1_DRYRUN -eq "1") { return $true }

    $scanNow = Read-R1Input "Dò IP loa ngay? [y/N]: " "n"
    if ($scanNow.ToLower() -in @("y","yes")) {
        $sec = 10
        while ($sec -ge 1) {
            $pct = 50 + (10 - $sec) * 4
            Set-R1Progress $pct "Chờ loa nhận IP (${sec}s)"
            Start-Sleep -Seconds 1
            $sec--
        }
        $foundIp = ""
        if ((Ensure-Adb) -and (Test-R1TcpPort "192.168.43.1" 5555 1)) {
            & adb connect "192.168.43.1:5555" 2>$null | Out-Null
            $apDhcp = (& adb -s "192.168.43.1:5555" shell getprop dhcp.wlan0.ipaddress 2>$null) -join "" -replace '\s',''
            & adb disconnect "192.168.43.1:5555" 2>$null | Out-Null
            if ($apDhcp -match '^\d{1,3}(\.\d{1,3}){3}$' -and $apDhcp -ne "192.168.43.1") { $foundIp = $apDhcp }
        }
        Complete-R1Progress
        if ($foundIp) {
            Ui-Ok "IP mới của loa: $foundIp"
            $rb = Read-R1Input "Khởi động lại loa ($foundIp)? [Y/n]: " "y"
            if ($rb.ToLower() -notin @("n","no")) { Safe-AdbReboot "192.168.43.1:5555" }
        } else {
            Ui-Warn "Chưa lấy được IP qua AP; chuyển về WiFi nhà rồi dùng [4] quét LAN."
        }
    }
    return $true
}

# ---------------- 4. Subnet & scan ----------------
function Detect-Subnet {
    $sub = ""
    if ($PY_BIN) {
        $py = @'
import socket
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect(("8.8.8.8", 80))
    ip = s.getsockname()[0]; s.close()
    p = ip.split(".")
    if len(p) == 4 and p[0] not in ("127","0","169"):
        print(f"{p[0]}.{p[1]}.{p[2]}")
except Exception:
    pass
'@
        try {
            $tmp = Join-Path $CACHE_DIR "subnet.py"
            Set-Content -Path $tmp -Value $py -Encoding UTF8
            $sub = (& $PY_BIN $tmp 2>$null) -join ""
            $sub = $sub.Trim()
        } catch {}
    }
    if (-not $sub) {
        try {
            $ip = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.*" } | Select-Object -First 1).IPAddress
            if ($ip) { $p = $ip.Split("."); $sub = "$($p[0]).$($p[1]).$($p[2])" }
        } catch {}
    }
    if (-not $sub) { $sub = "192.168.1" }
    return $sub
}

function Scan-SpeakerIp {
    param([string]$Sub = "")
    if (-not $Sub) { $Sub = Detect-Subnet }
    $script:scan_tmp = Join-Path $env:TEMP ("r1_scan_" + $PID)
    if (Test-Path $script:scan_tmp) { Remove-Item $script:scan_tmp -Recurse -Force -ErrorAction SilentlyContinue }
    Ensure-Dir $script:scan_tmp

    Clear-RunScreen
    Ui-Guide "Cùng mạng $Sub.0/24; chờ quét IP loa."
    Set-R1Progress 35 "Quét LAN $Sub.0/24"

    $adbIpsFile = Join-Path $script:scan_tmp "adb_ips.txt"
    if ($PY_BIN) {
        $py = @'
import sys, socket
from concurrent.futures import ThreadPoolExecutor
prefix = sys.argv[1]
def probe(i):
    ip = f"{prefix}.{i}"
    for port in (5555, 8080, 8081):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(0.5)
        try:
            if s.connect_ex((ip, port)) == 0:
                return f"{ip}|{port}"
        except Exception:
            pass
        finally:
            try: s.close()
            except Exception: pass
    return None
with ThreadPoolExecutor(max_workers=64) as ex:
    for r in ex.map(probe, range(1, 255)):
        if r: print(r)
'@
        try {
            $tmpPy = Join-Path $script:scan_tmp "scan.py"
            Set-Content -Path $tmpPy -Value $py -Encoding UTF8
            $out = & $PY_BIN $tmpPy $Sub 2>$null
            if ($out) { Set-Content -Path $adbIpsFile -Value $out -Encoding UTF8 }
        } catch {}
    } else {
        # Fallback: quét song song bằng runspace đơn giản (tuần tự để tránh phức tạp)
        $results = @()
        for ($j = 1; $j -le 254; $j++) {
            $target = "$Sub.$j"
            if (Test-R1TcpPort $target 5555 0.5) { $results += "$target|5555" }
            elseif (Test-R1TcpPort $target 8080 0.5) { $results += "$target|8080" }
        }
        if ($results.Count -gt 0) { Set-Content -Path $adbIpsFile -Value $results -Encoding UTF8 }
    }

    Set-R1Progress 80 "Xác thực ADB loa"
    $script:TOTAL_FOUND = 0
    $ipsFile = Join-Path $script:scan_tmp "ips.txt"
    if ((Test-Path $adbIpsFile) -and ((Get-Item $adbIpsFile).Length -gt 0)) {
        $lines = Get-Content $adbIpsFile
        foreach ($line in $lines) {
            $parts = $line.Trim().Split("|")
            if ($parts.Count -lt 2) { continue }
            $candIp = $parts[0].Trim()
            $candPort = $parts[1].Trim()
            if (-not $candIp) { continue }
            if ($candPort -eq "8080" -and -not (Test-R1TcpPort $candIp 5555 1)) {
                Revive-Speaker $candIp | Out-Null
                Start-Sleep -Seconds 1
            }
            if (-not (Test-R1TcpPort $candIp 5555 1)) { continue }
            $script:TOTAL_FOUND++
            Add-Content -Path $ipsFile -Value $candIp -Encoding UTF8
        }
    }
    Complete-R1Progress
    if ($script:TOTAL_FOUND -gt 0) {
        $ips = Get-Content $ipsFile
        $listTxt = ""
        for ($k = 0; $k -lt $ips.Count; $k++) { $listTxt += "[$($k+1)]$($ips[$k]) " }
        Ui-Ok "Tìm thấy $($script:TOTAL_FOUND) loa: $listTxt"
    } else {
        Ui-Warn "Không thấy loa trên $Sub.0/24."
    }
}

function Select-TargetSpeaker {
    $script:TARGET_IP = ""
    Scan-SpeakerIp
    $ipsFile = Join-Path $script:scan_tmp "ips.txt"
    if ($script:TOTAL_FOUND -gt 0) {
        $pick = Read-R1Input "Chọn số thứ tự loa (1-$($script:TOTAL_FOUND)) hoặc IP [1]: " "1"
        $ips = Get-Content $ipsFile
        if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $script:TOTAL_FOUND) {
            $script:TARGET_IP = $ips[[int]$pick - 1].Trim()
        } elseif ($pick -match '^\d{1,3}(\.\d{1,3}){3}$') {
            $script:TARGET_IP = $pick
        } else {
            $script:TARGET_IP = $ips[0].Trim()
        }
    } else {
        $script:TARGET_IP = Read-R1Input "Không tìm thấy loa tự động. Nhập IP thủ công (Enter để quay lại): " ""
    }
    if (Test-Path $script:scan_tmp) { Remove-Item $script:scan_tmp -Recurse -Force -ErrorAction SilentlyContinue }
    $script:TARGET_IP = $script:TARGET_IP.Trim()
}

# ---------------- 5. APK (Local -> Cache -> GitHub) ----------------
function Find-LocalApk {
    $cwd = (Get-Location).Path
    $cands = @()
    if ($env:R1_BAT_DIR) { $cands += (Join-Path $env:R1_BAT_DIR $APK_NAME) }
    $cands += (Join-Path $SCRIPT_DIR $APK_NAME)
    $cands += (Join-Path $cwd $APK_NAME)
    foreach ($c in $cands) {
        if ($c -and (Test-Path $c) -and ((Get-Item $c).Length -gt 0)) { return $c }
    }
    return $null
}

function Ensure-Apk {
    param([int]$ForceFresh = 0)
    Ensure-Dir $CACHE_DIR
    $cacheFile = Join-Path $CACHE_DIR $APK_NAME

    $localApk = Find-LocalApk
    if ($localApk) {
        if ($localApk -ne $cacheFile) { Copy-Item $localApk $cacheFile -Force }
        Ui-Ok "Dùng APK local: $localApk"
        return $true
    }
    if ($ForceFresh -ne 1 -and (Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -ge 1000000)) {
        Ui-Ok "Dùng APK cache: $cacheFile"
        return $true
    }
    if ($R1_DRYRUN -eq "1") { return $true }

    $url = "$($BASE_URL.TrimEnd('/'))/$APK_NAME"
    $ts = [int][double]::Parse((Get-Date -UFormat %s))
    Ui-Guide "Không có local, tải $APK_NAME từ $url"
    try {
        Invoke-WebRequest -Uri "$url?t=$ts" -OutFile "$cacheFile.tmp" -UseBasicParsing -TimeoutSec 120
        Move-Item "$cacheFile.tmp" $cacheFile -Force
    } catch {
        Remove-Item "$cacheFile.tmp" -Force -ErrorAction SilentlyContinue
    }
    if ((Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -ge 1000000)) { return $true }
    return $false
}

function Robust-AdbConnect {
    param([string]$Serial, [string]$Tip)
    if ($R1_DRYRUN -eq "1") { return $true }
    & adb start-server 2>$null | Out-Null
    if (Test-R1TcpPort $Tip 5555 1) {
        & adb disconnect $Serial 2>$null | Out-Null
        & adb connect $Serial 2>$null | Out-Null
        Start-Sleep -Seconds 1
        $st = ((& adb -s $Serial get-state 2>$null) -join "").Trim()
        if ($st -eq "device") { return $true }
    }
    Revive-Speaker $Tip | Out-Null
    Start-Sleep -Seconds 2
    for ($try = 1; $try -le 8; $try++) {
        if (Test-R1TcpPort $Tip 5555 1) {
            & adb disconnect $Serial 2>$null | Out-Null
            & adb connect $Serial 2>$null | Out-Null
            Start-Sleep -Seconds 1
            $st = ((& adb -s $Serial get-state 2>$null) -join "").Trim()
            if ($st -eq "device") { return $true }
        }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Wait-DetachedPmInstall {
    $installOut = ""
    $elapsed = 0
    while ($elapsed -lt 45) {
        Start-Sleep -Seconds 5
        $elapsed += 5
        $logOut = ((& adb -s $SERIAL shell "cat $REMOTE_LOG" 2>&1) -join "`n") -replace "`r",""
        if ($logOut -match "error: closed|device .* not found|offline") {
            & adb disconnect $SERIAL 2>$null | Out-Null
            & adb connect $SERIAL 2>$null | Out-Null
            & adb -s $SERIAL wait-for-device 2>$null | Out-Null
            $logOut = ((& adb -s $SERIAL shell "cat $REMOTE_LOG" 2>&1) -join "`n") -replace "`r",""
        }
        $installOut = $logOut.Trim()
        if ($installOut -match "Success|Failure") { break }
    }
    return $installOut
}

function Activate-MainAndWebUI {
    param([string]$Tip)
    & adb -s $SERIAL shell "rm -f $REMOTE_APK $REMOTE_LOG 2>/dev/null" 2>$null | Out-Null
    & adb -s $SERIAL shell "monkey -p $PKG_NAME -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; am force-stop $PKG_NAME; am start -n $PKG_NAME/.MainActivity" 2>$null | Out-Null
    $webuiReady = $false
    for ($k = 1; $k -le 8; $k++) {
        Start-Sleep -Seconds 2
        if (Test-R1TcpPort $Tip 8081 1) { $webuiReady = $true; break }
        $st = ((& adb -s $SERIAL get-state 2>$null) -join "").Trim()
        if ($st -ne "device") { & adb connect $SERIAL 2>$null | Out-Null; Start-Sleep -Seconds 1 }
        & adb -s $SERIAL shell "am start -n $PKG_NAME/.MainActivity" 2>$null | Out-Null
    }
    return $webuiReady
}

# ---------------- 6. Install APK ----------------
function Do-ExecuteInstall {
    param([string]$TargetIpRaw, [int]$CleanMode = 1)
    $targetIp = ($TargetIpRaw -replace '\s','') -replace ':5555$',''
    $script:SERIAL = "${targetIp}:5555"

    Clear-RunScreen
    Ui-Guide "Không rút nguồn loa khi đang cài $PKG_NAME."
    if (-not (Ensure-Adb)) { return $false }

    Set-R1Progress 15 "Chuẩn bị $APK_NAME"
    if (-not (Ensure-Apk 0)) { Ui-Err "Không tìm thấy/tải được $APK_NAME."; return $false }

    Set-R1Progress 30 "Kết nối ADB $($script:SERIAL)"
    if (-not (Robust-AdbConnect $script:SERIAL $targetIp)) { Ui-Err "Không kết nối được ADB tới $($script:SERIAL)."; return $false }

    $webuiMsg = "DRY-RUN"
    if ($R1_DRYRUN -ne "1") {
        Set-R1Progress 45 "Cấp quyền hệ thống"
        & adb -s $script:SERIAL shell settings put secure install_non_market_apps 1 2>$null | Out-Null

        if ($CleanMode -eq 1) {
            Set-R1Progress 55 "Dọn app hệ thống xung đột"
            & adb -s $script:SERIAL shell "rm -rf /sdcard/otaprop.txt /sdcard/incremental*.zip /data/local/tmp/*.apk 2>/dev/null" 2>$null | Out-Null
            foreach ($pkg in @("airskill","exceptionreporter","systemtool","device","otaservice","productiontest","bugreport")) {
                & adb -s $script:SERIAL shell /system/bin/pm hide "com.phicomm.speaker.$pkg" 2>$null | Out-Null
            }
        }

        Set-R1Progress 70 "Đẩy $APK_NAME -> $REMOTE_APK"
        $cacheFile = Join-Path $CACHE_DIR $APK_NAME
        & adb -s $script:SERIAL push $cacheFile $REMOTE_APK 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { Ui-Err "Push APK thất bại ($($script:SERIAL))."; return $false }

        Set-R1Progress 82 "Cài đặt tách nền (pm install -r)"
        & adb -s $script:SERIAL shell "rm -f $REMOTE_LOG; trap '' HUP; pm install -r $REMOTE_APK < /dev/null > $REMOTE_LOG 2>&1 &" 2>$null | Out-Null
        $installOut = Wait-DetachedPmInstall

        if ($installOut -match "INSTALL_FAILED_UPDATE_INCOMPATIBLE") {
            Ui-Warn "Lệch chữ ký, gỡ $PKG_NAME và cài lại..."
            & adb -s $script:SERIAL uninstall $PKG_NAME 2>$null | Out-Null
            & adb -s $script:SERIAL shell "rm -f $REMOTE_LOG; trap '' HUP; pm install -r $REMOTE_APK < /dev/null > $REMOTE_LOG 2>&1 &" 2>$null | Out-Null
            $installOut = Wait-DetachedPmInstall
        }

        if ($installOut -notmatch "Success") {
            & adb -s $script:SERIAL shell "rm -f $REMOTE_APK $REMOTE_LOG 2>/dev/null" 2>$null | Out-Null
            Ui-Err "Cài thất bại: $(if ($installOut) { $installOut } else { 'timeout' })"
            return $false
        }

        Set-R1Progress 92 "Kích hoạt MainActivity & WebUI"
        if (Activate-MainAndWebUI $targetIp) { $webuiMsg = "WebUI 8081 đã lên" }
        else { $webuiMsg = "WebUI 8081 chưa phản hồi sau 16s" }
    }

    Set-R1Progress 100 "Hoàn tất"
    Ui-Ok "Cài xong ($webuiMsg) -> http://${targetIp}:8081/"

    if ($ASSUME_YES -ne "1" -and $R1_DRYRUN -ne "1") {
        if ($targetIp -eq "192.168.43.1") {
            $cfg = Read-R1Input "Cấu hình WiFi nhà cho loa ngay bây giờ? [Y/n]: " "y"
            if ($cfg.ToLower() -notin @("n","no")) { Run-WifiConfig 1 | Out-Null }
        } else {
            $rb = Read-R1Input "Khởi động lại loa ngay bây giờ? [y/N]: " "n"
            if ($rb.ToLower() -in @("y","yes")) { Safe-AdbReboot $script:SERIAL }
            else { & adb disconnect $script:SERIAL 2>$null | Out-Null }
        }
    } else {
        & adb disconnect $script:SERIAL 2>$null | Out-Null
    }
    return $true
}

function Run-LanInstall {
    Select-TargetSpeaker
    if (-not $script:TARGET_IP) { return $false }
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA $($script:TARGET_IP)" -ForegroundColor Yellow
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  1) Cài mới hoàn toàn (Clean Install)"
    Write-Host "  2) Cập nhật / Nâng cấp (Update)"
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    $mode = Read-R1Input "Chọn chế độ [1-2, Mặc định: 1]: " "1"
    if ($mode -eq "2") { return (Do-ExecuteInstall $script:TARGET_IP 0) }
    return (Do-ExecuteInstall $script:TARGET_IP 1)
}

function Run-ApInstall {
    Clear-RunScreen
    Ui-Guide "Chuẩn bị $APK_NAME (local hoặc GitHub), sau đó nối WiFi Phicomm_R1_xxxx."
    Set-R1Progress 20 "Kiểm tra/tải sẵn $APK_NAME"
    if (-not (Ensure-Apk 0)) { Ui-Err "Không có/tải được $APK_NAME."; return $false }
    Complete-R1Progress
    Read-R1Input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi của Loa: " "" | Out-Null
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA (AP MODE)" -ForegroundColor Yellow
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  1) Cài mới hoàn toàn (Clean Install)"
    Write-Host "  2) Cập nhật / Nâng cấp (Update)"
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    $mode = Read-R1Input "Chọn chế độ [1-2, Mặc định: 1]: " "1"
    if ($mode -eq "2") { return (Do-ExecuteInstall "192.168.43.1" 0) }
    return (Do-ExecuteInstall "192.168.43.1" 1)
}

# ---------------- 7. Firmware update ----------------
function Has-FirmwareAssetLocal {
    param([string]$RelPath, [string]$CacheName)
    $urlRel = $RelPath -replace '\\','/'
    $dirs = @()
    if ($env:R1_BAT_DIR) { $dirs += $env:R1_BAT_DIR }
    $dirs += $SCRIPT_DIR
    $dirs += (Get-Location).Path
    foreach ($d in $dirs) {
        if (-not $d -or $d -eq "/tmp") { continue }
        $p = Join-Path $d $urlRel
        if ((Test-Path $p) -and ((Get-Item $p).Length -gt 0)) { return $true }
    }
    $cacheFile = Join-Path $CACHE_DIR $CacheName
    return ((Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -gt 0))
}

function Get-FirmwareAsset {
    param([string]$RelPath, [string]$CacheName)
    $urlRel = $RelPath -replace '\\','/'
    $dirs = @()
    if ($env:R1_BAT_DIR) { $dirs += $env:R1_BAT_DIR }
    $dirs += $SCRIPT_DIR
    $dirs += (Get-Location).Path
    foreach ($d in $dirs) {
        if (-not $d -or $d -eq "/tmp") { continue }
        $p = Join-Path $d $urlRel
        if ((Test-Path $p) -and ((Get-Item $p).Length -gt 0)) { return $p }
    }
    Ensure-Dir $CACHE_DIR
    $cacheFile = Join-Path $CACHE_DIR $CacheName
    if ((Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -gt 0)) { return $cacheFile }
    try {
        Invoke-WebRequest -Uri "$($BASE_URL.TrimEnd('/'))/$urlRel" -OutFile "$cacheFile.tmp" -UseBasicParsing -TimeoutSec 240
        Move-Item "$cacheFile.tmp" $cacheFile -Force
        if ((Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -gt 0)) { return $cacheFile }
    } catch { Remove-Item "$cacheFile.tmp" -Force -ErrorAction SilentlyContinue }
    return $null
}

function Prefetch-AllOtaAp {
    Ensure-Dir $CACHE_DIR
    if ($R1_DRYRUN -eq "1") { return }
    $total = 1 + ($OTA_STAGES.Count * 2)
    $doneCnt = 0
    Set-R1Progress 1 "Tải EchoService.apk (1 lần)"
    Get-FirmwareAsset "new_EchoService.apk" "new_EchoService.apk" | Out-Null
    $doneCnt++
    foreach ($v in $OTA_STAGES) {
        $zRel = "firmware/incremental-ota-${v}.zip"; $zCache = "incremental-ota-${v}.zip"
        $tRel = "ota/ota-${v}.txt";                 $tCache = "ota-${v}.txt"
        if (-not (Has-FirmwareAssetLocal $zRel $zCache)) {
            $pct = [int]($doneCnt * 100 / $total)
            Set-R1Progress $pct "Tải $zCache"
            Get-FirmwareAsset $zRel $zCache | Out-Null
        }
        $doneCnt++
        if (-not (Has-FirmwareAssetLocal $tRel $tCache)) {
            $pct = [int]($doneCnt * 100 / $total)
            Set-R1Progress $pct "Tải $tCache"
            Get-FirmwareAsset $tRel $tCache | Out-Null
        }
        $doneCnt++
    }
    Set-R1Progress 100 "Đã đồng bộ cache OTA"
    Complete-R1Progress
}

function Clean-OtaCachePrompt {
    if ($ASSUME_YES -eq "1" -or $R1_DRYRUN -eq "1") { return }
    $ans = Read-R1Input "Đã lên 3448. Xóa file OTA tạm trong $CACHE_DIR? [y/N]: " "n"
    if ($ans.ToLower() -in @("y","yes")) {
        Get-ChildItem $CACHE_DIR -Include "new_EchoService.apk","incremental-ota-*.zip","ota-*.txt" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
        Ui-Ok "Đã xóa file OTA tạm."
    }
}

function Run-FirmwareUpdate {
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  1) Quét tìm loa trong mạng LAN"
    Write-Host "  2) Kết nối qua WiFi của loa (AP Mode: 192.168.43.1)"
    Write-Host "  3) Nhập địa chỉ IP loa thủ công"
    Write-Host "  0) Quay lại menu chính"
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    $src = Read-R1Input "Chọn cách kết nối [1-3, Mặc định: 1]: " "1"
    $fwIp = ""
    switch ($src) {
        "0" { return }
        "2" { $fwIp = "192.168.43.1" }
        "3" { $fwIp = Read-R1Input "Nhập IP loa: " "" }
        default { Select-TargetSpeaker; $fwIp = $script:TARGET_IP }
    }
    if (-not $fwIp) { return $false }
    $fwIp = $fwIp.Split(":")[0]
    $fwSerial = "${fwIp}:5555"
    if (-not (Ensure-Adb)) { return $false }

    if ($fwIp -eq "192.168.43.1") {
        Clear-RunScreen
        Ui-Guide "Đang ở WiFi nhà: tải sẵn toàn bộ gói OTA 1 lần."
        Prefetch-AllOtaAp
        Ui-Ok "Cache OTA sẵn sàng tại $CACHE_DIR."
        Ui-Guide "Đổi WiFi sang 'Phicomm_R1_xxxx' rồi bấm Enter để đọc ROM."
        Read-R1Input "Enter: " "" | Out-Null
    }

    Clear-RunScreen
    Ui-Guide "Không rút nguồn loa khi đang kiểm tra/flash ROM."
    Set-R1Progress 20 "Kết nối & đọc ROM $fwSerial"
    if (-not (Robust-AdbConnect $fwSerial $fwIp)) { Ui-Err "Không kết nối được $fwSerial."; return $false }
    $fwVer = (((& adb -s $fwSerial shell getprop ro.build.version.incremental 2>$null) -join "") -replace "\s","").Trim()
    Complete-R1Progress

    if ($fwVer -eq "3448") {
        Ui-Ok "Loa $fwIp đã ở ROM 3448."
        if ($fwIp -eq "192.168.43.1") { Clean-OtaCachePrompt }
        & adb disconnect $fwSerial 2>$null | Out-Null
        return $true
    }

    $fwNext = ""
    switch ($fwVer) {
        "3119" { $fwNext = "3166" }
        "3166" { $fwNext = "3331" }
        "3174" { $fwNext = "3318" }
        "3318" { $fwNext = "3331" }
        "3331" { $fwNext = "3448" }
        "3415" { $fwNext = "3448" }
        default { Ui-Warn "Không hỗ trợ OTA cho ROM '$fwVer'."; & adb disconnect $fwSerial 2>$null | Out-Null; return $false }
    }

    Ui-Guide "ROM hiện tại: $fwVer -> chặng tiếp: $fwNext."
    $cf = Read-R1Input "Enter xác nhận flash $fwVer -> $fwNext (n=hủy): " "y"
    if ($cf.ToLower() -in @("n","no")) { & adb disconnect $fwSerial 2>$null | Out-Null; return $true }

    $echoApk = Get-FirmwareAsset "new_EchoService.apk" "new_EchoService.apk"
    if (-not $echoApk) { Ui-Err "Thiếu new_EchoService.apk."; return $false }
    $fwZip = Get-FirmwareAsset "firmware/incremental-ota-${fwVer}.zip" "incremental-ota-${fwVer}.zip"
    if (-not $fwZip) { Ui-Err "Thiếu incremental-ota-${fwVer}.zip."; return $false }
    $otaTxt = Get-FirmwareAsset "ota/ota-${fwVer}.txt" "ota-${fwVer}.txt"
    if (-not $otaTxt) { Ui-Err "Thiếu ota-${fwVer}.txt."; return $false }

    Set-R1Progress 65 "Đẩy EchoService & OTA ($fwVer)"
    & adb -s $fwSerial shell "am force-stop info.dourok.voicebot; /system/bin/pm unhide com.phicomm.speaker.otaservice; rm -f /sdcard/otaprop.txt /sdcard/incremental*.zip" 2>$null | Out-Null
    & adb -s $fwSerial push $echoApk /data/local/tmp/new_EchoService.apk 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Ui-Err "Push EchoService lỗi."; return $false }
    & adb -s $script:SERIAL shell /system/bin/pm install -r -d /data/local/tmp/new_EchoService.apk 2>$null | Out-Null
    & adb -s $fwSerial push $fwZip "/sdcard/incremental-ota-${fwVer}.zip" 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Ui-Err "Push OTA zip lỗi."; return $false }
    & adb -s $fwSerial push $otaTxt /sdcard/otaprop.txt 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Ui-Err "Push otaprop.txt lỗi."; return $false }

    Set-R1Progress 95 "Khởi động lại flash ROM"
    Safe-AdbReboot $fwSerial
    if ($fwNext -eq "3448") {
        Ui-Ok "Đã gửi chặng cuối -> 3448; chờ 2-4 phút rồi kiểm tra lại."
    } else {
        Ui-Ok "Đã gửi $fwVer -> $fwNext; chờ flash xong rồi chạy lại [5]->[2] (dùng sẵn cache)."
    }
    return $true
}

# ---------------- 8. Menu & entry ----------------
function Show-Menu {
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "     BỘ CÀI ĐẶT PHICOMM R1 (WINDOWS / R1-AI-V2)" -ForegroundColor Yellow
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "  1) Cấu hình WiFi cho loa (AP Mode)"
    Write-Host ""
    Write-Host "  2) Cài đặt qua mạng LAN (Quét tìm IP loa)"
    Write-Host ""
    Write-Host "  3) Cài đặt trực tiếp qua WiFi Loa (AP Mode)"
    Write-Host ""
    Write-Host "  4) Quét LAN, kiểm tra ROM & Khởi động lại loa"
    Write-Host ""
    Write-Host "  5) Cập nhật Firmware ROM lên 3448 (Fix lỗi LED)"
    Write-Host ""
    Write-Host "  6) Thoát"
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    $c = Read-R1Input "Chọn [1-6]: " "6"
    return ($c -replace '\s','')
}

# ---- CLI shortcuts ----
if ($RUN_WIFI_CLI) { Run-WifiConfig | Out-Null; exit 0 }
if ($RUN_SCAN_CLI) { Scan-SpeakerIp; exit 0 }
if ($RUN_CLEAN_CLI -and $USER_IP) { Do-ExecuteInstall $USER_IP 1 | Out-Null; exit 0 }
if ($RUN_AIONLY_CLI -and $USER_IP) { Do-ExecuteInstall $USER_IP 0 | Out-Null; exit 0 }
if ($USER_IP) { Do-ExecuteInstall $USER_IP 0 | Out-Null; exit 0 }

Setup-Tools
while ($true) {
    $choice = Show-Menu
    switch ($choice) {
        "1" { Run-WifiConfig | Out-Null }
        "2" { Run-LanInstall | Out-Null }
        "3" { Run-ApInstall | Out-Null }
        "4" {
            Scan-SpeakerIp
            if ($script:TOTAL_FOUND -gt 0) {
                $rb = Read-R1Input "STT reboot (Enter=bỏ): " ""
                if ($rb -match '^\d+$') {
                    $ipsFile = Join-Path $script:scan_tmp "ips.txt"
                    $ips = Get-Content $ipsFile
                    $idx = [int]$rb - 1
                    if ($idx -ge 0 -and $idx -lt $ips.Count) {
                        $ip = $ips[$idx].Trim()
                        if ((Ensure-Adb) -and (Robust-AdbConnect "${ip}:5555" $ip)) {
                            Safe-AdbReboot "${ip}:5555"
                            Ui-Ok "Đã reboot $ip."
                        }
                    }
                }
            }
            if ($script:scan_tmp -and (Test-Path $script:scan_tmp)) {
                Remove-Item $script:scan_tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        "5" { Run-FirmwareUpdate | Out-Null }
        { $_ -in @("6","q","Q","exit") } { Ui-Ok "Đã thoát."; break }
        default { Ui-Warn "Chọn 1-6."; continue }
    }
    if ($ASSUME_YES -ne "1" -and $R1_DRYRUN -ne "1") {
        Read-R1Input "Enter về menu: " "" | Out-Null
    }
    Clear-RunScreen
}