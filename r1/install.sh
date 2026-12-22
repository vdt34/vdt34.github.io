#!/bin/sh
# =================================================================
# BỘ CÀI ĐẶT PHICOMM R1 SIÊU TỐC - iSH / LINUX / ANDROID / MACOS
# Menu gốc + dọn màn hình khi chọn + giao diện chạy gọn 3 dòng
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
    bar=$(printf '\%*s' "$filled" '' | tr ' ' '#')
    pad=$(printf '\%*s' "$empty" '' | tr ' ' '.')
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

clear_menu_screen() {
    complete_r1_install_progress
    if [ -t 1 ] && [ "${TERM:-}" != "dumb" ]; then
        printf '\033[H\033[2J'
    fi
}

read_r1_input() {
    complete_r1_install_progress
    prompt="$1"
    default_val="$2"
    if [ "$ASSUME_YES" = "1" ] \vert{}\vert{} [ "$R1_DRYRUN" = "1" ]; then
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
    val=$(printf '%s' "$val" \vert{} sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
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
                mkdir -p "$mac_sdk" 2>/dev/null \vert{}\vert{} mac_sdk="$CACHE_DIR"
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
    [ -z "$rb_ser" ] \vert{}\vert{} [ "$R1_DRYRUN" = "1" ] && return 0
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
    esc_ssid=$(printf '\%s' "$ssid" | sed 's/\\/\\\\/g; s/"/\\"/g')
    esc_pass=$(printf '\%s' "$pass" | sed 's/\\/\\\\/g; s/"/\\"/g')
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