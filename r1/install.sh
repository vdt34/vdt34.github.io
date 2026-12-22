#!/bin/sh
# =================================================================
# BỘ CÀI ĐẶT PHICOMM R1 SIÊU TỐC - iSH / LINUX / ANDROID / MACOS
# Giữ nguyên toàn bộ menu gốc; chỉ dọn & hiện vài dòng khi chạy
# Hỗ trợ tải trước toàn bộ gói OTA (1 lần) cho AP Mode -> 3448
# =================================================================

USER_IP=""
ASSUME_YES=""
R1_DRYRUN="${R1_DRYRUN:-0}"
RUN_WIFI_CLI=""
RUN_SCAN_CLI=""
RUN_AIONLY_CLI=""
RUN_CLEAN_CLI=""

if [ -n "${R1_BAT_DIR:-}" ] && [ -d "$R1_BAT_DIR" ]; then
    SCRIPT_DIR=$(cd "$R1_BAT_DIR" 2>/dev/null && pwd)
else
    SCRIPT_DIR=$(cd "$(dirname -- "$0")" 2>/dev/null && pwd)
fi
[ -z "$SCRIPT_DIR" ] && SCRIPT_DIR="."
CACHE_DIR="/tmp/r1_cache"
BASE_URL="${NABU_R1_BASE:-https://vdt34.github.io/r1}"
OTA_STAGES="3119 3166 3174 3318 3331 3415"
R1_PROGRESS_ACTIVE=""
TOTAL_FOUND=0
SERIAL=""
TARGET_IP=""
scan_tmp=""

while [ $# -gt 0 ]; do
    case "$1" in
        192.168.43.1|192.168.43.1:*) USER_IP="192.168.43.1" ;;
        -Ip|--ip|-ip) shift; [ $# -gt 0 ] && USER_IP="$1" ;;
        [0-9]*.[0-9]*.[0-9]*.[0-9]*:[0-9]*|[0-9]*.[0-9]*.[0-9]*.[0-9]*) USER_IP="$1" ;;
        -Yes|-y|--yes|-yes) ASSUME_YES=1 ;;
        -DryRun|--dry-run|-dryrun) R1_DRYRUN=1 ;;
        -Wifi|--wifi|-wifi) RUN_WIFI_CLI=1 ;;
        -Scan|--scan|-scan) RUN_SCAN_CLI=1 ;;
        -Clean|--clean|-clean) RUN_CLEAN_CLI=1 ;;
        -Update|--update|-update|-AiOnly|--ai-only|-aionly|-ai) RUN_AIONLY_CLI=1 ;;
        -LocalDir|--local-dir) shift; [ $# -gt 0 ] && SCRIPT_DIR="$1" ;;
        -ApkBase|--apk-base) shift; [ $# -gt 0 ] && BASE_URL="$1" ;;
    esac
    shift
done

# ------------------------------------------------------------------------------
# TIỆN ÍCH GIAO DIỆN GỌN (KHÔNG LỆCH TRÊN iSH)
# ------------------------------------------------------------------------------
C_RESET=""; C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""
if [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
    C_RESET=$(printf '\033[0m')
    C_CYAN=$(printf '\033[36m')
    C_GREEN=$(printf '\033[32m')
    C_YELLOW=$(printf '\033[33m')
    C_RED=$(printf '\033[31m')
fi

ui_line() {
    complete_r1_install_progress
    printf '%s%s: %s%s\n' "$2" "$1" "$3" "$C_RESET"
}

ui_guide() { ui_line "HD"   "$C_CYAN"   "$1"; }
ui_ok()    { ui_line "OK"   "$C_GREEN"  "$1"; }
ui_warn()  { ui_line "WARN" "$C_YELLOW" "$1"; }
ui_err()   { ui_line "ERR"  "$C_RED"    "$1"; }

set_r1_install_progress() {
    percent="$1"
    status="$2"
    [ "$percent" -lt 0 ] 2>/dev/null && percent=0
    [ "$percent" -gt 100 ] 2>/dev/null && percent=100
    filled=$((percent / 5))
    empty=$((20 - filled))
    bar=$(printf '%*s' "$filled" '' | tr ' ' '#')
    pad=$(printf '%*s' "$empty" '' | tr ' ' '.')
    if [ -t 1 ]; then
        printf '\r\033[2K%s~ %s [%s%s] %3d%%%s' "$C_CYAN" "$status" "$bar" "$pad" "$percent" "$C_RESET"
    else
        printf '~ %s %3d%%\n' "$status" "$percent"
    fi
    R1_PROGRESS_ACTIVE=1
}

complete_r1_install_progress() {
    if [ "$R1_PROGRESS_ACTIVE" = "1" ]; then
        [ -t 1 ] && printf '\r\033[2K'
        R1_PROGRESS_ACTIVE=""
    fi
}

clear_run_screen() {
    complete_r1_install_progress
    if [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
        printf '\033[H\033[2J'
    fi
}

read_r1_input() {
    complete_r1_install_progress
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
    else
        read -r val 2>/dev/null || val=""
    fi
    val=$(printf '%s' "$val" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -z "$val" ] && val="$default_val"
    echo "$val"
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
    thost="$1"; tport="$2"; tsec="${3:-1}"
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
        set_r1_install_progress 10 "Cài đặt curl"
        if command -v apk >/dev/null 2>&1; then
            apk add --no-cache curl >/dev/null 2>&1 || true
        elif command -v pkg >/dev/null 2>&1; then
            pkg install -y curl >/dev/null 2>&1 || true
        elif command -v apt-get >/dev/null 2>&1; then
            apt-get update -y >/dev/null 2>&1 && apt-get install -y curl >/dev/null 2>&1 || true
        fi
    fi

    for d in "/opt/homebrew/bin" "/usr/local/bin" "$HOME/Library/Android/sdk/platform-tools" "$CACHE_DIR/platform-tools"; do
        if [ -x "$d/adb" ]; then
            case ":$PATH:" in
                *":$d:"*) ;;
                *) PATH="$d:$PATH"; export PATH ;;
            esac
        fi
    done

    if ! command -v adb >/dev/null 2>&1 || ! command -v nc >/dev/null 2>&1; then
        set_r1_install_progress 30 "Cài đặt adb/nc"
        if [ "$(uname -s 2>/dev/null)" = "Darwin" ]; then
            if ! command -v adb >/dev/null 2>&1; then
                mac_sdk="$HOME/Library/Android/sdk"
                mkdir -p "$mac_sdk" 2>/dev/null || mac_sdk="$CACHE_DIR"
                mac_zip="$CACHE_DIR/platform-tools-darwin.zip"
                if curl -fsSL --connect-timeout 20 --max-time 90 "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip" -o "$mac_zip" 2>/dev/null; then
                    unzip -oq "$mac_zip" -d "$mac_sdk" 2>/dev/null || true
                    rm -f "$mac_zip" 2>/dev/null || true
                    if [ -x "$mac_sdk/platform-tools/adb" ]; then
                        xattr -dr com.apple.quarantine "$mac_sdk/platform-tools" 2>/dev/null || true
                        chmod +x "$mac_sdk/platform-tools/adb" 2>/dev/null || true
                        PATH="$mac_sdk/platform-tools:$PATH"; export PATH
                    fi
                fi
            fi
        elif command -v apk >/dev/null 2>&1; then
            [ -f /etc/apk/repositories ] && sed -i 's/^#\(.*\/community\)/\1/' /etc/apk/repositories 2>/dev/null || true
            apk update >/dev/null 2>&1 || true
            apk add --no-cache android-tools netcat-openbsd >/dev/null 2>&1 || apk add --no-cache android-tools >/dev/null 2>&1 || true
        elif command -v pkg >/dev/null 2>&1; then
            pkg install -y android-tools netcat-openbsd >/dev/null 2>&1 || true
        elif command -v apt-get >/dev/null 2>&1; then
            apt-get update -y >/dev/null 2>&1 && apt-get install -y adb netcat >/dev/null 2>&1 || true
        fi
    fi
    complete_r1_install_progress
}

ensure_adb() {
    [ "$R1_DRYRUN" = "1" ] && return 0
    command -v adb >/dev/null 2>&1 && return 0
    setup_tools
    command -v adb >/dev/null 2>&1 && return 0
    ui_err "Không tìm thấy công cụ adb."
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
            f"GET / HTTP/1.1\r\n"
            f"Host: {ip}:8080\r\n"
            f"Upgrade: websocket\r\n"
            f"Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            f"Sec-WebSocket-Version: 13\r\n\r\n"
        )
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
EOF
        return 0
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

safe_adb_reboot() {
    rb_ser="$1"
    [ -z "$rb_ser" ] || [ "$R1_DRYRUN" = "1" ] && return 0
    ( adb -s "$rb_ser" reboot </dev/null >/dev/null 2>&1 ) &
    rb_pid=$!
    rb_w=0
    while [ "$rb_w" -lt 3 ]; do
        kill -0 "$rb_pid" 2>/dev/null || break
        sleep 1
        rb_w=$((rb_w + 1))
    done
    kill -9 "$rb_pid" 2>/dev/null || true
    wait "$rb_pid" 2>/dev/null || true
    ( adb disconnect "$rb_ser" </dev/null >/dev/null 2>&1 ) &
    dc_pid=$!
    sleep 1
    kill -9 "$dc_pid" 2>/dev/null || true
    wait "$dc_pid" 2>/dev/null || true
    return 0
}

# ------------------------------------------------------------------------------
# 3. CẤU HÌNH WIFI (8081 / 8989 / 8089)
# ------------------------------------------------------------------------------
send_wifi_config() {
    target_ip="$1"; ssid="$2"; pass="$3"; secure="${4:-WPA}"
    esc_ssid=$(printf '%s' "$ssid" | sed 's/\\/\\\\/g; s/"/\\"/g')
    esc_pass=$(printf '%s' "$pass" | sed 's/\\/\\\\/g; s/"/\\"/g')
    payload="{\"ssid\":\"$esc_ssid\",\"secure\":\"$secure\",\"password\":\"$esc_pass\",\"mac\":\"\"}"

    [ "$R1_DRYRUN" = "1" ] && return 0

    target_ports=""
    test_r1_tcp_port "$target_ip" 8081 2 && target_ports="8081"
    test_r1_tcp_port "$target_ip" 8989 2 && target_ports="$target_ports 8989"
    test_r1_tcp_port "$target_ip" 8089 2 && target_ports="$target_ports 8089"
    [ -z "$target_ports" ] && target_ports="8081 8989 8089"

    for p in $target_ports; do
        resp=""
        if command -v curl >/dev/null 2>&1; then
            resp=$(curl -s -m 6 -X POST "http://$target_ip:$p/api/configwifi" \
                -H "Content-Type: application/json" -d "$payload" 2>/dev/null || true)
        elif command -v wget >/dev/null 2>&1; then
            resp=$(wget -q -O- --timeout=6 --header="Content-Type: application/json" \
                --post-data="$payload" "http://$target_ip:$p/api/configwifi" 2>/dev/null || true)
        fi
        printf '%s' "$resp" | grep -qi 'success.*true' && return 0
    done
    return 0
}

run_wifi_config() {
    from_ap_install="${1:-0}"
    if [ "$from_ap_install" != "1" ]; then
        read_r1_input "Nhấn Enter khi đã kết nối WiFi 'Phicomm_R1_xxxx': " "" >/dev/null || true
    fi

    if [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ]; then
        ssid="MyWiFi"; pass="12345678"; secure="WPA"
    else
        ssid=""
        while [ -z "$ssid" ]; do
            ssid=$(read_r1_input "Tên WiFi nhà (SSID, 2.4GHz): " "")
        done
        pass=$(read_r1_input "Mật khẩu WiFi (Enter nếu không có): " "")
        secure="WPA"; [ -z "$pass" ] && secure="INSECURE"
    fi

    clear_run_screen
    ui_guide "Giữ loa bật AP 192.168.43.1 trong lúc gửi WiFi."
    set_r1_install_progress 20 "Kiểm tra API 192.168.43.1"
    ap_open=0
    if test_r1_tcp_port "192.168.43.1" 8081 2 || test_r1_tcp_port "192.168.43.1" 8989 2 || test_r1_tcp_port "192.168.43.1" 8089 2; then
        ap_open=1
    fi
    if [ "$ap_open" != "1" ] && [ "$R1_DRYRUN" != "1" ] && [ "$ASSUME_YES" != "1" ]; then
        cont=$(read_r1_input "Chưa thấy cổng 8081/8989, vẫn gửi? [Y/n]: " "y")
        case "$(printf '%s' "$cont" | tr '[:upper:]' '[:lower:]')" in
            n|no) ui_warn "Đã hủy cấu hình WiFi."; return 1 ;;
        esac
    fi

    set_r1_install_progress 65 "Gửi cấu hình WiFi -> $ssid"
    send_wifi_config "192.168.43.1" "$ssid" "$pass" "$secure"
    set_r1_install_progress 100 "Hoàn tất"
    ui_ok "Đã gửi WiFi '$ssid' tới loa."

    if [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ]; then
        return 0
    fi

    scan_now=$(read_r1_input "Dò IP loa ngay? [y/N]: " "n")
    case "$(printf '%s' "$scan_now" | tr '[:upper:]' '[:lower:]')" in
        y|yes)
            sec=10
            while [ "$sec" -ge 1 ]; do
                pct=$((50 + (10 - sec) * 4))
                set_r1_install_progress "$pct" "Chờ loa nhận IP (${sec}s)"
                sleep 1
                sec=$((sec - 1))
            done

            found_ip=""
            if ensure_adb >/dev/null 2>&1 && test_r1_tcp_port "192.168.43.1" 5555 1; then
                adb connect "192.168.43.1:5555" >/dev/null 2>&1 || true
                ap_dhcp_ip=$(adb -s "192.168.43.1:5555" shell getprop dhcp.wlan0.ipaddress </dev/null 2>/dev/null | tr -d ' \r\n')
                adb disconnect "192.168.43.1:5555" >/dev/null 2>&1 || true
                if printf '%s' "$ap_dhcp_ip" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' && [ "$ap_dhcp_ip" != "192.168.43.1" ]; then
                    found_ip="$ap_dhcp_ip"
                fi
            fi
            complete_r1_install_progress

            if [ -n "$found_ip" ]; then
                ui_ok "IP mới của loa: $found_ip"
                rb=$(read_r1_input "Khởi động lại loa ($found_ip)? [Y/n]: " "y")
                case "$(printf '%s' "$rb" | tr '[:upper:]' '[:lower:]')" in
                    n|no) ;;
                    *) safe_adb_reboot "192.168.43.1:5555" ;;
                esac
            else
                ui_warn "Chưa lấy được IP qua AP; chuyển về WiFi nhà rồi dùng [4] quét LAN."
            fi
            ;;
        *)
            return 0
            ;;
    esac
    return 0
}

# ------------------------------------------------------------------------------
# 4. DÒ MẠNG & QUÉT TÌM IP LOA
# ------------------------------------------------------------------------------
detect_subnet() {
    sub=""
    if [ -n "$PY_BIN" ]; then
        sub=$("$PY_BIN" - << 'EOF' 2>/dev/null
import socket
try:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect(("8.8.8.8", 80))
    ip = s.getsockname()[0]; s.close()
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
    [ -z "$sub" ] && sub="192.168.1"
    echo "$sub"
}

scan_speaker_ip() {
    sub="${1:-$(detect_subnet)}"
    scan_tmp="/tmp/r1_scan_$$"
    rm -rf "$scan_tmp" 2>/dev/null || true
    mkdir -p "$scan_tmp"

    clear_run_screen
    ui_guide "Cùng mạng $sub.0/24; chờ quét IP loa."
    set_r1_install_progress 35 "Quét LAN $sub.0/24"

    if [ -n "$PY_BIN" ]; then
        "$PY_BIN" - "$sub" << 'EOF' > "$scan_tmp/adb_ips.txt" 2>/dev/null || true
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
EOF
    else
        idx=1
        while [ "$idx" -le 254 ]; do
            bend=$((idx + 24)); [ "$bend" -gt 254 ] && bend=254
            i="$idx"
            while [ "$i" -le "$bend" ]; do
                (
                    target="${sub}.${i}"
                    if test_r1_tcp_port "$target" 5555 1; then
                        printf '%s|5555\n' "$target" >> "$scan_tmp/adb_ips.txt"
                    elif test_r1_tcp_port "$target" 8080 1; then
                        printf '%s|8080\n' "$target" >> "$scan_tmp/adb_ips.txt"
                    fi
                ) &
                i=$((i + 1))
            done
            wait
            idx=$((bend + 1))
        done
    fi

    set_r1_install_progress 80 "Xác thực ADB loa"
    TOTAL_FOUND=0
    if [ -s "$scan_tmp/adb_ips.txt" ]; then
        while IFS='|' read -r cand_ip cand_port || [ -n "$cand_ip" ]; do
            cand_ip=$(printf '%s' "$cand_ip" | tr -d ' \r\n')
            [ -z "$cand_ip" ] && continue
            [ "$cand_port" = "8080" ] && ! test_r1_tcp_port "$cand_ip" 5555 1 && revive_speaker "$cand_ip" && sleep 1
            test_r1_tcp_port "$cand_ip" 5555 1 || continue
            TOTAL_FOUND=$((TOTAL_FOUND + 1))
            echo "$cand_ip" >> "$scan_tmp/ips.txt"
        done < "$scan_tmp/adb_ips.txt"
    fi

    complete_r1_install_progress
    if [ "$TOTAL_FOUND" -gt 0 ]; then
        list_txt=$(awk '{printf "[%d]%s ", NR, $0}' "$scan_tmp/ips.txt")
        ui_ok "Tìm thấy $TOTAL_FOUND loa: $list_txt"
    else
        ui_warn "Không thấy loa trên $sub.0/24."
    fi
}

select_target_speaker() {
    TARGET_IP=""
    scan_speaker_ip
    if [ "$TOTAL_FOUND" -gt 0 ]; then
        pick=$(read_r1_input "Chọn số thứ tự loa (1-$TOTAL_FOUND) hoặc IP [1]: " "1")
        if [ "$pick" -ge 1 ] 2>/dev/null && [ "$pick" -le "$TOTAL_FOUND" ] 2>/dev/null; then
            TARGET_IP=$(sed -n "${pick}p" "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
        elif printf '%s' "$pick" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}'; then
            TARGET_IP="$pick"
        else
            TARGET_IP=$(head -n 1 "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
        fi
    else
        TARGET_IP=$(read_r1_input "Không tìm thấy loa tự động. Nhập IP thủ công (Enter để quay lại): " "")
    fi
    rm -rf "$scan_tmp" 2>/dev/null || true
    TARGET_IP=$(printf '%s' "$TARGET_IP" | tr -d ' \r\n')
}

# ------------------------------------------------------------------------------
# 5. APK & ADB CONNECT
# ------------------------------------------------------------------------------
clean_all_cached_apks() {
    rm -f "$CACHE_DIR"/ai-box*.apk* "$CACHE_DIR"/*.apk.tmp /tmp/ai-box*.apk 2>/dev/null || true
    if [ -n "$SERIAL" ]; then
        adb -s "$SERIAL" shell "rm -f /data/local/tmp/*.apk /sdcard/*.apk /sdcard/Download/*.apk 2>/dev/null" >/dev/null 2>&1 || true
    fi
}

ensure_apk() {
    force_fresh="$1"
    cache_file="$CACHE_DIR/ai-box-plus-app.apk"
    [ "$force_fresh" = "1" ] && clean_all_cached_apks
    mkdir -p "$CACHE_DIR" 2>/dev/null || true

    if [ "$SCRIPT_DIR" != "/tmp" ] && [ "$SCRIPT_DIR" != "$HOME" ]; then
        for f in "$SCRIPT_DIR"/ai-box*.apk "$SCRIPT_DIR"/R1_*.apk; do
            [ -f "$f" ] || continue
            case "${f##*/}" in *EchoService*) continue ;; esac
            cp -f "$f" "$cache_file"
            return 0
        done
    fi

    [ "$force_fresh" != "1" ] && [ -f "$cache_file" ] && [ "$(wc -c < "$cache_file" 2>/dev/null || echo 0)" -ge 1000000 ] && return 0
    [ "$R1_DRYRUN" = "1" ] && return 0

    TS=$(date +%s 2>/dev/null || echo 1)
    url=$(curl -k -fsSL --connect-timeout 15 --max-time 30 "$BASE_URL/version.json?t=$TS" 2>/dev/null | sed -n 's/.*"url": *"\([^"]*\)".*/\1/p' | head -n 1)
    [ -z "$url" ] && return 1
    curl -k -fsSL --connect-timeout 20 --max-time 60 -o "$cache_file.tmp" "$url?t=$TS" 2>/dev/null && mv -f "$cache_file.tmp" "$cache_file"
    [ -f "$cache_file" ] && [ "$(wc -c < "$cache_file" 2>/dev/null || echo 0)" -ge 1000000 ]
}

robust_adb_connect() {
    serial="$1"; tip="$2"
    [ "$R1_DRYRUN" = "1" ] && return 0
    adb start-server >/dev/null 2>&1 || true

    if test_r1_tcp_port "$tip" 5555 1; then
        adb disconnect "$serial" >/dev/null 2>&1 || true
        adb connect "$serial" >/dev/null 2>&1 || true
        sleep 1
        [ "$(adb -s "$serial" get-state 2>/dev/null | tr -d ' \r\n')" = "device" ] && return 0
    fi

    revive_speaker "$tip"
    sleep 2
    try=1
    while [ "$try" -le 8 ]; do
        if test_r1_tcp_port "$tip" 5555 1; then
            adb disconnect "$serial" >/dev/null 2>&1 || true
            adb connect "$serial" >/dev/null 2>&1 || true
            sleep 1
            [ "$(adb -s "$serial" get-state 2>/dev/null | tr -d ' \r\n')" = "device" ] && return 0
        fi
        sleep 1
        try=$((try + 1))
    done
    return 1
}

invoke_adb_install_step() {
    require_success="$1"; shift
    output=$(adb "$@" 2>&1)
    exit_code=$?
    if [ "$exit_code" -ne 0 ] || { [ "$require_success" = "1" ] && ! printf '%s\n' "$output" | grep -qi "success"; }; then
        if [ "$require_success" = "1" ]; then
            chk=1
            while [ "$chk" -le 10 ]; do
                sleep 3
                adb connect "$SERIAL" >/dev/null 2>&1 || true
                adb -s "$SERIAL" shell pm path info.dourok.voicebot 2>/dev/null | grep -q "info.dourok.voicebot" && return 0
                chk=$((chk + 1))
            done
        fi
        return 1
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 6. CÀI ĐẶT APK (LAN / AP)
# ------------------------------------------------------------------------------
do_execute_install() {
    target_ip=$(printf '%s' "$1" | tr -d '[:space:]')
    target_ip="${target_ip%:5555}"
    clean_mode="${2:-1}"
    SERIAL="$target_ip:5555"

    clear_run_screen
    ui_guide "Không rút nguồn loa khi đang cài AIBoxPlus."
    ensure_adb || return 1

    need_fresh=1; [ "$target_ip" = "192.168.43.1" ] && need_fresh=0
    set_r1_install_progress 15 "Chuẩn bị file APK"
    ensure_apk "$need_fresh" || { ui_err "Không tìm thấy/tải được APK."; return 1; }

    set_r1_install_progress 30 "Kết nối ADB $SERIAL"
    robust_adb_connect "$SERIAL" "$target_ip" || { ui_err "Không kết nối được ADB tới $SERIAL."; return 1; }

    if [ "$R1_DRYRUN" != "1" ]; then
        set_r1_install_progress 45 "Cấp quyền hệ thống"
        adb -s "$SERIAL" shell settings put secure install_non_market_apps 1 >/dev/null 2>&1 || true

        if [ "$clean_mode" = "1" ]; then
            set_r1_install_progress 55 "Dọn app rác cũ"
            adb -s "$SERIAL" shell "rm -rf /sdcard/otaprop.txt /sdcard/incremental*.zip /data/local/tmp/* 2>/dev/null" >/dev/null 2>&1 || true
            for pkg in airskill exceptionreporter systemtool device otaservice productiontest bugreport; do
                adb -s "$SERIAL" shell /system/bin/pm hide "com.phicomm.speaker.$pkg" >/dev/null 2>&1 || true
            done
            adb -s "$SERIAL" shell /system/bin/pm unhide com.phicomm.speaker.ijetty >/dev/null 2>&1 || true
            adb -s "$SERIAL" shell /system/bin/pm unhide com.phicomm.speaker.netctl >/dev/null 2>&1 || true
            adb -s "$SERIAL" shell /system/bin/pm uninstall info.dourok.voicebot >/dev/null 2>&1 || true
        fi

        set_r1_install_progress 70 "Đẩy APK vào loa"
        invoke_adb_install_step 0 -s "$SERIAL" push "$CACHE_DIR/ai-box-plus-app.apk" /data/local/tmp/ai-box-plus-app.apk || {
            clean_all_cached_apks; ui_err "Push APK thất bại ($SERIAL)."; return 1;
        }

        set_r1_install_progress 82 "Cài đặt APK (pm install)"
        invoke_adb_install_step 1 -s "$SERIAL" shell /system/bin/pm install -r /data/local/tmp/ai-box-plus-app.apk || {
            clean_all_cached_apks; ui_err "pm install thất bại."; return 1;
        }

        set_r1_install_progress 92 "Khởi động AI & WebUI"
        adb -s "$SERIAL" shell "rm -f /data/local/tmp/*.apk 2>/dev/null" >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell monkey -p info.dourok.voicebot -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell am start -n info.dourok.voicebot/info.dourok.voicebot.java.activities.MainActivity >/dev/null 2>&1 || true
        adb -s "$SERIAL" shell am broadcast -a info.dourok.voicebot.START >/dev/null 2>&1 || true
        sleep 3
    fi

    set_r1_install_progress 100 "Hoàn tất"
    clean_all_cached_apks
    ui_ok "Cài xong -> http://$target_ip:8081/"

    if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
        if [ "$target_ip" = "192.168.43.1" ]; then
            cfg=$(read_r1_input "Cấu hình WiFi nhà cho loa ngay bây giờ? [Y/n]: " "y")
            case "$(printf '%s' "$cfg" | tr '[:upper:]' '[:lower:]')" in
                n|no) ;;
                *) run_wifi_config 1 ;;
            esac
        else
            rb=$(read_r1_input "Khởi động lại loa ngay bây giờ? [y/N]: " "n")
            case "$(printf '%s' "$rb" | tr '[:upper:]' '[:lower:]')" in
                y|yes) safe_adb_reboot "$SERIAL" ;;
                *) adb disconnect "$SERIAL" >/dev/null 2>&1 || true ;;
            esac
        fi
    else
        adb disconnect "$SERIAL" >/dev/null 2>&1 || true
    fi
    return 0
}

run_lan_install() {
    select_target_speaker; [ -z "$TARGET_IP" ] && return 1
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA %s%s\n' "$C_YELLOW" "$TARGET_IP" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài mới hoàn toàn (Clean Install)"
    echo "  2) Cập nhật / Nâng cấp (Update)"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    mode=$(read_r1_input "Chọn chế độ [1-2, Mặc định: 1]: " "1")
    [ "$mode" = "2" ] && do_execute_install "$TARGET_IP" 0 || do_execute_install "$TARGET_IP" 1
}

run_ap_install() {
    clear_run_screen
    ui_guide "Tải APK trước, sau đó nối WiFi Phicomm_R1_xxxx."
    set_r1_install_progress 20 "Tải sẵn APK"
    ensure_apk 1 || { ui_err "Không tải trước được APK."; return 1; }
    complete_r1_install_progress
    read_r1_input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi của Loa: " "" >/dev/null || true
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA (AP MODE)%s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài mới hoàn toàn (Clean Install)"
    echo "  2) Cập nhật / Nâng cấp (Update)"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    mode=$(read_r1_input "Chọn chế độ [1-2, Mặc định: 1]: " "1")
    [ "$mode" = "2" ] && do_execute_install "192.168.43.1" 0 || do_execute_install "192.168.43.1" 1
}

# ------------------------------------------------------------------------------
# 7. CẬP NHẬT FIRMWARE ROM -> 3448 (PREFETCH 1 LẦN CHO AP MODE)
# ------------------------------------------------------------------------------
has_firmware_asset_local() {
    rel_path="$1"; cache_name="$2"
    url_rel=$(printf '%s' "$rel_path" | tr '\\' '/')
    for d in "$SCRIPT_DIR" "$(pwd 2>/dev/null)"; do
        [ -z "$d" ] || [ "$d" = "/tmp" ] && continue
        [ -s "$d/$url_rel" ] && return 0
    done
    [ -s "$CACHE_DIR/$cache_name" ] && return 0
    return 1
}

get_firmware_asset() {
    rel_path="$1"; cache_name="$2"
    url_rel=$(printf '%s' "$rel_path" | tr '\\' '/')
    for d in "$SCRIPT_DIR" "$(pwd 2>/dev/null)"; do
        [ -z "$d" ] || [ "$d" = "/tmp" ] && continue
        [ -s "$d/$url_rel" ] && { printf '%s' "$d/$url_rel"; return 0; }
    done
    mkdir -p "$CACHE_DIR" 2>/dev/null || true
    cache_file="$CACHE_DIR/$cache_name"
    [ -s "$cache_file" ] && { printf '%s' "$cache_file"; return 0; }
    curl -k -fsSL --connect-timeout 20 --max-time 240 "$BASE_URL/$url_rel" -o "$cache_file.tmp" 2>/dev/null && mv -f "$cache_file.tmp" "$cache_file" && [ -s "$cache_file" ] && { printf '%s' "$cache_file"; return 0; }
    rm -f "$cache_file.tmp" 2>/dev/null || true
    return 1
}

prefetch_all_ota_ap() {
    mkdir -p "$CACHE_DIR" 2>/dev/null || true
    [ "$R1_DRYRUN" = "1" ] && return 0

    total=1; done_cnt=0
    for v in $OTA_STAGES; do total=$((total + 2)); done

    set_r1_install_progress 1 "Tải EchoService.apk (1 lần)"
    get_firmware_asset "new_EchoService.apk" "new_EchoService.apk" >/dev/null 2>&1 || true
    done_cnt=$((done_cnt + 1))

    for v in $OTA_STAGES; do
        z_rel="firmware/incremental-ota-${v}.zip"; z_cache="incremental-ota-${v}.zip"
        t_rel="ota/ota-${v}.txt"; t_cache="ota-${v}.txt"

        if ! has_firmware_asset_local "$z_rel" "$z_cache"; then
            pct=$((done_cnt * 100 / total))
            set_r1_install_progress "$pct" "Tải $z_cache"
            get_firmware_asset "$z_rel" "$z_cache" >/dev/null 2>&1 || true
        fi
        done_cnt=$((done_cnt + 1))

        if ! has_firmware_asset_local "$t_rel" "$t_cache"; then
            pct=$((done_cnt * 100 / total))
            set_r1_install_progress "$pct" "Tải $t_cache"
            get_firmware_asset "$t_rel" "$t_cache" >/dev/null 2>&1 || true
        fi
        done_cnt=$((done_cnt + 1))
    done
    set_r1_install_progress 100 "Đã đồng bộ cache OTA"
    complete_r1_install_progress
}

clean_ota_cache_prompt() {
    [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ] && return 0
    ans=$(read_r1_input "Đã lên 3448. Xóa file OTA tạm trong $CACHE_DIR? [y/N]: " "n")
    case "$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')" in
        y|yes)
            rm -f "$CACHE_DIR"/new_EchoService.apk "$CACHE_DIR"/incremental-ota-*.zip "$CACHE_DIR"/ota-*.txt 2>/dev/null || true
            ui_ok "Đã xóa file OTA tạm."
            ;;
    esac
}

run_firmware_update() {
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Quét tìm loa trong mạng LAN"
    echo "  2) Kết nối qua WiFi của loa (AP Mode: 192.168.43.1)"
    echo "  3) Nhập địa chỉ IP loa thủ công"
    echo "  0) Quay lại menu chính"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    src=$(read_r1_input "Chọn cách kết nối [1-3, Mặc định: 1]: " "1")
    case "$src" in
        0) return 0 ;;
        2) fw_ip="192.168.43.1" ;;
        3) fw_ip=$(read_r1_input "Nhập IP loa: " "") ;;
        *) select_target_speaker; fw_ip="$TARGET_IP" ;;
    esac
    [ -z "$fw_ip" ] && return 1
    fw_ip="${fw_ip%%:*}"; fw_serial="${fw_ip}:5555"
    ensure_adb || return 1

    if [ "$fw_ip" = "192.168.43.1" ]; then
        clear_run_screen
        ui_guide "Đang ở WiFi nhà: tải sẵn toàn bộ gói OTA 1 lần."
        prefetch_all_ota_ap
        ui_ok "Cache OTA sẵn sàng tại $CACHE_DIR."
        ui_guide "Đổi WiFi sang 'Phicomm_R1_xxxx' rồi bấm Enter để đọc ROM."
        read_r1_input "Enter: " "" >/dev/null || true
    fi

    clear_run_screen
    ui_guide "Không rút nguồn loa khi đang kiểm tra/flash ROM."
    set_r1_install_progress 20 "Kết nối & đọc ROM $fw_serial"
    robust_adb_connect "$fw_serial" "$fw_ip" || { ui_err "Không kết nối được $fw_serial."; return 1; }
    fw_ver=$(adb -s "$fw_serial" shell getprop ro.build.version.incremental </dev/null 2>/dev/null | tr -d '\r\n')
    complete_r1_install_progress

    if [ "$fw_ver" = "3448" ]; then
        ui_ok "Loa $fw_ip đã ở ROM 3448."
        [ "$fw_ip" = "192.168.43.1" ] && clean_ota_cache_prompt
        adb disconnect "$fw_serial" >/dev/null 2>&1 || true
        return 0
    fi

    case "$fw_ver" in
        3119) fw_next="3166" ;;
        3166) fw_next="3331" ;;
        3174) fw_next="3318" ;;
        3318) fw_next="3331" ;;
        3331|3415) fw_next="3448" ;;
        *) ui_warn "Không hỗ trợ OTA cho ROM '$fw_ver'."; adb disconnect "$fw_serial" >/dev/null 2>&1 || true; return 1 ;;
    esac

    ui_guide "ROM hiện tại: $fw_ver -> chặng tiếp: $fw_next."
    cf=$(read_r1_input "Enter xác nhận flash $fw_ver -> $fw_next (n=hủy): " "y")
    case "$(printf '%s' "$cf" | tr '[:upper:]' '[:lower:]')" in
        n|no) adb disconnect "$fw_serial" >/dev/null 2>&1 || true; return 0 ;;
    esac

    echo_apk=$(get_firmware_asset "new_EchoService.apk" "new_EchoService.apk") || { ui_err "Thiếu new_EchoService.apk."; return 1; }
    fw_zip=$(get_firmware_asset "firmware/incremental-ota-${fw_ver}.zip" "incremental-ota-${fw_ver}.zip") || { ui_err "Thiếu incremental-ota-${fw_ver}.zip."; return 1; }
    ota_txt=$(get_firmware_asset "ota/ota-${fw_ver}.txt" "ota-${fw_ver}.txt") || { ui_err "Thiếu ota-${fw_ver}.txt."; return 1; }

    set_r1_install_progress 65 "Đẩy EchoService & OTA ($fw_ver)"
    adb -s "$fw_serial" shell "am force-stop info.dourok.voicebot; /system/bin/pm unhide com.phicomm.speaker.otaservice; rm -f /sdcard/otaprop.txt /sdcard/incremental*.zip" </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" push "$echo_apk" /data/local/tmp/new_EchoService.apk </dev/null >/dev/null 2>&1 || { ui_err "Push EchoService lỗi."; return 1; }
    adb -s "$fw_serial" shell /system/bin/pm install -r -d /data/local/tmp/new_EchoService.apk </dev/null >/dev/null 2>&1 || true
    adb -s "$fw_serial" push "$fw_zip" "/sdcard/incremental-ota-${fw_ver}.zip" </dev/null >/dev/null 2>&1 || { ui_err "Push OTA zip lỗi."; return 1; }
    adb -s "$fw_serial" push "$ota_txt" /sdcard/otaprop.txt </dev/null >/dev/null 2>&1 || { ui_err "Push otaprop.txt lỗi."; return 1; }

    set_r1_install_progress 95 "Khởi động lại flash ROM"
    safe_adb_reboot "$fw_serial"
    if [ "$fw_next" = "3448" ]; then
        ui_ok "Đã gửi chặng cuối -> 3448; chờ 2-4 phút rồi kiểm tra lại."
    else
        ui_ok "Đã gửi $fw_ver -> $fw_next; chờ flash xong rồi chạy lại [5]->[2] (dùng sẵn cache)."
    fi
    return 0
}

# ------------------------------------------------------------------------------
# 8. MENU GỐC & CLI
# ------------------------------------------------------------------------------
show_menu() {
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s     BỘ CÀI ĐẶT PHICOMM R1 (AI-BOX PLUS)     %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo ""
    echo "  1) Cấu hình WiFi cho loa (AP Mode)"
    echo ""
    echo "  2) Cài đặt qua mạng LAN (Quét tìm IP loa)"
    echo ""
    echo "  3) Cài đặt trực tiếp qua WiFi Loa (AP Mode)"
    echo ""
    echo "  4) Quét LAN, kiểm tra ROM & Khởi động lại loa"
    echo ""
    echo "  5) Cập nhật Firmware ROM lên 3448 (Fix lỗi LED)"
    echo ""
    echo "  6) Thoát"
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    CHOICE=$(read_r1_input "Chọn [1-6]: " "6")
    CHOICE=$(printf '%s' "$CHOICE" | tr -d ' \r\n')
    [ -z "$CHOICE" ] && CHOICE="6"
}

[ -n "$RUN_WIFI_CLI" ] && { run_wifi_config; exit $?; }
[ -n "$RUN_SCAN_CLI" ] && { scan_speaker_ip; exit 0; }
[ -n "$RUN_CLEAN_CLI" ] && [ -n "$USER_IP" ] && { do_execute_install "$USER_IP" 1; exit $?; }
[ -n "$RUN_AIONLY_CLI" ] && [ -n "$USER_IP" ] && { do_execute_install "$USER_IP" 0; exit $?; }
[ -n "$USER_IP" ] && { do_execute_install "$USER_IP" 0; exit $?; }

setup_tools
while :; do
    show_menu
    case "$CHOICE" in
        1) run_wifi_config ;;
        2) run_lan_install ;;
        3) run_ap_install ;;
        4)
            scan_speaker_ip
            if [ "$TOTAL_FOUND" -gt 0 ]; then
                rb=$(read_r1_input "STT reboot (Enter=bỏ): " "")
                if [ -n "$rb" ]; then
                    ip=$(sed -n "${rb}p" "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
                    [ -n "$ip" ] && ensure_adb && robust_adb_connect "$ip:5555" "$ip" && { safe_adb_reboot "$ip:5555"; ui_ok "Đã reboot $ip."; }
                fi
            fi
            rm -rf "$scan_tmp" 2>/dev/null || true
            ;;
        5) run_firmware_update ;;
        6|q|Q|exit) ui_ok "Đã thoát."; break ;;
        *) ui_warn "Chọn 1-6."; continue ;;
    esac
    if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
        read_r1_input "Enter về menu: " "" >/dev/null || true
    fi
    clear_run_screen
done