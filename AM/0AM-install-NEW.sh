#!/usr/bin/env bash

set -e

WRAPPER_STORE="/opt/ampm"
AM_INSTALLER_URL="https://github.com/ivan-hc/AM/raw/refs/heads/main/INSTALL"

COMMANDS=(
    "lookfor"
    "bringme"
    "install"
    "uninstall"
    "reinstall"
    "getridof"
    "buildme"
    "compress"
    "starwars"
    "cleanup-appimage"
    "cai"
    "cls"
    "myip"
    "open"
    "shutdown"
    "emptytrash"
    "now"
)

# -------------------------------------------------------------
# 1. GUI Sudo Setup (No terminal password prompts)
# -------------------------------------------------------------
setup_gui_sudo() {
    ASKPASS_SCRIPT=$(mktemp /tmp/ampm-askpass.XXXXXX)
    cat << 'EOF' > "$ASKPASS_SCRIPT"
#!/usr/bin/env bash
zenity --password --title="Authentication Required" \
       --text="Root privileges are required for this action.\nPlease enter your password:" 2>/dev/null
EOF
    chmod +x "$ASKPASS_SCRIPT"
    export SUDO_ASKPASS="$ASKPASS_SCRIPT"

    # Verify password through GUI
    while ! sudo -A -v 2>/dev/null; do
        if ! zenity --question --title="Authentication Failed" \
            --text="Password was incorrect or cancelled.\nWould you like to try again?" \
            --width=350 2>/dev/null; then
            rm -f "$ASKPASS_SCRIPT"
            exit 1
        fi
    done

    # Keep sudo authentication alive in the background
    ( while true; do sudo -A -n -v 2>/dev/null; sleep 40; done ) &
    SUDO_KEEP_PID=$!
}

cleanup_gui_sudo() {
    [ -n "$SUDO_KEEP_PID" ] && kill "$SUDO_KEEP_PID" 2>/dev/null || true
    [ -f "$ASKPASS_SCRIPT" ] && rm -f "$ASKPASS_SCRIPT"
}
trap cleanup_gui_sudo EXIT

# -------------------------------------------------------------
# 2. Graphical Downloader with Real Progress Bar
# -------------------------------------------------------------
gui_download() {
    local url="$1"
    local output="$2"
    local desc="$3"

    curl -fL -# "$url" -o "$output" 2>&1 | \
    stdbuf -oL tr '\r' '\n' | \
    stdbuf -oL grep -oE '[0-9]+(\.[0-9]+)?%' | \
    stdbuf -oL tr -d '%' | \
    while read -r pct; do
        int_pct="${pct%.*}"
        echo "$int_pct"
        echo "# $desc ($int_pct%)"
    done | zenity --progress \
        --title="Downloading" \
        --text="$desc" \
        --percentage=0 \
        --auto-close \
        --width=450 2>/dev/null

    if [ ! -s "$output" ]; then
        zenity --error --title="Download Failed" --text="Could not download file from:\n$url" --width=450
        exit 1
    fi
}

# -------------------------------------------------------------
# 3. Resolve AppImageLauncher Conflict
# -------------------------------------------------------------
resolve_appimagelauncher() {
    if command -v appimagelauncherd &>/dev/null || [ -e "/usr/sbin/appimagelauncherd" ] || [ -e "/usr/bin/appimagelauncherd" ]; then
        if zenity --question \
            --title="AppImageLauncher Conflict Detected" \
            --text="<b>AppImageLauncher</b> was detected on your system.\n\nThe AM package manager strictly refuses to install while AppImageLauncher is active.\n\nWould you like this script to remove it and restore native <i>systemd-binfmt</i> automatically?" \
            --width=480 2>/dev/null; then

            (
                echo "10"; echo "# Stopping background services..."
                sudo -A systemctl stop appimagelauncherd.service 2>/dev/null || true
                sudo -A systemctl disable appimagelauncherd.service 2>/dev/null || true
                sudo -A pkill -9 -f appimagelauncher 2>/dev/null || true

                echo "50"; echo "# Removing AppImageLauncher package..."
                if command -v pacman &>/dev/null; then
                    sudo -A pacman -Rdd --noconfirm appimagelauncher 2>/dev/null || sudo -A pacman -Rns --noconfirm appimagelauncher 2>/dev/null || true
                elif command -v apt-get &>/dev/null; then
                    sudo -A apt-get purge -y appimagelauncher 2>/dev/null || true
                elif command -v dnf &>/dev/null; then
                    sudo -A dnf remove -y appimagelauncher 2>/dev/null || true
                fi

                sudo -A rm -f /usr/sbin/appimagelauncherd /usr/bin/appimagelauncherd 2>/dev/null || true

                echo "85"; echo "# Restoring systemd-binfmt..."
                sudo -A systemctl restart systemd-binfmt 2>/dev/null || true
                echo "100"; echo "# Done."
            ) | zenity --progress --title="Conflict Resolution" --text="Removing AppImageLauncher..." --percentage=0 --auto-close --width=450

        else
            zenity --error --title="Aborted" --text="Installation cannot continue while AppImageLauncher is installed." --width=400
            exit 1
        fi
    fi
}

# -------------------------------------------------------------
# 4. Install System Dependencies
# -------------------------------------------------------------
install_system_deps() {
    (
        echo "20"; echo "# Identifying distribution package manager..."
        if [ -f /etc/arch-release ] || grep -qEi "(arch|manjaro|biglinux|endeavour)" /etc/os-release 2>/dev/null; then
            echo "40"; echo "# Updating pacman repositories..."
            sudo -A pacman -Sy --noconfirm --needed coreutils curl grep sed wget sudo fuse3 xdg-utils zenity
            sudo -A pacman -S --noconfirm --needed upx inetutils fuse2 2>/dev/null || true
        elif [ -f /etc/debian_version ] || grep -qEi "(debian|ubuntu|mint)" /etc/os-release 2>/dev/null; then
            echo "40"; echo "# Updating apt repositories..."
            sudo -A apt-get update -y
            sudo -A apt-get install -y coreutils curl grep sed wget sudo fuse3 xdg-utils zenity
            sudo -A apt-get install -y libfuse2 upx-ucl upx telnet 2>/dev/null || true
        elif [ -f /etc/redhat-release ] || grep -qEi "(fedora|rhel)" /etc/os-release 2>/dev/null; then
            sudo -A dnf install -y coreutils curl grep sed wget sudo fuse3 fuse-libs xdg-utils upx telnet zenity
        fi
        echo "100"; echo "# Base dependencies installed."
    ) | zenity --progress --title="Installing Dependencies" --text="Checking packages..." --percentage=0 --auto-close --width=450
}

# -------------------------------------------------------------
# 5. Build Smart Wrappers
# -------------------------------------------------------------
create_wrappers() {
    sudo -A mkdir -p "$WRAPPER_STORE"

    # --- SUPER SMART LOOKFOR ---
    sudo -A tee "$WRAPPER_STORE/lookfor" >/dev/null << 'EOF'
#!/usr/bin/env bash

QUERY="$1"

# 1. GUI Mode (Triggered by flag, or when launched outside a terminal)
if [ "$QUERY" = "--gui" ] || [ "$QUERY" = "-g" ] || [ -z "$QUERY" ] && [ ! -t 1 ]; then
    [ "$QUERY" = "--gui" ] || [ "$QUERY" = "-g" ] && shift
    QUERY="$1"

    if [ -z "$QUERY" ]; then
        QUERY=$(zenity --entry --title="Look For Apps" --text="Enter an application name or keyword to search:" 2>/dev/null)
        [ -z "$QUERY" ] && exit 0
    fi

    MATCHES=$(am -l --all 2>/dev/null | grep -i "$QUERY" || true)

    if [ -z "$MATCHES" ]; then
        zenity --info --title="Search Results" --text="No packages found matching: <b>$QUERY</b>" --width=350 2>/dev/null
        exit 0
    fi

    SELECTED=$(echo "$MATCHES" | zenity --list \
        --title="AM Search Results for '$QUERY'" \
        --text="Select an application to install:" \
        --column="Available Packages" \
        --width=450 --height=500 2>/dev/null)

    if [ -n "$SELECTED" ]; then
        if zenity --question --title="Confirm Installation" --text="Do you want to install <b>$SELECTED</b> now?" 2>/dev/null; then
            bringme "$SELECTED"
        fi
    fi
    exit 0
fi

# 2. Terminal Mode (Super-clear styled layout)
if [ -z "$QUERY" ]; then
    echo -e "\033[1;33mUsage:\033[0m lookfor <keyword>  \033[90m(or 'lookfor --gui')\033[0m"
    exit 1
fi

ALL_PKGS=$(am -l --all 2>/dev/null)
if [ -z "$ALL_PKGS" ]; then
    echo -e "\033[1;31m✖ Error: AM package database is empty or not reachable.\033[0m"
    exit 1
fi

RESULTS=($(echo "$ALL_PKGS" | grep -i "$QUERY" || true))
TOTAL=${#RESULTS[@]}

if [ $TOTAL -eq 0 ]; then
    echo -e "\033[1;31m✖ No applications found matching '\033[1;37m$QUERY\033[1;31m'.\033[0m"
    exit 0
fi

echo ""
echo -e "\033[1;34m╔══════════════════════════════════════════════════════════════════════════════╗\033[0m"
printf "\033[1;34m║\033[0m  \033[1;37mSEARCH RESULTS FOR:\033[0m '\033[1;33m%s\033[0m' \033[90m(Found %d packages)\033[0m\n" "$QUERY" "$TOTAL"
echo -e "\033[1;34m╚══════════════════════════════════════════════════════════════════════════════╝\033[0m"
echo ""

# Format items cleanly in multi-column rows with numbering and highlighted match
idx=1
for pkg in "${RESULTS[@]}"; do
    highlighted=$(echo "$pkg" | sed "s/\($QUERY\)/\o033[1;32m\1\o033[0m/gI")
    printf "  \033[90m%2d)\033[0m %-30b " "$idx" "$highlighted"
    if (( idx % 2 == 0 )); then
        echo ""
    fi
    ((idx++))
done
(( (idx - 1) % 2 != 0 )) && echo ""

echo ""
echo -e "\033[90m──────────────────────────────────────────────────────────────────────────────\033[0m"
echo -e " \033[1;32m✔ Tip:\033[0m Type \033[1;33mbringme <name>\033[0m to install and run immediately."
echo -e " \033[1;34m✔ GUI:\033[0m Type \033[1;33mlookfor --gui\033[0m to search and click-to-install."
echo ""
EOF

    # bringme
    sudo -A tee "$WRAPPER_STORE/bringme" >/dev/null << 'EOF'
#!/usr/bin/env bash
[ -z "$1" ] && { echo "Usage: bringme <app>"; exit 1; }
am -i "$1" && am nolibfuse "$1" && "$1"
EOF

    # install (safe wrapper for coreutils)
    sudo -A tee "$WRAPPER_STORE/install" >/dev/null << 'EOF'
#!/usr/bin/env bash
if [ "$#" -eq 0 ] || [[ "$1" == -* ]] || [ -f "$1" ] || [ -d "$1" ]; then
    exec /usr/bin/install "$@"
fi

for program in "$@"; do
    echo "Installing $program via AM..."
    am -i "$program" && yes | am nolibfuse "$program"
done
EOF

    # uninstall
    sudo -A tee "$WRAPPER_STORE/uninstall" >/dev/null << 'EOF'
#!/usr/bin/env bash
[ -z "$1" ] && { echo "Usage: uninstall <app>"; exit 1; }
am -R "$@"
EOF

    # reinstall
    sudo -A tee "$WRAPPER_STORE/reinstall" >/dev/null << 'EOF'
#!/usr/bin/env bash
[ -z "$1" ] && { echo "Usage: reinstall <app>"; exit 1; }
am -R "$1" && am -i "$1" && "$1"
EOF

    # getridof
    sudo -A tee "$WRAPPER_STORE/getridof" >/dev/null << 'EOF'
#!/usr/bin/env bash
[ -z "$1" ] && { echo "Usage: getridof <app>"; exit 1; }
pkill -f "$1" 2>/dev/null || true
am -R "$1"
EOF

    # buildme
    sudo -A tee "$WRAPPER_STORE/buildme" >/dev/null << 'EOF'
#!/usr/bin/env bash
[ -z "$1" ] && { echo "Usage: buildme <script-without-.sh>"; exit 1; }
bunster build "$1".sh -o "$1".bin && strip --strip-all "$1".bin && upx --best --ultra-brute "$1".bin
EOF

    # compress
    sudo -A tee "$WRAPPER_STORE/compress" >/dev/null << 'EOF'
#!/usr/bin/env bash
[ -z "$1" ] && { echo "Usage: compress <file>"; exit 1; }
upx --best --ultra-brute "$@"
EOF

    # starwars
    sudo -A tee "$WRAPPER_STORE/starwars" >/dev/null << 'EOF'
#!/usr/bin/env bash
telnet towel.blinkenlights.nl
EOF

    # cleanup-appimage
    sudo -A tee "$WRAPPER_STORE/cleanup-appimage" >/dev/null << 'EOF'
#!/usr/bin/env bash
echo "Cleaning up AppImage mounts..."
for mount in /tmp/.mount_appima*; do
    [ -d "$mount" ] && fusermount -u "$mount" 2>/dev/null && echo "Unmounted: $mount"
done
pkill -f "\.AppImage" 2>/dev/null || true
echo "Done!"
EOF

    sudo -A ln -sf "$WRAPPER_STORE/cleanup-appimage" "$WRAPPER_STORE/cai"

    # cls
    sudo -A tee "$WRAPPER_STORE/cls" >/dev/null << 'EOF'
#!/usr/bin/env bash
clear
EOF

    # myip
    sudo -A tee "$WRAPPER_STORE/myip" >/dev/null << 'EOF'
#!/usr/bin/env bash
ip -brief addr show 2>/dev/null || ip addr show | grep inet
EOF

    # open
    sudo -A tee "$WRAPPER_STORE/open" >/dev/null << 'EOF'
#!/usr/bin/env bash
xdg-open "${1:-.}" >/dev/null 2>&1
EOF

    # shutdown
    sudo -A tee "$WRAPPER_STORE/shutdown" >/dev/null << 'EOF'
#!/usr/bin/env bash
sudo -A /sbin/shutdown -h now
EOF

    # emptytrash
    sudo -A tee "$WRAPPER_STORE/emptytrash" >/dev/null << 'EOF'
#!/usr/bin/env bash
rm -rf "$HOME/.local/share/Trash/*"
echo "Trash emptied."
EOF

    # now
    sudo -A tee "$WRAPPER_STORE/now" >/dev/null << 'EOF'
#!/usr/bin/env bash
date "+%Y-%m-%d %H:%M:%S"
EOF

    sudo -A chmod +x "$WRAPPER_STORE"/*

    # Symlink to /usr/local/bin for instant global PATH access
    for cmd in "${COMMANDS[@]}"; do
        sudo -A ln -sf "$WRAPPER_STORE/$cmd" "/usr/local/bin/$cmd"
    done
}

# -------------------------------------------------------------
# 6. Full Installation
# -------------------------------------------------------------
do_install() {
    setup_gui_sudo
    resolve_appimagelauncher
    install_system_deps

    # Download AM with GUI progress bar
    TMP_INSTALLER=$(mktemp /tmp/AM_INSTALL.XXXXXX)
    gui_download "$AM_INSTALLER_URL" "$TMP_INSTALLER" "Downloading AM installer script..."
    chmod +x "$TMP_INSTALLER"

    (
        echo "20"; echo "# Executing official AM Installer..."
        sudo -A bash "$TMP_INSTALLER" >/dev/null 2>&1
        rm -f "$TMP_INSTALLER"

        echo "70"; echo "# Creating wrappers and links in /usr/local/bin..."
        # Purge any old test configs from ~/.bashrc or ~/.local/bin
        rm -rf "$HOME/.local/bin/ampm"
        [ -f "$HOME/.bashrc" ] && sed -i '/# >>> AM and AMPM wrappers >>>/,/# <<< AM and AMPM wrappers <<</d' "$HOME/.bashrc" 2>/dev/null || true
        create_wrappers

        echo "100"; echo "# Setup completed!"
    ) | zenity --progress --title="Finalizing Setup" --text="Configuring AM..." --percentage=0 --auto-close --width=450

    hash -r 2>/dev/null || true

    zenity --info --title="Installation Successful" \
           --text="<b>AM Package Manager</b> and all wrappers have been installed globally!\n\nTry testing it right now:\n• In terminal: <b>lookfor &lt;query&gt;</b>\n• In GUI: <b>lookfor --gui</b>" \
           --width=450
}

# -------------------------------------------------------------
# 7. Full Uninstallation
# -------------------------------------------------------------
do_uninstall() {
    if ! zenity --question \
        --title="Uninstall Confirmation" \
        --text="Are you sure you want to completely uninstall <b>AM</b> and all wrappers?" \
        --width=450 2>/dev/null; then
        exit 0
    fi

    setup_gui_sudo

    PURGE_APPS="no"
    if zenity --question \
        --title="Remove Downloaded Apps?" \
        --text="Do you also want to permanently delete all downloaded applications and configuration folders (~/Applications, ~/.config/am)?" \
        --width=450 2>/dev/null; then
        PURGE_APPS="yes"
    fi

    (
        echo "20"; echo "# Removing wrapper links from /usr/local/bin..."
        for cmd in "${COMMANDS[@]}"; do
            sudo -A rm -f "/usr/local/bin/$cmd"
        done
        sudo -A rm -rf "$WRAPPER_STORE"

        echo "50"; echo "# Removing AM binaries and system folders..."
        sudo -A rm -f /usr/local/bin/am /usr/bin/am
        sudo -A rm -rf /opt/am /var/am /etc/am

        echo "80"
        if [ "$PURGE_APPS" = "yes" ]; then
            echo "# Removing ~/Applications and ~/.config/am..."
            rm -rf "$HOME/.config/am" "$HOME/.local/share/AM" "$HOME/Applications"
        fi

        echo "100"; echo "# Uninstallation complete."
    ) | zenity --progress --title="Uninstalling AM" --text="Cleaning files..." --percentage=0 --auto-close --width=450

    hash -r 2>/dev/null || true

    zenity --info --title="Uninstalled" --text="AM and wrappers were cleanly removed from your system." --width=380
}

# -------------------------------------------------------------
# Main GUI Menu
# -------------------------------------------------------------
ACTION=$(zenity --list \
    --title="AM Package Manager Suite" \
    --text="Choose an action:" \
    --radiolist \
    --column="Select" --column="Operation" \
    TRUE "Install AM & Wrappers" \
    FALSE "Uninstall AM & Wrappers" \
    FALSE "Search Packages (lookfor GUI)" \
    --width=420 --height=260 2>/dev/null)

case "$ACTION" in
    "Install AM & Wrappers")
        do_install
        ;;
    "Uninstall AM & Wrappers")
        do_uninstall
        ;;
    "Search Packages (lookfor GUI)")
        if command -v lookfor &>/dev/null; then
            lookfor --gui
        else
            zenity --error --text="AM and wrappers are not installed yet. Please run Install first." --width=380
        fi
        ;;
    *)
        exit 0
        ;;
esac
