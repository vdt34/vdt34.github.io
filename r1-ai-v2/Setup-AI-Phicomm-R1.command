#!/bin/sh
# =====================================================================
# Bo cai dat AIbox Phicomm R1 cho macOS - bam dup tep nay de chay.
# 1. Tu kiem tra va cai dat ADB (Android Platform-Tools) tu Google neu chua co.
# 2. Uu tien dung install.sh + file APK cuc bo nam cung thu muc.
# 3. Neu khong co san, tu dong tai ban moi nhat tu GitHub.
# =====================================================================

NABU_R1_BASE="${NABU_R1_BASE:-https://vdt34.github.io/r1-ai-v2}"
export NABU_R1_BASE

R1_BAT_DIR=$(cd "$(dirname -- "$0")" 2>/dev/null && pwd)
[ -z "$R1_BAT_DIR" ] && R1_BAT_DIR="."
export R1_BAT_DIR
cd "$R1_BAT_DIR" || true

# Them cac duong dan ADB pho bien tren macOS vao PATH
for d in "/opt/homebrew/bin" "/usr/local/bin" "$HOME/Library/Android/sdk/platform-tools"; do
    if [ -x "$d/adb" ]; then
        case ":$PATH:" in
            *":$d:"*) ;;
            *) PATH="$d:$PATH"; export PATH ;;
        esac
    fi
done

# =====================================================================
# ===== TU KIEM TRA VA TU CAI ADB NEU CHUA CO =========================
# =====================================================================
if ! adb version >/dev/null 2>&1; then
    echo "[INFO] Khong tim thay adb, dang tu dong tai Android Platform-Tools cho macOS..."
    SDK_DIR="$HOME/Library/Android/sdk"
    ADB_DIR="$SDK_DIR/platform-tools"
    mkdir -p "$SDK_DIR" 2>/dev/null || true

    if [ ! -x "$ADB_DIR/adb" ]; then
        TMP_ZIP="/tmp/platform-tools-darwin-$$.zip"
        echo "[INFO] Dang tai Platform-Tools chinh chu tu Google..."
        if ! curl -fsSL --connect-timeout 20 --max-time 90 \
            "https://dl.google.com/android/repository/platform-tools-latest-darwin.zip" \
            -o "$TMP_ZIP"; then
            echo "[LOI] Tai Platform-Tools that bai. Vui long kiem tra mang Internet roi thu lai."
            rm -f "$TMP_ZIP" 2>/dev/null || true
            printf "Nhan Enter de dong cua so..."
            read -r _
            exit 1
        fi

        if ! unzip -oq "$TMP_ZIP" -d "$SDK_DIR"; then
            echo "[LOI] Giai nen Platform-Tools that bai."
            rm -f "$TMP_ZIP" 2>/dev/null || true
            printf "Nhan Enter de dong cua so..."
            read -r _
            exit 1
        fi
        rm -f "$TMP_ZIP" 2>/dev/null || true
        xattr -dr com.apple.quarantine "$ADB_DIR" 2>/dev/null || true
        chmod +x "$ADB_DIR/adb" 2>/dev/null || true
    fi

    PATH="$ADB_DIR:$PATH"
    export PATH

    # Luu vao ~/.zshrc de cac phien Terminal sau dung luon
    ZSHRC="$HOME/.zshrc"
    if [ -w "$HOME" ]; then
        if ! grep -Fq 'Library/Android/sdk/platform-tools' "$ZSHRC" 2>/dev/null; then
            printf '\nexport PATH="$HOME/Library/Android/sdk/platform-tools:$PATH"\n' >> "$ZSHRC" 2>/dev/null || true
        fi
    fi

    if ! adb version >/dev/null 2>&1; then
        echo "[LOI] Tu dong cai ADB that bai. Vui long cai thu cong Android Platform-Tools."
        printf "Nhan Enter de dong cua so..."
        read -r _
        exit 1
    fi
    echo "[OK] Da cai dat ADB vao: $ADB_DIR"
else
    echo "[OK] Da tim thay adb trong he thong."
fi
# =====================================================================
# ===== GOI INSTALL.SH (UU TIEN CUC BO, FALLBACK GITHUB) ==============
# =====================================================================
if [ -f "$R1_BAT_DIR/install.sh" ]; then
    echo "[INFO] Dang chay install.sh cuc bo..."
    sh "$R1_BAT_DIR/install.sh" "$@"
    exit $?
fi

echo "[INFO] Dang tai bo cai dat moi nhat tu $NABU_R1_BASE/install.sh..."
TMP_SH="/tmp/r1_install_$$.sh"
TS=$(date +%s 2>/dev/null || echo "1")
if ! curl -fsSL --connect-timeout 15 --max-time 30 "$NABU_R1_BASE/install.sh?t=$TS" -o "$TMP_SH"; then
    echo "[LOI] Khong the tai install.sh tu $NABU_R1_BASE/install.sh."
    rm -f "$TMP_SH" 2>/dev/null || true
    printf "Nhan Enter de dong cua so..."
    read -r _
    exit 1
fi

sh "$TMP_SH" "$@"
RC=$?
rm -f "$TMP_SH" 2>/dev/null || true
exit "$RC"
