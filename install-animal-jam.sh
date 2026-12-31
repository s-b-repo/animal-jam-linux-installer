#!/usr/bin/env bash
# Animal Jam (Play Wild) — automated installer for Debian / Ubuntu / Kali via Wine.
#
# Unofficial. The official desktop apps are Windows/Mac only:
#   https://help.animaljam.com/hc/en-us/articles/1260800788590
# This script downloads the official Windows payload from WildWorks' CDN
# (resolved dynamically from launcher.ini) and runs it under Wine.
set -euo pipefail

LAUNCHER_INI_URL="https://ajpw-download.animaljam.com/desktop/win64/launcher.ini"
INSTALLER_URL_FALLBACK="https://ajpw-download.animaljam.com/desktop/win64/AnimalJamInstaller.exe"

PREFIX="${ANIMAL_JAM_PREFIX:-$HOME/.local/share/animal-jam/prefix}"
USE_SHIM=1
SKIP_APT=0
IPV6_SYSCTL_DEFAULT=0
ACTION="install"

log() { printf '[animal-jam] %s\n' "$*"; }
warn() { printf '[animal-jam] WARNING: %s\n' "$*" >&2; }
die() { printf '[animal-jam] ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
Usage: install-animal-jam.sh [options]

Options:
  --prefix DIR      Wine prefix location (default: ~/.local/share/animal-jam/prefix)
  --temp            Install into /tmp/animal-jam (gone on reboot)
  --no-shim         Don't build/use the per-process IPv4 (IPv6-fix) shim
  --ipv6-sysctl     Make the launcher temporarily disable IPv6 system-wide
                    while the game runs (opt-in alternative to the shim)
  --skip-apt        Skip apt (wine32:i386 etc. must already be installed)
  --uninstall       Remove the Wine prefix, launcher, shim and desktop entry
  -h, --help        Show this help

Environment:
  ANIMAL_JAM_PREFIX overrides --prefix default
  ANIMALJAM_IPV4_ONLY=0   (launcher) disable the IPv4 shim for a run
  ANIMALJAM_DISABLE_IPV6=1 (launcher) use the sysctl IPv6 mode for a run
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --prefix)    PREFIX="$2"; shift 2 ;;
        --prefix=*)  PREFIX="${1#--prefix=}"; shift ;;
        --temp)      PREFIX="/tmp/animal-jam/prefix"; shift ;;
        --no-shim)   USE_SHIM=0; shift ;;
        --ipv6-sysctl) IPV6_SYSCTL_DEFAULT=1; shift ;;
        --skip-apt)  SKIP_APT=1; shift ;;
        --uninstall) ACTION="uninstall"; shift ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

case "$PREFIX" in
    ""|"/") die "Refusing to use PREFIX='$PREFIX'" ;;
esac

BASE_DIR="$(dirname "$PREFIX")"
WORK_DIR="$BASE_DIR/download"
LAUNCHER_PATH="$BASE_DIR/run-animal-jam.sh"
SHIM_PATH="$BASE_DIR/ipv4-force.so"
DESKTOP_FILE="$HOME/.local/share/applications/animal-jam.desktop"

if [ "$ACTION" = "uninstall" ]; then
    case "$PREFIX" in
        "$HOME"|"/usr"|"/usr/"*|"/etc"|"/etc/"*|"/bin"|"/bin/"*)
            die "Refusing to uninstall PREFIX='$PREFIX'" ;;
    esac
    log "Removing $PREFIX, $WORK_DIR, $LAUNCHER_PATH, $SHIM_PATH, $DESKTOP_FILE"
    rm -rf -- "$PREFIX" "$WORK_DIR" "$LAUNCHER_PATH" "$SHIM_PATH" "$DESKTOP_FILE"
    rmdir -- "$BASE_DIR" 2>/dev/null || true
    log "Uninstalled. (System packages such as wine were left installed.)"
    exit 0
fi

[ "$(id -u)" -ne 0 ] || die "Re-run as a normal user; the script uses sudo only for apt."
command -v apt-get >/dev/null 2>&1 || die "This script supports Debian/Ubuntu/Kali (apt-get) systems only."
mkdir -p "$WORK_DIR" "$BASE_DIR"

SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

# ---------------------------------------------------------------- packages
install_packages() {
    log "Installing packages (this enables i386 for wine32)..."
    sudo dpkg --add-architecture i386
    sudo apt-get update
    local pkgs=(wine wine32:i386 curl ca-certificates p7zip-full file icoutils)
    if [ "$USE_SHIM" = "1" ] && ! command -v gcc >/dev/null 2>&1; then
        pkgs+=(gcc)
    fi
    DEBIAN_FRONTEND=noninteractive sudo apt-get install -y --no-install-recommends "${pkgs[@]}"
}

if [ "$SKIP_APT" = "0" ]; then
    install_packages
else
    log "--skip-apt: checking for wine, curl, 7z, file"
    for cmd in wine curl 7z file; do
        command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' not found. Install it or re-run without --skip-apt."
    done
fi

# ------------------------------------------------------------ IPv4 shim (C)
# Some Wine/Proton users hit "connect device to internet" with IPv6 enabled
# (see ProtonDB for Animal Jam). This shim only affects the game process:
# getaddrinfo(AF_UNSPEC) tries AF_INET first, explicit AF_INET6 requests and
# IPv6 literals still work, and IPv4 failures fall back to the original query.
write_shim_source() {
    local dest="$1"
    if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/ipv4-force.c" ]; then
        cp -f "$SCRIPT_DIR/ipv4-force.c" "$dest"
        return
    fi
    cat > "$dest" <<'EOF'
#define _GNU_SOURCE
#include <dlfcn.h>
#include <netdb.h>
#include <sys/socket.h>
#include <string.h>
#include <errno.h>
typedef int (*getaddrinfo_fn)(const char *, const char *, const struct addrinfo *, struct addrinfo **);
int getaddrinfo(const char *node, const char *service, const struct addrinfo *hints, struct addrinfo **res) {
    static getaddrinfo_fn real_fn = NULL;
    if (!real_fn) real_fn = (getaddrinfo_fn)dlsym(RTLD_NEXT, "getaddrinfo");
    if (!real_fn) return EAI_SYSTEM;
    if (hints && hints->ai_family == AF_INET6) return real_fn(node, service, hints, res);
    if (!hints || hints->ai_family == AF_UNSPEC || hints->ai_family == AF_INET) {
        struct addrinfo h4; memset(&h4, 0, sizeof(h4));
        if (hints) h4 = *hints;
        h4.ai_family = AF_INET;
        int rc = real_fn(node, service, &h4, res);
        if (rc == 0) return rc;
    }
    return real_fn(node, service, hints, res);
}
EOF
}

# ------------------------------------------------------- resolve download
log "Fetching $LAUNCHER_INI_URL"
curl -fsSL "$LAUNCHER_INI_URL" -o "$WORK_DIR/launcher.ini"
ini_get() { sed -n "s/^$1=//p" "$WORK_DIR/launcher.ini" | head -n 1 | tr -d '\r'; }
GAME_VERSION="$(ini_get ApplicationVersion)"
PAYLOAD_URL="$(ini_get ApplicationDownloadUrl)"
INSTALLER_URL="$(ini_get LauncherInstallerDownloadUrl)"
[ -n "$GAME_VERSION" ] || die "Could not parse ApplicationVersion from launcher.ini"
[ -n "$PAYLOAD_URL" ] || die "Could not parse ApplicationDownloadUrl from launcher.ini"
[ -n "$INSTALLER_URL" ] || INSTALLER_URL="$INSTALLER_URL_FALLBACK"
log "Game version: $GAME_VERSION"

download() {
    local url="$1" dest="$2" expected="" actual=0
    mkdir -p "$(dirname "$dest")"
    expected="$(curl -fsIL "$url" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="content-length:"{v=$2} END{print v}')"
    if [ -n "$expected" ] && [ -f "$dest" ]; then
        actual="$(stat -c%s "$dest")"
        if [ "$actual" = "$expected" ]; then
            log "Already downloaded $(basename "$dest") (skipping)"
            return 0
        fi
        if [ "$actual" -gt "$expected" ]; then
            rm -f "$dest"
        fi
    fi
    log "Downloading $(basename "$dest")"
    curl -fL --retry 3 --retry-delay 2 -C - -o "$dest" "$url"
}

PAYLOAD_FILE="$WORK_DIR/$(basename "$PAYLOAD_URL")"
INSTALLER_FILE="$WORK_DIR/AnimalJamInstaller.exe"
download "$PAYLOAD_URL" "$PAYLOAD_FILE"
download "$INSTALLER_URL" "$INSTALLER_FILE"

# ------------------------------------------------------------ Wine prefix
if [ ! -f "$PREFIX/system.reg" ]; then
    log "Creating Wine prefix at $PREFIX"
    mkdir -p "$PREFIX"
    WINEPREFIX="$PREFIX" WINEARCH=win64 WINEDLLOVERRIDES='mscoree,mshtml=' \
        wineboot -i >/dev/null 2>&1 || true
    # wineboot can return while its background services are still initialising;
    # wait for the registry and a user directory to appear before proceeding.
    for _ in $(seq 1 60); do
        if [ -f "$PREFIX/system.reg" ] && [ -d "$PREFIX/drive_c/users" ] && \
           [ -n "$(find "$PREFIX/drive_c/users" -mindepth 1 -maxdepth 1 ! -name Public ! -name Default -print -quit 2>/dev/null)" ]; then
            break
        fi
        sleep 2
    done
    [ -f "$PREFIX/system.reg" ] || die "wineboot failed to create $PREFIX"
fi

WINE_USER=""
for d in "$PREFIX/drive_c/users"/*; do
    [ -d "$d" ] || continue
    n="$(basename "$d")"
    if [ "$n" = "${USER:-}" ]; then WINE_USER="$n"; break; fi
    if [ "$n" != "Public" ] && [ -z "$WINE_USER" ]; then WINE_USER="$n"; fi
done
[ -n "$WINE_USER" ] || die "No user directory found under $PREFIX/drive_c/users"

INSTALL_ROOT="$PREFIX/drive_c/users/$WINE_USER/AppData/Local/Programs/WildWorks/Animal Jam"
GAME_EXE="$INSTALL_ROOT/build/Play Wild.exe"
VERSION_FILE="$INSTALL_ROOT/.animal-jam-version"
mkdir -p "$INSTALL_ROOT"

CURRENT_VERSION=""
[ -f "$VERSION_FILE" ] && CURRENT_VERSION="$(cat "$VERSION_FILE")"
if [ ! -f "$GAME_EXE" ] || [ "$CURRENT_VERSION" != "$GAME_VERSION" ]; then
    log "Extracting game payload $GAME_VERSION (~1.2 GB)..."
    7z x -y "-o$INSTALL_ROOT" "$PAYLOAD_FILE" >/dev/null
    printf '%s' "$GAME_VERSION" > "$VERSION_FILE"
else
    log "Game $GAME_VERSION already extracted, skipping."
fi
[ -f "$GAME_EXE" ] || die "Expected game executable not found: $GAME_EXE"

# Official Launcher.exe/config/DLLs from the NSIS installer (for reference/updater files).
NSIS_DIR="$WORK_DIR/nsis"
rm -rf -- "$NSIS_DIR"
mkdir -p "$NSIS_DIR"
if 7z x -y "-o$NSIS_DIR" "$INSTALLER_FILE" >/dev/null 2>&1; then
    find "$NSIS_DIR" -maxdepth 1 \( -name 'Launcher.exe' -o -name 'ContentInstaller.exe' \
        -o -name 'config.ini' -o -name '*.dll' \) -exec cp -f {} "$INSTALL_ROOT/" \; 2>/dev/null || true
fi

# ---------------------------------------------------------------- shim
if [ "$USE_SHIM" = "1" ]; then
    if command -v gcc >/dev/null 2>&1; then
        write_shim_source "$WORK_DIR/ipv4-force.c"
        if gcc -shared -fPIC -o "$SHIM_PATH" "$WORK_DIR/ipv4-force.c" -ldl; then
            log "Built IPv6-fix shim: $SHIM_PATH"
        else
            warn "Shim build failed; game will run without it."
        fi
    else
        warn "gcc not found; skipping IPv4 shim (re-run without --skip-apt to install gcc)."
    fi
fi

# ---------------------------------------------------------------- launcher
log "Writing launcher: $LAUNCHER_PATH"
cat > "$LAUNCHER_PATH" <<EOF
#!/usr/bin/env bash
# Generated by install-animal-jam.sh — re-run that script to regenerate.
set -uo pipefail
export WINEPREFIX="$PREFIX"
export WINEARCH=win64
GAME_EXE="$GAME_EXE"
SHIM_PATH="$SHIM_PATH"
SYSCTL_DEFAULT="$IPV6_SYSCTL_DEFAULT"

# IPv6 quirk fix 1 (default): per-process IPv4 preference via LD_PRELOAD shim.
# No sudo, no system-wide change. Disable with ANIMALJAM_IPV4_ONLY=0.
if [ "\${ANIMALJAM_IPV4_ONLY:-1}" != "0" ] && [ -f "\$SHIM_PATH" ]; then
    if [ -n "\${LD_PRELOAD:-}" ]; then
        export LD_PRELOAD="\$SHIM_PATH:\$LD_PRELOAD"
    else
        export LD_PRELOAD="\$SHIM_PATH"
    fi
fi

# IPv6 quirk fix 2 (opt-in): temporarily disable IPv6 system-wide while the
# game runs and restore it on exit. Enable with ANIMALJAM_DISABLE_IPV6=1.
if [ "\${ANIMALJAM_DISABLE_IPV6:-\$SYSCTL_DEFAULT}" = "1" ]; then
    if [ "\$(id -u)" -eq 0 ]; then
        RUN_ROOT=""
    elif command -v pkexec >/dev/null 2>&1; then
        RUN_ROOT="pkexec"
    else
        RUN_ROOT="sudo"
    fi
    OLD_ALL="\$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo 0)"
    OLD_DEF="\$(sysctl -n net.ipv6.conf.default.disable_ipv6 2>/dev/null || echo 0)"
    restore_ipv6() {
        \$RUN_ROOT sysctl -w "net.ipv6.conf.all.disable_ipv6=\$OLD_ALL" >/dev/null 2>&1 || true
        \$RUN_ROOT sysctl -w "net.ipv6.conf.default.disable_ipv6=\$OLD_DEF" >/dev/null 2>&1 || true
    }
    changed=0
    if [ "\$OLD_ALL" != "1" ]; then
        \$RUN_ROOT sysctl -w net.ipv6.conf.all.disable_ipv6=1 >/dev/null 2>&1 || true
        \$RUN_ROOT sysctl -w net.ipv6.conf.default.disable_ipv6=1 >/dev/null 2>&1 || true
        changed=1
        trap restore_ipv6 EXIT INT TERM
    fi
    wine "\$GAME_EXE" "\$@"
    rc=\$?
    [ "\$changed" = "1" ] && restore_ipv6
    trap - EXIT INT TERM
    exit "\$rc"
fi

exec wine "\$GAME_EXE" "\$@"
EOF
chmod +x "$LAUNCHER_PATH"

# ------------------------------------------------------------ desktop entry
ICON_LINE="Icon=applications-games"
if [ -f "$NSIS_DIR/logo.ico" ] && command -v icotool >/dev/null 2>&1; then
    ICON_EXTRACT="$WORK_DIR/icon-extract"
    ICON_DIR="$HOME/.local/share/icons/hicolor/256x256/apps"
    mkdir -p "$ICON_EXTRACT" "$ICON_DIR"
    if icotool -x -o "$ICON_EXTRACT" "$NSIS_DIR/logo.ico" >/dev/null 2>&1; then
        ICON_SRC="$(find "$ICON_EXTRACT" -name '*.png' -printf '%s %p\n' 2>/dev/null | sort -nr | head -n 1 | cut -d' ' -f2-)"
        if [ -n "$ICON_SRC" ] && [ -f "$ICON_SRC" ]; then
            cp -f "$ICON_SRC" "$ICON_DIR/animal-jam.png"
            ICON_LINE="Icon=$ICON_DIR/animal-jam.png"
        fi
    fi
fi

mkdir -p "$(dirname "$DESKTOP_FILE")"
{
    printf '[Desktop Entry]\n'
    printf 'Type=Application\n'
    printf 'Version=1.0\n'
    printf 'Name=Animal Jam\n'
    printf 'GenericName=Animal Jam (Play Wild)\n'
    printf 'Comment=Unofficial Wine install (prefix: %s)\n' "$PREFIX"
    printf 'Exec=%s\n' "$LAUNCHER_PATH"
    printf '%s\n' "$ICON_LINE"
    printf 'Terminal=false\n'
    printf 'Categories=Game;OnlineGame;\n'
    printf 'StartupNotify=true\n'
} > "$DESKTOP_FILE"
command -v update-desktop-database >/dev/null 2>&1 && \
    update-desktop-database "$(dirname "$DESKTOP_FILE")" >/dev/null 2>&1 || true

# ---------------------------------------------------------------- done
log "Done. Animal Jam $GAME_VERSION installed."
printf '  Launch:        %s\n' "$LAUNCHER_PATH"
printf '  Desktop entry: %s\n' "$DESKTOP_FILE"
printf '  Wine prefix:   %s\n' "$PREFIX"
printf '  IPv6 fix:      per-process IPv4 shim by default (ANIMALJAM_IPV4_ONLY=0 disables).\n'
printf '                 ANIMALJAM_DISABLE_IPV6=1 = temporary system-wide IPv6 off while playing.\n'
printf '  Update:        re-run this script (it checks launcher.ini for a new version).\n'
printf '  Uninstall:     %s --uninstall\n' "$0"
if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
    warn "No graphical session detected; the game needs a display to play."
fi
