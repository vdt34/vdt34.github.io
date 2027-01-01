#!/bin/sh
# =================================================================
# BỘ CÀI ĐẶT PHICOMM R1 - iSH (iPhone)
# Tự chọn APK mới nhất: Local semver (r1-ai-v2-*.apk) -> version.json
# URL gốc: https://vdt34.github.io/r1-ai-v2/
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
BASE_URL="${NABU_R1_BASE:-https://vdt34.github.io/r1-ai-v2}"
APK_NAME=""
APK_URL=""
APK_VERSION=""
APK_SHA256=""
PREPARED_APK_PATH=""
PREPARED_APK_NAME=""
OTA_WIFI_SSID=""
OTA_WIFI_PASS=""
OTA_WIFI_SECURE="WPA"
PKG_NAME="com.vdt.r1ai"
REMOTE_APK="/data/local/tmp/r1-ai-v2.apk"
REMOTE_LOG="/data/local/tmp/install.log"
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
# 1. CÔNG CỤ TRÊN iSH (APK / ADB / NC)
# ------------------------------------------------------------------------------
setup_tools() {
    mkdir -p "$HOME/.android" "$CACHE_DIR" 2>/dev/null || true
    [ "$R1_DRYRUN" = "1" ] && return 0

    if ! command -v curl >/dev/null 2>&1 && command -v apk >/dev/null 2>&1; then
        set_r1_install_progress 10 "Cài đặt curl (apk)"
        apk add --no-cache curl >/dev/null 2>&1 || true
    fi

    if ! command -v adb >/dev/null 2>&1 || ! command -v nc >/dev/null 2>&1; then
        set_r1_install_progress 30 "Cài đặt android-tools (apk)"
        if command -v apk >/dev/null 2>&1; then
            [ -f /etc/apk/repositories ] && sed -i 's/^#\(.*\/community\)/\1/' /etc/apk/repositories 2>/dev/null || true
            apk update >/dev/null 2>&1 || true
            apk add --no-cache android-tools netcat-openbsd >/dev/null 2>&1 || apk add --no-cache android-tools >/dev/null 2>&1 || true
        fi
    fi
    complete_r1_install_progress
}

ensure_adb() {
    [ "$R1_DRYRUN" = "1" ] && return 0
    command -v adb >/dev/null 2>&1 && return 0
    setup_tools
    command -v adb >/dev/null 2>&1 && return 0
    ui_err "Không tìm thấy adb trên iSH."
    return 1
}

# ------------------------------------------------------------------------------
# 2. ĐÁNH THỨC ADB & REBOOT AN TOÀN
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
# 3. CẤU HÌNH WIFI (r1-ai-v2 /api/wifi/connect -> fallback /api/configwifi)
# ------------------------------------------------------------------------------
send_wifi_config() {
    target_ip="$1"; ssid="$2"; pass="$3"; secure="${4:-WPA}"
    esc_ssid=$(printf '%s' "$ssid" | sed 's/\\/\\\\/g; s/"/\\"/g')
    esc_pass=$(printf '%s' "$pass" | sed 's/\\/\\\\/g; s/"/\\"/g')
    v2_payload="{\"ssid\":\"$esc_ssid\",\"password\":\"$esc_pass\"}"
    legacy_payload="{\"ssid\":\"$esc_ssid\",\"secure\":\"$secure\",\"password\":\"$esc_pass\",\"mac\":\"\"}"

    [ "$R1_DRYRUN" = "1" ] && return 0
    command -v curl >/dev/null 2>&1 || return 1

    # Ưu tiên API của r1-ai-v2 trên cổng 8081: POST /api/wifi/connect
    if test_r1_tcp_port "$target_ip" 8081 2; then
        resp=$(curl -s --connect-timeout 3 -m 6 -X POST "http://$target_ip:8081/api/wifi/connect" \
            -H "Content-Type: application/json" -d "$v2_payload" 2>/dev/null || true)
        if printf '%s' "$resp" | grep -qE '"ok"[[:space:]]*:[[:space:]]*true'; then
            return 0
        fi
    fi

    # Fallback cho loa ROM gốc / bản cũ: POST /api/configwifi
    target_ports=""
    test_r1_tcp_port "$target_ip" 8081 2 && target_ports="8081"
    test_r1_tcp_port "$target_ip" 8989 2 && target_ports="$target_ports 8989"
    test_r1_tcp_port "$target_ip" 8089 2 && target_ports="$target_ports 8089"
    [ -z "$target_ports" ] && target_ports="8081 8989 8089"

    for p in $target_ports; do
        resp=$(curl -s --connect-timeout 3 -m 6 -X POST "http://$target_ip:$p/api/configwifi" \
            -H "Content-Type: application/json" -d "$legacy_payload" 2>/dev/null || true)
        printf '%s' "$resp" | grep -qi 'success.*true' && return 0
    done
    return 1
}

run_wifi_config() {
    from_ap_install="${1:-0}"
    if [ "$from_ap_install" = "0" ]; then
        read_r1_input "Nhấn Enter khi đã kết nối WiFi 'Phicomm_R1_xxxx': " "" >/dev/null || true
    fi

    if [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ]; then
        ssid="MyWiFi"; pass="12345678"; secure="WPA"
    else
        use_saved="n"
        if [ "$from_ap_install" = "2" ] && [ -n "$OTA_WIFI_SSID" ]; then
            reuse=$(read_r1_input "Dùng lại WiFi '$OTA_WIFI_SSID'? [Y/n]: " "y")
            case "$(printf '%s' "$reuse" | tr '[:upper:]' '[:lower:]')" in
                n|no) use_saved="n" ;;
                *) use_saved="y" ;;
            esac
        fi
        if [ "$use_saved" = "y" ]; then
            ssid="$OTA_WIFI_SSID"
            pass="$OTA_WIFI_PASS"
            secure="$OTA_WIFI_SECURE"
        else
            ssid=""
            while [ -z "$ssid" ]; do
                ssid=$(read_r1_input "Tên WiFi nhà (SSID, 2.4GHz): " "")
            done
            pass=$(read_r1_input "Mật khẩu WiFi (Enter nếu không có): " "")
            secure="WPA"; [ -z "$pass" ] && secure="INSECURE"
            if [ "$from_ap_install" = "2" ]; then
                OTA_WIFI_SSID="$ssid"
                OTA_WIFI_PASS="$pass"
                OTA_WIFI_SECURE="$secure"
            fi
        fi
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
    if send_wifi_config "192.168.43.1" "$ssid" "$pass" "$secure"; then
        set_r1_install_progress 100 "Hoàn tất"
        ui_ok "Đã gửi WiFi '$ssid' tới loa."
    else
        complete_r1_install_progress
        ui_err "Không gửi được WiFi '$ssid' tới 192.168.43.1 (kiểm tra đang nối WiFi loa hoặc mở http://192.168.43.1:8081 để nhập tay)."
        return 1
    fi

    [ "$from_ap_install" = "2" ] && return 0
    [ "$ASSUME_YES" = "1" ] || [ "$R1_DRYRUN" = "1" ] && return 0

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
    ui_guide "Cùng mạng $sub.0/24; chờ quét IP & đọc thông tin loa."
    set_r1_install_progress 35 "Quét LAN $sub.0/24"

    if [ -n "$PY_BIN" ]; then
        "$PY_BIN" - "$sub" << 'EOF' > "$scan_tmp/adb_ips.txt" 2>/dev/null || true
import sys, socket
from concurrent.futures import ThreadPoolExecutor
prefix = sys.argv[1]
def probe(i):
    ip = f"{prefix}.{i}"
    open_ports = []
    for port in (5555, 8081, 8080):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(0.5)
        try:
            if s.connect_ex((ip, port)) == 0:
                open_ports.append(str(port))
        except Exception:
            pass
        finally:
            try: s.close()
            except Exception: pass
    if open_ports:
        return f"{ip}|{','.join(open_ports)}"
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
                    ports_open=""
                    if test_r1_tcp_port "$target" 5555 1; then
                        ports_open="5555"
                    fi
                    if test_r1_tcp_port "$target" 8081 1; then
                        ports_open="${ports_open:+$ports_open,}8081"
                    fi
                    if test_r1_tcp_port "$target" 8080 1; then
                        ports_open="${ports_open:+$ports_open,}8080"
                    fi
                    [ -n "$ports_open" ] && printf '%s|%s\n' "$target" "$ports_open" >> "$scan_tmp/adb_ips.txt"
                ) &
                i=$((i + 1))
            done
            wait
            idx=$((bend + 1))
        done
    fi

    set_r1_install_progress 75 "Xác thực ADB & đọc thông tin loa"
    TOTAL_FOUND=0
    if [ -s "$scan_tmp/adb_ips.txt" ]; then
        while IFS='|' read -r cand_ip cand_ports || [ -n "$cand_ip" ]; do
            cand_ip=$(printf '%s' "$cand_ip" | tr -d ' \r\n')
            cand_ports=$(printf '%s' "$cand_ports" | tr -d ' \r\n')
            [ -z "$cand_ip" ] && continue
            has_5555=0; has_8080=0; has_8081=0
            case ",$cand_ports," in *,5555,*) has_5555=1 ;; esac
            case ",$cand_ports," in *,8080,*) has_8080=1 ;; esac
            case ",$cand_ports," in *,8081,*) has_8081=1 ;; esac
            if [ "$has_5555" = "0" ] && [ "$has_8080" = "1" ]; then
                revive_speaker "$cand_ip"
                sleep 1
                test_r1_tcp_port "$cand_ip" 5555 1 && has_5555=1
            fi
            if [ "$has_5555" = "1" ]; then
                TOTAL_FOUND=$((TOTAL_FOUND + 1))
                echo "$cand_ip" >> "$scan_tmp/ips.txt"
                p_list=""
                [ "$has_5555" = "1" ] && p_list="${p_list:+$p_list }ADB:5555"
                [ "$has_8081" = "1" ] && p_list="${p_list:+$p_list }WebUI:8081"
                [ "$has_8080" = "1" ] && p_list="${p_list:+$p_list }Shell:8080"
                probe_speaker_info "$cand_ip" "$has_5555" "$has_8081" "$p_list" "$TOTAL_FOUND" >> "$scan_tmp/info.txt"
            fi
        done < "$scan_tmp/adb_ips.txt"
    fi

    complete_r1_install_progress
    if [ "$TOTAL_FOUND" -gt 0 ]; then
        ui_ok "Tìm thấy $TOTAL_FOUND loa Phicomm R1 trên $sub.0/24:"
        printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
        cat "$scan_tmp/info.txt"
        printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    else
        ui_warn "Không thấy loa trên $sub.0/24."
    fi
}

run_cmd_timeout() {
    rt_sec="$1"
    shift
    ( "$@" </dev/null ) &
    rt_pid=$!
    rt_w=0
    while [ "$rt_w" -lt "$rt_sec" ]; do
        kill -0 "$rt_pid" 2>/dev/null || break
        sleep 1
        rt_w=$((rt_w + 1))
    done
    if kill -0 "$rt_pid" 2>/dev/null; then
        kill -9 "$rt_pid" 2>/dev/null || true
    fi
    wait "$rt_pid" 2>/dev/null || true
}

json_get_str() {
    jg_json="$1"
    jg_key="$2"
    if [ -n "$PY_BIN" ]; then
        printf '%s' "$jg_json" | "$PY_BIN" -c '
import json, sys
try:
    d = json.loads(sys.stdin.read())
    v = d.get(sys.argv[1], "")
    if isinstance(v, (str, int, float)) and v is not None:
        print(str(v).strip())
except Exception:
    pass
' "$jg_key" 2>/dev/null
        return 0
    fi
    printf '%s' "$jg_json" | tr -d '\r\n' | sed -n "s/.*\"${jg_key}\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1
}

probe_speaker_info() {
    sp_ip="$1"
    sp_has5555="$2"
    sp_has8081="$3"
    sp_ports_txt="$4"
    sp_idx="$5"

    sp_name=""
    sp_rom=""
    sp_os=""
    sp_appver=""
    sp_mac=""
    sp_uptime=""
    sp_ram=""
    sp_temp=""

    # Nguồn 1: WebUI :8081/api/system (nhanh, không chiếm ADB)
    if [ "$sp_has8081" = "1" ] && command -v curl >/dev/null 2>&1; then
        sp_json=$(curl -s --connect-timeout 2 --max-time 3 "http://$sp_ip:8081/api/system" 2>/dev/null || true)
        if [ -n "$sp_json" ]; then
            sp_name=$(json_get_str "$sp_json" "deviceName")
            sp_rom=$(json_get_str "$sp_json" "romBuild")
            sp_os=$(json_get_str "$sp_json" "osVersion")
            sp_appver=$(json_get_str "$sp_json" "appVersion")
            sp_mac=$(json_get_str "$sp_json" "deviceId")
            sp_uptime=$(json_get_str "$sp_json" "uptime")
            if [ -z "$sp_uptime" ]; then
                sp_upsec=$(json_get_str "$sp_json" "uptimeSec")
                if [ -n "$sp_upsec" ] && [ "$sp_upsec" -ge 0 ] 2>/dev/null; then
                    sp_h=$((sp_upsec / 3600))
                    sp_m=$(((sp_upsec % 3600) / 60))
                    if [ "$sp_h" -gt 0 ]; then
                        sp_uptime="${sp_h}h ${sp_m}m"
                    else
                        sp_uptime="${sp_m}m"
                    fi
                fi
            fi
            sp_ram=$(json_get_str "$sp_json" "ramFree")
            if [ -z "$sp_ram" ]; then
                sp_rammb=$(json_get_str "$sp_json" "ramFreeMb")
                [ -n "$sp_rammb" ] && sp_ram="${sp_rammb} MB"
            fi
            sp_temp=$(json_get_str "$sp_json" "cpuTemp")
            if [ -z "$sp_temp" ]; then
                sp_tempc=$(json_get_str "$sp_json" "cpuTempC")
                [ -n "$sp_tempc" ] && [ "$sp_tempc" != "null" ] && sp_temp="${sp_tempc}°C"
            fi
        fi
    fi

    # Nguồn 2: ADB gộp 1 lệnh nếu còn thiếu thông tin
    if [ "$sp_has5555" = "1" ] && [ "$R1_DRYRUN" != "1" ] && command -v adb >/dev/null 2>&1; then
        if [ -z "$sp_rom" ] || [ -z "$sp_name" ] || [ -z "$sp_appver" ] || [ -z "$sp_mac" ]; then
            sp_ser="$sp_ip:5555"
            run_cmd_timeout 3 adb connect "$sp_ser" >/dev/null 2>&1 || true
            sp_raw=$(run_cmd_timeout 4 adb -s "$sp_ser" shell 'echo "M=$(getprop ro.product.model)"; echo "R=$(getprop ro.build.version.incremental)"; echo "O=$(getprop ro.build.version.release)"; echo "A=$(cat /sys/class/net/wlan0/address 2>/dev/null)"; echo "V=$(dumpsys package com.vdt.r1ai 2>/dev/null | grep versionName | head -n 1)"' 2>/dev/null | tr -d '\r')
            run_cmd_timeout 2 adb disconnect "$sp_ser" >/dev/null 2>&1 || true

            [ -z "$sp_name" ] && sp_name=$(printf '%s\n' "$sp_raw" | sed -n 's/^M=//p' | head -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
            [ -z "$sp_rom" ] && sp_rom=$(printf '%s\n' "$sp_raw" | sed -n 's/^R=//p' | head -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
            [ -z "$sp_os" ] && sp_os=$(printf '%s\n' "$sp_raw" | sed -n 's/^O=//p' | head -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
            [ -z "$sp_mac" ] && sp_mac=$(printf '%s\n' "$sp_raw" | sed -n 's/^A=//p' | head -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
            if [ -z "$sp_appver" ]; then
                sp_vraw=$(printf '%s\n' "$sp_raw" | sed -n 's/^V=.*versionName=//p' | head -n 1 | awk '{print $1}')
                [ -n "$sp_vraw" ] && sp_appver="$sp_vraw"
            fi
        fi
    fi

    [ -z "$sp_name" ] && sp_name="Phicomm R1"
    printf '%s[%d] %s%s  (%s)\n' "$C_GREEN" "$sp_idx" "$sp_ip" "$C_RESET" "$sp_name"
    if [ -n "$sp_rom" ]; then
        sp_rom_note=""
        [ "$sp_rom" != "3448" ] && sp_rom_note=" (Nên lên 3448)"
        if [ -n "$sp_os" ]; then
            printf '    ROM     : %s (Android %s)%s\n' "$sp_rom" "$sp_os" "$sp_rom_note"
        else
            printf '    ROM     : %s%s\n' "$sp_rom" "$sp_rom_note"
        fi
    fi
    if [ -n "$sp_appver" ]; then
        if [ "$sp_has8081" = "1" ]; then
            printf '    R1-AI   : v%s (WebUI :8081 ONLINE)\n' "${sp_appver#v}"
        else
            printf '    R1-AI   : v%s (WebUI tắt)\n' "${sp_appver#v}"
        fi
    elif [ "$sp_has8081" = "1" ]; then
        printf '    R1-AI   : WebUI :8081 ONLINE\n'
    else
        printf '    R1-AI   : Chưa cài / WebUI tắt\n'
    fi
    [ -n "$sp_mac" ] && printf '    MAC     : %s\n' "$sp_mac"
    sp_sys=""
    [ -n "$sp_uptime" ] && sp_sys="Uptime $sp_uptime"
    [ -n "$sp_ram" ] && sp_sys="${sp_sys:+$sp_sys | }RAM $sp_ram"
    [ -n "$sp_temp" ] && [ "$sp_temp" != "N/A" ] && sp_sys="${sp_sys:+$sp_sys | }$sp_temp"
    [ -n "$sp_sys" ] && printf '    Hệ thống: %s\n' "$sp_sys"
    [ -n "$sp_ports_txt" ] && printf '    Cổng mở : %s\n' "$sp_ports_txt"
}

select_target_speaker() {
    TARGET_IP=""
    scan_speaker_ip
    if [ "$TOTAL_FOUND" -gt 0 ]; then
        pick=$(read_r1_input "Nhập STT loa (1-$TOTAL_FOUND) hoặc IP (Enter để về menu): " "")
        if [ -z "$pick" ]; then
            TARGET_IP=""
        elif [ "$pick" -ge 1 ] 2>/dev/null && [ "$pick" -le "$TOTAL_FOUND" ] 2>/dev/null; then
            TARGET_IP=$(sed -n "${pick}p" "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
        elif printf '%s' "$pick" | grep -Eq '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$'; then
            TARGET_IP="$pick"
        else
            ui_warn "STT/IP không hợp lệ, quay lại menu."
            TARGET_IP=""
        fi
    else
        TARGET_IP=$(read_r1_input "Không tìm thấy loa tự động. Nhập IP thủ công (Enter để quay lại): " "")
    fi
    rm -rf "$scan_tmp" 2>/dev/null || true
    TARGET_IP=$(printf '%s' "$TARGET_IP" | tr -d ' \r\n')
}

# ------------------------------------------------------------------------------
# 5. APK (LOCAL SEMVER -> VERSION.JSON) & ADB
# ------------------------------------------------------------------------------
semver_key_from_name() {
    sk_base=$(basename -- "$1" 2>/dev/null || echo "$1")
    sk_ver=$(printf '%s' "$sk_base" | sed -n 's/^r1-ai-v2-\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)\.apk$/\1/p')
    [ -z "$sk_ver" ] && { echo "0"; return 0; }
    printf '%s' "$sk_ver" | awk -F'.' '{ printf "%.0f\n", ($1 * 1000000) + ($2 * 1000) + $3 }'
}

find_local_apk() {
    cwd_dir=$(pwd 2>/dev/null || echo "")
    bat_dir="${R1_BAT_DIR:-}"
    best_ver_path=""
    best_ver_key=0

    for d in "$bat_dir" "$SCRIPT_DIR" "$cwd_dir"; do
        [ -z "$d" ] || [ ! -d "$d" ] && continue
        for f in "$d"/r1-ai-v2-*.apk; do
            [ -f "$f" ] && [ -s "$f" ] || continue
            f_size=$(wc -c < "$f" 2>/dev/null || echo 0)
            [ "$f_size" -ge 1000000 ] 2>/dev/null || continue
            f_key=$(semver_key_from_name "$f")
            if [ "$f_key" -gt "$best_ver_key" ] 2>/dev/null; then
                best_ver_key="$f_key"
                best_ver_path="$f"
            fi
        done
    done
    if [ -n "$best_ver_path" ]; then
        printf '%s' "$best_ver_path"
        return 0
    fi
    return 1
}

find_cached_apk() {
    best_ver_path=""
    best_ver_key=0
    [ ! -d "$CACHE_DIR" ] && return 1
    for f in "$CACHE_DIR"/r1-ai-v2-*.apk; do
        [ -f "$f" ] && [ -s "$f" ] || continue
        f_size=$(wc -c < "$f" 2>/dev/null || echo 0)
        [ "$f_size" -ge 1000000 ] 2>/dev/null || continue
        f_key=$(semver_key_from_name "$f")
        if [ "$f_key" -gt "$best_ver_key" ] 2>/dev/null; then
            best_ver_key="$f_key"
            best_ver_path="$f"
        fi
    done
    if [ -n "$best_ver_path" ]; then
        printf '%s' "$best_ver_path"
        return 0
    fi
    return 1
}

fetch_latest_apk_meta() {
    APK_NAME=""
    APK_URL=""
    APK_VERSION=""
    APK_SHA256=""

    [ "$R1_DRYRUN" = "1" ] && return 0
    command -v curl >/dev/null 2>&1 || return 1

    meta_ts=$(date +%s 2>/dev/null || echo 1)
    meta_json=$(curl -k -fsSL --connect-timeout 6 --max-time 12 "${BASE_URL%/}/version.json?t=$meta_ts" 2>/dev/null || true)
    [ -z "$meta_json" ] && return 1

    m_url=$(json_get_str "$meta_json" "url")
    m_ver=$(json_get_str "$meta_json" "versionName")
    m_sha=$(json_get_str "$meta_json" "sha256")
    case "$m_url" in
        http://*.apk|https://*.apk)
            APK_URL="$m_url"
            APK_NAME=$(basename -- "$m_url")
            APK_VERSION="$m_ver"
            APK_SHA256=$(printf '%s' "$m_sha" | tr '[:upper:]' '[:lower:]')
            return 0
            ;;
    esac
    return 1
}

verify_apk_sha256() {
    va_file="$1"
    va_expect="$2"
    [ -z "$va_expect" ] && return 0
    command -v sha256sum >/dev/null 2>&1 || return 0
    va_actual=$(sha256sum "$va_file" 2>/dev/null | awk '{print $1}' | tr '[:upper:]' '[:lower:]')
    [ "$va_actual" = "$va_expect" ]
}

# mode: "online" (LAN/có mạng), "prepare" (AP bước 1 tải sẵn), "offline" (AP bước 2 - KHÔNG gọi GitHub)
ensure_apk() {
    mode="${1:-online}"
    mkdir -p "$CACHE_DIR" 2>/dev/null || true

    # Chế độ OFFLINE (AP Mode bước 2): tuyệt đối không gọi version.json
    if [ "$mode" = "offline" ]; then
        if [ -n "$PREPARED_APK_PATH" ] && [ -s "$PREPARED_APK_PATH" ]; then
            APK_NAME=$(basename -- "$PREPARED_APK_PATH")
            ui_ok "Dùng APK đã tải sẵn (AP offline): $APK_NAME"
            return 0
        fi
        local_apk=$(find_local_apk || true)
        if [ -n "$local_apk" ]; then
            APK_NAME=$(basename -- "$local_apk")
            cache_file="$CACHE_DIR/$APK_NAME"
            [ "$local_apk" != "$cache_file" ] && cp -f "$local_apk" "$cache_file"
            PREPARED_APK_PATH="$cache_file"
            PREPARED_APK_NAME="$APK_NAME"
            ui_ok "Dùng APK local (AP offline): $APK_NAME ($local_apk)"
            return 0
        fi
        cached_apk=$(find_cached_apk || true)
        if [ -n "$cached_apk" ]; then
            APK_NAME=$(basename -- "$cached_apk")
            PREPARED_APK_PATH="$cached_apk"
            PREPARED_APK_NAME="$APK_NAME"
            ui_ok "Dùng APK cache (AP offline): $APK_NAME"
            return 0
        fi
        [ "$R1_DRYRUN" = "1" ] && return 0
        ui_err "Chưa có APK local/cache cho chế độ AP (không có Internet)."
        ui_guide "Hãy kết nối WiFi nhà trước, chọn lại mục [3] để tải sẵn APK rồi mới nối WiFi loa."
        return 1
    fi

    # Chế độ ONLINE (LAN) / PREPARE (AP bước 1)
    local_apk=$(find_local_apk || true)
    if [ -n "$local_apk" ]; then
        local_name=$(basename -- "$local_apk")
        use_local=1
        if [ "$R1_DRYRUN" != "1" ] && fetch_latest_apk_meta && [ -n "$APK_URL" ] && [ -n "$APK_NAME" ]; then
            local_key=$(semver_key_from_name "$local_name")
            remote_key=$(semver_key_from_name "$APK_NAME")
            if [ "$remote_key" -gt "$local_key" ] 2>/dev/null; then
                ui_warn "GitHub có bản mới hơn local: $APK_NAME (local: $local_name)."
                if [ "$ASSUME_YES" != "1" ]; then
                    pick_src=$(read_r1_input "Tải $APK_NAME từ GitHub thay vì local? [Y/n]: " "y")
                    case "$(printf '%s' "$pick_src" | tr '[:upper:]' '[:lower:]')" in
                        n|no) use_local=1 ;;
                        *) use_local=0 ;;
                    esac
                fi
            elif [ "$remote_key" -eq "$local_key" ] 2>/dev/null && [ -n "$APK_SHA256" ] && ! verify_apk_sha256 "$local_apk" "$APK_SHA256"; then
                ui_warn "Cùng tên $local_name nhưng SHA-256 khác bản mới nhất trên GitHub."
                if [ "$ASSUME_YES" != "1" ]; then
                    pick_src=$(read_r1_input "Tải lại $APK_NAME mới nhất từ GitHub? [Y/n]: " "y")
                    case "$(printf '%s' "$pick_src" | tr '[:upper:]' '[:lower:]')" in
                        n|no) use_local=1 ;;
                        *) use_local=0 ;;
                    esac
                fi
            fi
        fi
        if [ "$use_local" = "1" ]; then
            APK_NAME="$local_name"
            cache_file="$CACHE_DIR/$APK_NAME"
            [ "$local_apk" != "$cache_file" ] && cp -f "$local_apk" "$cache_file"
            PREPARED_APK_PATH="$cache_file"
            PREPARED_APK_NAME="$APK_NAME"
            ui_ok "Dùng APK local: $APK_NAME ($local_apk)"
            return 0
        fi
    fi

    [ "$R1_DRYRUN" = "1" ] && return 0

    if [ -z "$APK_URL" ] || [ -z "$APK_NAME" ]; then
        if ! fetch_latest_apk_meta || [ -z "$APK_URL" ] || [ -z "$APK_NAME" ]; then
            # Fallback sang cache cũ nếu mất mạng tạm thời
            cached_apk=$(find_cached_apk || true)
            if [ -n "$cached_apk" ]; then
                APK_NAME=$(basename -- "$cached_apk")
                PREPARED_APK_PATH="$cached_apk"
                PREPARED_APK_NAME="$APK_NAME"
                ui_warn "Không đọc được version.json, dùng tạm APK cache: $APK_NAME"
                return 0
            fi
            ui_err "Không đọc được version.json từ ${BASE_URL%/}/version.json (kiểm tra Internet)."
            return 1
        fi
    fi

    cache_file="$CACHE_DIR/$APK_NAME"
    ver_label=""
    [ -n "$APK_VERSION" ] && ver_label=" (v$APK_VERSION)"

    if [ -s "$cache_file" ] && [ "$(wc -c < "$cache_file" 2>/dev/null || echo 0)" -ge 1000000 ]; then
        if verify_apk_sha256 "$cache_file" "$APK_SHA256"; then
            PREPARED_APK_PATH="$cache_file"
            PREPARED_APK_NAME="$APK_NAME"
            ui_ok "Dùng APK cache khớp SHA-256: $APK_NAME$ver_label"
            return 0
        fi
        ui_warn "Cache $APK_NAME lệch SHA-256, tải lại bản mới nhất..."
    fi

    TS=$(date +%s 2>/dev/null || echo 1)
    ui_guide "Đang tải $APK_NAME$ver_label từ $APK_URL ..."
    if curl -k -fsSL --connect-timeout 15 --max-time 120 -o "$cache_file.tmp" "$APK_URL?t=$TS" 2>/dev/null; then
        tmp_size=$(wc -c < "$cache_file.tmp" 2>/dev/null || echo 0)
        if [ "$tmp_size" -ge 1000000 ]; then
            if verify_apk_sha256 "$cache_file.tmp" "$APK_SHA256"; then
                mv -f "$cache_file.tmp" "$cache_file"
                PREPARED_APK_PATH="$cache_file"
                PREPARED_APK_NAME="$APK_NAME"
                ui_ok "Đã tải & xác thực SHA-256: $APK_NAME$ver_label"
                return 0
            else
                ui_err "File tải về lệch SHA-256 ($APK_NAME)."
            fi
        else
            ui_err "File tải về quá nhỏ (${tmp_size} bytes)."
        fi
    else
        ui_err "Tải $APK_NAME thất bại (kiểm tra Internet/GitHub)."
    fi
    rm -f "$cache_file.tmp" 2>/dev/null || true
    return 1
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

wait_detached_pm_install() {
    install_out=""
    elapsed=0
    while [ "$elapsed" -lt 45 ]; do
        sleep 5
        elapsed=$((elapsed + 5))
        log_out=$(adb -s "$SERIAL" shell "cat $REMOTE_LOG" 2>&1 | tr -d '\r')
        case "$log_out" in
            *"error: closed"*|*"device "*" not found"*|*"offline"*)
                adb disconnect "$SERIAL" >/dev/null 2>&1 || true
                adb connect "$SERIAL" >/dev/null 2>&1 || true
                adb -s "$SERIAL" wait-for-device >/dev/null 2>&1 || true
                log_out=$(adb -s "$SERIAL" shell "cat $REMOTE_LOG" 2>&1 | tr -d '\r')
                ;;
        esac
        install_out=$(printf '%s' "$log_out" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        printf '%s\n' "$install_out" | grep -qE "Success|Failure" && break
    done
    printf '%s' "$install_out"
}

activate_main_and_webui() {
    tip="$1"
    adb -s "$SERIAL" shell "rm -f $REMOTE_APK $REMOTE_LOG 2>/dev/null" >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell "am force-stop $PKG_NAME; am start -n $PKG_NAME/.MainActivity" >/dev/null 2>&1 || true

    webui_ready=0
    i=1
    while [ "$i" -le 8 ]; do
        sleep 2
        if test_r1_tcp_port "$tip" 8081 1; then
            webui_ready=1
            break
        fi
        if [ "$(adb -s "$SERIAL" get-state 2>/dev/null | tr -d ' \r\n')" != "device" ]; then
            adb connect "$SERIAL" >/dev/null 2>&1 || true
            sleep 1
        fi
        adb -s "$SERIAL" shell "am start -n $PKG_NAME/.MainActivity" >/dev/null 2>&1 || true
        i=$((i + 1))
    done
    return $((1 - webui_ready))
}

# ------------------------------------------------------------------------------
# 6. CÀI ĐẶT APK (LAN / AP)
# ------------------------------------------------------------------------------
do_execute_install() {
    target_ip=$(printf '%s' "$1" | tr -d '[:space:]')
    target_ip="${target_ip%:5555}"
    clean_mode="${2:-1}"
    install_ctx="${3:-auto}"
    if [ "$install_ctx" = "auto" ]; then
        if [ "$target_ip" = "192.168.43.1" ]; then
            install_ctx="ap"
        else
            install_ctx="lan"
        fi
    fi
    SERIAL="$target_ip:5555"

    clear_run_screen
    ui_guide "Không rút nguồn loa khi đang cài $PKG_NAME."
    ensure_adb || return 1

    set_r1_install_progress 15 "Tìm & chuẩn bị APK mới nhất"
    if [ "$install_ctx" = "ap" ]; then
        ensure_apk offline || return 1
    else
        ensure_apk online || return 1
    fi

    set_r1_install_progress 30 "Kết nối ADB $SERIAL"
    robust_adb_connect "$SERIAL" "$target_ip" || { ui_err "Không kết nối được ADB tới $SERIAL."; return 1; }

    if [ "$R1_DRYRUN" != "1" ]; then
        # Đẩy APK lên loa TRƯỚC khi ẩn/gỡ app cũ (tránh mất mạng giữa chừng làm loa trống app)
        set_r1_install_progress 50 "Đẩy $APK_NAME -> $REMOTE_APK"
        adb -s "$SERIAL" push "$CACHE_DIR/$APK_NAME" "$REMOTE_APK" >/dev/null 2>&1 || {
            ui_err "Push APK thất bại ($SERIAL). Chưa thay đổi app trên loa."
            return 1
        }

        set_r1_install_progress 62 "Cấp quyền hệ thống"
        adb -s "$SERIAL" shell settings put secure install_non_market_apps 1 >/dev/null 2>&1 || true

        if [ "$clean_mode" = "1" ]; then
            set_r1_install_progress 70 "Ẩn app Phicomm gốc & gỡ app AI/bên thứ 3 cũ"
            adb -s "$SERIAL" shell "rm -rf /sdcard/otaprop.txt /sdcard/incremental*.zip 2>/dev/null" >/dev/null 2>&1 || true
            for pkg in player ijetty airskill device exceptionreporter systemtool otaservice productiontest bugreport; do
                adb -s "$SERIAL" shell /system/bin/pm hide "com.phicomm.speaker.$pkg" >/dev/null 2>&1 || true
            done

            # Đọc danh sách app bên thứ 3 (retry nếu ADB vừa rớt/đóng sau chuỗi pm hide)
            third_raw=""
            list_ok=0
            for try_list in 1 2; do
                third_raw=$(adb -s "$SERIAL" shell "/system/bin/pm list packages -3" </dev/null 2>&1 | tr -d '\r')
                case "$third_raw" in
                    *"error: closed"*|*"not found"*|*"offline"*|*"device offline"*)
                        robust_adb_connect "$SERIAL" "$target_ip" >/dev/null 2>&1 || true
                        ;;
                    *)
                        if [ -n "$third_raw" ] || [ "$try_list" = "2" ]; then
                            list_ok=1
                            break
                        fi
                        ;;
                esac
                sleep 1
            done

            clean_candidates=""
            if [ "$list_ok" = "1" ]; then
                clean_candidates=$(printf '%s\n' "$third_raw" | sed -n 's/^[[:space:]]*package:\([^[:space:]]*\).*/\1/p' | sort -u)
            else
                ui_warn "Không đọc được danh sách app bên thứ 3 (/system/bin/pm list packages -3): $third_raw"
            fi

            # Luôn kiểm tra tường minh app AI cũ info.dourok.voicebot (kể cả khi nằm ngoài -3)
            has_vb=$(adb -s "$SERIAL" shell "/system/bin/pm path info.dourok.voicebot" </dev/null 2>/dev/null | tr -d '\r')
            if printf '%s' "$has_vb" | grep -q "package:"; then
                if ! printf '%s\n' "$clean_candidates" | grep -qx "info.dourok.voicebot"; then
                    clean_candidates="${clean_candidates:+$clean_candidates
}info.dourok.voicebot"
                fi
            fi

            # Gỡ toàn bộ app bên thứ 3 người dùng cài (bất kể app gì), chỉ giữ hệ thống android và $PKG_NAME đang cài
            removed_cnt=0
            hidden_cnt=0
            failed_pkgs=""
            for tp in $clean_candidates; do
                tp=$(printf '%s' "$tp" | tr -d ' \r\t')
                case "$tp" in
                    ""|android|"$PKG_NAME") continue ;;
                esac
                adb -s "$SERIAL" shell "am force-stop $tp" </dev/null >/dev/null 2>&1 || true
                u_out=$(adb -s "$SERIAL" shell "/system/bin/pm uninstall $tp" </dev/null 2>&1 | tr -d '\r')
                case "$u_out" in
                    *"error: closed"*|*"not found"*|*"offline"*)
                        robust_adb_connect "$SERIAL" "$target_ip" >/dev/null 2>&1 || true
                        u_out=$(adb -s "$SERIAL" shell "/system/bin/pm uninstall $tp" </dev/null 2>&1 | tr -d '\r')
                        ;;
                esac
                if printf '%s' "$u_out" | grep -qi "Success"; then
                    ui_ok "Đã gỡ app bên thứ 3: $tp"
                    removed_cnt=$((removed_cnt + 1))
                else
                    # Fallback nếu uninstall bị từ chối (vd: app hệ thống / device admin): ẩn bằng pm hide
                    h_out=$(adb -s "$SERIAL" shell "/system/bin/pm hide $tp" </dev/null 2>&1 | tr -d '\r')
                    if printf '%s' "$h_out" | grep -qiE "new hidden state: true|hidden|Success"; then
                        ui_ok "Đã ẩn app (pm hide): $tp"
                        hidden_cnt=$((hidden_cnt + 1))
                    else
                        ui_warn "Không gỡ/ẩn được $tp (uninstall: ${u_out:-rỗng} | hide: ${h_out:-rỗng})"
                        failed_pkgs="${failed_pkgs:+$failed_pkgs, }$tp"
                    fi
                fi
            done

            # Kiểm tra lại sau khi dọn để chắc chắn không còn sót app bên thứ 3 nào
            verify_raw=$(adb -s "$SERIAL" shell "/system/bin/pm list packages -3" </dev/null 2>&1 | tr -d '\r')
            leftover=""
            if ! printf '%s' "$verify_raw" | grep -qiE "error: closed|not found|offline"; then
                for lp in $(printf '%s\n' "$verify_raw" | sed -n 's/^[[:space:]]*package:\([^[:space:]]*\).*/\1/p' | sort -u); do
                    case "$lp" in
                        ""|android|"$PKG_NAME") continue ;;
                    esac
                    # Thử gỡ lại thêm 1 lần nếu còn sót
                    adb -s "$SERIAL" shell "am force-stop $lp" </dev/null >/dev/null 2>&1 || true
                    u2_out=$(adb -s "$SERIAL" shell "/system/bin/pm uninstall $lp" </dev/null 2>&1 | tr -d '\r')
                    if printf '%s' "$u2_out" | grep -qi "Success"; then
                        ui_ok "Đã gỡ (lần 2): $lp"
                        removed_cnt=$((removed_cnt + 1))
                    else
                        leftover="${leftover:+$leftover, }$lp"
                    fi
                done
            fi

            if [ -n "$leftover" ] || [ -n "$failed_pkgs" ]; then
                ui_warn "Còn app bên thứ 3 chưa gỡ hết: ${leftover:-$failed_pkgs}"
            elif [ "$list_ok" = "1" ]; then
                ui_ok "Sạch hoàn toàn app bên thứ 3 (đã gỡ $removed_cnt, ẩn $hidden_cnt, còn lại 0)."
            fi
        fi

        set_r1_install_progress 82 "Cài đặt tách nền (pm install -r)"
        adb -s "$SERIAL" shell "rm -f $REMOTE_LOG; trap '' HUP; pm install -r $REMOTE_APK < /dev/null > $REMOTE_LOG 2>&1 &" >/dev/null 2>&1 || true
        install_out=$(wait_detached_pm_install)

        if printf '%s' "$install_out" | grep -q "INSTALL_FAILED_UPDATE_INCOMPATIBLE"; then
            ui_warn "Lệch chữ ký, gỡ $PKG_NAME và cài lại..."
            adb -s "$SERIAL" uninstall "$PKG_NAME" >/dev/null 2>&1 || true
            adb -s "$SERIAL" shell "rm -f $REMOTE_LOG; trap '' HUP; pm install -r $REMOTE_APK < /dev/null > $REMOTE_LOG 2>&1 &" >/dev/null 2>&1 || true
            install_out=$(wait_detached_pm_install)
        fi

        if ! printf '%s' "$install_out" | grep -q "Success"; then
            adb -s "$SERIAL" shell "rm -f $REMOTE_APK $REMOTE_LOG 2>/dev/null" >/dev/null 2>&1 || true
            ui_err "Cài thất bại: ${install_out:-timeout}"
            return 1
        fi

        set_r1_install_progress 92 "Kích hoạt MainActivity & WebUI"
        if activate_main_and_webui "$target_ip"; then
            webui_msg="WebUI 8081 đã lên"
        else
            webui_msg="WebUI 8081 chưa phản hồi sau 16s"
        fi
        rm -f "$CACHE_DIR/$APK_NAME" "$CACHE_DIR"/*.tmp 2>/dev/null || true
        PREPARED_APK_PATH=""
        PREPARED_APK_NAME=""
    else
        webui_msg="DRY-RUN"
    fi

    set_r1_install_progress 100 "Hoàn tất"
    ui_ok "Cài xong ($webui_msg) -> http://$target_ip:8081/ (đã dọn file tạm trên loa & điện thoại)"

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
    select_target_speaker
    if [ -z "$TARGET_IP" ]; then
        SKIP_MENU_PAUSE=1
        return 0
    fi
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA %s (LAN)%s\n' "$C_YELLOW" "$TARGET_IP" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài sạch (Ẩn app Phicomm gốc, gỡ app bên thứ 3 khác)"
    echo "  2) Cập nhật / Nâng cấp (Giữ nguyên dữ liệu)"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    mode=$(read_r1_input "Chọn chế độ [1-2, Mặc định: 1]: " "1")
    [ "$mode" = "2" ] && do_execute_install "$TARGET_IP" 0 lan || do_execute_install "$TARGET_IP" 1 lan
}

run_ap_install() {
    clear_run_screen
    ui_guide "CHẾ ĐỘ AP (KHÔNG INTERNET) - Bước 1/2: Đảm bảo điện thoại đang có Internet/WiFi nhà để tải sẵn APK."
    set_r1_install_progress 20 "Tải sẵn / kiểm tra APK mới nhất"
    ensure_apk prepare || return 1
    complete_r1_install_progress
    ui_guide "Bước 2/2: Giữ nút đỉnh loa ~6s bật AP, nối WiFi 'Phicomm_R1_xxxx' (sẽ dùng cache offline, KHÔNG gọi GitHub nữa)."
    read_r1_input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi của Loa: " "" >/dev/null || true
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s  CHỌN PHƯƠNG THỨC CÀI ĐẶT CHO LOA (AP MODE)%s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo "  1) Cài sạch (Ẩn app Phicomm gốc, gỡ app bên thứ 3 khác)"
    echo "  2) Cập nhật / Nâng cấp (Giữ nguyên dữ liệu)"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    mode=$(read_r1_input "Chọn chế độ [1-2, Mặc định: 1]: " "1")
    [ "$mode" = "2" ] && do_execute_install "192.168.43.1" 0 ap || do_execute_install "192.168.43.1" 1 ap
}

# ------------------------------------------------------------------------------
# 7. CẬP NHẬT FIRMWARE ROM -> 3448
# ------------------------------------------------------------------------------
has_firmware_asset_local() {
    rel_path="$1"; cache_name="$2"
    url_rel=$(printf '%s' "$rel_path" | tr '\\' '/')
    for d in "${R1_BAT_DIR:-}" "$SCRIPT_DIR" "$(pwd 2>/dev/null)"; do
        [ -z "$d" ] || [ "$d" = "/tmp" ] && continue
        [ -s "$d/$url_rel" ] && return 0
    done
    [ -s "$CACHE_DIR/$cache_name" ] && return 0
    return 1
}

get_firmware_asset() {
    rel_path="$1"; cache_name="$2"
    url_rel=$(printf '%s' "$rel_path" | tr '\\' '/')
    for d in "${R1_BAT_DIR:-}" "$SCRIPT_DIR" "$(pwd 2>/dev/null)"; do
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
    total=1; done_cnt=0; fail_cnt=0
    for v in $OTA_STAGES; do total=$((total + 2)); done
    set_r1_install_progress 1 "Tải EchoService.apk (1 lần)"
    if ! has_firmware_asset_local "new_EchoService.apk" "new_EchoService.apk"; then
        get_firmware_asset "new_EchoService.apk" "new_EchoService.apk" >/dev/null 2>&1 || fail_cnt=$((fail_cnt + 1))
    fi
    done_cnt=$((done_cnt + 1))
    for v in $OTA_STAGES; do
        z_rel="firmware/incremental-ota-${v}.zip"; z_cache="incremental-ota-${v}.zip"
        t_rel="ota/ota-${v}.txt"; t_cache="ota-${v}.txt"
        if ! has_firmware_asset_local "$z_rel" "$z_cache"; then
            pct=$((done_cnt * 100 / total))
            set_r1_install_progress "$pct" "Tải $z_cache"
            get_firmware_asset "$z_rel" "$z_cache" >/dev/null 2>&1 || fail_cnt=$((fail_cnt + 1))
        fi
        done_cnt=$((done_cnt + 1))
        if ! has_firmware_asset_local "$t_rel" "$t_cache"; then
            pct=$((done_cnt * 100 / total))
            set_r1_install_progress "$pct" "Tải $t_cache"
            get_firmware_asset "$t_rel" "$t_cache" >/dev/null 2>&1 || fail_cnt=$((fail_cnt + 1))
        fi
        done_cnt=$((done_cnt + 1))
    done
    complete_r1_install_progress
    [ "$fail_cnt" -eq 0 ]
}

verify_ota_zip_size() {
    vz_zip="$1"; vz_txt="$2"
    [ ! -s "$vz_zip" ] && return 1
    [ ! -s "$vz_txt" ] && return 0
    vz_expect=$(tr -d '\r' < "$vz_txt" 2>/dev/null | sed -n 's/^ota_fw_bin_size=\([0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -z "$vz_expect" ] && return 0
    vz_actual=$(wc -c < "$vz_zip" 2>/dev/null || echo 0)
    [ "$vz_actual" = "$vz_expect" ]
}

has_all_ota_cache() {
    has_firmware_asset_local "new_EchoService.apk" "new_EchoService.apk" || return 1
    for v in $OTA_STAGES; do
        has_firmware_asset_local "firmware/incremental-ota-${v}.zip" "incremental-ota-${v}.zip" || return 1
        has_firmware_asset_local "ota/ota-${v}.txt" "ota-${v}.txt" || return 1
    done
    return 0
}

clean_ota_cache_prompt() {
    [ "$R1_DRYRUN" = "1" ] && return 0
    rm -f "$CACHE_DIR"/new_EchoService.apk "$CACHE_DIR"/incremental-ota-*.zip "$CACHE_DIR"/ota-*.txt 2>/dev/null || true
    ui_ok "Đã dọn sạch file OTA tạm trên điện thoại & loa."
}

run_firmware_update() {
    fw_ip="192.168.43.1"
    fw_serial="${fw_ip}:5555"
    ensure_adb || return 1

    clear_run_screen
    ui_guide "Cập nhật Firmware ROM lên 3448 (chỉ chạy qua AP Mode: $fw_ip)."
    if has_all_ota_cache; then
        ui_ok "Đã có sẵn đủ cache OTA trong $CACHE_DIR (không cần tải lại)."
    else
        ui_guide "Đang ở WiFi nhà: tải sẵn toàn bộ gói OTA 1 lần."
        if prefetch_all_ota_ap && has_all_ota_cache; then
            ui_ok "Cache OTA sẵn sàng tại $CACHE_DIR."
        else
            ui_warn "Một số file OTA chưa tải đủ (kiểm tra Internet trước khi chuyển sang AP Mode)."
            if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
                cont_ota=$(read_r1_input "Vẫn tiếp tục? [y/N]: " "n")
                case "$(printf '%s' "$cont_ota" | tr '[:upper:]' '[:lower:]')" in
                    y|yes) ;;
                    *) return 1 ;;
                esac
            fi
        fi
    fi

    ui_guide "Bật AP Mode trên loa (giữ nút đỉnh 6 giây nếu cần), sau đó kết nối WiFi 'Phicomm_R1_xxxx'."
    ans=$(read_r1_input "Nhấn Enter khi ĐÃ KẾT NỐI vào WiFi loa (q=về menu): " "")
    case "$(printf '%s' "$ans" | tr '[:upper:]' '[:lower:]')" in
        q|quit|exit) return 0 ;;
    esac

    while :; do
        clear_run_screen
        ui_guide "Không rút nguồn loa khi đang kiểm tra/flash ROM (AP Mode)."
        set_r1_install_progress 20 "Kết nối & đọc ROM $fw_serial"
        if ! robust_adb_connect "$fw_serial" "$fw_ip"; then
            complete_r1_install_progress
            ui_warn "Chưa kết nối được $fw_serial."
            ui_guide "Chờ loa khởi động xong, đưa loa về AP Mode và nối lại WiFi 'Phicomm_R1_xxxx'."
            retry_ans=$(read_r1_input "Enter để thử kết nối lại (q=về menu): " "")
            case "$(printf '%s' "$retry_ans" | tr '[:upper:]' '[:lower:]')" in
                q|quit|exit) return 1 ;;
                *) continue ;;
            esac
        fi

        fw_ver=$(adb -s "$fw_serial" shell getprop ro.build.version.incremental </dev/null 2>/dev/null | tr -d '\r\n')
        complete_r1_install_progress

        if [ "$fw_ver" = "3448" ]; then
            ui_ok "Loa đã ở ROM mới nhất 3448!"
            adb -s "$fw_serial" shell "rm -f /data/local/tmp/new_EchoService.apk /sdcard/otaprop.txt /sdcard/incremental*.zip 2>/dev/null" </dev/null >/dev/null 2>&1 || true
            clean_ota_cache_prompt
            adb disconnect "$fw_serial" >/dev/null 2>&1 || true
            echo ""
            cfg_now=$(read_r1_input "Nạp cấu hình WiFi nhà cho loa luôn? [Y/n]: " "y")
            case "$(printf '%s' "$cfg_now" | tr '[:upper:]' '[:lower:]')" in
                n|no) ;;
                *) run_wifi_config 1 ;;
            esac
            return 0
        fi

        case "$fw_ver" in
            3119) fw_next="3166" ;;
            3166) fw_next="3331" ;;
            3174) fw_next="3318" ;;
            3318) fw_next="3331" ;;
            3331|3415) fw_next="3448" ;;
            *)
                ui_warn "Không hỗ trợ OTA cho ROM '$fw_ver'."
                adb disconnect "$fw_serial" >/dev/null 2>&1 || true
                return 1
                ;;
        esac

        ui_guide "ROM hiện tại: $fw_ver -> chặng tiếp: $fw_next."
        cf=$(read_r1_input "Enter xác nhận flash $fw_ver -> $fw_next (n=hủy về menu): " "y")
        case "$(printf '%s' "$cf" | tr '[:upper:]' '[:lower:]')" in
            n|no|q) adb disconnect "$fw_serial" >/dev/null 2>&1 || true; return 0 ;;
        esac

        echo_apk=$(get_firmware_asset "new_EchoService.apk" "new_EchoService.apk") || { ui_err "Thiếu new_EchoService.apk."; return 1; }
        ota_txt=$(get_firmware_asset "ota/ota-${fw_ver}.txt" "ota-${fw_ver}.txt") || { ui_err "Thiếu ota-${fw_ver}.txt."; return 1; }
        fw_zip=$(get_firmware_asset "firmware/incremental-ota-${fw_ver}.zip" "incremental-ota-${fw_ver}.zip") || { ui_err "Thiếu incremental-ota-${fw_ver}.zip."; return 1; }
        if ! verify_ota_zip_size "$fw_zip" "$ota_txt"; then
            ui_err "File $fw_zip bị thiếu/lỗi dung lượng. Xóa cache rồi tải lại khi có mạng."
            return 1
        fi

        set_r1_install_progress 65 "Đẩy EchoService & OTA ($fw_ver)"
        adb -s "$fw_serial" shell "am force-stop $PKG_NAME; am force-stop info.dourok.voicebot; /system/bin/pm unhide com.phicomm.speaker.otaservice; rm -f /sdcard/otaprop.txt /sdcard/incremental*.zip" </dev/null >/dev/null 2>&1 || true
        adb -s "$fw_serial" push "$echo_apk" /data/local/tmp/new_EchoService.apk </dev/null >/dev/null 2>&1 || { ui_err "Push EchoService lỗi."; return 1; }
        adb -s "$fw_serial" shell /system/bin/pm install -r -d /data/local/tmp/new_EchoService.apk </dev/null >/dev/null 2>&1 || true
        adb -s "$fw_serial" shell "rm -f /data/local/tmp/new_EchoService.apk 2>/dev/null" </dev/null >/dev/null 2>&1 || true
        adb -s "$fw_serial" push "$fw_zip" "/sdcard/incremental-ota-${fw_ver}.zip" </dev/null >/dev/null 2>&1 || { ui_err "Push OTA zip lỗi."; return 1; }
        adb -s "$fw_serial" push "$ota_txt" /sdcard/otaprop.txt </dev/null >/dev/null 2>&1 || { ui_err "Push otaprop.txt lỗi."; return 1; }

        set_r1_install_progress 95 "Khởi động lại để kích hoạt OTA"
        safe_adb_reboot "$fw_serial"
        complete_r1_install_progress

        echo ""
        ui_ok "Đã đẩy gói OTA $fw_ver -> $fw_next và khởi động lại loa."
        ui_guide "1. Chờ loa khởi động lại hoàn toàn (~30-45 giây, KHÔNG rút nguồn)."
        ui_guide "2. Đưa loa về AP Mode (giữ nút đỉnh 6 giây nếu chưa tự phát WiFi)."
        ui_guide "3. Kết nối lại điện thoại vào WiFi 'Phicomm_R1_xxxx' để nạp WiFi kích hoạt OTA."
        ap_wifi_ans=$(read_r1_input "Enter khi ĐÃ NỐI LẠI WiFi loa để nạp WiFi nhà (q=về menu): " "")
        case "$(printf '%s' "$ap_wifi_ans" | tr '[:upper:]' '[:lower:]')" in
            q|quit|exit) return 0 ;;
        esac

        run_wifi_config 2

        echo ""
        if [ "$fw_next" = "3448" ]; then
            ui_ok "Loa đã nhận WiFi và sẽ tự chạy OTA lên 3448 trong 2-4 phút (KHÔNG rút nguồn)."
            ui_guide "Sau 3-4 phút dùng mục [4] Quét LAN để kiểm tra ROM 3448."
            if [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
                rm_cache=$(read_r1_input "Đã đến chặng cuối 3448. Xóa cache OTA tạm trên điện thoại luôn? [Y/n]: " "y")
                case "$(printf '%s' "$rm_cache" | tr '[:upper:]' '[:lower:]')" in
                    n|no) ;;
                    *) clean_ota_cache_prompt ;;
                esac
            fi
            return 0
        fi

        ui_ok "Loa đã nhận WiFi và đang tự chạy OTA lên $fw_next (chờ 2-4 phút, KHÔNG rút nguồn)."
        ui_guide "Sau khi loa nâng xong lên $fw_next: giữ nút đỉnh 6 giây về AP Mode, nối lại 'Phicomm_R1_xxxx'."
        next_ans=$(read_r1_input "Enter sau khi nối lại AP để chạy chặng tiếp theo (giữ cache OTA, q=về menu): " "")
        case "$(printf '%s' "$next_ans" | tr '[:upper:]' '[:lower:]')" in
            q|quit|exit) return 0 ;;
        esac
    done
}

# ------------------------------------------------------------------------------
# 8. MENU & CLI
# ------------------------------------------------------------------------------
show_menu() {
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    printf '%s     BỘ CÀI ĐẶT PHICOMM R1 (iSH / R1-AI-V2)  %s\n' "$C_YELLOW" "$C_RESET"
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    echo ""
    echo "  1) Cấu hình WiFi cho loa (AP Mode 192.168.43.1)"
    echo ""
    echo "  2) Cài đặt qua mạng LAN (Có mạng - tự lấy bản mới nhất)"
    echo ""
    echo "  3) Cài đặt qua WiFi Loa / AP (Tải sẵn trước -> nối AP)"
    echo ""
    echo "  4) Quét LAN, kiểm tra ROM & Khởi động lại loa"
    echo ""
    echo "  5) Cập nhật Firmware ROM lên 3448 (Tải trước -> flash AP)"
    echo ""
    echo "  6) Thoát"
    echo ""
    printf '%s---------------------------------------------%s\n' "$C_CYAN" "$C_RESET"
    CHOICE=$(read_r1_input "Chọn [1-6]: " "6")
    CHOICE=$(printf '%s' "$CHOICE" | tr -d ' \r\n')
    [ -z "$CHOICE" ] && CHOICE="6"
}

[ -n "$RUN_WIFI_CLI" ] && { run_wifi_config; exit $?; }
[ -n "$RUN_SCAN_CLI" ] && { scan_speaker_ip; rm -rf "$scan_tmp" 2>/dev/null || true; exit 0; }
[ -n "$RUN_CLEAN_CLI" ] && [ -n "$USER_IP" ] && { do_execute_install "$USER_IP" 1; exit $?; }
[ -n "$RUN_AIONLY_CLI" ] && [ -n "$USER_IP" ] && { do_execute_install "$USER_IP" 0; exit $?; }
[ -n "$USER_IP" ] && { do_execute_install "$USER_IP" 0; exit $?; }

setup_tools
while :; do
    SKIP_MENU_PAUSE=0
    show_menu
    case "$CHOICE" in
        1) run_wifi_config ;;
        2) run_lan_install ;;
        3) run_ap_install ;;
        4)
            scan_speaker_ip
            if [ "$TOTAL_FOUND" -gt 0 ]; then
                rb=$(read_r1_input "Nhập STT loa để reboot (Enter để về menu): " "")
                if [ -z "$rb" ]; then
                    SKIP_MENU_PAUSE=1
                elif [ "$rb" -ge 1 ] 2>/dev/null && [ "$rb" -le "$TOTAL_FOUND" ] 2>/dev/null; then
                    ip=$(sed -n "${rb}p" "$scan_tmp/ips.txt" 2>/dev/null | tr -d ' \r\n')
                    [ -n "$ip" ] && ensure_adb && robust_adb_connect "$ip:5555" "$ip" && { safe_adb_reboot "$ip:5555"; ui_ok "Đã reboot $ip."; }
                else
                    ui_warn "STT không hợp lệ, quay lại menu."
                    SKIP_MENU_PAUSE=1
                fi
            else
                SKIP_MENU_PAUSE=1
            fi
            rm -rf "$scan_tmp" 2>/dev/null || true
            ;;
        5) run_firmware_update ;;
        6|q|Q|exit) ui_ok "Đã thoát."; break ;;
        *) ui_warn "Chọn 1-6."; continue ;;
    esac
    if [ "$SKIP_MENU_PAUSE" != "1" ] && [ "$ASSUME_YES" != "1" ] && [ "$R1_DRYRUN" != "1" ]; then
        read_r1_input "Enter về menu: " "" >/dev/null || true
    fi
    clear_run_screen
done