param(
    [switch]$Reboot
)

$ErrorActionPreference = "Continue"

$Ip = (Read-Host "Nhap IP loa Phicomm R1").Trim()
if ([string]::IsNullOrWhiteSpace($Ip)) {
    Write-Error "IP khong duoc de trong."
    exit 1
}

$Target = "${Ip}:5555"
$Pkg = "com.vdt.r1ai"

# Tìm file APK nằm ngay cạnh script này (ưu tiên app-release.apk nếu có nhiều file)
$ApkPath = Join-Path $PSScriptRoot "app-release.apk"
if (-not (Test-Path $ApkPath)) {
    $FoundApk = Get-ChildItem -Path $PSScriptRoot -Filter "*.apk" -File | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($FoundApk) {
        $ApkPath = $FoundApk.FullName
    }
}

$RemoteApk = "/data/local/tmp/r1-ai-v2.apk"
$RemoteLog = "/data/local/tmp/install.log"

if (-not (Test-Path $ApkPath)) {
    Write-Error "APK not found next to script in: $PSScriptRoot"
    exit 1
}

Write-Host "Using APK: $ApkPath"
Write-Host "[1/6] Connecting to $Target ..."
$connOut = & adb connect $Target 2>&1 | Out-String
Write-Host $connOut.Trim()
if ($LASTEXITCODE -ne 0 -or $connOut -match "unable to connect|cannot connect|failed to connect") {
    Write-Error "Failed to connect to $Target"
    exit 1
}
& adb -s $Target wait-for-device 2>&1 | Out-Null

Write-Host "[2/6] Enabling non-market install & hiding conflicting OEM apps ..."
& adb -s $Target shell "settings put secure install_non_market_apps 1" 2>&1 | Out-Null
$HidePkgs = @(
    "com.phicomm.speaker.player",
    "com.phicomm.speaker.ijetty",
    "com.phicomm.speaker.airskill",
    "com.phicomm.speaker.device",
    "com.phicomm.speaker.exceptionreporter",
    "com.phicomm.speaker.systemtool",
    "com.phicomm.speaker.otaservice",
    "com.phicomm.speaker.productiontest",
    "com.phicomm.speaker.bugreport"
)
foreach ($hp in $HidePkgs) {
    & adb -s $Target shell "/system/bin/pm hide $hp" 2>&1 | Out-Null
}

Write-Host "[3/6] Pushing $ApkPath -> $RemoteApk ..."
$pushOut = & adb -s $Target push $ApkPath $RemoteApk 2>&1 | Out-String
Write-Host $pushOut.Trim()
if ($LASTEXITCODE -ne 0) {
    Write-Error "Failed to push APK"
    exit 1
}

Write-Host "[4/6] Starting detached pm install -r ..."
& adb connect $Target 2>&1 | Out-Null
& adb -s $Target wait-for-device 2>&1 | Out-Null
$startOut = & adb -s $Target shell "rm -f $RemoteLog; trap '' HUP; pm install -r $RemoteApk < /dev/null > $RemoteLog 2>&1 &" 2>&1 | Out-String
if ($startOut -match "error: closed|device .* not found|offline") {
    & adb disconnect $Target 2>&1 | Out-Null
    & adb connect $Target 2>&1 | Out-Null
    & adb -s $Target wait-for-device 2>&1 | Out-Null
    & adb -s $Target shell "rm -f $RemoteLog; trap '' HUP; pm install -r $RemoteApk < /dev/null > $RemoteLog 2>&1 &" 2>&1 | Out-Null
}

Write-Host "[5/6] Polling $RemoteLog (every 5s, max 45s) ..."
$installOut = ""
for ($elapsed = 0; $elapsed -lt 45; $elapsed += 5) {
    Start-Sleep -Seconds 5
    $logOut = & adb -s $Target shell "cat $RemoteLog" 2>&1 | Out-String
    if ($logOut -match "error: closed|device .* not found|offline") {
        & adb connect $Target 2>&1 | Out-Null
        & adb -s $Target wait-for-device 2>&1 | Out-Null
        $logOut = & adb -s $Target shell "cat $RemoteLog" 2>&1 | Out-String
    }
    $installOut = $logOut.Trim()
    if ($installOut -match "Success" -or $installOut -match "Failure") {
        break
    }
    Write-Host "  ... waiting ($($elapsed + 5)s)"
}

Write-Host "Install log: $installOut"

if ($installOut -match "INSTALL_FAILED_UPDATE_INCOMPATIBLE") {
    Write-Warning "Signature mismatch detected (INSTALL_FAILED_UPDATE_INCOMPATIBLE). Uninstalling $Pkg and retrying..."
    & adb -s $Target uninstall $Pkg 2>&1 | Out-String | Write-Host
    & adb -s $Target shell "rm -f $RemoteLog; trap '' HUP; pm install -r $RemoteApk < /dev/null > $RemoteLog 2>&1 &" 2>&1 | Out-Null
    $installOut = ""
    for ($elapsed = 0; $elapsed -lt 45; $elapsed += 5) {
        Start-Sleep -Seconds 5
        $logOut = & adb -s $Target shell "cat $RemoteLog" 2>&1 | Out-String
        $installOut = $logOut.Trim()
        if ($installOut -match "Success" -or $installOut -match "Failure") {
            break
        }
    }
    Write-Host "Retry install log: $installOut"
}

& adb -s $Target shell "rm -f $RemoteApk $RemoteLog" 2>&1 | Out-Null

if ($installOut -notmatch "Success") {
    Write-Error "APK installation failed: $installOut"
    exit 1
}

if ($Reboot) {
    Write-Host "[6/6] Activating $Pkg & rebooting R1 speaker ($Target) ..."
    & adb -s $Target shell "am start -n $Pkg/.MainActivity" 2>&1 | Out-Null
    & adb -s $Target reboot 2>&1 | Out-String | Write-Host
    Write-Host "Waiting 25s for speaker to boot..."
    Start-Sleep -Seconds 25
    $webOk = $false
    for ($elapsed = 0; $elapsed -lt 45; $elapsed += 3) {
        try {
            $resp = Invoke-WebRequest -Uri "http://${Ip}:8081" -UseBasicParsing -TimeoutSec 3 -ErrorAction Stop
            if ($resp.StatusCode -eq 200) {
                $webOk = $true
                break
            }
        } catch {
        }
        Write-Host "  ... waiting for WebUI (${elapsed}s/45s)"
        Start-Sleep -Seconds 3
    }
    if ($webOk) {
        Write-Host "Speaker rebooted and BootReceiver started WebUI successfully (200 OK)!"
    } else {
        Write-Warning "WebUI did not respond within 45s after reboot."
    }
} else {
    Write-Host "[6/6] Restarting $Pkg ..."
    & adb -s $Target shell "am force-stop $Pkg; am start -n $Pkg/.MainActivity" 2>&1 | Out-String | Write-Host
    Start-Sleep -Seconds 2
}

Write-Host "Deploy complete!"
Write-Host "WebUI: http://${Ip}:8081"