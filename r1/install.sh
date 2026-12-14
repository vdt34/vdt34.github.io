#!/bin/sh
# =================================================================
# BỘ CÀI ĐẶT PHICOMM R1 SIÊU TỐC - iSH (iPHONE) / LINUX / ANDROID / MACOS
# Đồng bộ chuẩn xác 100% theo install.ps1 (install_src.ps1)
# Hỗ trợ WiFi AP, Cài đặt qua AP Mode, Cài đặt qua LAN, Quét loa, ADB ổn định
# =================================================================

USER_IP=""
ASSUME_YES=""
R1_DRYRUN="${R1_DRYRUN:-0}"
RUN_WIFI_CLI=""
RUN_SCAN_CLI=""
RUN_AIONLY_CLI=""
RUN_CLEAN_CLI=""

SCRIPT_DIR=$(cd "$(dirname -- "$0")" 2>/dev/null && pwd)
[ -z "$SCRIPT_DIR" ] && SCRIPT_DIR="."
CACHE_DIR="/tmp/r1_cache"
BASE_URL="${NABU_R1_BASE:-https://vdt34.github.io/r1}"

while [ $# -gt 0 ]; do
    case "$1" in
        192.168.43.1|192.168.43.1:*)
            USER_IP="192.168.43.1"
            ;;
        -Ip|--ip|-ip)
            shift
            [ $# -gt 0 ] && USER_IP="$1"
            ;;
        [0-9]*.[0-9]*.[0-9]*.[0-9]*:[0-9]*|[0-9]*.[0-9]*.[0-9]*.[0-9]*)
            USER_IP="$1"
            ;;
        -Yes|-y|--yes|-yes)
            ASSUME_YES=1
            ;;
        -DryRun|--dry-run|-dryrun)
            R1_DRYRUN=1
            ;;
        -Wifi|--wifi|-wifi)
            RUN_WIFI_CLI=1
            ;;
        -Scan|--scan|-scan)
            RUN_SCAN_CLI=1
            ;;
        -Clean|--clean|-clean)
            RUN_CLEAN_CLI=1
            ;;
        -Update|--update|-update|-AiOnly|--ai-only|-aionly|-ai)
            RUN_AIONLY_CLI=1
            ;;
        -LocalDir|--local-dir)
            shift
            [ $# -gt 0 ] && SCRIPT_DIR="$1"
            ;;
        -ApkBase|--apk-base)
            shift
            [ $# -gt 0 ] && BASE_URL="$1"
            ;;
    esac
    shift
done

# ------------------------------------------------------------------------------
# TIỆN ÍCH GIAO DIỆN & THANH TIẾN TRÌNH
# ------------------------------------------------------------------------------
C_RESET=""
C_CYAN=""
C_GREEN=""
C_YELLOW=""
C_RED=""
C_GRAY=""
if [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
    C_RESET=$(printf '[0m')
    C_CYAN=$(printf '[36m')
    C_GREEN=$(printf '[32m')
    C_YELLOW=$(printf '[33m')
    C_RED=$(printf '[31m')
    C_GRAY=$(printf '[90m')
fi

read_r1_input() {
    prompt="$1"
    default_val="$2"
    if [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ]; then
        echo "$default_val"
        return
    fi
    if [ -w /dev/tty ]; then
        printf "%s" "$prompt" > /dev/tty
    else
        printf "%s" "$prompt" >&2
    fi
    val=""
    if [ -r /dev/tty ]; then
        read -r val < /dev/tty 2>/dev/null || val=""
    elif [ -t 0 ]; then
        read -r val 2>/dev/null || val=""
    else
        read -r val 2>/dev/null || val=""
    fi
    val=$(printf '%s' "$val" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -z "$val" ] && val="$default_val"
    echo "$val"
}

set_r1_install_progress() {
    percent="$1"
    status="$2"
    [ -t 1 ] || return 0
    filled=$((percent / 4))
    empty=$((25 - filled))
    bar=""
    i=0
    while [ "$i" -lt "$filled" ]; do bar="${bar}█"; i=$((i + 1)); done
    i=0
    while [ "$i" -lt "$empty" ]; do bar="${bar}░"; i=$((i + 1)); done
    if [ "$R1_PROGRESS_ACTIVE" = "1" ]; then
        printf '[2A
[J'
    fi
    printf '[?7l%s   %s%s\n' "$C_CYAN" "$status" "$C_RESET"
    printf '%s   [%s] %3s%%%s[?7h\n' "$C_CYAN" "$bar" "$percent" "$C_RESET"
    R1_PROGRESS_ACTIVE=1
}

complete_r1_install_progress() {
    if [ -t 1 ] && [ "$R1_PROGRESS_ACTIVE" = "1" ]; then
        printf '[2A
[J'
        R1_PROGRESS_ACTIVE=""
    fi
}

wait_r1_speaker_boot() {
    serial="$1"
    attempts="${2:-45}"
    try=1
    while [ "$try" -le "$attempts" ]; do
        adb connect "$serial" >/dev/null 2>&1 || true
        state=$(adb -s "$serial" get-state 2>/dev/null | tr -d ' \r\n')
        if [ "$state" = "device" ]; then
            boot_state=$(adb -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d ' \r\n')
            if [ "$boot_state" = "1" ]; then
                return 0
            fi
        fi
        set_r1_install_progress 98 "Đang chờ loa khởi động lại ($try/$attempts)"
        sleep 2
        try=$((try + 1))
    done
    return 1
}

find_python() {
    if command -v python3 >/dev/null 2>&1 && python3 -c "import socket" >/dev/null 2>&1; then
        echo "python3"
    elif command -v python >/dev/null 2>&1 && python -c "import socket" >/dev/null 2>&1; then
        echo "python"
    else
        echo ""
    fi
}
PY_BIN=$(find_python)

test_r1_tcp_port() {
    thost="$1"
    tport="$2"
    tsec="${3:-1}"
    if [ -n "$PY_BIN" ]; then
        "$PY_BIN" - "$thost" "$tport" "$tsec" << 'EOF' >/dev/null 2>&1
import socket, sys
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(float(sys.argv[3]))
    rc = s.connect_ex((sys.argv[1], int(sys.argv[2])))
    s.close()
    sys.exit(0 if rc == 0 else 1)
except Exception:
    sys.exit(1)
EOF
        return $?
    fi
    if command -v nc >/dev/null 2>&1; then
        nc -z -w "$tsec" "$thost" "$tport" </dev/null >/dev/null 2>&1
        return $?
    fi
    if command -v curl >/dev/null 2>&1; then
        curl -s -m "$tsec" --connect-timeout "$tsec" -o /dev/null "http://$thost:$tport/" </dev/null 2>/dev/null
        rc=$?
        case "$rc" in 0|1|52|56) return 0 ;; esac
    fi
    return 1
}

# ------------------------------------------------------------------------------
# 1. ĐẢM BẢO CÔNG CỤ (CURL / ADB)
# ------------------------------------------------------------------------------
setup_tools() {
    mkdir -p "$HOME/.android" "$CACHE_DIR" 2>/dev/null || true
    [ "$R1_DRYRUN" = "1" ] && return 0

    if ! command -v curl >/dev/null 2>&1; then
        echo ">> Đang cài đặt curl..."
        if command -v apk >/dev/null 2>&1; then
            apk add --no-cache curl >/dev/null 2>&1 || true
        elif command -v pkg >/dev/null 2>&1; then
            pkg install -y curl >/dev/null 2>&1 || true
        elif command -v apt-get >/dev/null 2>&1; then
            apt-get update -y >/dev/null 2>&1 && apt-get install -y curl >/dev/null 2>&1 || true
        fi
    fi

    if ! command -v adb >/dev/null 2>&1 || ! command -v nc >/dev/null 2>&1; then
        if command -v apk >/dev/null 2>&1; then
            if [ -f /etc/apk/repositories ]; then
                sed -i 's/^#\(.*\/community\)/\1/' /etc/apk/repositories 2>/dev/null || true
            fi
            apk update >/dev/null 2>&1 || true
            apk add --no-cache android-tools netcat-openbsd >/dev/null 2>&1 || apk add --no-cache android-tools >/dev/null 2>&1 || true
        elif command -v pkg >/dev/null 2>&1; then
            pkg install -y android-tools netcat-openbsd >/dev/null 2>&1 || true
        elif command -v apt-get >/dev/null 2>&1; then
            apt-get update -y >/dev/null 2>&1 && apt-get install -y adb netcat >/dev/null 2>&1 || true
        fi
    fi
}

ensure_adb() {
    [ "$R1_DRYRUN" = "1" ] && return 0
    if command -v adb >/dev/null 2>&1; then
        return 0
    fi
    setup_tools
    if command -v adb >/dev/null 2>&1; then
        return 0
    fi
    printf '%s>> [LỖI] Không tìm thấy công cụ adb trên hệ thống.%s\n' "$C_RED" "$C_RESET"
    return 1
}

# ------------------------------------------------------------------------------
# 2. ĐÁNH THỨC ADB LOA R1
# ------------------------------------------------------------------------------
revive_speaker() {
    tip="$1"
    [ -z "$tip" ] && return 1
    [ "$R1_DRYRUN" = "1" ] && return 0

    if [ -n "$PY_BIN" ]; then
        "$PY_BIN" - "$tip" << 'EOF' >/dev/null 2>&1 || true
import sys, socket, base64, os, time
ip = sys.argv[1]
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(1.2)
    if s.connect_ex((ip, 8080)) == 0:
        key = base64.b64encode(os.urandom(16)).decode()
        req = (
            f"GET / HTTP/1.1
"
            f"Host: {ip}:8080
"
            f"Upgrade: websocket
"
            f"Connection: Upgrade
"
            f"Sec-WebSocket-Key: {key}
"
            f"Sec-WebSocket-Version: 13

"
        )
        s.sendall(req.encode())
        resp = s.recv(1024)
        if b"101" in resp:
            payload = b'{"type":"shell","type_id":"myshell","shell":"setprop service.adb.tcp.port 5555; stop adbd; start adbd"}'
            mask = os.urandom(4)
            length = len(payload)
            header = bytearray([0x81, 0x80 | length]) + mask
            masked = bytearray(payload[i] ^ mask[i % 4] for i in range(length))
            s.sendall(header + masked)
            time.sleep(0.2)
    s.close()
except Exception:
    pass
EOF
        return 0
    fi

    if command -v nc >/dev/null 2>&1; then
        (
            printf 'GET / HTTP/1.1
Host: %s:8080
Upgrade: websocket
Connection: Upgrade
Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==
Sec-WebSocket-Version: 13

' "$tip"
            sleep 1
            printf '\201\347\000\000\000\000{"type":"shell","type_id":"myshell","shell":"setprop service.adb.tcp.port 5555; stop adbd; start adbd"}'
            sleep 1
        ) | nc -w 1 "$tip" 8080 >/dev/null 2>&1 || true
    fi

    if command -v curl >/dev/null 2>&1; then
        curl -s -m 1 --connect-timeout 1 "http://$tip:8080/" >/dev/null 2>&1 || true
        curl -s -m 1 --connect-timeout 1 "http://$tip:8081/" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O- --timeout=1 "http://$tip:8080/" >/dev/null 2>&1 || true
        wget -q -O- --timeout=1 "http://$tip:8081/" >/dev/null 2>&1 || true
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 3. CẤU HÌNH WIFI (HỖ TRỢ CỔNG 8081 VÀ 8089)
# ------------------------------------------------------------------------------
send_wifi_config() {
    target_ip="$1"
    ssid="$2"
    pass="$3"
    secure="$4"
    [ -z "$secure" ] && secure="WPA"

    esc_ssid=$(printf '%s' "$ssid" | sed 's/\\/\\\\/g; s/"/\\"/g')
    esc_pass=$(printf '%s' "$pass" | sed 's/\\/\\\\/g; s/"/\\"/g')
    payload="{\"ssid\":\"$esc_ssid\",\"secure\":\"$secure\",\"password\":\"$esc_pass\",\"mac\":\"\"}"

    if [ "$R1_DRYRUN" = "1" ]; then
        printf '%s   [DRY-RUN] Đã gửi cấu hình WiFi SSID='\''%s'\'' tới http://%s:8081 & 8089%s\n' "$C_YELLOW" "$ssid" "$target_ip" "$C_RESET"
        return 0
    fi

    target_ports=""
    if test_r1_tcp_port "$target_ip" 8081 2; then
        target_ports="8081"
    fi
    if test_r1_tcp_port "$target_ip" 8989 2; then
        target_ports="$target_ports 8989"
    fi
    if test_r1_tcp_port "$target_ip" 8089 2; then
        target_ports="$target_ports 8089"
    fi
    [ -z "$target_ports" ] && target_ports="8081 8989 8089"

    for p in $target_ports; do
        printf '%s>> Đang gửi cấu hình tới http://%s:%s/api/configwifi...%s\n' "$C_CYAN" "$target_ip" "$p" "$C_RESET"
        resp=""
        if command -v curl >/dev/null 2>&1; then
            resp=$(curl -s -m 6 -X POST "http://$target_ip:$p/api/configwifi" \
                 -H "Content-Type: application/json" \
                 -d "$payload" 2>/dev/null || true)
        elif command -v wget >/dev/null 2>&1; then
            resp=$(wget -q -O- --timeout=6 --header="Content-Type: application/json" \
                 --post-data="$payload" "http://$target_ip:$p/api/configwifi" 2>/dev/null || true)
        fi
        if printf '%s' "$resp" | grep -qi 'success.*true'; then
            printf '%s   [OK] Loa đã xác nhận lưu cấu hình WiFi qua cổng %s!%s\n' "$C_GREEN" "$p" "$C_RESET"
            break
        fi
    done
    return 0
}

run_wifi_config() {
    from_ap_install="${1:-0}"
    echo ""
    printf '%s=============================================%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CẤU HÌNH WIFI CHO LOA (CHẾ ĐỘ AP 192.168.43.1)%s\n' "$C_YELLOW" "$C_RESET"
    printf '%s=============================================%s\n' "$C_CYAN" "$C_RESET"

    if [ "$from_ap_install" != "1" ]; then
        # Nếu chưa có file APK cục bộ/cache thì tải sẵn lúc máy/điện thoại còn Internet
        if [ "$R1_DRYRUN" != "1" ]; then
            pre_local=$(get_local_ai_apk 2>/dev/null || true)
            pre_cache="$CACHE_DIR/ai-box-plus-app.apk"
            if [ -z "$pre_local" ] && [ ! -s "$pre_cache" ]; then
                printf '%s>> Đang tải sẵn AI-Box Plus (khi còn Internet) để mở cổng WiFi 8081...%s\n' "$C_CYAN" "$C_RESET"
                ensure_apk 0 >/dev/null 2>&1 || true
            fi
        fi

        echo " Hướng dẫn chuẩn bị:"
        echo "  1. Loa vừa reset sẽ phát mạng WiFi 'Phicomm_R1_xxxx'."
        echo "  2. Trên Điện thoại / Máy tính: Vào Cài đặt WiFi -> Kết nối 'Phicomm_R1_xxxx'."
        printf '%s=============================================%s\n' "$C_CYAN" "$C_RESET"

        if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
            read_r1_input "Nhấn Enter khi đã kết nối WiFi của loa: " "" >/dev/null || true
        fi
    fi

    echo ""
    printf '%s>> Đang kiểm tra kết nối tới loa (192.168.43.1:8081 / 8989 / 8089)...%s\n' "$C_CYAN" "$C_RESET"
    port_8081_open=0
    port_8089_open=0
    if test_r1_tcp_port "192.168.43.1" 8081 2; then
        port_8081_open=1
    fi
    if test_r1_tcp_port "192.168.43.1" 8989 2 || test_r1_tcp_port "192.168.43.1" 8089 2; then
        port_8089_open=1
    fi

    if [ "$port_8081_open" = "1" ]; then
        printf '%s   [OK] Đã kết nối API loa qua cổng 8081 (AIBoxPlus).%s\n' "$C_GREEN" "$C_RESET"
    else
        if [ "$R1_DRYRUN" != "1" ]; then
            printf '%s   [LƯU Ý] Loa chưa mở cổng cấu hình WiFi 8081 (chưa cài AI-Box Plus hoặc app chưa chạy).%s\n' "$C_YELLOW" "$C_RESET"
            boot_ans="y"
            [ "$ASSUME_YES" != "1" ] && boot_ans=$(read_r1_input "   Tự động cài nhanh AI-Box Plus qua ADB (192.168.43.1) để mở cổng 8081 ngay? [Y/n]: " "y")
            case "$(printf '%s' "$boot_ans" | tr '[:upper:]' '[:lower:]')" in
                "n"|"no") ;;
                *)
                    if ensure_adb; then
                        ap_serial="192.168.43.1:5555"
                        if robust_adb_connect "$ap_serial" "192.168.43.1"; then
                            apk_src=""
                            local_ai_cand=$(get_local_ai_apk 2>/dev/null || true)
                            if [ -n "$local_ai_cand" ] && [ -s "$local_ai_cand" ]; then
                                apk_src="$local_ai_cand"
                            elif [ -s "$CACHE_DIR/ai-box-plus-app.apk" ]; then
                                apk_src="$CACHE_DIR/ai-box-plus-app.apk"
                            fi
                            if [ -n "$apk_src" ] && [ -s "$apk_src" ]; then
                                printf '%s>> Đang cài nhanh AI-Box Plus từ %s...%s\n' "$C_CYAN" "$(basename "$apk_src")" "$C_RESET"
                                adb -s "$ap_serial" shell "settings put secure install_non_market_apps 1 2>/dev/null" </dev/null >/dev/null 2>&1 || true
                                if adb -s "$ap_serial" push "$apk_src" "/data/local/tmp/ai-box-plus-app.apk" </dev/null >/dev/null 2>&1; then
                                    SERIAL="$ap_serial"
                                    if invoke_adb_install_step 1 -s "$ap_serial" shell /system/bin/pm install -r /data/local/tmp/ai-box-plus-app.apk; then
                                        adb -s "$ap_serial" shell "rm -f /data/local/tmp/ai-box-plus-app.apk 2>/dev/null" </dev/null >/dev/null 2>&1 || true
                                        st_now=$(adb -s "$ap_serial" get-state 2>/dev/null | tr -d ' \r\n')
                                        [ "$st_now" != "device" ] && robust_adb_connect "$ap_serial" "192.168.43.1" >/dev/null 2>&1 || true
                                        adb -s "$ap_serial" shell monkey -p info.dourok.voicebot -c android.intent.category.LAUNCHER 1 </dev/null >/dev/null 2>&1 || true
                                        adb -s "$ap_serial" shell am start -n info.dourok.voicebot/info.dourok.voicebot.java.activities.MainActivity </dev/null >/dev/null 2>&1 || true
                                        printf '%s>> Đang chờ cổng cấu hình WiFi 8081 khởi động...%s\n' "$C_CYAN" "$C_RESET"
                                        w_ap=1
                                        while [ "$w_ap" -le 8 ]; do
                                            sleep 2
                                            if test_r1_tcp_port "192.168.43.1" 8081 1; then
                                                port_8081_open=1
                                                printf '%s   [OK] Cổng 8081 (AI-Box Plus) đã sẵn sàng!%s\n' "$C_GREEN" "$C_RESET"
                                                break
                                            fi
                                            adb -s "$ap_serial" shell monkey -p info.dourok.voicebot -c android.intent.category.LAUNCHER 1 </dev/null >/dev/null 2>&1 || true
                                            w_ap=$((w_ap + 1))
                                        done
                                    fi
                                fi
                            else
                                printf '%s   [LỖI] Không thấy file APK cục bộ/cache. Hãy chạy lại lúc có mạng trước để tải sẵn APK.%s\n' "$C_RED" "$C_RESET"
                            fi
                            adb disconnect "$ap_serial" >/dev/null 2>&1 || true
                        else
                            printf '%s   [LỖI] Không kết nối được ADB tới 192.168.43.1:5555.%s\n' "$C_RED" "$C_RESET"
                        fi
                    fi
                    ;;
            esac
            if [ "$port_8081_open" != "1" ] && [ "$port_8089_open" != "1" ] && [ "$ASSUME_YES" != "1" ]; then
                cont=$(read_r1_input "   Vẫn tiếp tục gửi cấu hình WiFi? [y/N]: " "n")
                case "$(printf '%s' "$cont" | tr '[:upper:]' '[:lower:]')" in
                    "y"|"yes") ;;
                    *) return 1 ;;
                esac
            fi
        fi
    fi

    ssid=""
    pass=""
    secure="WPA"

    if [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ]; then
        ssid="MyWiFi"
        pass="12345678"
    else
        scanned_count=0
        scan_file="/tmp/r1_cache/scanned_wifi.txt"
        mkdir -p "/tmp/r1_cache" 2>/dev/null || true
        rm -f "$scan_file" 2>/dev/null || true

        if [ "$port_8081_open" = "1" ] && [ "$from_ap_install" != "1" ]; then
            printf '\n%s>> Đang quét các mạng WiFi xung quanh loa...%s\n' "$C_CYAN" "$C_RESET"
            raw_scan=""
            scan_attempt=1
            while [ "$scan_attempt" -le 3 ]; do
                if command -v curl >/dev/null 2>&1; then
                    raw_scan=$(curl -s -m 4 "http://192.168.43.1:8081/api/getwifilist" 2>/dev/null || true)
                elif command -v wget >/dev/null 2>&1; then
                    raw_scan=$(wget -q -O- --timeout=4 "http://192.168.43.1:8081/api/getwifilist" 2>/dev/null || true)
                fi
                # Nếu đã có dữ liệu mạng (chứa "ssid":)
                case "$raw_scan" in
                    *'"ssid":'*) break ;;
                esac
                sleep 1
                scan_attempt=$((scan_attempt + 1))
            done

            if [ -n "$raw_scan" ]; then
                py_cmd=$(find_python)
                if [ -n "$py_cmd" ]; then
                    "$py_cmd" -c '
import sys, json
try:
    data = json.loads(sys.argv[1])
    nets = data.get("networks", [])
    seen = set()
    uniq = []
    for n in nets:
        s = (n.get("ssid") or "").strip()
        if s and s not in seen:
            seen.add(s)
            uniq.append((s, n.get("level", -100), bool(n.get("is_secure", True))))
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        for s, lvl, sec in uniq[:15]:
            f.write(f"{s}\t{lvl}\t{sec}\n")
except Exception:
    pass
' "$raw_scan" "$scan_file" 2>/dev/null || true
                fi

                # Fallback AWK thuần POSIX nếu máy không có Python hoặc Python chưa ghi được file
                if [ ! -s "$scan_file" ] && command -v awk >/dev/null 2>&1; then
                    printf '%s\n' "$raw_scan" | awk -F'"ssid":"' '
{
    for (i = 2; i <= NF; i++) {
        split($i, a, "\"");
        s = a[1];
        if (s == "") continue;
        lvl = -100;
        if (match($i, /"level":-?[0-9]+/)) {
            substr_lvl = substr($i, RSTART, RLENGTH);
            split(substr_lvl, b, ":");
            lvl = b[2] + 0;
        }
        sec = "True";
        if (match($i, /"is_secure":(true|false)/)) {
            substr_sec = substr($i, RSTART, RLENGTH);
            split(substr_sec, c, ":");
            if (c[2] == "false") sec = "False";
        }
        if (!(s in seen)) {
            seen[s] = 1;
            order[++count] = s;
            levels[s] = lvl;
            secures[s] = sec;
        } else if (lvl > levels[s]) {
            levels[s] = lvl;
        }
    }
}
END {
    for (j = 1; j <= count && j <= 15; j++) {
        name = order[j];
        print name "\t" levels[name] "\t" secures[name];
    }
}
' > "$scan_file" 2>/dev/null || true
                fi
            fi
        fi

        if [ -s "$scan_file" ]; then
            scanned_count=$(wc -l < "$scan_file" | tr -d ' ')
            printf '%s>> Tìm thấy %s mạng WiFi xung quanh loa:%s\n' "$C_GREEN" "$scanned_count" "$C_RESET"
            printf '%s----------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
            idx=1
            while IFS="$(printf '\t')" read -r net_ssid net_level net_sec || [ -n "$net_ssid" ]; do
                [ -z "$net_ssid" ] && continue
                sec_text="Khóa"
                [ "$net_sec" = "False" ] && sec_text="Mở"
                printf '  [%2d] %-28s (%s dBm) [%s]\n' "$idx" "$net_ssid" "$net_level" "$sec_text"
                idx=$((idx + 1))
            done < "$scan_file"
            printf '  [ 0] Nhập tên WiFi thủ công (nếu WiFi bị ẩn)\n'
            printf '%s----------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"

            pick=$(read_r1_input ">> Chọn số thứ tự WiFi (1-$scanned_count) hoặc 0 để tự nhập [Mặc định: 1]: " "1")
            pick=$(printf '%s' "$pick" | tr -d ' ')
            if [ "$pick" -ge 1 ] 2>/dev/null && [ "$pick" -le "$scanned_count" ] 2>/dev/null; then
                line_picked=$(sed -n "${pick}p" "$scan_file")
                ssid=$(printf '%s' "$line_picked" | cut -f1)
                sec_val=$(printf '%s' "$line_picked" | cut -f3)
                if [ "$sec_val" = "False" ]; then
                    secure="INSECURE"
                else
                    secure="WPA"
                fi
                printf '%s   -> Đã chọn mạng: %s (%s)%s\n' "$C_GREEN" "$ssid" "$secure" "$C_RESET"
            fi
        fi

        while [ -z "$ssid" ]; do
            echo ""
            echo "Nhập thông tin mạng WiFi nhà để loa kết nối (2.4GHz):"
            printf '%s----------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
            ssid=$(read_r1_input ">> Tên WiFi nhà (SSID, phân biệt HOA/thường): " "")
            if [ -z "$ssid" ]; then
                printf '%s   [!] Tên WiFi không được để trống!%s\n' "$C_YELLOW" "$C_RESET"
            fi
        done

        if [ "$secure" = "INSECURE" ]; then
            echo "   -> Mạng không có mật khẩu (INSECURE)"
            pass=""
        else
            pass=$(read_r1_input ">> Mật khẩu WiFi (nhấn Enter nếu WiFi không có pass): " "")
            if [ -z "$pass" ]; then
                secure="INSECURE"
                echo "   -> Chế độ WiFi không mật khẩu (INSECURE)"
            else
                pass_len=$(printf '%s' "$pass" | wc -c)
                if [ "$pass_len" -lt 8 ]; then
                    printf '%s   [!] CẢNH BÁO: Mật khẩu WiFi thông thường từ 8 ký tự trở lên!%s\n' "$C_YELLOW" "$C_RESET"
                fi
            fi
        fi
    fi

    echo ""
    send_wifi_config "192.168.43.1" "$ssid" "$pass" "$secure"

    echo ""
    printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"
    printf '%s            ĐÃ GỬI CẤU HÌNH WIFI CHO LOA!                 %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"
    printf '  1. Loa đang kết nối vào mạng WiFi '\''%s'\''.\n' "$ssid"
    printf '%s  2. Đang chờ loa nhận địa chỉ IP từ router (khoảng 10-15 giây)...%s\n' "$C_CYAN" "$C_RESET"
    printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"

    if [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ]; then
        return 0
    fi

    sec=10
    while [ "$sec" -ge 1 ]; do
        printf '\r>> Đang chờ loa nhận IP... còn %2d giây   ' "$sec"
        sleep 1
        sec=$((sec - 1))
    done
    printf '\r>> Đã chờ xong, bắt đầu kiểm tra IP mới của loa...          \n'

    found_ip=""
    reboot_serial=""
    if ensure_adb >/dev/null 2>&1; then
        if test_r1_tcp_port "192.168.43.1" 5555 1; then
            adb connect "192.168.43.1:5555" >/dev/null 2>&1 || true
            ap_dhcp_ip=$(adb -s "192.168.43.1:5555" shell getprop dhcp.wlan0.ipaddress </dev/null 2>/dev/null | tr -d ' \r\n')
            adb disconnect "192.168.43.1:5555" >/dev/null 2>&1 || true
            if printf '%s' "$ap_dhcp_ip" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' && [ "$ap_dhcp_ip" != "192.168.43.1" ]; then
                found_ip="$ap_dhcp_ip"
                reboot_serial="192.168.43.1:5555"
                printf '%s   [OK] Loa đã nhận IP WiFi nhà: %s%s\n' "$C_GREEN" "$found_ip" "$C_RESET"
            fi
        fi
    fi

    if [ -z "$found_ip" ]; then
        echo ""
        printf '%s>> Hãy chuyển Điện thoại / Máy tính về lại mạng WiFi nhà '\''%s'\'' (cùng mạng với loa).%s\n' "$C_YELLOW" "$ssid" "$C_RESET"
        read_r1_input "   Nhấn Enter khi đã vào lại WiFi nhà để quét tìm IP loa: " "" >/dev/null || true
        sleep 3
        lan_try=1
        while [ "$lan_try" -le 3 ]; do
            printf '%s>> Đang quét tìm IP loa trong mạng LAN (lần %d/3)...%s\n' "$C_CYAN" "$lan_try" "$C_RESET"
            scan_speaker_ip
            if [ "$TOTAL_FOUND" -gt 0 ] && [ -s "$scan_tmp/ips.txt" ]; then
                found_ip=$(head -n 1 "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
                rm -rf "$scan_tmp" 2>/dev/null || true
                [ -n "$found_ip" ] && reboot_serial="${found_ip}:5555" && break
            fi
            rm -rf "$scan_tmp" 2>/dev/null || true
            [ "$lan_try" -lt 3 ] && printf '%s   Chưa thấy loa, chờ thêm 5 giây rồi quét lại...%s\n' "$C_YELLOW" "$C_RESET" && sleep 5
            lan_try=$((lan_try + 1))
        done
    fi

    echo ""
    if [ -n "$found_ip" ]; then
        printf '%s==========================================================%s\n' "$C_GREEN" "$C_RESET"
        printf '%s   [OK] ĐÃ TÌM THẤY IP MỚI CỦA LOA: %s%s\n' "$C_YELLOW" "$found_ip" "$C_RESET"
        printf '%s==========================================================%s\n' "$C_GREEN" "$C_RESET"
        rb_ans=$(read_r1_input "Nhấn Enter để KHỞI ĐỘNG LẠI loa ($found_ip) và quay lại menu chính (gõ 'n' để bỏ qua): " "y")
        case "$(printf '%s' "$rb_ans" | tr '[:upper:]' '[:lower:]')" in
            "n"|"no") ;;
            *)
                if ensure_adb >/dev/null 2>&1; then
                    target_ser="${reboot_serial:-${found_ip}:5555}"
                    adb connect "$target_ser" >/dev/null 2>&1 || true
                    adb -s "$target_ser" reboot </dev/null >/dev/null 2>&1 || true
                    sleep 1
                    adb disconnect "$target_ser" >/dev/null 2>&1 || true
                    printf '%s>> Đã gửi lệnh khởi động lại loa (%s)!%s\n' "$C_GREEN" "$found_ip" "$C_RESET"
                fi
                ;;
        esac
    else
        printf '%s>> [CẢNH BÁO] Chưa quét thấy IP loa. Hãy chờ thêm vài giây rồi dùng mục [4] để quét lại.%s\n' "$C_YELLOW" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu chính: " "" >/dev/null || true
    fi
    return 0
}
# ------------------------------------------------------------------------------
# 4. DÒ MẠNG & QUÉT TÌM IP LOA (CỔNG 5555 / 8080)
# ------------------------------------------------------------------------------
decode_proc_hex_ip() {
    hex_ip="$1"
    [ "${#hex_ip}" -eq 8 ] || return 1
    b1=$(printf '%d' "0x$(printf '%s' "$hex_ip" | cut -c 7-8)" 2>/dev/null)
    b2=$(printf '%d' "0x$(printf '%s' "$hex_ip" | cut -c 5-6)" 2>/dev/null)
    b3=$(printf '%d' "0x$(printf '%s' "$hex_ip" | cut -c 3-4)" 2>/dev/null)
    if [ -n "$b1" ] && [ -n "$b2" ] && [ -n "$b3" ] && [ "$b1" != "127" ] && [ "$b1" != "0" ] && [ "$b1" != "169" ]; then
        echo "${b1}.${b2}.${b3}"
        return 0
    fi
    return 1
}

detect_subnet() {
    sub=""
    if command -v curl >/dev/null 2>&1; then
        lip=$(curl -s -w "%{local_ip}" -o /dev/null --connect-timeout 2 --max-time 3 "http://1.1.1.1/" 2>/dev/null || true)
        if [ -n "$lip" ]; then
            sub=$(printf '%s' "$lip" | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | grep -vE '^(127\.|0\.|169\.254\.)' | awk -F'.' '{print $1"."$2"."$3}')
        fi
    fi
    if [ -z "$sub" ] && [ -n "$PY_BIN" ]; then
        sub=$("$PY_BIN" - << 'EOF' 2>/dev/null
import socket
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect(("8.8.8.8", 80))
    ip = s.getsockname()[0]
    s.close()
    p = ip.split(".")
    if len(p) == 4 and p[0] not in ("127", "0", "169"):
        print(f"{p[0]}.{p[1]}.{p[2]}")
except Exception:
    pass
EOF
)
    fi
    if [ -z "$sub" ] && command -v ip >/dev/null 2>&1; then
        sub=$(ip -4 route get 8.8.8.8 2>/dev/null | grep -oE 'src [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | awk '{print $2}' | head -n 1 | awk -F'.' '{print $1"."$2"."$3}')
    fi
    if [ -z "$sub" ] && command -v ifconfig >/dev/null 2>&1; then
        sub=$(ifconfig 2>/dev/null | grep -oE 'inet (addr:)?[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | grep -vE '^(127\.|169\.254\.)' | head -n 1 | awk -F'.' '{print $1"."$2"."$3}')
    fi
    if [ -z "$sub" ] && [ -r /proc/net/tcp ]; then
        for hex_candidate in $(awk 'NR>1 {split($2,a,":"); print a[1]}' /proc/net/tcp /proc/net/udp 2>/dev/null); do
            decoded=$(decode_proc_hex_ip "$hex_candidate")
            if [ -n "$decoded" ]; then
                sub="$decoded"
                break
            fi
        done
    fi
    [ -z "$sub" ] && sub="192.168.1"
    echo "$sub"
}

scan_single_subnet() {
    sub="$1"
    scan_tmp="$2"

    if [ -n "$PY_BIN" ]; then
        "$PY_BIN" - "$sub" << 'EOF' >> "$scan_tmp/adb_ips.txt" 2>/dev/null || true
import sys, socket
from concurrent.futures import ThreadPoolExecutor
prefix = sys.argv[1]
def probe_cand(i):
    ip = f"{prefix}.{i}"
    for port in (5555, 8080, 8081):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(0.6)
        try:
            if s.connect_ex((ip, port)) == 0:
                return (ip, port)
        except Exception:
            pass
        finally:
            try: s.close()
            except Exception: pass
    return None

with ThreadPoolExecutor(max_workers=64) as ex:
    for res in ex.map(probe_cand, range(1, 255)):
        if res:
            print(f"{res[0]}|{res[1]}")
EOF
    else
        idx=1
        while [ "$idx" -le 254 ]; do
            bend=$((idx + 19))
            [ "$bend" -gt 254 ] && bend=254
            i="$idx"
            while [ "$i" -le "$bend" ]; do
                (
                    target="${sub}.${i}"
                    if test_r1_tcp_port "$target" 5555 1; then
                        printf '%03d|%s|5555\n' "$i" "$target" >> "$scan_tmp/raw.txt"
                    elif test_r1_tcp_port "$target" 8080 1; then
                        printf '%03d|%s|8080\n' "$i" "$target" >> "$scan_tmp/raw.txt"
                    fi
                ) &
                i=$((i + 1))
            done
            wait
            idx=$((bend + 1))
        done
        if [ -f "$scan_tmp/raw.txt" ]; then
            sort -u "$scan_tmp/raw.txt" | awk -F'|' '{print $2 "|" $3}' >> "$scan_tmp/adb_ips.txt"
        fi
    fi

    # Xác thực thông tin thiết bị qua ADB getprop
    if [ -s "$scan_tmp/adb_ips.txt" ]; then
        while IFS='|' read -r cand_ip cand_port || [ -n "$cand_ip" ]; do
            cand_ip=$(printf '%s' "$cand_ip" | tr -d ' \r\n')
            cand_port=$(printf '%s' "$cand_port" | tr -d ' \r\n')
            [ -z "$cand_ip" ] && continue

            if [ "$cand_port" = "8080" ]; then
                if ! test_r1_tcp_port "$cand_ip" 5555 1; then
                    revive_speaker "$cand_ip" </dev/null >/dev/null 2>&1 || true
                    sleep 1
                fi
            fi

            test_r1_tcp_port "$cand_ip" 5555 1 || continue

            adb connect "$cand_ip:5555" </dev/null >/dev/null 2>&1 || true
            model=$(adb -s "$cand_ip:5555" shell getprop ro.product.model </dev/null 2>/dev/null | tr -d '\r\n')
            hostname=$(adb -s "$cand_ip:5555" shell getprop net.hostname </dev/null 2>/dev/null | tr -d '\r\n')
            aver=$(adb -s "$cand_ip:5555" shell getprop ro.build.version.release </dev/null 2>/dev/null | tr -d '\r\n')
            fwver=$(adb -s "$cand_ip:5555" shell getprop ro.build.version.incremental </dev/null 2>/dev/null | tr -d '\r\n')
            adb disconnect "$cand_ip:5555" </dev/null >/dev/null 2>&1 || true

            [ -z "$model" ] && model="Phicomm R1"
            [ -z "$hostname" ] && hostname="Phicomm_R1"
            [ -z "$aver" ] && aver="5.1.1"
            [ -z "$fwver" ] && fwver="Không rõ"

            # Đưa mọi thiết bị mở ADB cổng 5555 vào danh sách loa để chọn cài đặt
            printf '%s|(ADB: 5555)|%s|%s|%s|%s\n' "$cand_ip" "$hostname" "$model" "$aver" "$fwver" >> "$scan_tmp/result.txt"
        done < "$scan_tmp/adb_ips.txt"
    fi
}

scan_speaker_ip() {
    sub="$1"
    [ -z "$sub" ] && sub=$(detect_subnet)
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s         TÌM KIẾM LOA PHICOMM R1             %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '  Mạng: %s.0/24\n' "$sub"
    printf '%s  Thời gian: khoảng 15-30 giây...%s\n' "$C_GRAY" "$C_RESET"
    echo ""

    scan_tmp="/tmp/r1_scan_$$"
    rm -rf "$scan_tmp" 2>/dev/null || true
    mkdir -p "$scan_tmp"

    scan_single_subnet "$sub" "$scan_tmp"

    TOTAL_FOUND=0
    if [ -s "$scan_tmp/result.txt" ]; then
        while IFS='|' read -r ip_val port_info h_name m_name a_ver fw_ver || [ -n "$ip_val" ]; do
            ip_val=$(printf '%s' "$ip_val" | tr -d ' \r\n')
            port_info=$(printf '%s' "$port_info" | tr -d '\r\n')
            [ -z "$ip_val" ] && continue
            TOTAL_FOUND=$((TOTAL_FOUND + 1))
            echo "$ip_val" >> "$scan_tmp/ips.txt"
            echo "$ip_val $port_info" >> "$scan_tmp/display.txt"
        done < "$scan_tmp/result.txt"
    fi

    if [ "$TOTAL_FOUND" -gt 0 ]; then
        echo ""
        printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
        printf '%s              KẾT QUẢ TÌM KIẾM               %s\n' "$C_YELLOW" "$C_RESET"
        printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
        printf '%s  Tìm thấy: %s loa Phicomm R1%s\n\n' "$C_GREEN" "$TOTAL_FOUND" "$C_RESET"
        d_idx=1
        while IFS='|' read -r s_ip s_ports h_name m_name a_ver fw_ver || [ -n "$s_ip" ]; do
            s_ip=$(printf '%s' "$s_ip" | tr -d ' \r\n')
            fw_ver=$(printf '%s' "$fw_ver" | tr -d ' \r\n')
            [ -z "$s_ip" ] && continue
            printf '  [%d] Loa Phicomm R1\n' "$d_idx"
            printf '%s      IP:       %s%s\n' "$C_YELLOW" "$s_ip" "$C_RESET"
            [ -n "$h_name" ] && printf '      Hostname: %s\n' "$h_name"
            [ -n "$m_name" ] && printf '      Model:    %s\n' "$m_name"
            [ -n "$a_ver" ] && printf '      Android:  %s\n' "$a_ver"
            if [ "$fw_ver" = "3448" ]; then
                printf '%s      Firmware: %s (Mới nhất ✓)%s\n' "$C_GREEN" "$fw_ver" "$C_RESET"
            elif [ -n "$fw_ver" ] && [ "$fw_ver" -lt 3448 ] 2>/dev/null; then
                printf '%s      Firmware: %s (Bản cũ - Nên cập nhật lên 3448 tránh lỗi LED!)%s\n' "$C_YELLOW" "$fw_ver" "$C_RESET"
            elif [ -n "$fw_ver" ]; then
                printf '      Firmware: %s\n' "$fw_ver"
            fi
            echo ""
            d_idx=$((d_idx + 1))
        done < "$scan_tmp/result.txt"

        if [ -s "$scan_tmp/other.txt" ]; then
            other_cnt=$(grep -c '[0-9]' "$scan_tmp/other.txt" 2>/dev/null || echo 0)
            printf '%s  Thiết bị khác có ADB (%s):%s\n' "$C_YELLOW" "$other_cnt" "$C_RESET"
            while IFS='|' read -r o_ip o_model || [ -n "$o_ip" ]; do
                printf '%s    - %s (%s)%s\n' "$C_GRAY" "$o_ip" "$o_model" "$C_RESET"
            done < "$scan_tmp/other.txt"
            echo ""
        fi

        printf '%s---------------------------------------------%s\n' "$C_GRAY" "$C_RESET"
        printf '%s  Quét hoàn tất!%s\n' "$C_GREEN" "$C_RESET"
        printf '%s---------------------------------------------%s\n' "$C_GRAY" "$C_RESET"
    else
        echo ""
        printf '%s  Không tìm thấy loa Phicomm R1 trong mạng.%s\n' "$C_YELLOW" "$C_RESET"
    fi
}

# ------------------------------------------------------------------------------
# 5. CHUẨN BỊ VÀ DỌN DẸP FILE APK (AIBOXPLUS ALL-IN-ONE)
# ------------------------------------------------------------------------------
clean_all_cached_apks() {
    # 1. Chỉ dọn dẹp file APK tạm trên máy tính/điện thoại (giữ nguyên file Firmware OTA nếu đã cache)
    rm -f "$CACHE_DIR"/ai-box*.apk* "$CACHE_DIR"/*.apk.tmp 2>/dev/null || true
    rm -f /tmp/r1_cache/ai-box*.apk* /tmp/ai-box-plus*.apk /tmp/ai-box*.apk 2>/dev/null || true
    rm -f "$SCRIPT_DIR"/*.apk.tmp ./*.apk.tmp 2>/dev/null || true
    rm -f "$HOME"/ai-box-plus*.apk "$HOME"/ai-box*.apk 2>/dev/null || true
    if [ "$SCRIPT_DIR" = "/tmp" ] || [ "$SCRIPT_DIR" = "$HOME" ] || [ "$SCRIPT_DIR" = "." ]; then
        rm -f "$SCRIPT_DIR"/ai-box-plus-app.apk 2>/dev/null || true
    fi

    # 2. Dọn dẹp sạch toàn bộ file APK tạm và file OTA rác trên loa R1
    if [ -n "$SERIAL" ]; then
        adb -s "$SERIAL" shell "rm -f /data/local/tmp/*.apk /data/local/tmp/ai-box* /sdcard/*.apk /sdcard/Download/*.apk /sdcard/ai-box* /sdcard/incremental*.zip 2>/dev/null" >/dev/null 2>&1 || true
    fi
}

get_local_ai_apk() {
    # Chỉ tìm file APK cục bộ trong thư mục script nếu không phải thư mục tạm (/tmp) hoặc HOME
    for check_dir in "$SCRIPT_DIR"; do
        [ -n "$check_dir" ] && [ -d "$check_dir" ] || continue
        [ "$check_dir" = "/tmp" ] || [ "$check_dir" = "$HOME" ] && continue

        # 1. Tìm bản có số phiên bản cao nhất theo dạng ai-box-plus-X-Y-Z.apk (sắp xếp theo số chuẩn xác)
        best_file=$(
            for f in "$check_dir"/ai-box-plus-*-*-*.apk; do
                [ -f "$f" ] || continue
                bn=${f##*/}
                ver_key=$(printf '%s\n' "$bn" | sed -n 's/^ai-box-plus-\([0-9][0-9]*\)-\([0-9][0-9]*\)-\([0-9][0-9]*\)\.apk$/\1 \2 \3/p')
                [ -n "$ver_key" ] && printf '%s\t%s\n' "$ver_key" "$f"
            done | sort -k1,1n -k2,2n -k3,3n | tail -n 1 | cut -f2-
        )
        if [ -n "$best_file" ] && [ -f "$best_file" ]; then
            echo "$best_file"
            return 0
        fi

        # 2. Tìm file apk có tên chứa ai-box / aiboxplus / R1_ (loại trừ new_EchoService)
        for f in "$check_dir"/[aA][iI]-[bB][oO][xX]*.apk "$check_dir"/[aA][iI][bB][oO][xX]*.apk "$check_dir"/R1_*.apk; do
            [ -f "$f" ] || continue
            case "${f##*/}" in
                *EchoService*) continue ;;
            esac
            echo "$f"
            return 0
        done
    done

    return 1
}

ensure_apk() {
    force_fresh="$1"
    target_apk_name="ai-box-plus-app.apk"
    cache_file="$CACHE_DIR/$target_apk_name"

    # Khi yêu cầu tải mới (force_fresh=1), xóa sạch cache cũ để tránh cài nhầm bản lỗi cũ
    if [ "$force_fresh" = "1" ]; then
        clean_all_cached_apks
    fi
    mkdir -p "$CACHE_DIR" 2>/dev/null || true

    # 1. Kiểm tra file đã tải trong CACHE (chỉ dùng khi KHÔNG force_fresh, ví dụ bước 2 AP Mode)
    if [ "$force_fresh" != "1" ] && [ -f "$cache_file" ] && [ "$(wc -c < "$cache_file" 2>/dev/null || echo 0)" -ge 1000000 ]; then
        apk_bytes=$(wc -c < "$cache_file" 2>/dev/null | tr -d ' ')
        apk_mb=$((apk_bytes / 1048576))
        printf '%s>> [CACHE] Đã có sẵn file APK đã tải: %s (~%s MB).%s\n' "$C_GREEN" "$target_apk_name" "$apk_mb" "$C_RESET"
        return 0
    fi

    # 2. Tìm file local trước (chỉ khi không force_fresh)
    if [ "$force_fresh" != "1" ]; then
        local_ai=$(get_local_ai_apk)
        if [ -n "$local_ai" ] && [ -f "$local_ai" ]; then
            printf '%s>> [LOCAL] Đã tìm thấy file APK cục bộ: %s%s\n' "$C_GREEN" "$(basename "$local_ai")" "$C_RESET"
            if [ "$local_ai" != "$cache_file" ]; then
                cp -f "$local_ai" "$cache_file"
            fi
            return 0
        fi
    fi

    # 3. Tải bản mới nhất từ máy chủ (có timestamp chống cache)
    printf '%s>> [ONLINE] Đang kiểm tra phiên bản mới nhất từ máy chủ (%s/version.json)...%s\n' "$C_CYAN" "$BASE_URL" "$C_RESET"

    TS=$(date +%s 2>/dev/null || echo "1")
    json_raw=""
    if command -v curl >/dev/null 2>&1; then
        json_raw=$(curl -k -fsSL --connect-timeout 15 --max-time 30 "$BASE_URL/version.json?t=$TS" 2>/dev/null)
    elif command -v wget >/dev/null 2>&1; then
        json_raw=$(wget -q --no-check-certificate --timeout=30 -O - "$BASE_URL/version.json?t=$TS" 2>/dev/null)
    fi

    ai_download_url=$(printf '%s\n' "$json_raw" | sed -n 's/.*"url": *"\([^"]*\)".*/\1/p' | head -n 1)
    ai_apk_name=$(printf '%s\n' "$json_raw" | sed -n 's/.*"name": *"\([^"]*\)".*/\1/p' | head -n 1)
    ai_ver=$(printf '%s\n' "$json_raw" | sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' | head -n 1)

    if [ -z "$ai_download_url" ]; then
        printf '%s>> [LỖI] Không tìm thấy file APK cục bộ và không thể tải APK từ máy chủ.%s\n' "$C_RED" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    printf '%s>> Phiên bản mới nhất trên máy chủ: %s (v%s)%s\n' "$C_GREEN" "$ai_apk_name" "$ai_ver" "$C_RESET"
    printf '%s>> Đang tải bản mới nhất: %s...%s\n' "$C_CYAN" "$ai_download_url" "$C_RESET"

    if command -v curl >/dev/null 2>&1; then
        curl -k -fsSL --connect-timeout 20 --max-time 60 -o "$cache_file.tmp" "$ai_download_url?t=$TS" 2>/dev/null && mv -f "$cache_file.tmp" "$cache_file"
    elif command -v wget >/dev/null 2>&1; then
        wget -q --no-check-certificate --timeout=60 -O "$cache_file.tmp" "$ai_download_url?t=$TS" 2>/dev/null && mv -f "$cache_file.tmp" "$cache_file"
    fi

    if [ ! -f "$cache_file" ] || [ "$(wc -c < "$cache_file" 2>/dev/null || echo 0)" -lt 1000000 ]; then
        printf '%s>> [LỖI] Tải %s từ máy chủ thất bại.%s\n' "$C_RED" "$ai_apk_name" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 6. THỰC THI LỆNH ADB CÀI ĐẶT
# ------------------------------------------------------------------------------
invoke_adb_install_step() {
    require_success="$1"
    shift

    output=$(adb "$@" 2>&1)
    exit_code=$?
    pkg_failed=0
    if [ "$require_success" = "1" ]; then
        case "$output" in
            *Success*) pkg_failed=0 ;;
            *)
                if printf '%s\n' "$output" | grep -qi "success"; then
                    pkg_failed=0
                else
                    pkg_failed=1
                fi
                ;;
        esac
    fi

    # Xử lý khi rớt stream ADB (iSH / WiFi AP timeout khi chạy dex2oat 30-45s)
    if [ "$exit_code" -ne 0 ] || [ "$pkg_failed" -ne 0 ]; then
        if [ "$require_success" = "1" ]; then
            chk_try=1
            while [ "$chk_try" -le 10 ]; do
                sleep 3
                adb connect "$SERIAL" >/dev/null 2>&1 || true
                if adb -s "$SERIAL" shell pm path info.dourok.voicebot 2>/dev/null | grep -q "info.dourok.voicebot"; then
                    return 0
                fi
                chk_try=$((chk_try + 1))
            done
        fi

        complete_r1_install_progress
        [ -n "$output" ] && printf '%s\n' "$output"
        if [ "$exit_code" -ne 0 ]; then
            printf '%s>> [LỖI] ADB kết thúc với mã lỗi %s.%s\n' "$C_RED" "$exit_code" "$C_RESET"
        elif [ "$pkg_failed" -eq 1 ]; then
            printf '%s>> [LỖI] ADB không xác nhận cài đặt thành công.%s\n' "$C_RED" "$C_RESET"
        fi
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 7. KẾT NỐI ADB CHẮC CHẮN VÀ TỰ ĐỘNG ĐÁNH THỨC CỔNG 5555
# ------------------------------------------------------------------------------
robust_adb_connect() {
    serial="$1"
    tip="$2"

    [ "$R1_DRYRUN" = "1" ] && return 0

    adb start-server >/dev/null 2>&1 || true

    # Bước 1: Thử nhanh nếu cổng 5555 đã mở sẵn
    if test_r1_tcp_port "$tip" 5555 1; then
        adb disconnect "$serial" >/dev/null 2>&1 || true
        adb connect "$serial" >/dev/null 2>&1 || true
        sleep 1
        state=$(adb -s "$serial" get-state 2>/dev/null | tr -d ' \r\n')
        if [ "$state" = "device" ]; then
            if adb -s "$serial" shell echo 1 >/dev/null 2>&1; then
                return 0
            fi
        fi
    fi

    # Bước 2: Cổng 5555 chưa mở -> Đánh thức qua WebSocket cổng 8080
    printf '%s>> Cổng ADB 5555 chưa mở. Đang kích hoạt ADB qua WebSocket 8080...%s\n' "$C_YELLOW" "$C_RESET"
    revive_speaker "$tip"
    sleep 2

    # Bước 3: Vòng lặp chờ cổng 5555 sẵn sàng và kết nối
    try=1
    while [ "$try" -le 8 ]; do
        if test_r1_tcp_port "$tip" 5555 1; then
            adb disconnect "$serial" >/dev/null 2>&1 || true
            adb connect "$serial" >/dev/null 2>&1 || true
            sleep 1
            state=$(adb -s "$serial" get-state 2>/dev/null | tr -d ' \r\n')
            if [ "$state" = "device" ]; then
                if adb -s "$serial" shell echo 1 >/dev/null 2>&1; then
                    return 0
                fi
            fi
        fi
        sleep 1
        try=$((try + 1))
    done

    return 1
}

# ------------------------------------------------------------------------------
# 8. HÀM THỰC THI NẠP APK (DO_EXECUTE_INSTALL)
# ------------------------------------------------------------------------------
do_execute_install() {
    target_ip="$1"
    clean_mode="$2"   # 1 = Clean Install, 0 = Update

    target_ip=$(printf '%s' "$target_ip" | tr -d '[:space:]')
    case "$target_ip" in
        *:5555) target_ip="${target_ip%:5555}" ;;
    esac
    SERIAL="$target_ip:5555"

    mode_title="CẬP NHẬT / NÂNG CẤP (GIỮ DỮ LIỆU)"
    if [ "$clean_mode" = "1" ]; then
        mode_title="CÀI ĐẶT MỚI HOÀN TOÀN (CLEAN INSTALL)"
    fi

    echo ""
    printf '%s=============================================%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  BẮT ĐẦU: %s%s\n' "$C_YELLOW" "$mode_title" "$C_RESET"
    printf '%s  Mục tiêu: %s%s\n' "$C_CYAN" "$SERIAL" "$C_RESET"
    printf '%s=============================================%s\n' "$C_CYAN" "$C_RESET"

    if ! ensure_adb; then return 1; fi

    set_r1_install_progress 15 "Đang chuẩn bị file APK AIBoxPlus"
    # Nếu cài qua mạng LAN (target_ip khác 192.168.43.1), luôn tải bản mới nhất (force_fresh=1)
    # Nếu cài qua AP Mode (192.168.43.1), dùng file vừa tải ở Bước 1
    need_fresh=1
    if [ "$target_ip" = "192.168.43.1" ]; then
        need_fresh=0
    fi
    if ! ensure_apk "$need_fresh"; then
        complete_r1_install_progress
        return 1
    fi

    set_r1_install_progress 30 "Đang kết nối ADB tới $SERIAL"
    if ! robust_adb_connect "$SERIAL" "$target_ip"; then
        complete_r1_install_progress
        echo ""
        printf '%s=============================================%s\n' "$C_RED" "$C_RESET"
        printf '%s  [LỖI] KẾT NỐI THẤT BẠI TỚI LOA TẠI %s%s\n' "$C_RED" "$SERIAL" "$C_RESET"
        printf '%s=============================================%s\n' "$C_RED" "$C_RESET"
        printf '%sVui lòng kiểm tra:%s\n' "$C_YELLOW" "$C_RESET"
        echo " 1. Loa đã cắm nguồn và đang bật."
        echo " 2. Máy tính/Điện thoại đang kết nối ĐÚNG mạng (WiFi AP hoặc WiFi nhà)."
        echo " 3. Địa chỉ IP của loa ($target_ip) đã chính xác."
        printf '%s=============================================%s\n' "$C_RED" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    set_r1_install_progress 45 "Đang cấu hình quyền cài đặt hệ thống"
    adb -s "$SERIAL" shell settings put secure install_non_market_apps 1 >/dev/null 2>&1 || true

    if [ "$clean_mode" = "1" ]; then
        set_r1_install_progress 50 "Đang dọn dẹp hệ thống và ứng dụng rác"
        adb -s "$SERIAL" shell rm /sdcard/otaprop.txt >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell rm /sdcard/incremental\*.zip >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm clear com.phicomm.speaker.otaservice >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell "rm -rf /data/local/tmp/* 2>/dev/null" >/dev/null 2>&1 || true

        # Ẩn các app rác gây crash / xung đột mic
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.airskill >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.exceptionreporter >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.systemtool >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.device >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.otaservice >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.productiontest >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm hide com.phicomm.speaker.bugreport >/dev/null 2>&1 || true

        # Gỡ sạch các app cũ nếu còn sót lại (AutoDLNA và Unisound cũ)
        adb -s "$SERIAL" shell "am force-stop com.phicomm.speaker.player 2>/dev/null; /system/bin/pm uninstall com.phicomm.speaker.player 2>/dev/null; /system/bin/pm uninstall --user 0 com.phicomm.speaker.player 2>/dev/null" >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell "am force-stop com.phicomm.speaker.device 2>/dev/null; /system/bin/pm uninstall com.phicomm.speaker.device 2>/dev/null; /system/bin/pm uninstall --user 0 com.phicomm.speaker.device 2>/dev/null" >/dev/null 2>&1 || true

        # Đảm bảo dịch vụ hệ thống cần thiết hoạt động
        adb -s "$SERIAL" shell /system/bin/pm unhide com.phicomm.speaker.ijetty >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell /system/bin/pm unhide com.phicomm.speaker.netctl >/dev/null 2>&1 || true

        set_r1_install_progress 60 "Đang gỡ bỏ bản AI cũ"
        adb -s "$SERIAL" shell /system/bin/pm uninstall info.dourok.voicebot >/dev/null 2>&1 || true
    fi

    # Xóa sạch các file APK cũ còn sót lại trong /data/local/tmp trên loa trước khi truyền file mới
    adb -s "$SERIAL" shell "rm -f /data/local/tmp/*.apk 2>/dev/null" >/dev/null 2>&1 || true

    # Đẩy APK vào /data/local/tmp
    local_apk="$CACHE_DIR/ai-box-plus-app.apk"
    remote_apk="/data/local/tmp/ai-box-plus-app.apk"

    set_r1_install_progress 70 "Đang truyền file APK vào loa"
    if ! invoke_adb_install_step 0 -s "$SERIAL" push "$local_apk" "$remote_apk"; then
        complete_r1_install_progress
        clean_all_cached_apks
        printf '%s>> [LỖI] Không thể truyền file APK lên loa tại %s.%s\n' "$C_RED" "$SERIAL" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    set_r1_install_progress 80 "Đang cài đặt APK (pm install -r)..."
    if ! invoke_adb_install_step 1 -s "$SERIAL" shell /system/bin/pm install -r "$remote_apk"; then
        complete_r1_install_progress
        clean_all_cached_apks
        printf '%s>> [LỖI] Cài đặt APK thất bại.%s\n' "$C_RED" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi
    # Xóa sạch file APK cài đặt trên loa ngay khi vừa cài xong
    adb -s "$SERIAL" shell "rm -f /data/local/tmp/*.apk /data/local/tmp/ai-box* /sdcard/*.apk /sdcard/Download/*.apk /sdcard/ai-box* 2>/dev/null" >/dev/null 2>&1 || true

    set_r1_install_progress 90 "Đang khởi động dịch vụ AI & WebUI (8081)"
    adb -s "$SERIAL" shell "tinymix -D 2 0 5; tinymix -D 2 1 5; tinymix -D 2 6 207; tinymix -D 2 7 207; tinymix -D 2 8 207; tinymix -D 2 9 207; tinymix -D 2 17 1; tinymix -D 2 18 1; tinymix -D 2 46 1; tinymix -D 2 47 1" >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell "settings put global bluetooth_on 1 2>/dev/null; service call bluetooth_manager 6 2>/dev/null; setprop persist.sys.r1_led 0 2>/dev/null; lights_test set 7fffff8000 0 2>/dev/null; lights_test set 7fffff0000 ffffff 2>/dev/null" >/dev/null 2>&1 || true

    # Đảm bảo ADB vẫn kết nối sau pm install (dex2oat hay làm rớt phiên ADB trên R1)
    st_now=$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d ' \r\n')
    if [ "$st_now" != "device" ]; then
        robust_adb_connect "$SERIAL" "$target_ip" >/dev/null 2>&1 || true
    fi

    # Dùng monkey LAUNCHER trước để gỡ chắc chắn trạng thái stopped=true/notLaunched=true trên bản cài sạch
    adb -s "$SERIAL" shell monkey -p info.dourok.voicebot -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell am start -n info.dourok.voicebot/info.dourok.voicebot.java.activities.MainActivity >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell am broadcast -a info.dourok.voicebot.START >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell am startservice -n info.dourok.voicebot/info.dourok.voicebot.java.services.BootStartService >/dev/null 2>&1 || true

    # Chờ WebUI cổng 8081 sẵn sàng (tối đa 16 giây)
    webui_ready=0
    w_try=1
    while [ "$w_try" -le 8 ]; do
        sleep 2
        if test_r1_tcp_port "$target_ip" 8081 1; then
            webui_ready=1
            break
        fi
        st_loop=$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d ' \r\n')
        if [ "$st_loop" != "device" ]; then
            adb connect "$SERIAL" >/dev/null 2>&1 || true
            sleep 1
        fi
        adb -s "$SERIAL" shell monkey -p info.dourok.voicebot -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell am start -n info.dourok.voicebot/info.dourok.voicebot.java.activities.MainActivity >/dev/null 2>&1 || true
        w_try=$((w_try + 1))
    done

    set_r1_install_progress 100 "Hoàn tất cài đặt!"
    complete_r1_install_progress

    # Dọn dẹp sạch toàn bộ file APK đệm trên máy tính/điện thoại và trên loa sau khi cài đặt thành công
    clean_all_cached_apks

    # 1. Trường hợp cài đặt trực tiếp qua WiFi của Loa (AP Mode: 192.168.43.1)
    if [ "$target_ip" = "192.168.43.1" ]; then
        echo ""
        printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"
        printf '%s        CÀI ĐẶT THÀNH CÔNG QUA AP MODE!            %s\n' "$C_YELLOW" "$C_RESET"
        printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"
        if [ "$clean_mode" = "1" ]; then
            echo ">> Đã cài sạch và kích hoạt AIBoxPlus All-in-One."
        else
            echo ">> Đã cập nhật AIBoxPlus thành công (giữ nguyên cấu hình & token)."
        fi
        if [ "$webui_ready" = "1" ]; then
            echo ">> Dịch vụ AI & WebUI (8081) của loa đang chạy!"
        else
            printf '%s>> [CẢNH BÁO] Cổng WebUI 8081 chưa phản hồi sau 16s. Hãy chờ thêm vài giây hoặc khởi động lại loa.%s\n' "$C_YELLOW" "$C_RESET"
        fi
        adb disconnect "$SERIAL" >/dev/null 2>&1 || true
        if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
            echo ""
            cfg_now=$(read_r1_input "Cấu hình WiFi nhà cho loa ngay bây giờ? [Y/n]: " "y")
            case "$(printf '%s' "$cfg_now" | tr '[:upper:]' '[:lower:]')" in
                "n"|"no")
                    echo ""
                    printf '%s>> CẤU HÌNH WIFI THỦ CÔNG SAU:%s\n' "$C_YELLOW" "$C_RESET"
                    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
                    echo "  Cách 1 (Offline - giữ WiFi loa 'Phicomm_R1_xxxx'):"
                    printf '%s     -> http://192.168.43.1:8081/wifi-setup.html%s\n' "$C_GREEN" "$C_RESET"
                    echo "  Cách 2 (Sóng âm + QR - chuyển về WiFi nhà / 4G):"
                    printf '%s     -> https://vdt34.github.io/r1/setup.html%s\n' "$C_GREEN" "$C_RESET"
                    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
                    echo ""
                    read_r1_input "Nhấn Enter để quay lại menu chính..." "" >/dev/null || true
                    ;;
                *)
                    run_wifi_config 1
                    ;;
            esac
        fi
        return 0
    fi

    # 2. Trường hợp cài đặt qua mạng LAN (giữ nguyên hỏi Reboot)
    echo ""
    printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"
    printf '%s                 CÀI ĐẶT THÀNH CÔNG!                      %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"
    if [ "$clean_mode" = "1" ]; then
        echo ">> Đã cài mới hoàn toàn AIBoxPlus All-in-One."
        echo ">> Truy cập Xiaozhi.me để nhập mã kích hoạt 6 số nếu cần."
    else
        echo ">> Đã cập nhật thành công AIBoxPlus (giữ nguyên dữ liệu & token)."
    fi
    printf '%s>> Bảng điều khiển WebUI: http://%s:8081/%s\n' "$C_CYAN" "$target_ip" "$C_RESET"
    if [ "$webui_ready" != "1" ]; then
        printf '%s>> [CẢNH BÁO] Cổng WebUI 8081 chưa phản hồi sau 16s. Hãy chọn khởi động lại loa bên dưới.%s\n' "$C_YELLOW" "$C_RESET"
    fi
    printf '%s=============================================%s\n' "$C_GREEN" "$C_RESET"

    if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
        echo ""
        rb=$(read_r1_input "Khởi động lại loa ngay bây giờ? [y/N]: " "n")
        case "$(printf '%s' "$rb" | tr '[:upper:]' '[:lower:]')" in
            "y"|"yes")
                adb -s "$SERIAL" reboot >/dev/null 2>&1 || true
                printf '%s>> Đã gửi lệnh khởi động lại loa.%s\n' "$C_GREEN" "$C_RESET"
                ;;
        esac
        adb disconnect "$SERIAL" >/dev/null 2>&1 || true
        echo ""
        read_r1_input "Nhấn Enter để quay lại menu chính..." "" >/dev/null || true
    else
        adb disconnect "$SERIAL" >/dev/null 2>&1 || true
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 9. GIAO DIỆN MENU CHÍNH & CHỌN LOA
# ------------------------------------------------------------------------------
select_target_speaker() {
    TARGET_IP=""
    scan_speaker_ip
    if [ "$TOTAL_FOUND" -gt 0 ]; then
        echo ""
        pick=$(read_r1_input "   Chọn số thứ tự loa (1-$TOTAL_FOUND) hoặc nhập IP khác [Mặc định: 1]: " "1")
        pick=$(printf '%s' "$pick" | tr -d ' \r\n')
        [ -z "$pick" ] && pick="1"
        if [ "$pick" -ge 1 ] 2>/dev/null && [ "$pick" -le "$TOTAL_FOUND" ] 2>/dev/null; then
            TARGET_IP=$(sed -n "${pick}p" "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
        elif printf '%s' "$pick" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}'; then
            TARGET_IP="$pick"
        else
            TARGET_IP=$(head -n 1 "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
        fi
    else
        echo ""
        manual=$(read_r1_input "   Không tìm thấy loa tự động. Nhập IP loa thủ công (Enter để quay lại): " "")
        manual=$(printf '%s' "$manual" | tr -d ' \r\n')
        [ -n "$manual" ] && TARGET_IP="$manual"
    fi
    rm -rf "$scan_tmp" 2>/dev/null || true
    TARGET_IP=$(printf '%s' "$TARGET_IP" | tr -d ' \r\n')
}

run_lan_install() {
    select_target_speaker
    [ -z "$TARGET_IP" ] && return 1

    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA %s%s\n' "$C_YELLOW" "$TARGET_IP" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài mới hoàn toàn (Clean Install)"
    printf '%s     -> Gỡ sạch app rác cũ, cài đặt bản mới nhất%s\n' "$C_GRAY" "$C_RESET"
    echo ""
    echo "  2) Cập nhật / Nâng cấp (Update)"
    printf '%s     -> Nâng cấp app, giữ nguyên cấu hình và token/license%s\n' "$C_GRAY" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    mode_pick=$(read_r1_input "Chọn chế độ [1-2, Mặc định: 1]: " "1")
    mode_pick=$(printf '%s' "$mode_pick" | tr -d ' \r\n')
    clean_mode=1
    case "$mode_pick" in
        "2") clean_mode=0 ;;
        *) clean_mode=1 ;;
    esac

    do_execute_install "$TARGET_IP" "$clean_mode"
}

# ------------------------------------------------------------------------------
# 8B. CÀI ĐẶT TRỰC TIẾP QUA CHẾ ĐỘ AP MODE (192.168.43.1)
# ------------------------------------------------------------------------------
run_ap_install() {
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s   CÀI ĐẶT TRỰC TIẾP QUA WIFI CỦA LOA (AP)   %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo ""
    printf '%s>> BƯỚC 1: Tải sẵn file APK trước khi ngắt mạng Internet...%s\n' "$C_CYAN" "$C_RESET"

    if ! ensure_apk 1; then
        printf '%s>> [LỖI] Không thể tải trước file APK. Vui lòng kiểm tra mạng Internet.%s\n' "$C_RED" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu chính..." "" >/dev/null || true
        return 1
    fi

    echo ""
    printf '%s>> BƯỚC 2: Kết nối thiết bị vào WiFi của Loa R1%s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_GRAY" "$C_RESET"
    echo "  1. Nếu loa chưa phát WiFi AP:"
    echo "     -> Nhấn giữ nút [||] (Play/Pause) trên đỉnh loa khoảng 5-6 giây."
    echo "     -> Đèn loa nhấp nháy tím/xanh và phát WiFi: Phicomm_R1_xxxx."
    echo "  2. Trên Điện thoại / Máy tính:"
    echo "     -> Vào Cài đặt WiFi -> Kết nối vào mạng 'Phicomm_R1_xxxx'."
    echo "     -> (Nếu điện thoại hỏi 'WiFi không có internet, giữ kết nối?': Chọn CÓ)."
    printf '%s---------------------------------------------%s\n' "$C_GRAY" "$C_RESET"
    echo ""
    read_r1_input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi của Loa: " "" >/dev/null || true

    echo ""
    printf '%s>> Đang kiểm tra kết nối tới loa (192.168.43.1)...%s\n' "$C_CYAN" "$C_RESET"
    ap_ok=0
    ap_try=1
    while [ "$ap_try" -le 5 ]; do
        if test_r1_tcp_port "192.168.43.1" 5555 1 || test_r1_tcp_port "192.168.43.1" 8080 1 || test_r1_tcp_port "192.168.43.1" 8081 1; then
            ap_ok=1
            break
        fi
        sleep 1
        ap_try=$((ap_try + 1))
    done

    if [ "$ap_ok" != "1" ]; then
        printf '%s>> [CẢNH BÁO] Chưa kết nối được IP 192.168.43.1 của loa.%s\n' "$C_YELLOW" "$C_RESET"
        printf '%s   Hãy kiểm tra: Bạn đã kết nối đúng WiFi Phicomm_R1 chưa?%s\n' "$C_GRAY" "$C_RESET"
        cont=$(read_r1_input "   Bạn vẫn muốn thử kết nối và cài đặt? [y/N]: " "n")
        case "$(printf '%s' "$cont" | tr '[:upper:]' '[:lower:]')" in
            "y"|"yes") ;;
            *) return 1 ;;
        esac
    else
        printf '%s   [OK] Đã kết nối thành công tới loa tại 192.168.43.1!%s\n' "$C_GREEN" "$C_RESET"
    fi

    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA (AP MODE)%s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài mới hoàn toàn (Clean Install)"
    printf '%s     -> Gỡ sạch app rác cũ, cài đặt bản mới nhất%s\n' "$C_GRAY" "$C_RESET"
    echo ""
    echo "  2) Cập nhật / Nâng cấp (Update)"
    printf '%s     -> Nâng cấp app, giữ nguyên cấu hình và token/license%s\n' "$C_GRAY" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    mode_pick=$(read_r1_input "Chọn chế độ [1-2, Mặc định: 1]: " "1")
    mode_pick=$(printf '%s' "$mode_pick" | tr -d ' \r\n')
    clean_mode=1
    case "$mode_pick" in
        "2") clean_mode=0 ;;
        *) clean_mode=1 ;;
    esac

    # Thực hiện cài đặt vào IP 192.168.43.1
    do_execute_install "192.168.43.1" "$clean_mode"
    return $?
}

# ------------------------------------------------------------------------------
# 8C. KIỂM TRA & CẬP NHẬT FIRMWARE ROM PHICOMM R1 LÊN 3448 (OFFLINE-FIRST + ONLINE)
# ------------------------------------------------------------------------------
has_firmware_asset_local() {
    rel_path="$1"
    cache_name="$2"
    url_rel=$(printf '%s' "$rel_path" | tr '\\' '/')
    for d in "$SCRIPT_DIR" "$(pwd 2>/dev/null)"; do
        [ -z "$d" ] && continue
        [ "$d" = "/tmp" ] && continue
        [ -s "$d/$url_rel" ] && return 0
    done
    [ -s "$CACHE_DIR/$cache_name" ] && return 0
    return 1
}

get_firmware_asset() {
    rel_path="$1"
    cache_name="$2"
    url_rel=$(printf '%s' "$rel_path" | tr '\\' '/')

    # 1. Ưu tiên dùng file cục bộ (offline) nếu có sẵn cạnh script hoặc thư mục hiện tại
    for d in "$SCRIPT_DIR" "$(pwd 2>/dev/null)"; do
        [ -z "$d" ] && continue
        [ "$d" = "/tmp" ] && continue
        local_file="$d/$url_rel"
        if [ -s "$local_file" ]; then
            printf '%s>> [OFFLINE] Dùng file cục bộ: %s%s\n' "$C_GREEN" "$url_rel" "$C_RESET" >&2
            printf '%s' "$local_file"
            return 0
        fi
    done

    # 2. Kiểm tra bộ nhớ đệm đã tải sẵn trong CACHE_DIR
    mkdir -p "$CACHE_DIR" 2>/dev/null || true
    cache_file="$CACHE_DIR/$cache_name"
    if [ -s "$cache_file" ]; then
        printf '%s>> [CACHE] Dùng file đã tải sẵn: %s%s\n' "$C_GREEN" "$cache_name" "$C_RESET" >&2
        printf '%s' "$cache_file"
        return 0
    fi

    # 3. Fallback: tải trực tuyến từ máy chủ $BASE_URL
    dl_url="$BASE_URL/$url_rel"
    printf '%s>> [ONLINE] Đang tải %s từ máy chủ...%s\n' "$C_CYAN" "$url_rel" "$C_RESET" >&2
    dl_ok=0
    if command -v curl >/dev/null 2>&1; then
        if curl -k -fsSL --connect-timeout 20 --max-time 240 "$dl_url" -o "$cache_file.tmp" 2>/dev/null; then
            dl_ok=1
        fi
    elif command -v wget >/dev/null 2>&1; then
        if wget -q --no-check-certificate --timeout=120 -O "$cache_file.tmp" "$dl_url" 2>/dev/null; then
            dl_ok=1
        fi
    else
        printf '%s>> [LỖI] Thiếu curl/wget để tải %s.%s\n' "$C_RED" "$url_rel" "$C_RESET" >&2
        return 1
    fi

    if [ "$dl_ok" -eq 1 ] && [ -s "$cache_file.tmp" ]; then
        mv -f "$cache_file.tmp" "$cache_file"
        printf '%s>> [ONLINE] Đã tải xong %s%s\n' "$C_GREEN" "$url_rel" "$C_RESET" >&2
        printf '%s' "$cache_file"
        return 0
    fi

    rm -f "$cache_file.tmp" 2>/dev/null || true
    printf '%s>> [LỖI] Không tìm thấy file cục bộ "%s" và không tải được từ %s.%s\n' "$C_RED" "$url_rel" "$dl_url" "$C_RESET" >&2
    return 1
}

run_firmware_update() {
    echo ""
    printf '%s==========================================================%s\n' "$C_CYAN" "$C_RESET"
    printf '%s   KIỂM TRA & CẬP NHẬT FIRMWARE ROM PHICOMM R1 (-> 3448)  %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s==========================================================%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Quét tìm loa trong mạng LAN (Chế độ thường - Khuyên dùng)"
    printf '%s     -> Không cần reset hay cài lại WiFi sau khi reboot%s\n' "$C_GRAY" "$C_RESET"
    echo "  2) Kết nối qua WiFi của loa (AP Mode: 192.168.43.1)"
    echo "  3) Nhập địa chỉ IP loa thủ công"
    printf '%s  0) Quay lại menu chính%s\n' "$C_GRAY" "$C_RESET"
    printf '%s----------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    src_pick=$(read_r1_input "Chọn cách kết nối [1-3, Mặc định: 1]: " "1")
    src_pick=$(printf '%s' "$src_pick" | tr -d ' \r\n')
    [ -z "$src_pick" ] && src_pick="1"
    [ "$src_pick" = "0" ] && return 0

    if ! ensure_adb; then
        printf '%s>> [LỖI] Không thể khởi tạo công cụ ADB.%s\n' "$C_RED" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    fw_ip=""
    if [ "$src_pick" = "2" ]; then
        fw_ip="192.168.43.1"
    elif [ "$src_pick" = "3" ]; then
        fw_ip=$(read_r1_input "Nhập IP loa (vd 192.168.1.100): " "")
        fw_ip=$(printf '%s' "$fw_ip" | tr -d ' \r\n')
    else
        select_target_speaker
        fw_ip="$TARGET_IP"
    fi

    [ -z "$fw_ip" ] && return 1
    fw_ip=${fw_ip%%:*}
    fw_serial="${fw_ip}:5555"

    echo ""
    printf '%s>> Đang kết nối ADB tới %s...%s\n' "$C_CYAN" "$fw_serial" "$C_RESET"
    if ! robust_adb_connect "$fw_serial" "$fw_ip"; then
        printf '%s>> [LỖI] Không thể kết nối ADB tới %s.%s\n' "$C_RED" "$fw_serial" "$C_RESET"
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    fw_ver=$(adb -s "$fw_serial" shell getprop ro.build.version.incremental </dev/null 2>/dev/null | tr -d '\r\n')
    fw_host=$(adb -s "$fw_serial" shell getprop net.hostname </dev/null 2>/dev/null | tr -d '\r\n')
    fw_model=$(adb -s "$fw_serial" shell getprop ro.product.model </dev/null 2>/dev/null | tr -d '\r\n')

    echo ""
    printf '%s----------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '  Thiết bị:   %s (%s)\n' "$fw_host" "$fw_model"
    printf '  Địa chỉ IP: %s\n' "$fw_ip"
    printf '%s  Firmware:   %s%s\n' "$C_YELLOW" "$fw_ver" "$C_RESET"
    printf '%s----------------------------------------------------------%s\n' "$C_CYAN" "$C_RESET"

    if [ "$fw_ver" = "3448" ]; then
        printf '%s>> [OK] Loa đã ở phiên bản Firmware mới nhất (3448), không cần cập nhật!%s\n' "$C_GREEN" "$C_RESET"
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 0
    fi

    fw_next=""
    fw_path_desc=""
    case "$fw_ver" in
        3119) fw_next="3166"; fw_path_desc="3119 -> 3166 -> 3331 -> 3448 (3 chặng)" ;;
        3166) fw_next="3331"; fw_path_desc="3166 -> 3331 -> 3448 (2 chặng)" ;;
        3174) fw_next="3318"; fw_path_desc="3174 -> 3318 -> 3331 -> 3448 (3 chặng)" ;;
        3318) fw_next="3331"; fw_path_desc="3318 -> 3331 -> 3448 (2 chặng)" ;;
        3331) fw_next="3448"; fw_path_desc="3331 -> 3448 (1 chặng cuối)" ;;
        3415) fw_next="3448"; fw_path_desc="3415 -> 3448 (1 chặng cuối)" ;;
        *)
            printf '%s>> [CẢNH BÁO] Chưa có gói nâng cấp OTA cho phiên bản Firmware "%s".%s\n' "$C_YELLOW" "$fw_ver" "$C_RESET"
            printf '%s   Các bản hỗ trợ: 3119, 3166, 3174, 3318, 3331, 3415 -> 3448.%s\n' "$C_GRAY" "$C_RESET"
            adb disconnect "$fw_serial" >/dev/null 2>&1 || true
            read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
            return 1
            ;;
    esac

    printf '%s>> Lộ trình nâng cấp: %s%s\n' "$C_CYAN" "$fw_path_desc" "$C_RESET"
    printf '%s>> Chặng này sẽ nâng từ %s lên %s.%s\n' "$C_YELLOW" "$fw_ver" "$fw_next" "$C_RESET"
    printf '%s   LƯU Ý: KHÔNG rút nguồn loa trong lúc loa đang tự cập nhật!%s\n' "$C_RED" "$C_RESET"
    fw_conf=$(read_r1_input "Tiếp tục cập nhật Firmware chặng $fw_ver -> $fw_next? [Y/n]: " "y")
    case "$fw_conf" in
        n|N)
            adb disconnect "$fw_serial" >/dev/null 2>&1 || true
            return 0
            ;;
    esac

    fw_rel_zip="firmware/incremental-ota-${fw_ver}.zip"
    fw_cache_zip="incremental-ota-${fw_ver}.zip"
    ota_rel_txt="ota/ota-${fw_ver}.txt"
    ota_cache_txt="ota-${fw_ver}.txt"

    # Nếu đang ở AP Mode (192.168.43.1) mà thiếu file offline -> tạm chuyển về WiFi nhà có mạng để tải
    need_ap_net_switch=0
    if [ "$fw_ip" = "192.168.43.1" ]; then
        if ! has_firmware_asset_local "new_EchoService.apk" "new_EchoService.apk" ||
           ! has_firmware_asset_local "$fw_rel_zip" "$fw_cache_zip" ||
           ! has_firmware_asset_local "$ota_rel_txt" "$ota_cache_txt"; then
            need_ap_net_switch=1
            adb disconnect "$fw_serial" >/dev/null 2>&1 || true
            echo ""
            printf '%s==========================================================%s\n' "$C_YELLOW" "$C_RESET"
            printf '%s  [AP MODE] Đang thiếu file Firmware cục bộ cho bản %s%s\n' "$C_YELLOW" "$fw_ver" "$C_RESET"
            printf '%s==========================================================%s\n' "$C_YELLOW" "$C_RESET"
            echo "  1. Chuyển thiết bị tạm về WiFi nhà (có Internet) để tải gói $fw_ver."
            echo "  2. Sau khi tải xong vào cache, nối lại WiFi loa để script nạp."
            read_r1_input "Nhấn Enter khi ĐÃ CÓ INTERNET để bắt đầu tải: " "" >/dev/null || true
        fi
    fi

    echo_apk=$(get_firmware_asset "new_EchoService.apk" "new_EchoService.apk") || {
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    }
    fw_zip=$(get_firmware_asset "$fw_rel_zip" "$fw_cache_zip") || {
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    }
    ota_txt=$(get_firmware_asset "$ota_rel_txt" "$ota_cache_txt") || {
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    }

    if [ "$need_ap_net_switch" = "1" ]; then
        echo ""
        printf '%s>> Đã tải xong gói Firmware %s! Hãy kết nối lại WiFi '\''Phicomm_R1_xxxx'\'' của loa.%s\n' "$C_GREEN" "$fw_ver" "$C_RESET"
        read_r1_input "Nhấn Enter khi đã nối lại WiFi AP của loa: " "" >/dev/null || true
        if ! robust_adb_connect "$fw_serial" "$fw_ip"; then
            printf '%s>> [LỖI] Không kết nối lại được ADB tới %s.%s\n' "$C_RED" "$fw_serial" "$C_RESET"
            read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
            return 1
        fi
    fi

    echo ""
    printf '%s>> [1/5] Chuẩn bị dịch vụ OTA (khôi phục otaservice & dọn cache)...%s\n' "$C_CYAN" "$C_RESET"
    adb -s "$fw_serial" shell "am force-stop info.dourok.voicebot 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "/system/bin/pm unhide com.phicomm.speaker.otaservice 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "/system/bin/pm unhide com.phicomm.speaker.ijetty 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "/system/bin/pm unhide com.phicomm.speaker.netctl 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "rm -f /sdcard/otaprop.txt /sdcard/incremental*.zip 2>/dev/null; rm -rf /data/local/tmp/* 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "/system/bin/pm clear com.phicomm.speaker.otaservice 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "settings put secure install_non_market_apps 1 2>/dev/null" </dev/null >/dev/null 2>&1 || true

    printf '%s>> [2/5] Cài đặt dịch vụ hỗ trợ OTA (new_EchoService.apk)...%s\n' "$C_CYAN" "$C_RESET"
    if ! adb -s "$fw_serial" push "$echo_apk" "/data/local/tmp/new_EchoService.apk" </dev/null; then
        printf '%s>> [LỖI] Không đẩy được new_EchoService.apk lên loa.%s\n' "$C_RED" "$C_RESET"
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi
    pm_echo_out=$(adb -s "$fw_serial" shell /system/bin/pm install -r -d /data/local/tmp/new_EchoService.apk </dev/null 2>&1)
    if ! printf '%s\n' "$pm_echo_out" | grep -qi "success"; then
        printf '%s\n' "$pm_echo_out"
        printf '%s>> [LỖI] Cài đặt new_EchoService.apk thất bại.%s\n' "$C_RED" "$C_RESET"
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi
    adb -s "$fw_serial" shell "rm -f /data/local/tmp/new_EchoService.apk 2>/dev/null" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" shell "am startservice com.phicomm.speaker.player/.EchoService 2>/dev/null" </dev/null >/dev/null 2>&1 || true

    printf '%s>> [3/5] Đang đẩy gói Firmware incremental-ota-%s.zip lên loa...%s\n' "$C_CYAN" "$fw_ver" "$C_RESET"
    if ! adb -s "$fw_serial" push "$fw_zip" "/sdcard/incremental-ota-${fw_ver}.zip" </dev/null; then
        printf '%s>> [LỖI] Đẩy file Firmware lên loa thất bại.%s\n' "$C_RED" "$C_RESET"
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    printf '%s>> [4/5] Đang đẩy cấu hình OTA (otaprop.txt)...%s\n' "$C_CYAN" "$C_RESET"
    if ! adb -s "$fw_serial" push "$ota_txt" "/sdcard/otaprop.txt" </dev/null; then
        printf '%s>> [LỖI] Đẩy file otaprop.txt lên loa thất bại.%s\n' "$C_RED" "$C_RESET"
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        read_r1_input "Nhấn Enter để quay lại menu: " "" >/dev/null || true
        return 1
    fi

    printf '%s>> [5/5] Khởi động lại loa để tự động flash lên %s...%s\n' "$C_GREEN" "$fw_next" "$C_RESET"
    adb -s "$fw_serial" reboot </dev/null >/dev/null 2>&1 || true
    sleep 1
    adb disconnect "$fw_serial" >/dev/null 2>&1 || true

    echo ""
    printf '%s==========================================================%s\n' "$C_GREEN" "$C_RESET"
    printf '%s        ĐÃ GỬI GÓI CẬP NHẬT FIRMWARE (%s -> %s)        %s\n' "$C_YELLOW" "$fw_ver" "$fw_next" "$C_RESET"
    printf '%s==========================================================%s\n' "$C_GREEN" "$C_RESET"
    if [ "$fw_ip" = "192.168.43.1" ]; then
        printf '%s>> Chế độ AP: Sau khi loa khởi động lại, hãy cấu hình WiFi nhà cho loa%s\n' "$C_YELLOW" "$C_RESET"
        printf '%s   để dịch vụ OTA tự động kích hoạt flash Firmware.%s\n' "$C_YELLOW" "$C_RESET"
    else
        echo ">> Chế độ LAN: Loa sẽ tự kết nối lại WiFi nhà và tự vào Recovery"
        printf '   flash lên %s (mất khoảng 2-4 phút, KHÔNG rút nguồn).\n' "$fw_next"
    fi
    if [ "$fw_next" != "3448" ]; then
        printf '%s>> Sau khi loa lên xong bản %s, chạy lại mục [5] để lên tiếp 3448!%s\n' "$C_CYAN" "$fw_next" "$C_RESET"
    else
        printf '%s>> Sau khi loa hoàn tất lên 3448, chọn mục [2] -> Cài mới (Clean Install)%s\n' "$C_CYAN" "$C_RESET"
        printf '%s   để dọn dịch vụ OTA cũ và cài AI-Box Plus sạch sẽ.%s\n' "$C_CYAN" "$C_RESET"
    fi
    printf '%s==========================================================%s\n' "$C_GREEN" "$C_RESET"
    read_r1_input "Nhấn Enter để quay lại menu chính: " "" >/dev/null || true
    return 0
}

show_menu() {
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s     BỘ CÀI ĐẶT PHICOMM R1 (AI-BOX PLUS)     %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài đặt trực tiếp qua WiFi Loa (AP Mode)"
    printf '%s     -> Tải sẵn APK, kết nối WiFi loa (Cài mới hoặc Cập nhật)%s\n' "$C_GRAY" "$C_RESET"
    echo ""
    echo "  2) Cài đặt qua mạng LAN (Quét tìm IP loa)"
    printf '%s     -> Tùy chọn cài mới (gỡ app cũ) hoặc cập nhật (giữ token)%s\n' "$C_GRAY" "$C_RESET"
    echo ""
    echo "  3) Cấu hình WiFi cho loa (chế độ AP 192.168.43.1)"
    printf '%s     -> Kết nối loa vào WiFi nhà sau khi reset%s\n' "$C_GRAY" "$C_RESET"
    echo ""
    echo "  4) Quét tìm IP, Kiểm tra Firmware & Khởi động lại loa trong LAN"
    echo "  5) Kiểm tra & Cập nhật Firmware ROM lên 3448 (Fix lỗi LED)"
    printf '%s     -> Ưu tiên file cục bộ, tự tải online nếu chưa có (LAN/AP)%s\n' "$C_GRAY" "$C_RESET"
    echo "  6) Thoát"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    CHOICE=$(read_r1_input "Chọn [1-6]: " "6")
    CHOICE=$(printf '%s' "$CHOICE" | tr -d ' \r\n')
    [ -z "$CHOICE" ] && CHOICE="6"
}

# Xử lý tham số dòng lệnh trực tiếp (Automation / Scripts)
if [ -n "$RUN_WIFI_CLI" ]; then
    run_wifi_config
    exit $?
fi

if [ -n "$RUN_SCAN_CLI" ]; then
    scan_speaker_ip
    exit 0
fi

if [ -n "$RUN_CLEAN_CLI" ] && [ -n "$USER_IP" ]; then
    do_execute_install "$USER_IP" 1
    exit $?
fi

if [ -n "$RUN_AIONLY_CLI" ] && [ -n "$USER_IP" ]; then
    do_execute_install "$USER_IP" 0
    exit $?
fi

if [ -n "$USER_IP" ]; then
    do_execute_install "$USER_IP" 0
    exit $?
fi

# Tự động đảm bảo công cụ cần thiết (ADB, Netcat, v.v.) ngay khi khởi chạy
setup_tools

# Vòng lặp Menu chính
while :; do
    show_menu
    case "$CHOICE" in
        1)
            run_ap_install
            ;;
        2)
            run_lan_install
            ;;
        3)
            run_wifi_config
            ;;
        4)
            scan_speaker_ip
            echo ""
            if [ "$TOTAL_FOUND" -gt 0 ]; then
                rb_pick=$(read_r1_input "   Chọn số thứ tự loa muốn Khởi động lại (1-$TOTAL_FOUND) hoặc nhấn Enter để quay lại menu: " "")
                rb_pick=$(printf '%s' "$rb_pick" | tr -d ' \r\n')
                if [ -n "$rb_pick" ]; then
                    rb_ip=""
                    if [ "$rb_pick" -ge 1 ] 2>/dev/null && [ "$rb_pick" -le "$TOTAL_FOUND" ] 2>/dev/null; then
                        rb_ip=$(sed -n "${rb_pick}p" "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
                    elif printf '%s' "$rb_pick" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'; then
                        rb_ip="$rb_pick"
                    fi
                    if [ -n "$rb_ip" ]; then
                        printf '%s>> Đang kết nối ADB và gửi lệnh khởi động lại loa %s...%s\n' "$C_CYAN" "$rb_ip" "$C_RESET"
                        if ensure_adb && robust_adb_connect "$rb_ip:5555" "$rb_ip"; then
                            adb -s "$rb_ip:5555" reboot </dev/null >/dev/null 2>&1 || true
                            adb disconnect "$rb_ip:5555" >/dev/null 2>&1 || true
                            printf '%s   [OK] Đã gửi lệnh khởi động lại loa %s!%s\n' "$C_GREEN" "$rb_ip" "$C_RESET"
                        else
                            printf '%s   [LỖI] Không kết nối được ADB tới %s:5555.%s\n' "$C_RED" "$rb_ip" "$C_RESET"
                        fi
                        read_r1_input "   Nhấn Enter để quay lại menu chính: " "" >/dev/null || true
                    else
                        printf '%s   Lựa chọn không hợp lệ.%s\n' "$C_YELLOW" "$C_RESET"
                        sleep 1
                    fi
                fi
            else
                read_r1_input "   Nhấn Enter để quay lại menu chính: " "" >/dev/null || true
            fi
            rm -rf "$scan_tmp" 2>/dev/null || true
            ;;
        5)
            run_firmware_update
            ;;
        6|q|Q|exit)
            echo "Thoát chương trình."
            break
            ;;
        *)
            printf '%sLựa chọn không hợp lệ. Vui lòng nhập số từ 1 đến 6.%s\n' "$C_YELLOW" "$C_RESET"
            sleep 1
            ;;
    esac
done
