param(
    [string]$Ip = "",
    [switch]$Yes,
    [switch]$DryRun,
    [switch]$Wifi,
    [switch]$Scan,
    [switch]$Clean,
    [switch]$Update,
    [switch]$AiOnly,
    [string]$LocalDir = "",
    [string]$ApkBase = ""
)

# =================================================================
# BỘ CÀI ĐẶT PHICOMM R1 - WINDOWS (PowerShell 5.1 / 7+)
# Đồng bộ 1:1 với install.sh
# Tự chọn APK mới nhất: Local semver -> version.json -> app-release.apk
# URL gốc: https://vdt34.github.io/r1-ai-v2/
# =================================================================

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    [Console]::InputEncoding = [System.Text.Encoding]::UTF8
} catch {}
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {}

if (-not [string]::IsNullOrWhiteSpace($LocalDir)) {
    $script:ScriptDir = $LocalDir.TrimEnd('\', '/')
} elseif (-not [string]::IsNullOrWhiteSpace($env:R1_BAT_DIR) -and (Test-Path $env:R1_BAT_DIR)) {
    $script:ScriptDir = $env:R1_BAT_DIR.TrimEnd('\', '/')
} elseif (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) {
    $script:ScriptDir = $PSScriptRoot.TrimEnd('\', '/')
} else {
    $script:ScriptDir = (Get-Location).Path.TrimEnd('\', '/')
}

$script:BaseUrl = if (-not [string]::IsNullOrWhiteSpace($ApkBase)) {
    $ApkBase.TrimEnd('/')
} elseif (-not [string]::IsNullOrWhiteSpace($env:NABU_R1_BASE)) {
    $env:NABU_R1_BASE.TrimEnd('/')
} else {
    "https://vdt34.github.io/r1-ai-v2"
}

$script:CacheDir = Join-Path $env:TEMP "r1_cache"
$script:ApkName = "app-release.apk"
$script:ApkUrl = ""
$script:ApkVersion = ""
$script:ApkSha256 = ""
$script:OtaWifiSsid = ""
$script:OtaWifiPass = ""
$script:OtaWifiSecure = "WPA"
$script:PkgName = "com.vdt.r1ai"
$script:RemoteApk = "/data/local/tmp/r1-ai-v2.apk"
$script:RemoteLog = "/data/local/tmp/install.log"
$script:OtaStages = @("3119", "3166", "3174", "3318", "3331", "3415")
$script:AdbExe = ""
$script:FoundSpeakers = @()
$script:SkipMenuPause = $false
$script:ProgressActive = $false

$script:IsDryRun = [bool]($DryRun -or $env:R1_DRYRUN -eq "1")
$script:AssumeYes = [bool]$Yes

# ------------------------------------------------------------------------------
# UI HELPERS
# ------------------------------------------------------------------------------
function Complete-R1Progress {
    if ($script:ProgressActive) {
        try {
            $pad = " " * 78
            Write-Host "`r$pad`r" -NoNewline
        } catch {}
        $script:ProgressActive = $false
    }
}

function Set-R1Progress {
    param([int]$Percent, [string]$Status)
    if ($Percent -lt 0) { $Percent = 0 }
    if ($Percent -gt 100) { $Percent = 100 }
    $filled = [int][math]::Floor($Percent / 5)
    $empty = 20 - $filled
    $bar = ("#" * $filled) + ("." * $empty)
    Write-Host ("`r~ {0,-38} [{1}] {2,3}%" -f $Status, $bar, $Percent) -NoNewline -ForegroundColor Cyan
    $script:ProgressActive = $true
}

function Clear-RunScreen {
    Complete-R1Progress
    try { Clear-Host } catch {}
}

function Write-UiGuide { param([string]$Msg) Complete-R1Progress; Write-Host "HD: $Msg" -ForegroundColor Cyan }
function Write-UiOk    { param([string]$Msg) Complete-R1Progress; Write-Host "OK: $Msg" -ForegroundColor Green }
function Write-UiWarn  { param([string]$Msg) Complete-R1Progress; Write-Host "WARN: $Msg" -ForegroundColor Yellow }
function Write-UiErr   { param([string]$Msg) Complete-R1Progress; Write-Host "ERR: $Msg" -ForegroundColor Red }

function Read-R1Input {
    param([string]$Prompt, [string]$DefaultValue = "")
    Complete-R1Progress
    if ($script:AssumeYes -or $script:IsDryRun) {
        return $DefaultValue
    }
    Write-Host $Prompt -NoNewline
    $val = Read-Host
    if ($null -eq $val) { return $DefaultValue }
    $val = $val.Trim()
    if ([string]::IsNullOrEmpty($val)) { return $DefaultValue }
    return $val
}

# ------------------------------------------------------------------------------
# 1. NETWORK & ADB HELPERS (CÓ TIMEOUT CHỐNG TREO)
# ------------------------------------------------------------------------------
function Test-R1TcpPort {
    param([string]$HostIp, [int]$Port, [int]$TimeoutMs = 1000)
    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($HostIp, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            return $false
        }
        $client.EndConnect($iar)
        return $true
    } catch {
        return $false
    } finally {
        if ($null -ne $client) {
            try { $client.Close() } catch {}
            try { $client.Dispose() } catch {}
        }
    }
}

function Find-AdbExe {
    $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path $cmd.Source)) {
        return $cmd.Source
    }
    $cands = @(
        (Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"),
        (Join-Path $script:ScriptDir "platform-tools\adb.exe"),
        (Join-Path $script:ScriptDir "adb.exe")
    )
    foreach ($c in $cands) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return ""
}

function Ensure-Adb {
    if ($script:IsDryRun) { return $true }
    if (-not [string]::IsNullOrEmpty($script:AdbExe) -and (Test-Path $script:AdbExe)) {
        return $true
    }
    $found = Find-AdbExe
    if (-not [string]::IsNullOrEmpty($found)) {
        $script:AdbExe = $found
        $dir = Split-Path $found -Parent
        if ($env:Path -notlike "*$dir*") { $env:Path = "$dir;$env:Path" }
        return $true
    }

    Write-UiGuide "Không tìm thấy adb.exe, đang tự động tải Platform-Tools từ Google..."
    $dest = Join-Path $env:LOCALAPPDATA "Android\Sdk"
    $zip = Join-Path $env:TEMP "platform-tools.zip"
    try {
        New-Item -ItemType Directory -Force -Path $dest | Out-Null
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 120 -Uri "https://dl.google.com/android/repository/platform-tools-latest-windows.zip" -OutFile $zip -ErrorAction Stop
        Expand-Archive -Path $zip -DestinationPath $dest -Force -ErrorAction Stop
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
    } catch {
        Write-UiErr "Không thể tải/giải nén Platform-Tools: $($_.Exception.Message)"
        return $false
    }

    $found = Find-AdbExe
    if (-not [string]::IsNullOrEmpty($found)) {
        $script:AdbExe = $found
        $dir = Split-Path $found -Parent
        if ($env:Path -notlike "*$dir*") { $env:Path = "$dir;$env:Path" }
        Write-UiOk "Đã cài ADB tại $found"
        return $true
    }
    Write-UiErr "Không tìm thấy adb.exe sau khi giải nén."
    return $false
}

function Invoke-Adb {
    param(
        [string]$Arguments,
        [int]$TimeoutSec = 10
    )
    if ($script:IsDryRun) {
        return [pscustomobject]@{ ExitCode = 0; StdOut = ""; StdErr = ""; TimedOut = $false }
    }
    if ([string]::IsNullOrEmpty($script:AdbExe)) {
        if (-not (Ensure-Adb)) {
            return [pscustomobject]@{ ExitCode = -1; StdOut = ""; StdErr = "No adb"; TimedOut = $false }
        }
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:AdbExe
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $finished = $proc.WaitForExit($TimeoutSec * 1000)
        if (-not $finished) {
            try { $proc.Kill() } catch {}
            return [pscustomobject]@{ ExitCode = -2; StdOut = ""; StdErr = "ADB_TIMEOUT"; TimedOut = $true }
        }
        $proc.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut   = ($outTask.Result -replace "`r", "")
            StdErr   = ($errTask.Result -replace "`r", "")
            TimedOut = $false
        }
    } catch {
        return [pscustomobject]@{ ExitCode = -1; StdOut = ""; StdErr = $_.Exception.Message; TimedOut = $false }
    } finally {
        $proc.Dispose()
    }
}

# ------------------------------------------------------------------------------
# 2. ĐÁNH THỨC ADB (WS :8080) & REBOOT AN TOÀN
# ------------------------------------------------------------------------------
function Invoke-ReviveSpeaker {
    param([string]$TargetIp)
    if ([string]::IsNullOrWhiteSpace($TargetIp) -or $script:IsDryRun) { return }
    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $iar = $client.BeginConnect($TargetIp, 8080, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(1200, $false)) { return }
        $client.EndConnect($iar)
        $client.ReceiveTimeout = 1200
        $client.SendTimeout = 1200
        $stream = $client.GetStream()
        $keyBytes = New-Object byte[] 16
        [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($keyBytes)
        $key = [Convert]::ToBase64String($keyBytes)
        $req = "GET / HTTP/1.1`r`nHost: ${TargetIp}:8080`r`nUpgrade: websocket`r`nConnection: Upgrade`r`nSec-WebSocket-Key: $key`r`nSec-WebSocket-Version: 13`r`n`r`n"
        $reqBytes = [System.Text.Encoding]::ASCII.GetBytes($req)
        $stream.Write($reqBytes, 0, $reqBytes.Length)
        $buf = New-Object byte[] 1024
        $read = $stream.Read($buf, 0, $buf.Length)
        $resp = [System.Text.Encoding]::ASCII.GetString($buf, 0, $read)
        if ($resp -match "101") {
            $payload = [System.Text.Encoding]::UTF8.GetBytes('{"type":"shell","type_id":"myshell","shell":"setprop service.adb.tcp.port 5555; stop adbd; start adbd"}')
            $mask = New-Object byte[] 4
            [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($mask)
            $frame = New-Object byte[] (6 + $payload.Length)
            $frame[0] = 0x81
            $frame[1] = [byte](0x80 -bor $payload.Length)
            [Array]::Copy($mask, 0, $frame, 2, 4)
            for ($i = 0; $i -lt $payload.Length; $i++) {
                $frame[6 + $i] = [byte]($payload[$i] -bxor $mask[$i % 4])
            }
            $stream.Write($frame, 0, $frame.Length)
            Start-Sleep -Milliseconds 250
        }
    } catch {}
    finally {
        if ($null -ne $client) {
            try { $client.Close() } catch {}
            try { $client.Dispose() } catch {}
        }
    }
}

function Invoke-SafeAdbReboot {
    param([string]$Serial)
    if ([string]::IsNullOrWhiteSpace($Serial) -or $script:IsDryRun) { return }
    [void](Invoke-Adb -Arguments "-s `"$Serial`" reboot" -TimeoutSec 3)
    Start-Sleep -Milliseconds 500
    [void](Invoke-Adb -Arguments "disconnect `"$Serial`"" -TimeoutSec 2)
}

function Invoke-RobustAdbConnect {
    param([string]$Serial, [string]$TargetIp)
    if ($script:IsDryRun) { return $true }
    [void](Invoke-Adb -Arguments "start-server" -TimeoutSec 6)

    if (Test-R1TcpPort -HostIp $TargetIp -Port 5555 -TimeoutMs 1200) {
        [void](Invoke-Adb -Arguments "disconnect `"$Serial`"" -TimeoutSec 3)
        [void](Invoke-Adb -Arguments "connect `"$Serial`"" -TimeoutSec 5)
        Start-Sleep -Milliseconds 800
        $st = (Invoke-Adb -Arguments "-s `"$Serial`" get-state" -TimeoutSec 4).StdOut.Trim()
        if ($st -eq "device") { return $true }
    }

    Invoke-ReviveSpeaker -TargetIp $TargetIp
    Start-Sleep -Seconds 2
    for ($i = 1; $i -le 8; $i++) {
        if (Test-R1TcpPort -HostIp $TargetIp -Port 5555 -TimeoutMs 1000) {
            [void](Invoke-Adb -Arguments "disconnect `"$Serial`"" -TimeoutSec 3)
            [void](Invoke-Adb -Arguments "connect `"$Serial`"" -TimeoutSec 5)
            Start-Sleep -Milliseconds 800
            $st = (Invoke-Adb -Arguments "-s `"$Serial`" get-state" -TimeoutSec 4).StdOut.Trim()
            if ($st -eq "device") { return $true }
        }
        Start-Sleep -Seconds 1
    }
    return $false
}

# ------------------------------------------------------------------------------
# 3. CẤU HÌNH WIFI (8081 / 8989 / 8089)
# ------------------------------------------------------------------------------
function Send-WifiConfig {
    param([string]$TargetIp, [string]$Ssid, [string]$Password, [string]$Secure = "WPA")
    if ($script:IsDryRun) { return $true }

    $payloadObj = @{
        ssid     = $Ssid
        secure   = $Secure
        password = $Password
        mac      = ""
    }
    $payload = $payloadObj | ConvertTo-Json -Compress
    $ports = @()
    if (Test-R1TcpPort -HostIp $TargetIp -Port 8081 -TimeoutMs 1500) { $ports += 8081 }
    if (Test-R1TcpPort -HostIp $TargetIp -Port 8989 -TimeoutMs 1500) { $ports += 8989 }
    if (Test-R1TcpPort -HostIp $TargetIp -Port 8089 -TimeoutMs 1500) { $ports += 8089 }
    if ($ports.Count -eq 0) { $ports = @(8081, 8989, 8089) }

    foreach ($p in $ports) {
        try {
            $resp = Invoke-RestMethod -Uri "http://${TargetIp}:${p}/api/configwifi" -Method Post -ContentType "application/json; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) -TimeoutSec 6 -ErrorAction Stop
            if ($resp -and ($resp.success -eq $true -or "$resp" -match 'success.*true')) {
                return $true
            }
        } catch {}
    }
    return $false
}

function Invoke-WifiConfig {
    param([int]$Mode = 0)
    # Mode: 0 = Menu [1], 1 = Sau cài APK qua AP, 2 = Sau reboot kích hoạt OTA (không hỏi reboot ngang)
    if ($Mode -eq 0) {
        [void](Read-R1Input "Nhấn Enter khi đã kết nối WiFi 'Phicomm_R1_xxxx': " "")
    }

    if ($script:AssumeYes -or $script:IsDryRun) {
        $ssid = "MyWiFi"
        $pass = "12345678"
        $secure = "WPA"
    } else {
        $useSaved = $false
        if ($Mode -eq 2 -and -not [string]::IsNullOrEmpty($script:OtaWifiSsid)) {
            $reuse = Read-R1Input "Dùng lại WiFi '$($script:OtaWifiSsid)'? [Y/n]: " "y"
            if ($reuse.ToLower() -notin @("n", "no")) { $useSaved = $true }
        }
        if ($useSaved) {
            $ssid = $script:OtaWifiSsid
            $pass = $script:OtaWifiPass
            $secure = $script:OtaWifiSecure
        } else {
            $ssid = ""
            while ([string]::IsNullOrWhiteSpace($ssid)) {
                $ssid = Read-R1Input "Tên WiFi nhà (SSID, 2.4GHz): " ""
            }
            $pass = Read-R1Input "Mật khẩu WiFi (Enter nếu không có): " ""
            $secure = if ([string]::IsNullOrEmpty($pass)) { "INSECURE" } else { "WPA" }
            if ($Mode -eq 2) {
                $script:OtaWifiSsid = $ssid
                $script:OtaWifiPass = $pass
                $script:OtaWifiSecure = $secure
            }
        }
    }

    Clear-RunScreen
    Write-UiGuide "Giữ loa bật AP 192.168.43.1 trong lúc gửi WiFi."
    Set-R1Progress 20 "Kiểm tra API 192.168.43.1"
    $apOpen = (Test-R1TcpPort "192.168.43.1" 8081 1500) -or (Test-R1TcpPort "192.168.43.1" 8989 1500) -or (Test-R1TcpPort "192.168.43.1" 8089 1500)
    if (-not $apOpen -and -not $script:IsDryRun -and -not $script:AssumeYes) {
        $cont = Read-R1Input "Chưa thấy cổng 8081/8989, vẫn gửi? [Y/n]: " "y"
        if ($cont.ToLower() -in @("n", "no")) {
            Write-UiWarn "Đã hủy cấu hình WiFi."
            return $false
        }
    }

    Set-R1Progress 65 "Gửi cấu hình WiFi -> $ssid"
    [void](Send-WifiConfig -TargetIp "192.168.43.1" -Ssid $ssid -Password $pass -Secure $secure)
    Set-R1Progress 100 "Hoàn tất"
    Write-UiOk "Đã gửi WiFi '$ssid' tới loa."

    if ($Mode -eq 2 -or $script:AssumeYes -or $script:IsDryRun) {
        return $true
    }

    $scanNow = Read-R1Input "Dò IP loa ngay? [y/N]: " "n"
    if ($scanNow.ToLower() -in @("y", "yes")) {
        for ($sec = 10; $sec -ge 1; $sec--) {
            Set-R1Progress (50 + (10 - $sec) * 4) "Chờ loa nhận IP (${sec}s)"
            Start-Sleep -Seconds 1
        }
        $foundIp = ""
        if ((Ensure-Adb) -and (Test-R1TcpPort "192.168.43.1" 5555 1000)) {
            [void](Invoke-Adb -Arguments "connect 192.168.43.1:5555" -TimeoutSec 4)
            $apDhcp = (Invoke-Adb -Arguments "-s 192.168.43.1:5555 shell getprop dhcp.wlan0.ipaddress" -TimeoutSec 4).StdOut.Trim()
            [void](Invoke-Adb -Arguments "disconnect 192.168.43.1:5555" -TimeoutSec 3)
            if ($apDhcp -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$' -and $apDhcp -ne "192.168.43.1") {
                $foundIp = $apDhcp
            }
        }
        Complete-R1Progress
        if (-not [string]::IsNullOrEmpty($foundIp)) {
            Write-UiOk "IP mới của loa: $foundIp"
            $rb = Read-R1Input "Khởi động lại loa ($foundIp)? [Y/n]: " "y"
            if ($rb.ToLower() -notin @("n", "no")) {
                Invoke-SafeAdbReboot -Serial "192.168.43.1:5555"
            }
        } else {
            Write-UiWarn "Chưa lấy được IP qua AP; chuyển về WiFi nhà rồi dùng [4] quét LAN."
        }
    }
    return $true
}

# ------------------------------------------------------------------------------
# 4. DÒ MẠNG & QUÉT IP HIỂN THỊ THÔNG TIN LOA
# ------------------------------------------------------------------------------
function Detect-Subnet {
    try {
        $s = New-Object System.Net.Sockets.Socket([System.Net.Sockets.AddressFamily]::InterNetwork, [System.Net.Sockets.SocketType]::Dgram, [System.Net.Sockets.ProtocolType]::Udp)
        $s.Connect("8.8.8.8", 80)
        $ip = $s.LocalEndPoint.Address.ToString()
        $s.Close()
        $parts = $ip.Split('.')
        if ($parts.Length -eq 4 -and $parts[0] -notin @("127", "0", "169")) {
            return "$($parts[0]).$($parts[1]).$($parts[2])"
        }
    } catch {}
    return "192.168.1"
}

function Probe-SpeakerInfo {
    param([string]$TargetIp, [bool]$Has5555, [bool]$Has8081, [string]$PortsText, [int]$Index)
    $spName = ""
    $spRom = ""
    $spOs = ""
    $spAppVer = ""
    $spMac = ""
    $spUptime = ""
    $spRam = ""
    $spTemp = ""

    # Nguồn 1: WebUI :8081/api/system (nhanh, không chiếm ADB)
    if ($Has8081) {
        try {
            $d = Invoke-RestMethod -Uri "http://${TargetIp}:8081/api/system" -Method Get -TimeoutSec 3 -ErrorAction Stop
            if ($d) {
                if ($d.deviceName) { $spName = "$($d.deviceName)".Trim() }
                if ($d.romBuild)   { $spRom = "$($d.romBuild)".Trim() }
                if ($d.osVersion)  { $spOs = "$($d.osVersion)".Trim() }
                if ($d.appVersion) { $spAppVer = "$($d.appVersion)".Trim() }
                if ($d.deviceId)   { $spMac = "$($d.deviceId)".Trim() }
                if ($d.uptime)     { $spUptime = "$($d.uptime)".Trim() }
                if ($d.ramFree)    { $spRam = "$($d.ramFree)".Trim() }
                if ($d.cpuTemp)    { $spTemp = "$($d.cpuTemp)".Trim() }
            }
        } catch {}
    }

    # Nguồn 2: ADB gộp 1 lệnh nếu còn thiếu thông tin
    if ($Has5555 -and -not $script:IsDryRun -and (Ensure-Adb)) {
        if (-not $spRom -or -not $spName -or -not $spAppVer -or -not $spMac) {
            $ser = "${TargetIp}:5555"
            [void](Invoke-Adb -Arguments "connect `"$ser`"" -TimeoutSec 3)
            $cmd = 'echo "M=$(getprop ro.product.model)"; echo "R=$(getprop ro.build.version.incremental)"; echo "O=$(getprop ro.build.version.release)"; echo "A=$(cat /sys/class/net/wlan0/address 2>/dev/null)"; echo "V=$(dumpsys package com.vdt.r1ai 2>/dev/null | grep versionName | head -n 1)"'
            $res = Invoke-Adb -Arguments "-s `"$ser`" shell '$cmd'" -TimeoutSec 5
            [void](Invoke-Adb -Arguments "disconnect `"$ser`"" -TimeoutSec 2)
            foreach ($line in ($res.StdOut -split "`n")) {
                $l = $line.Trim()
                if ($l.StartsWith("M=") -and -not $spName) { $spName = $l.Substring(2).Trim() }
                elseif ($l.StartsWith("R=") -and -not $spRom) { $spRom = $l.Substring(2).Trim() }
                elseif ($l.StartsWith("O=") -and -not $spOs) { $spOs = $l.Substring(2).Trim() }
                elseif ($l.StartsWith("A=") -and -not $spMac) { $spMac = $l.Substring(2).Trim() }
                elseif ($l.StartsWith("V=") -and -not $spAppVer -and $l -match 'versionName=([^\s]+)') {
                    $spAppVer = $Matches[1].Trim()
                }
            }
        }
    }

    if (-not $spName) { $spName = "Phicomm R1" }
    Write-Host ("[{0}] {1}  ({2})" -f $Index, $TargetIp, $spName) -ForegroundColor Green
    if ($spRom) {
        $romNote = if ($spRom -ne "3448") { " (Nên lên 3448)" } else { "" }
        if ($spOs) {
            Write-Host "    ROM     : $spRom (Android $spOs)$romNote"
        } else {
            Write-Host "    ROM     : $spRom$romNote"
        }
    }
    if ($spAppVer) {
        $cleanVer = $spAppVer.TrimStart('v', 'V')
        if ($Has8081) {
            Write-Host "    R1-AI   : v$cleanVer (WebUI :8081 ONLINE)"
        } else {
            Write-Host "    R1-AI   : v$cleanVer (WebUI tắt)"
        }
    } elseif ($Has8081) {
        Write-Host "    R1-AI   : WebUI :8081 ONLINE"
    } else {
        Write-Host "    R1-AI   : Chưa cài / WebUI tắt"
    }
    if ($spMac) { Write-Host "    MAC     : $spMac" }
    $sysParts = @()
    if ($spUptime) { $sysParts += "Uptime $spUptime" }
    if ($spRam)    { $sysParts += "RAM $spRam" }
    if ($spTemp -and $spTemp -ne "N/A") { $sysParts += $spTemp }
    if ($sysParts.Count -gt 0) { Write-Host ("    Hệ thống: " + ($sysParts -join " | ")) }
    if ($PortsText) { Write-Host "    Cổng mở : $PortsText" }
}

function Scan-SpeakerIp {
    param([string]$Subnet = "")
    if ([string]::IsNullOrWhiteSpace($Subnet)) { $Subnet = Detect-Subnet }
    $script:FoundSpeakers = @()

    Clear-RunScreen
    Write-UiGuide "Cùng mạng ${Subnet}.0/24; chờ quét IP & đọc thông tin loa."
    Set-R1Progress 30 "Quét LAN ${Subnet}.0/24"

    $candidates = @()
    $ports = @(5555, 8081, 8080)
    $batchSize = 64

    for ($start = 1; $start -le 254; $start += $batchSize) {
        $end = [math]::Min(254, $start + $batchSize - 1)
        $handles = @()
        for ($i = $start; $i -le $end; $i++) {
            $ipAddr = "$Subnet.$i"
            foreach ($p in $ports) {
                $c = New-Object System.Net.Sockets.TcpClient
                try {
                    $iar = $c.BeginConnect($ipAddr, $p, $null, $null)
                    $handles += [pscustomobject]@{ Ip = $ipAddr; Port = $p; Client = $c; Iar = $iar }
                } catch {
                    try { $c.Close() } catch {}
                }
            }
        }
        $deadline = [DateTime]::UtcNow.AddMilliseconds(550)
        $openMap = @{}
        foreach ($h in $handles) {
            $remain = [int][math]::Max(0, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            try {
                if ($h.Iar.AsyncWaitHandle.WaitOne($remain, $false) -and $h.Client.Connected) {
                    if (-not $openMap.ContainsKey($h.Ip)) { $openMap[$h.Ip] = @() }
                    $openMap[$h.Ip] += $h.Port
                }
            } catch {}
            finally {
                try { $h.Client.Close() } catch {}
                try { $h.Client.Dispose() } catch {}
            }
        }
        foreach ($k in $openMap.Keys) {
            $candidates += [pscustomobject]@{ Ip = $k; Ports = $openMap[$k] }
        }
        $pct = [int](30 + ($end / 254.0) * 45)
        Set-R1Progress $pct "Quét LAN ${Subnet}.0/24"
    }

    Set-R1Progress 80 "Xác thực ADB & đọc thông tin loa"
    $speakers = @()
    foreach ($cand in ($candidates | Sort-Object { [int]($_.Ip.Split('.')[3]) })) {
        $has5555 = $cand.Ports -contains 5555
        $has8081 = $cand.Ports -contains 8081
        $has8080 = $cand.Ports -contains 8080
        if (-not $has5555 -and $has8080) {
            Invoke-ReviveSpeaker -TargetIp $cand.Ip
            Start-Sleep -Seconds 1
            if (Test-R1TcpPort -HostIp $cand.Ip -Port 5555 -TimeoutMs 1000) {
                $has5555 = $true
            }
        }
        if ($has5555) {
            $pList = @()
            if ($has5555) { $pList += "ADB:5555" }
            if ($has8081) { $pList += "WebUI:8081" }
            if ($has8080) { $pList += "Shell:8080" }
            $speakers += [pscustomobject]@{
                Ip        = $cand.Ip
                Has5555   = $has5555
                Has8081   = $has8081
                PortsText = ($pList -join " ")
            }
        }
    }

    Complete-R1Progress
    $script:FoundSpeakers = $speakers
    if ($speakers.Count -gt 0) {
        Write-UiOk "Tìm thấy $($speakers.Count) loa Phicomm R1 trên ${Subnet}.0/24:"
        Write-Host "---------------------------------------------" -ForegroundColor Cyan
        $idx = 1
        foreach ($sp in $speakers) {
            Probe-SpeakerInfo -TargetIp $sp.Ip -Has5555 $sp.Has5555 -Has8081 $sp.Has8081 -PortsText $sp.PortsText -Index $idx
            $idx++
        }
        Write-Host "---------------------------------------------" -ForegroundColor Cyan
    } else {
        Write-UiWarn "Không thấy loa trên ${Subnet}.0/24."
    }
}

function Select-TargetSpeaker {
    Scan-SpeakerIp
    $count = $script:FoundSpeakers.Count
    if ($count -gt 0) {
        $pick = Read-R1Input "Nhập STT loa (1-$count) hoặc IP (Enter để về menu): " ""
        if ([string]::IsNullOrWhiteSpace($pick)) {
            $script:SkipMenuPause = $true
            return ""
        }
        $num = 0
        if ([int]::TryParse($pick, [ref]$num) -and $num -ge 1 -and $num -le $count) {
            return $script:FoundSpeakers[$num - 1].Ip
        }
        if ($pick -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$') {
            return $pick
        }
        Write-UiWarn "STT/IP không hợp lệ, quay lại menu."
        $script:SkipMenuPause = $true
        return ""
    } else {
        $manual = Read-R1Input "Không tìm thấy loa tự động. Nhập IP thủ công (Enter để quay lại): " ""
        if ([string]::IsNullOrWhiteSpace($manual)) {
            $script:SkipMenuPause = $true
            return ""
        }
        return $manual.Trim()
    }
}

# ------------------------------------------------------------------------------
# 5. APK (LOCAL SEMVER -> VERSION.JSON -> APP-RELEASE.APK)
# ------------------------------------------------------------------------------
function Get-SemverKey {
    param([string]$FileName)
    $base = [System.IO.Path]::GetFileName($FileName)
    if ($base -match '^r1-ai-v2-(\d+)\.(\d+)\.(\d+)\.apk$') {
        return ([long]$Matches[1] * 1000000L) + ([long]$Matches[2] * 1000L) + [long]$Matches[3]
    }
    return 0L
}

function Find-LocalApk {
    $dirs = @($script:ScriptDir, (Get-Location).Path) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
    $bestPath = ""
    $bestKey = 0L

    foreach ($d in $dirs) {
        Get-ChildItem -Path $d -Filter "r1-ai-v2-*.apk" -File -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.Length -ge 1000000) {
                $k = Get-SemverKey -FileName $_.Name
                if ($k -gt $bestKey) {
                    $bestKey = $k
                    $bestPath = $_.FullName
                }
            }
        }
    }
    if ($bestPath) { return $bestPath }

    foreach ($d in $dirs) {
        $fallback = Join-Path $d "app-release.apk"
        if ((Test-Path $fallback) -and ((Get-Item $fallback).Length -ge 1000000)) {
            return $fallback
        }
    }
    return ""
}

function Fetch-LatestApkMeta {
    $script:ApkName = "app-release.apk"
    $script:ApkUrl = "$($script:BaseUrl)/app-release.apk"
    $script:ApkVersion = ""
    $script:ApkSha256 = ""
    if ($script:IsDryRun) { return }

    try {
        $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $meta = Invoke-RestMethod -Uri "$($script:BaseUrl)/version.json?t=$ts" -Method Get -TimeoutSec 10 -ErrorAction Stop
        if ($meta -and $meta.url -and "$($meta.url)" -match '^https?://.*\.apk$') {
            $script:ApkUrl = "$($meta.url)".Trim()
            $script:ApkName = [System.IO.Path]::GetFileName(([uri]$script:ApkUrl).AbsolutePath)
            if ($meta.versionName) { $script:ApkVersion = "$($meta.versionName)".Trim() }
            if ($meta.sha256) { $script:ApkSha256 = "$($meta.sha256)".Trim().ToLowerInvariant() }
        }
    } catch {}
}

function Test-ApkSha256 {
    param([string]$FilePath, [string]$Expected)
    if ([string]::IsNullOrWhiteSpace($Expected)) { return $true }
    try {
        $actual = (Get-FileHash -Path $FilePath -Algorithm SHA256).Hash.ToLowerInvariant()
        return ($actual -eq $Expected.ToLowerInvariant())
    } catch {
        return $false
    }
}

function Ensure-Apk {
    param([bool]$ForceFresh = $false)
    New-Item -ItemType Directory -Force -Path $script:CacheDir | Out-Null

    $localApk = Find-LocalApk
    if (-not [string]::IsNullOrEmpty($localApk)) {
        $script:ApkName = [System.IO.Path]::GetFileName($localApk)
        $cacheFile = Join-Path $script:CacheDir $script:ApkName
        if ($localApk -ne $cacheFile) {
            Copy-Item -Path $localApk -Destination $cacheFile -Force
        }
        Write-UiOk "Dùng APK local mới nhất: $($script:ApkName) ($localApk)"
        return $true
    }

    Fetch-LatestApkMeta
    $cacheFile = Join-Path $script:CacheDir $script:ApkName
    $verLabel = if ($script:ApkVersion) { " (v$($script:ApkVersion))" } else { "" }

    if (-not $ForceFresh -and (Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -ge 1000000)) {
        if (Test-ApkSha256 -FilePath $cacheFile -Expected $script:ApkSha256) {
            Write-UiOk "Dùng APK cache: $($script:ApkName)$verLabel"
            return $true
        }
    }

    if ($script:IsDryRun) { return $true }

    $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $tmpFile = "$cacheFile.tmp"
    Write-UiGuide "Không có local, tải $($script:ApkName)$verLabel từ $($script:ApkUrl)"
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 120 -Uri "$($script:ApkUrl)?t=$ts" -OutFile $tmpFile -ErrorAction Stop
        if ((Test-Path $tmpFile) -and ((Get-Item $tmpFile).Length -ge 1000000) -and (Test-ApkSha256 -FilePath $tmpFile -Expected $script:ApkSha256)) {
            Move-Item -Path $tmpFile -Destination $cacheFile -Force
            return $true
        }
    } catch {}
    Remove-Item $tmpFile -Force -ErrorAction SilentlyContinue

    if ($script:ApkName -ne "app-release.apk") {
        Write-UiWarn "Tải $($script:ApkName) lỗi, chuyển fallback sang app-release.apk..."
        $script:ApkName = "app-release.apk"
        $script:ApkUrl = "$($script:BaseUrl)/app-release.apk"
        $script:ApkSha256 = ""
        $cacheFile = Join-Path $script:CacheDir $script:ApkName
        $tmpFile = "$cacheFile.tmp"
        try {
            Invoke-WebRequest -UseBasicParsing -TimeoutSec 120 -Uri "$($script:ApkUrl)?t=$ts" -OutFile $tmpFile -ErrorAction Stop
            if ((Test-Path $tmpFile) -and ((Get-Item $tmpFile).Length -ge 1000000)) {
                Move-Item -Path $tmpFile -Destination $cacheFile -Force
                return $true
            }
        } catch {}
        Remove-Item $tmpFile -Force -ErrorAction SilentlyContinue
    }
    return $false
}

# ------------------------------------------------------------------------------
# 6. CÀI ĐẶT APK (LAN / AP)
# ------------------------------------------------------------------------------
function Wait-DetachedPmInstall {
    param([string]$Serial)
    $installOut = ""
    $elapsed = 0
    while ($elapsed -lt 45) {
        Start-Sleep -Seconds 5
        $elapsed += 5
        $res = Invoke-Adb -Arguments "-s `"$Serial`" shell `"cat $($script:RemoteLog)`"" -TimeoutSec 8
        $logOut = "$($res.StdOut)`n$($res.StdErr)"
        if ($logOut -match 'error: closed|not found|offline') {
            [void](Invoke-Adb -Arguments "disconnect `"$Serial`"" -TimeoutSec 3)
            [void](Invoke-Adb -Arguments "connect `"$Serial`"" -TimeoutSec 5)
            Start-Sleep -Seconds 1
            $res = Invoke-Adb -Arguments "-s `"$Serial`" shell `"cat $($script:RemoteLog)`"" -TimeoutSec 8
            $logOut = "$($res.StdOut)"
        }
        $installOut = $logOut.Trim()
        if ($installOut -match 'Success|Failure') { break }
    }
    return $installOut
}

function Enable-MainAndWebUi {
    param([string]$Serial, [string]$TargetIp)
    [void](Invoke-Adb -Arguments "-s `"$Serial`" shell `"rm -f $($script:RemoteApk) $($script:RemoteLog) 2>/dev/null`"" -TimeoutSec 6)
    [void](Invoke-Adb -Arguments "-s `"$Serial`" shell `"am force-stop $($script:PkgName); am start -n $($script:PkgName)/.MainActivity`"" -TimeoutSec 8)
    for ($i = 1; $i -le 8; $i++) {
        Start-Sleep -Seconds 2
        if (Test-R1TcpPort -HostIp $TargetIp -Port 8081 -TimeoutMs 1000) {
            return $true
        }
        $st = (Invoke-Adb -Arguments "-s `"$Serial`" get-state" -TimeoutSec 4).StdOut.Trim()
        if ($st -ne "device") {
            [void](Invoke-Adb -Arguments "connect `"$Serial`"" -TimeoutSec 4)
            Start-Sleep -Seconds 1
        }
        [void](Invoke-Adb -Arguments "-s `"$Serial`" shell `"am start -n $($script:PkgName)/.MainActivity`"" -TimeoutSec 6)
    }
    return $false
}

function Invoke-ExecuteInstall {
    param([string]$TargetIp, [int]$CleanMode = 1)
    $cleanIp = ($TargetIp.Trim() -replace ':5555$', '')
    $serial = "${cleanIp}:5555"

    Clear-RunScreen
    Write-UiGuide "Không rút nguồn loa khi đang cài $($script:PkgName)."
    if (-not (Ensure-Adb)) { return $false }

    Set-R1Progress 15 "Tìm & chuẩn bị APK mới nhất"
    if (-not (Ensure-Apk -ForceFresh $false)) {
        Write-UiErr "Không tìm thấy/tải được $($script:ApkName)."
        return $false
    }

    Set-R1Progress 30 "Kết nối ADB $serial"
    if (-not (Invoke-RobustAdbConnect -Serial $serial -TargetIp $cleanIp)) {
        Write-UiErr "Không kết nối được ADB tới $serial."
        return $false
    }

    $webuiMsg = "DRY-RUN"
    if (-not $script:IsDryRun) {
        Set-R1Progress 45 "Cấp quyền hệ thống"
        [void](Invoke-Adb -Arguments "-s `"$serial`" shell settings put secure install_non_market_apps 1" -TimeoutSec 6)

        if ($CleanMode -eq 1) {
            Set-R1Progress 55 "Dọn app hệ thống & app bên thứ 3 cũ"
            [void](Invoke-Adb -Arguments "-s `"$serial`" shell `"rm -rf /sdcard/otaprop.txt /sdcard/incremental*.zip /data/local/tmp/*.apk 2>/dev/null`"" -TimeoutSec 8)
            $hidePkgs = @("player", "ijetty", "airskill", "device", "exceptionreporter", "systemtool", "otaservice", "productiontest", "bugreport")
            foreach ($hp in $hidePkgs) {
                [void](Invoke-Adb -Arguments "-s `"$serial`" shell /system/bin/pm hide com.phicomm.speaker.$hp" -TimeoutSec 5)
            }
            $thirdRes = Invoke-Adb -Arguments "-s `"$serial`" shell pm list packages -3" -TimeoutSec 8
            $removedCnt = 0
            foreach ($line in ($thirdRes.StdOut -split "`n")) {
                if ($line -match '^package:(.+)$') {
                    $tp = $Matches[1].Trim()
                    if (-not $tp -or $tp -like "com.phicomm.*" -or $tp -like "com.android.*" -or $tp -eq "android") { continue }
                    [void](Invoke-Adb -Arguments "-s `"$serial`" shell `"am force-stop $tp; pm uninstall $tp`"" -TimeoutSec 10)
                    $removedCnt++
                }
            }
            if ($removedCnt -gt 0) {
                Write-UiOk "Đã gỡ $removedCnt app bên thứ 3 cũ."
            }
        }

        $localCacheApk = Join-Path $script:CacheDir $script:ApkName
        Set-R1Progress 70 "Đẩy $($script:ApkName) -> loa"
        $pushRes = Invoke-Adb -Arguments "-s `"$serial`" push `"$localCacheApk`" `"$($script:RemoteApk)`"" -TimeoutSec 60
        if ($pushRes.ExitCode -ne 0) {
            Write-UiErr "Push APK thất bại ($serial): $($pushRes.StdErr)"
            return $false
        }

        Set-R1Progress 82 "Cài đặt tách nền (pm install -r)"
        [void](Invoke-Adb -Arguments "-s `"$serial`" shell `"rm -f $($script:RemoteLog); trap '' HUP; pm install -r $($script:RemoteApk) < /dev/null > $($script:RemoteLog) 2>&1 &`"" -TimeoutSec 8)
        $installOut = Wait-DetachedPmInstall -Serial $serial

        if ($installOut -match 'INSTALL_FAILED_UPDATE_INCOMPATIBLE') {
            Write-UiWarn "Lệch chữ ký, gỡ $($script:PkgName) và cài lại..."
            [void](Invoke-Adb -Arguments "-s `"$serial`" uninstall $($script:PkgName)" -TimeoutSec 12)
            [void](Invoke-Adb -Arguments "-s `"$serial`" shell `"rm -f $($script:RemoteLog); trap '' HUP; pm install -r $($script:RemoteApk) < /dev/null > $($script:RemoteLog) 2>&1 &`"" -TimeoutSec 8)
            $installOut = Wait-DetachedPmInstall -Serial $serial
        }

        if ($installOut -notmatch 'Success') {
            [void](Invoke-Adb -Arguments "-s `"$serial`" shell `"rm -f $($script:RemoteApk) $($script:RemoteLog) 2>/dev/null`"" -TimeoutSec 6)
            Write-UiErr "Cài thất bại: $(if ($installOut) { $installOut } else { 'timeout' })"
            return $false
        }

        Set-R1Progress 92 "Kích hoạt MainActivity & WebUI"
        if (Enable-MainAndWebUi -Serial $serial -TargetIp $cleanIp) {
            $webuiMsg = "WebUI 8081 đã lên"
        } else {
            $webuiMsg = "WebUI 8081 chưa phản hồi sau 16s"
        }
        Remove-Item -Path $localCacheApk -Force -ErrorAction SilentlyContinue
        Get-ChildItem -Path $script:CacheDir -Filter "*.tmp" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    }

    Set-R1Progress 100 "Hoàn tất"
    Write-UiOk "Cài xong ($webuiMsg) -> http://${cleanIp}:8081/ (đã dọn file tạm trên loa & PC)"

    if (-not $script:AssumeYes -and -not $script:IsDryRun) {
        if ($cleanIp -eq "192.168.43.1") {
            $cfg = Read-R1Input "Cấu hình WiFi nhà cho loa ngay bây giờ? [Y/n]: " "y"
            if ($cfg.ToLower() -notin @("n", "no")) {
                [void](Invoke-WifiConfig -Mode 1)
            }
        } else {
            $rb = Read-R1Input "Khởi động lại loa ngay bây giờ? [y/N]: " "n"
            if ($rb.ToLower() -in @("y", "yes")) {
                Invoke-SafeAdbReboot -Serial $serial
            } else {
                [void](Invoke-Adb -Arguments "disconnect `"$serial`"" -TimeoutSec 3)
            }
        }
    } else {
        [void](Invoke-Adb -Arguments "disconnect `"$serial`"" -TimeoutSec 3)
    }
    return $true
}

function Invoke-LanInstall {
    $targetIp = Select-TargetSpeaker
    if ([string]::IsNullOrWhiteSpace($targetIp)) { return }
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA $targetIp" -ForegroundColor Yellow
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  1) Cài mới hoàn toàn (Clean Install)"
    Write-Host "  2) Cập nhật / Nâng cấp (Update)"
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    $mode = Read-R1Input "Chọn chế độ [1-2, Mặc định: 1]: " "1"
    if ($mode -eq "2") {
        [void](Invoke-ExecuteInstall -TargetIp $targetIp -CleanMode 0)
    } else {
        [void](Invoke-ExecuteInstall -TargetIp $targetIp -CleanMode 1)
    }
}

function Invoke-ApInstall {
    Clear-RunScreen
    Write-UiGuide "Chuẩn bị APK mới nhất (local hoặc GitHub), sau đó nối WiFi Phicomm_R1_xxxx."
    Set-R1Progress 20 "Kiểm tra/tải sẵn APK mới nhất"
    if (-not (Ensure-Apk -ForceFresh $false)) {
        Write-UiErr "Không có/tải được $($script:ApkName)."
        return
    }
    Complete-R1Progress
    [void](Read-R1Input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi của Loa: " "")
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA (AP MODE)" -ForegroundColor Yellow
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "  1) Cài mới hoàn toàn (Clean Install)"
    Write-Host "  2) Cập nhật / Nâng cấp (Update)"
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    $mode = Read-R1Input "Chọn chế độ [1-2, Mặc định: 1]: " "1"
    if ($mode -eq "2") {
        [void](Invoke-ExecuteInstall -TargetIp "192.168.43.1" -CleanMode 0)
    } else {
        [void](Invoke-ExecuteInstall -TargetIp "192.168.43.1" -CleanMode 1)
    }
}

# ------------------------------------------------------------------------------
# 7. CẬP NHẬT FIRMWARE ROM -> 3448 (THUẦN AP MODE 192.168.43.1)
# ------------------------------------------------------------------------------
function Get-FirmwareAsset {
    param([string]$RelPath, [string]$CacheName, [switch]$CheckOnly)
    $winRel = $RelPath -replace '/', '\'
    $urlRel = $RelPath -replace '\\', '/'
    $dirs = @($script:ScriptDir, (Get-Location).Path) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
    foreach ($d in $dirs) {
        $p = Join-Path $d $winRel
        if ((Test-Path $p) -and ((Get-Item $p).Length -gt 0)) { return $p }
    }
    $cacheFile = Join-Path $script:CacheDir $CacheName
    if ((Test-Path $cacheFile) -and ((Get-Item $cacheFile).Length -gt 0)) { return $cacheFile }
    if ($CheckOnly -or $script:IsDryRun) { return "" }

    New-Item -ItemType Directory -Force -Path $script:CacheDir | Out-Null
    $tmp = "$cacheFile.tmp"
    try {
        Invoke-WebRequest -UseBasicParsing -TimeoutSec 240 -Uri "$($script:BaseUrl)/$urlRel" -OutFile $tmp -ErrorAction Stop
        if ((Test-Path $tmp) -and ((Get-Item $tmp).Length -gt 0)) {
            Move-Item -Path $tmp -Destination $cacheFile -Force
            return $cacheFile
        }
    } catch {}
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    return ""
}

function Test-AllOtaCache {
    if (-not (Get-FirmwareAsset -RelPath "new_EchoService.apk" -CacheName "new_EchoService.apk" -CheckOnly)) { return $false }
    foreach ($v in $script:OtaStages) {
        if (-not (Get-FirmwareAsset -RelPath "firmware/incremental-ota-$v.zip" -CacheName "incremental-ota-$v.zip" -CheckOnly)) { return $false }
        if (-not (Get-FirmwareAsset -RelPath "ota/ota-$v.txt" -CacheName "ota-$v.txt" -CheckOnly)) { return $false }
    }
    return $true
}

function Invoke-PrefetchAllOta {
    if ($script:IsDryRun) { return }
    New-Item -ItemType Directory -Force -Path $script:CacheDir | Out-Null
    $total = 1 + ($script:OtaStages.Count * 2)
    $done = 0
    Set-R1Progress 1 "Tải new_EchoService.apk (1 lần)"
    [void](Get-FirmwareAsset -RelPath "new_EchoService.apk" -CacheName "new_EchoService.apk")
    $done++
    foreach ($v in $script:OtaStages) {
        if (-not (Get-FirmwareAsset -RelPath "firmware/incremental-ota-$v.zip" -CacheName "incremental-ota-$v.zip" -CheckOnly)) {
            Set-R1Progress ([int]($done * 100 / $total)) "Tải incremental-ota-$v.zip"
            [void](Get-FirmwareAsset -RelPath "firmware/incremental-ota-$v.zip" -CacheName "incremental-ota-$v.zip")
        }
        $done++
        if (-not (Get-FirmwareAsset -RelPath "ota/ota-$v.txt" -CacheName "ota-$v.txt" -CheckOnly)) {
            Set-R1Progress ([int]($done * 100 / $total)) "Tải ota-$v.txt"
            [void](Get-FirmwareAsset -RelPath "ota/ota-$v.txt" -CacheName "ota-$v.txt")
        }
        $done++
    }
    Set-R1Progress 100 "Đã đồng bộ cache OTA"
    Complete-R1Progress
}

function Clear-OtaCache {
    if ($script:IsDryRun) { return }
    Remove-Item (Join-Path $script:CacheDir "new_EchoService.apk") -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $script:CacheDir -Filter "incremental-ota-*.zip" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Get-ChildItem -Path $script:CacheDir -Filter "ota-*.txt" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Write-UiOk "Đã dọn sạch file OTA tạm trên PC & loa."
}

function Invoke-FirmwareUpdate {
    $fwIp = "192.168.43.1"
    $fwSerial = "${fwIp}:5555"
    if (-not (Ensure-Adb)) { return }

    Clear-RunScreen
    Write-UiGuide "Cập nhật Firmware ROM lên 3448 (chỉ chạy qua AP Mode: $fwIp)."
    if (Test-AllOtaCache) {
        Write-UiOk "Đã có sẵn đủ cache OTA trong $($script:CacheDir) (không cần tải lại)."
    } else {
        Write-UiGuide "Đang ở WiFi nhà: tải sẵn toàn bộ gói OTA 1 lần."
        Invoke-PrefetchAllOta
        Write-UiOk "Cache OTA sẵn sàng tại $($script:CacheDir)."
    }

    Write-UiGuide "Bật AP Mode trên loa (giữ nút đỉnh 6 giây nếu cần), sau đó kết nối WiFi 'Phicomm_R1_xxxx'."
    $ans = Read-R1Input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi loa (q=về menu): " ""
    if ($ans.ToLower() -in @("q", "quit", "exit")) { return }

    while ($true) {
        Clear-RunScreen
        Write-UiGuide "Không rút nguồn loa khi đang kiểm tra/flash ROM (AP Mode)."
        Set-R1Progress 20 "Kết nối & đọc ROM $fwSerial"
        if (-not (Invoke-RobustAdbConnect -Serial $fwSerial -TargetIp $fwIp)) {
            Complete-R1Progress
            Write-UiWarn "Chưa kết nối được $fwSerial."
            Write-UiGuide "Chờ loa khởi động xong, đưa loa về AP Mode và nối lại WiFi 'Phicomm_R1_xxxx'."
            $retryAns = Read-R1Input "Enter để thử kết nối lại (q=về menu): " ""
            if ($retryAns.ToLower() -in @("q", "quit", "exit")) { return }
            continue
        }

        $fwVer = (Invoke-Adb -Arguments "-s `"$fwSerial`" shell getprop ro.build.version.incremental" -TimeoutSec 5).StdOut.Trim()
        Complete-R1Progress

        if ($fwVer -eq "3448") {
            Write-UiOk "Loa đã ở ROM mới nhất 3448!"
            [void](Invoke-Adb -Arguments "-s `"$fwSerial`" shell `"rm -f /data/local/tmp/new_EchoService.apk /sdcard/otaprop.txt /sdcard/incremental*.zip 2>/dev/null`"" -TimeoutSec 6)
            Clear-OtaCache
            [void](Invoke-Adb -Arguments "disconnect `"$fwSerial`"" -TimeoutSec 3)
            Write-Host ""
            $cfgNow = Read-R1Input "Nạp cấu hình WiFi nhà cho loa luôn? [Y/n]: " "y"
            if ($cfgNow.ToLower() -notin @("n", "no")) {
                [void](Invoke-WifiConfig -Mode 1)
            }
            return
        }

        $fwNext = switch ($fwVer) {
            "3119" { "3166" }
            "3166" { "3331" }
            "3174" { "3318" }
            "3318" { "3331" }
            "3331" { "3448" }
            "3415" { "3448" }
            default { "" }
        }
        if (-not $fwNext) {
            Write-UiWarn "Không hỗ trợ OTA cho ROM '$fwVer'."
            [void](Invoke-Adb -Arguments "disconnect `"$fwSerial`"" -TimeoutSec 3)
            return
        }

        Write-UiGuide "ROM hiện tại: $fwVer -> chặng tiếp: $fwNext."
        $cf = Read-R1Input "Enter xác nhận flash $fwVer -> $fwNext (n=hủy về menu): " "y"
        if ($cf.ToLower() -in @("n", "no", "q")) {
            [void](Invoke-Adb -Arguments "disconnect `"$fwSerial`"" -TimeoutSec 3)
            return
        }

        $echoApk = Get-FirmwareAsset -RelPath "new_EchoService.apk" -CacheName "new_EchoService.apk"
        $fwZip = Get-FirmwareAsset -RelPath "firmware/incremental-ota-$fwVer.zip" -CacheName "incremental-ota-$fwVer.zip"
        $otaTxt = Get-FirmwareAsset -RelPath "ota/ota-$fwVer.txt" -CacheName "ota-$fwVer.txt"
        if (-not $echoApk -or -not $fwZip -or -not $otaTxt) {
            Write-UiErr "Thiếu file OTA cho ROM $fwVer."
            return
        }

        Set-R1Progress 65 "Đẩy EchoService & OTA ($fwVer)"
        [void](Invoke-Adb -Arguments "-s `"$fwSerial`" shell `"am force-stop info.dourok.voicebot; /system/bin/pm unhide com.phicomm.speaker.otaservice; rm -f /sdcard/otaprop.txt /sdcard/incremental*.zip`"" -TimeoutSec 8)
        if ((Invoke-Adb -Arguments "-s `"$fwSerial`" push `"$echoApk`" /data/local/tmp/new_EchoService.apk" -TimeoutSec 60).ExitCode -ne 0) {
            Write-UiErr "Push EchoService lỗi."; return
        }
        [void](Invoke-Adb -Arguments "-s `"$fwSerial`" shell /system/bin/pm install -r -d /data/local/tmp/new_EchoService.apk" -TimeoutSec 30)
        [void](Invoke-Adb -Arguments "-s `"$fwSerial`" shell rm -f /data/local/tmp/new_EchoService.apk" -TimeoutSec 5)
        if ((Invoke-Adb -Arguments "-s `"$fwSerial`" push `"$fwZip`" `"/sdcard/incremental-ota-$fwVer.zip`"" -TimeoutSec 120).ExitCode -ne 0) {
            Write-UiErr "Push OTA zip lỗi."; return
        }
        if ((Invoke-Adb -Arguments "-s `"$fwSerial`" push `"$otaTxt`" /sdcard/otaprop.txt" -TimeoutSec 15).ExitCode -ne 0) {
            Write-UiErr "Push otaprop.txt lỗi."; return
        }

        Set-R1Progress 95 "Khởi động lại để kích hoạt OTA"
        Invoke-SafeAdbReboot -Serial $fwSerial
        Complete-R1Progress

        Write-Host ""
        Write-UiOk "Đã đẩy gói OTA $fwVer -> $fwNext và khởi động lại loa."
        Write-UiGuide "1. Chờ loa khởi động lại hoàn toàn (~30-45 giây, KHÔNG rút nguồn)."
        Write-UiGuide "2. Đưa loa về AP Mode (giữ nút đỉnh 6 giây nếu chưa tự phát WiFi)."
        Write-UiGuide "3. Kết nối lại WiFi 'Phicomm_R1_xxxx' để nạp WiFi kích hoạt OTA."
        $apWifiAns = Read-R1Input "Enter khi ĐÃ NỐI LẠI WiFi loa để nạp WiFi nhà (q=về menu): " ""
        if ($apWifiAns.ToLower() -in @("q", "quit", "exit")) { return }

        [void](Invoke-WifiConfig -Mode 2)

        Write-Host ""
        if ($fwNext -eq "3448") {
            Write-UiOk "Loa đã nhận WiFi và sẽ tự chạy OTA lên 3448 trong 2-4 phút (KHÔNG rút nguồn)."
            Write-UiGuide "Sau 3-4 phút dùng mục [4] Quét LAN để kiểm tra ROM 3448."
            if (-not $script:AssumeYes -and -not $script:IsDryRun) {
                $rmCache = Read-R1Input "Đã đến chặng cuối 3448. Xóa cache OTA tạm trên PC luôn? [Y/n]: " "y"
                if ($rmCache.ToLower() -notin @("n", "no")) {
                    Clear-OtaCache
                }
            }
            return
        }

        Write-UiOk "Loa đã nhận WiFi và đang tự chạy OTA lên $fwNext (chờ 2-4 phút, KHÔNG rút nguồn)."
        Write-UiGuide "Sau khi loa nâng xong lên ${fwNext}: giữ nút đỉnh 6 giây về AP Mode, nối lại 'Phicomm_R1_xxxx'."
        $nextAns = Read-R1Input "Enter sau khi nối lại AP để chạy chặng tiếp theo (giữ cache OTA, q=về menu): " ""
        if ($nextAns.ToLower() -in @("q", "quit", "exit")) { return }
    }
}

# ------------------------------------------------------------------------------
# 8. MENU & CLI ENTRYPOINT
# ------------------------------------------------------------------------------
function Show-MainMenu {
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    Write-Host "   BỘ CÀI ĐẶT PHICOMM R1 (WINDOWS/R1-AI-V2)  " -ForegroundColor Yellow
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
    Write-Host "  5) Cập nhật Firmware ROM lên 3448 (AP Mode)"
    Write-Host ""
    Write-Host "  6) Thoát"
    Write-Host ""
    Write-Host "---------------------------------------------" -ForegroundColor Cyan
    return (Read-R1Input "Chọn [1-6]: " "6").Trim()
}

if ($Wifi) { [void](Invoke-WifiConfig -Mode 0); exit 0 }
if ($Scan) { Scan-SpeakerIp; exit 0 }
if ($Clean -and $Ip) { $ok = Invoke-ExecuteInstall -TargetIp $Ip -CleanMode 1; exit $(if ($ok) { 0 } else { 1 }) }
if (($Update -or $AiOnly) -and $Ip) { $ok = Invoke-ExecuteInstall -TargetIp $Ip -CleanMode 0; exit $(if ($ok) { 0 } else { 1 }) }
if ($Ip) { $ok = Invoke-ExecuteInstall -TargetIp $Ip -CleanMode 0; exit $(if ($ok) { 0 } else { 1 }) }

[void](Ensure-Adb)
while ($true) {
    $script:SkipMenuPause = $false
    $choice = Show-MainMenu
    switch ($choice) {
        "1" { [void](Invoke-WifiConfig -Mode 0) }
        "2" { Invoke-LanInstall }
        "3" { Invoke-ApInstall }
        "4" {
            Scan-SpeakerIp
            $count = $script:FoundSpeakers.Count
            if ($count -gt 0) {
                $rb = Read-R1Input "Nhập STT loa để reboot (Enter để về menu): " ""
                if ([string]::IsNullOrWhiteSpace($rb)) {
                    $script:SkipMenuPause = $true
                } else {
                    $num = 0
                    if ([int]::TryParse($rb, [ref]$num) -and $num -ge 1 -and $num -le $count) {
                        $selIp = $script:FoundSpeakers[$num - 1].Ip
                        if ((Ensure-Adb) -and (Invoke-RobustAdbConnect -Serial "${selIp}:5555" -TargetIp $selIp)) {
                            Invoke-SafeAdbReboot -Serial "${selIp}:5555"
                            Write-UiOk "Đã reboot $selIp."
                        }
                    } else {
                        Write-UiWarn "STT không hợp lệ, quay lại menu."
                        $script:SkipMenuPause = $true
                    }
                }
            } else {
                $script:SkipMenuPause = $true
            }
        }
        "5" { Invoke-FirmwareUpdate }
        { $_ -in @("6", "q", "Q", "exit") } { Write-UiOk "Đã thoát."; break }
        default { Write-UiWarn "Chọn 1-6."; continue }
    }
    if (-not $script:SkipMenuPause -and -not $script:AssumeYes -and -not $script:IsDryRun) {
        [void](Read-R1Input "Enter về menu: " "")
    }
    Clear-RunScreen
}
