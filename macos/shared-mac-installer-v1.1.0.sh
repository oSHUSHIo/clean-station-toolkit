#!/bin/bash

set -euo pipefail

APP_NAME="Shared Mac Toolkit"
VERSION="1.1.0"

SERVICE_LABEL="com.sharedmac.cleanup-watcher"
SCRIPT_DIR="/opt/shared-mac"
LOG_DIR="/var/log/shared-mac"
PLIST_PATH="/Library/LaunchDaemons/${SERVICE_LABEL}.plist"

DEFAULT_TARGET_USER="user"
TARGET_USER="${TARGET_USER:-$DEFAULT_TARGET_USER}"
START_INTERVAL="${START_INTERVAL:-60}"

CONFIG_PATH="$SCRIPT_DIR/config.env"
CLEANUP_PATH="$SCRIPT_DIR/cleanup.sh"
WATCHER_PATH="$SCRIPT_DIR/cleanup-watcher.sh"

print_header() {
    echo "================================="
    echo "$APP_NAME"
    echo "Version: $VERSION"
    echo "================================="
}

require_root() {
    if [ "$EUID" -ne 0 ]; then
        echo "ERROR: Please run with sudo."
        echo "Example:"
        echo "sudo TARGET_USER=\"$TARGET_USER\" $0 install"
        exit 1
    fi
}

ensure_target_user() {
    if [ -z "$TARGET_USER" ]; then
        echo "ERROR: TARGET_USER is empty."
        exit 1
    fi

    case "$TARGET_USER" in
        root|daemon|nobody|_*)
            echo "ERROR: Refusing to use protected system user: $TARGET_USER"
            exit 1
            ;;
    esac

    if [ ! -d "/Users/$TARGET_USER" ]; then
        echo "ERROR: Target user home does not exist: /Users/$TARGET_USER"
        echo ""
        echo "Create the shared user first, or run with:"
        echo "sudo TARGET_USER=\"shareduser\" $0 install"
        exit 1
    fi

    TARGET_UID="$(/usr/bin/id -u "$TARGET_USER" 2>/dev/null || true)"

    if [ -z "$TARGET_UID" ]; then
        echo "ERROR: Cannot resolve UID for target user: $TARGET_USER"
        exit 1
    fi

    if [ "$TARGET_UID" -lt 500 ]; then
        echo "ERROR: Refusing to use system/service account with UID < 500: $TARGET_USER ($TARGET_UID)"
        exit 1
    fi

    if /usr/sbin/dseditgroup -o checkmember -m "$TARGET_USER" admin | /usr/bin/grep -q "yes"; then
        echo "ERROR: TARGET_USER appears to be an admin user: $TARGET_USER"
        echo "This tool should only target a disposable/shared Standard user."
        exit 1
    fi
}

write_config() {
    mkdir -p "$SCRIPT_DIR"

    cat > "$CONFIG_PATH" <<EOF
TARGET_USER="$TARGET_USER"
SCRIPT_DIR="$SCRIPT_DIR"
LOG_DIR="$LOG_DIR"
CLEANUP_INTERVAL_SECONDS="$START_INTERVAL"
ENABLE_IDLE_LOGOUT="false"
IDLE_TIMEOUT_SECONDS="900"
EOF
}

write_cleanup_script() {
    cat > "$CLEANUP_PATH" <<'EOF'
#!/bin/bash

CONFIG_FILE="/opt/shared-mac/config.env"

if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
fi

TARGET_USER="${TARGET_USER:-user}"
LOG_DIR="${LOG_DIR:-/var/log/shared-mac}"
USER_HOME="/Users/$TARGET_USER"
LOGFILE="$LOG_DIR/cleanup.log"

mkdir -p "$LOG_DIR"

echo "=================================" >> "$LOGFILE"
echo "CLEANUP START $(date)" >> "$LOGFILE"
echo "SCRIPT VERSION = V20260529-BROWSER-FIX1" >> "$LOGFILE"
echo "RUNNING AS USER: $(whoami)" >> "$LOGFILE"
echo "PID: $$" >> "$LOGFILE"
echo "Target user: $TARGET_USER" >> "$LOGFILE"
echo "Target home: $USER_HOME" >> "$LOGFILE"

if [ ! -d "$USER_HOME" ]; then
    echo "ERROR: User home not found: $USER_HOME" >> "$LOGFILE"
    exit 1
fi

clean_dir_contents() {
    local DIR="$1"

    if [ ! -d "$DIR" ]; then
        echo "Skip missing dir: $DIR" >> "$LOGFILE"
        return
    fi

    echo "Cleaning dir: $DIR" >> "$LOGFILE"

    /bin/rm -rf "$DIR"/* 2>> "$LOGFILE"
    /bin/rm -rf "$DIR"/.[!.]* 2>> "$LOGFILE"
    /bin/rm -rf "$DIR"/..?* 2>> "$LOGFILE"
}

remove_path() {
    local TARGET_PATH="$1"

    if [ -e "$TARGET_PATH" ] || [ -d "$TARGET_PATH" ]; then
        echo "Removing: $TARGET_PATH" >> "$LOGFILE"
        /bin/rm -rf "$TARGET_PATH" 2>> "$LOGFILE"
    fi
}

echo "Killing common apps..." >> "$LOGFILE"

/usr/bin/pkill -u "$TARGET_USER" -x "Google Chrome" 2>/dev/null
/usr/bin/pkill -u "$TARGET_USER" -x "Safari" 2>/dev/null
/usr/bin/pkill -u "$TARGET_USER" -x "TextEdit" 2>/dev/null
/usr/bin/pkill -u "$TARGET_USER" -f "com.apple.WebKit" 2>/dev/null

sleep 3

echo "Cleaning user folders..." >> "$LOGFILE"

clean_dir_contents "$USER_HOME/Desktop"
clean_dir_contents "$USER_HOME/Documents"
clean_dir_contents "$USER_HOME/Downloads"

echo "Cleaning Safari browser data..." >> "$LOGFILE"

remove_path "$USER_HOME/Library/Safari/History.db"
remove_path "$USER_HOME/Library/Safari/History.db-wal"
remove_path "$USER_HOME/Library/Safari/History.db-shm"
remove_path "$USER_HOME/Library/Safari/Downloads.plist"
remove_path "$USER_HOME/Library/Safari/LastSession.plist"
remove_path "$USER_HOME/Library/Safari/RecentlyClosedTabs.plist"
remove_path "$USER_HOME/Library/Safari/CloudTabs.db"
remove_path "$USER_HOME/Library/Safari/CloudTabs.db-wal"
remove_path "$USER_HOME/Library/Safari/CloudTabs.db-shm"
remove_path "$USER_HOME/Library/Safari/TopSites.plist"
remove_path "$USER_HOME/Library/Safari/SearchDescriptions.plist"
remove_path "$USER_HOME/Library/Safari/PerSitePreferences.db"
remove_path "$USER_HOME/Library/Safari/PerSitePreferences.db-wal"
remove_path "$USER_HOME/Library/Safari/PerSitePreferences.db-shm"

remove_path "$USER_HOME/Library/Caches/com.apple.Safari"
remove_path "$USER_HOME/Library/WebKit"
remove_path "$USER_HOME/Library/Cookies"

remove_path "$USER_HOME/Library/Containers/com.apple.Safari/Data/Library/Safari"
remove_path "$USER_HOME/Library/Containers/com.apple.Safari/Data/Library/Caches"
remove_path "$USER_HOME/Library/Containers/com.apple.Safari/Data/Library/WebKit"
remove_path "$USER_HOME/Library/Containers/com.apple.Safari/Data/Library/Cookies"

echo "Cleaning Google Chrome browser data..." >> "$LOGFILE"

CHROME_BASE="$USER_HOME/Library/Application Support/Google/Chrome"

if [ -d "$CHROME_BASE" ]; then
    for PROFILE_DIR in "$CHROME_BASE"/Default "$CHROME_BASE"/Profile\ * "$CHROME_BASE"/Guest\ Profile; do
        if [ -d "$PROFILE_DIR" ]; then
            echo "Cleaning Chrome profile: $PROFILE_DIR" >> "$LOGFILE"

            remove_path "$PROFILE_DIR/History"
            remove_path "$PROFILE_DIR/History-journal"

            remove_path "$PROFILE_DIR/Cookies"
            remove_path "$PROFILE_DIR/Cookies-journal"

            remove_path "$PROFILE_DIR/Network/Cookies"
            remove_path "$PROFILE_DIR/Network/Cookies-journal"

            remove_path "$PROFILE_DIR/Cache"
            remove_path "$PROFILE_DIR/Code Cache"
            remove_path "$PROFILE_DIR/GPUCache"

            remove_path "$PROFILE_DIR/Session Storage"
            remove_path "$PROFILE_DIR/Local Storage"
            remove_path "$PROFILE_DIR/Sessions"

            remove_path "$PROFILE_DIR/Visited Links"
            remove_path "$PROFILE_DIR/Top Sites"
            remove_path "$PROFILE_DIR/Shortcuts"

            remove_path "$PROFILE_DIR/Favicons"
            remove_path "$PROFILE_DIR/Favicons-journal"

            remove_path "$PROFILE_DIR/Login Data"
            remove_path "$PROFILE_DIR/Login Data-journal"

            remove_path "$PROFILE_DIR/Web Data"
            remove_path "$PROFILE_DIR/Web Data-journal"

            remove_path "$PROFILE_DIR/Preferences"
        fi
    done
fi

remove_path "$USER_HOME/Library/Caches/Google/Chrome"
remove_path "$USER_HOME/Library/Caches/com.google.Chrome"

echo "Cleaning recent items..." >> "$LOGFILE"

remove_path "$USER_HOME/Library/Application Support/com.apple.sharedfilelist"

echo "Cleaning user caches and logs..." >> "$LOGFILE"

clean_dir_contents "$USER_HOME/Library/Logs"
clean_dir_contents "$USER_HOME/Library/Caches"

echo "Verification after cleanup:" >> "$LOGFILE"

DESKTOP_COUNT=$(/usr/bin/find "$USER_HOME/Desktop" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
DOCUMENTS_COUNT=$(/usr/bin/find "$USER_HOME/Documents" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
DOWNLOADS_COUNT=$(/usr/bin/find "$USER_HOME/Downloads" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')

TOTAL_REMAINING=$((DESKTOP_COUNT + DOCUMENTS_COUNT + DOWNLOADS_COUNT))

echo "Desktop remaining count: $DESKTOP_COUNT" >> "$LOGFILE"
echo "Documents remaining count: $DOCUMENTS_COUNT" >> "$LOGFILE"
echo "Downloads remaining count: $DOWNLOADS_COUNT" >> "$LOGFILE"
echo "Total remaining count: $TOTAL_REMAINING" >> "$LOGFILE"

echo "Desktop after cleanup:" >> "$LOGFILE"
/usr/bin/find "$USER_HOME/Desktop" -mindepth 1 >> "$LOGFILE" 2>&1

echo "Documents after cleanup:" >> "$LOGFILE"
/usr/bin/find "$USER_HOME/Documents" -mindepth 1 >> "$LOGFILE" 2>&1

echo "Downloads after cleanup:" >> "$LOGFILE"
/usr/bin/find "$USER_HOME/Downloads" -mindepth 1 >> "$LOGFILE" 2>&1

if [ "$TOTAL_REMAINING" -gt 0 ]; then
    echo "CLEANUP FAILED: files still remain in Desktop/Documents/Downloads" >> "$LOGFILE"
    echo "CLEANUP COMPLETE WITH ERROR $(date)" >> "$LOGFILE"
    exit 1
fi

echo "CLEANUP COMPLETE $(date)" >> "$LOGFILE"

exit 0
EOF
}

write_watcher_script() {
    cat > "$WATCHER_PATH" <<'EOF'
#!/bin/bash

CONFIG_FILE="/opt/shared-mac/config.env"

if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
fi

TARGET_USER="${TARGET_USER:-user}"
LOG_DIR="${LOG_DIR:-/var/log/shared-mac}"

WATCHER_LOG="$LOG_DIR/watcher.log"
DEBUG_LOG="$LOG_DIR/debug.log"
STATE_FILE="$LOG_DIR/user-state"
LOCK_FILE="/tmp/shared-mac-cleanup.lock"

USER_HOME="/Users/$TARGET_USER"

mkdir -p "$LOG_DIR"

echo "=================================" >> "$WATCHER_LOG"
echo "WATCHER RUN $(date)" >> "$WATCHER_LOG"

if [ ! -d "$USER_HOME" ]; then
    echo "Target user does not exist: $TARGET_USER" >> "$WATCHER_LOG"
    exit 0
fi

if [ -f "$LOCK_FILE" ]; then
    echo "Lock file exists. Skip." >> "$WATCHER_LOG"
    exit 0
fi

touch "$LOCK_FILE"
trap 'rm -f "$LOCK_FILE"' EXIT

USER_LOGGED_IN="false"

if /usr/bin/who | /usr/bin/grep -q "^$TARGET_USER "; then
    USER_LOGGED_IN="true"
fi

CURRENT_STATE="unknown"

if [ -f "$STATE_FILE" ]; then
    CURRENT_STATE=$(/bin/cat "$STATE_FILE")
fi

echo "Target user logged in: $USER_LOGGED_IN" >> "$WATCHER_LOG"
echo "Current state: $CURRENT_STATE" >> "$WATCHER_LOG"

if [ "$USER_LOGGED_IN" = "true" ]; then
    echo "logged_in" > "$STATE_FILE"
    echo "User is logged in. Mark state logged_in. Skip cleanup." >> "$WATCHER_LOG"
    exit 0
fi

DESKTOP_COUNT=$(/usr/bin/find "$USER_HOME/Desktop" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
DOCUMENTS_COUNT=$(/usr/bin/find "$USER_HOME/Documents" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
DOWNLOADS_COUNT=$(/usr/bin/find "$USER_HOME/Downloads" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')

TOTAL_REMAINING=$((DESKTOP_COUNT + DOCUMENTS_COUNT + DOWNLOADS_COUNT))

echo "Remaining files count: $TOTAL_REMAINING" >> "$WATCHER_LOG"

if [ "$CURRENT_STATE" = "cleaned" ] && [ "$TOTAL_REMAINING" -eq 0 ]; then
    echo "User already cleaned and no files remain. Skip cleanup." >> "$WATCHER_LOG"
    exit 0
fi

if [ "$CURRENT_STATE" = "cleaned" ] && [ "$TOTAL_REMAINING" -gt 0 ]; then
    echo "State is cleaned but files still remain. Running cleanup again..." >> "$WATCHER_LOG"
else
    echo "User is not logged in and state is not cleaned. Running cleanup..." >> "$WATCHER_LOG"
fi

echo "WATCHER CALLING CLEANUP $(date)" >> "$DEBUG_LOG"

/opt/shared-mac/cleanup.sh

CLEANUP_EXIT_CODE=$?

echo "WATCHER CLEANUP RETURN CODE=$CLEANUP_EXIT_CODE" >> "$DEBUG_LOG"

if [ "$CLEANUP_EXIT_CODE" -eq 0 ]; then
    echo "cleaned" > "$STATE_FILE"
    echo "Watcher completed $(date)" >> "$WATCHER_LOG"
else
    echo "Cleanup failed with exit code $CLEANUP_EXIT_CODE" >> "$WATCHER_LOG"
fi

exit 0
EOF
}

write_plist() {
    cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$SERVICE_LABEL</string>

    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$WATCHER_PATH</string>
    </array>

    <key>RunAtLoad</key>
    <true/>

    <key>StartInterval</key>
    <integer>$START_INTERVAL</integer>

    <key>StandardOutPath</key>
    <string>$LOG_DIR/launchdaemon.stdout.log</string>

    <key>StandardErrorPath</key>
    <string>$LOG_DIR/launchdaemon.stderr.log</string>
</dict>
</plist>
EOF
}

set_permissions() {
    chown -R root:wheel "$SCRIPT_DIR"
    chmod 755 "$SCRIPT_DIR"
    chmod 644 "$CONFIG_PATH"
    chmod 755 "$CLEANUP_PATH"
    chmod 755 "$WATCHER_PATH"

    mkdir -p "$LOG_DIR"
    chown -R root:wheel "$LOG_DIR"
    chmod 755 "$LOG_DIR"

    chown root:wheel "$PLIST_PATH"
    chmod 644 "$PLIST_PATH"
}

validate_files() {
    echo "Validating files..."

    bash -n "$CLEANUP_PATH"
    bash -n "$WATCHER_PATH"
    plutil "$PLIST_PATH" >/dev/null

    echo "Validation OK."
}

load_service() {
    echo "Loading LaunchDaemon..."

    launchctl bootout system "$PLIST_PATH" 2>/dev/null || true
    sleep 1

    if ! launchctl bootstrap system "$PLIST_PATH"; then
        echo "ERROR: Failed to bootstrap LaunchDaemon."
        echo "Debug command: sudo launchctl print system/$SERVICE_LABEL"
        launchctl print "system/$SERVICE_LABEL" 2>/dev/null || true
        exit 1
    fi

    launchctl kickstart -k "system/$SERVICE_LABEL"
}

clear_runtime_state() {
    rm -f "$LOG_DIR/user-state"
    rm -f "$LOG_DIR/last-cleanup.timestamp"
    rm -f "$LOG_DIR/debug.log"
    rm -f /tmp/shared-mac-cleanup.lock
}

rotate_logs() {
    require_root

    MAX_SIZE_BYTES="${MAX_LOG_SIZE_BYTES:-5242880}"

    mkdir -p "$LOG_DIR"

    echo "Rotating logs larger than $MAX_SIZE_BYTES bytes..."

    for LOG_FILE in \
        "$LOG_DIR/cleanup.log" \
        "$LOG_DIR/watcher.log" \
        "$LOG_DIR/debug.log" \
        "$LOG_DIR/launchdaemon.stderr.log" \
        "$LOG_DIR/launchdaemon.stdout.log"
    do
        if [ -f "$LOG_FILE" ]; then
            FILE_SIZE=$(/usr/bin/stat -f%z "$LOG_FILE" 2>/dev/null || echo 0)

            if [ "$FILE_SIZE" -ge "$MAX_SIZE_BYTES" ]; then
                echo "Rotating: $LOG_FILE"

                rm -f "$LOG_FILE.3"
                if [ -f "$LOG_FILE.2" ]; then mv "$LOG_FILE.2" "$LOG_FILE.3"; fi
                if [ -f "$LOG_FILE.1" ]; then mv "$LOG_FILE.1" "$LOG_FILE.2"; fi
                mv "$LOG_FILE" "$LOG_FILE.1"
                touch "$LOG_FILE"
                chown root:wheel "$LOG_FILE"
                chmod 644 "$LOG_FILE"
            else
                echo "OK: $LOG_FILE ($FILE_SIZE bytes)"
            fi
        fi
    done

    echo "Log rotation complete."
}

install_toolkit() {
    print_header
    require_root
    ensure_target_user

    echo ""
    echo "WARNING:"
    echo "This tool will permanently delete data from:"
    echo "/Users/$TARGET_USER/Desktop"
    echo "/Users/$TARGET_USER/Documents"
    echo "/Users/$TARGET_USER/Downloads"
    echo "Safari and Chrome local history/cache/session data"
    echo ""

    if [ "${AUTO_CONFIRM:-false}" != "true" ]; then
        echo "Type YES to continue installing for TARGET_USER=\"$TARGET_USER\":"
        read -r CONFIRM_INSTALL

        if [ "$CONFIRM_INSTALL" != "YES" ]; then
            echo "Install cancelled."
            exit 1
        fi
    fi

    echo "Installing for target user: $TARGET_USER"
    echo "Install path: $SCRIPT_DIR"
    echo "Log path: $LOG_DIR"
    echo "Start interval: $START_INTERVAL seconds"
    echo ""

    mkdir -p "$SCRIPT_DIR"
    mkdir -p "$LOG_DIR"

    write_config
    write_cleanup_script
    write_watcher_script
    write_plist

    set_permissions
    validate_files
    clear_runtime_state
    load_service

    echo ""
    echo "Install complete."
    echo ""
    echo "IMPORTANT:"
    echo "Enable Full Disk Access for /bin/bash:"
    echo "System Settings → Privacy & Security → Full Disk Access → + → Cmd+Shift+G → /bin → bash"
    echo ""
    echo "Verify:"
    echo "sudo launchctl print system/$SERVICE_LABEL"
    echo "sudo tail -80 $LOG_DIR/watcher.log"
    echo "sudo tail -80 $LOG_DIR/cleanup.log"
}

uninstall_toolkit() {
    print_header
    require_root

    echo "Uninstalling..."

    launchctl bootout system "$PLIST_PATH" 2>/dev/null || true

    rm -f "$PLIST_PATH"
    rm -rf "$SCRIPT_DIR"
    rm -f /tmp/shared-mac-cleanup.lock

    echo ""
    echo "Uninstall complete."
    echo "Logs are kept at: $LOG_DIR"
    echo "To remove logs:"
    echo "sudo rm -rf $LOG_DIR"
}

status_toolkit() {
    print_header

    echo "Service:"
    launchctl print "system/$SERVICE_LABEL" 2>/dev/null || echo "Service not loaded"

    echo ""
    echo "Files:"
    ls -la "$SCRIPT_DIR" 2>/dev/null || echo "$SCRIPT_DIR not found"

    echo ""
    echo "Plist:"
    ls -la "$PLIST_PATH" 2>/dev/null || echo "$PLIST_PATH not found"

    echo ""
    echo "Logs:"
    ls -la "$LOG_DIR" 2>/dev/null || echo "$LOG_DIR not found"
}

test_toolkit() {
    print_header
    require_root
    ensure_target_user

    if /usr/bin/who | /usr/bin/grep -q "^$TARGET_USER "; then
        echo "ERROR: Target user '$TARGET_USER' is currently logged in."
        echo "Please logout from the target user before running test."
        exit 1
    fi

    echo "Creating test files..."

    sh -c "echo test > /Users/$TARGET_USER/Desktop/SHARED_MAC_TEST_DESKTOP.txt"
    sh -c "echo test > /Users/$TARGET_USER/Documents/SHARED_MAC_TEST_DOCUMENTS.txt"
    sh -c "echo test > /Users/$TARGET_USER/Downloads/SHARED_MAC_TEST_DOWNLOADS.txt"

    clear_runtime_state

    echo "Waiting for LaunchDaemon cleanup..."
    echo "Please wait 90 seconds."

    sleep 90

    echo ""
    echo "Checking remaining files..."

    find "/Users/$TARGET_USER/Desktop" -mindepth 1
    find "/Users/$TARGET_USER/Documents" -mindepth 1
    find "/Users/$TARGET_USER/Downloads" -mindepth 1

    echo ""
    echo "Recent logs:"
    tail -80 "$LOG_DIR/watcher.log" 2>/dev/null || true
    tail -80 "$LOG_DIR/debug.log" 2>/dev/null || true
}

doctor_toolkit() {
    print_header

    echo "Running health check..."
    echo ""

    ERROR_COUNT=0
    WARNING_COUNT=0

    check_ok() {
        echo "✅ $1"
    }

    check_warn() {
        echo "⚠️  $1"
        WARNING_COUNT=$((WARNING_COUNT + 1))
    }

    check_fail() {
        echo "❌ $1"
        ERROR_COUNT=$((ERROR_COUNT + 1))
    }

    echo "1. Checking target user..."
    if [ -d "/Users/$TARGET_USER" ]; then
        check_ok "Target user home exists: /Users/$TARGET_USER"

        if /usr/sbin/dseditgroup -o checkmember -m "$TARGET_USER" admin | /usr/bin/grep -q "yes"; then
            check_fail "TARGET_USER is admin. This is unsafe: $TARGET_USER"
        else
            check_ok "TARGET_USER is not an admin user"
        fi
    else
        check_fail "Target user home not found: /Users/$TARGET_USER"
    fi

    echo ""
    echo "2. Checking installed files..."

    if [ -f "$CONFIG_PATH" ]; then
        check_ok "Config exists: $CONFIG_PATH"
    else
        check_fail "Missing config: $CONFIG_PATH"
    fi

    if [ -x "$CLEANUP_PATH" ]; then
        check_ok "Cleanup script exists and executable: $CLEANUP_PATH"
    else
        check_fail "Cleanup script missing or not executable: $CLEANUP_PATH"
    fi

    if [ -x "$WATCHER_PATH" ]; then
        check_ok "Watcher script exists and executable: $WATCHER_PATH"
    else
        check_fail "Watcher script missing or not executable: $WATCHER_PATH"
    fi

    if [ -f "$PLIST_PATH" ]; then
        check_ok "LaunchDaemon plist exists: $PLIST_PATH"
    else
        check_fail "Missing LaunchDaemon plist: $PLIST_PATH"
    fi

    echo ""
    echo "3. Checking syntax..."

    if [ -f "$CLEANUP_PATH" ] && bash -n "$CLEANUP_PATH" 2>/tmp/shared-mac-cleanup-syntax.err; then
        check_ok "cleanup.sh syntax OK"
    else
        check_fail "cleanup.sh syntax failed"
        cat /tmp/shared-mac-cleanup-syntax.err 2>/dev/null
    fi

    if [ -f "$WATCHER_PATH" ] && bash -n "$WATCHER_PATH" 2>/tmp/shared-mac-watcher-syntax.err; then
        check_ok "cleanup-watcher.sh syntax OK"
    else
        check_fail "cleanup-watcher.sh syntax failed"
        cat /tmp/shared-mac-watcher-syntax.err 2>/dev/null
    fi

    if [ -f "$PLIST_PATH" ] && plutil "$PLIST_PATH" >/dev/null 2>&1; then
        check_ok "LaunchDaemon plist OK"
    else
        check_fail "LaunchDaemon plist validation failed"
    fi

    echo ""
    echo "4. Checking LaunchDaemon..."

    if launchctl print "system/$SERVICE_LABEL" >/dev/null 2>&1; then
        check_ok "LaunchDaemon is loaded: $SERVICE_LABEL"
    else
        check_fail "LaunchDaemon is not loaded"
    fi

    echo ""
    echo "5. Checking logs..."

    if [ -d "$LOG_DIR" ]; then
        check_ok "Log directory exists: $LOG_DIR"
    else
        check_fail "Log directory missing: $LOG_DIR"
    fi

    if [ -f "$LOG_DIR/launchdaemon.stderr.log" ]; then
        if tail -50 "$LOG_DIR/launchdaemon.stderr.log" | grep -q "syntax error\|Operation not permitted\|No such file"; then
            check_warn "Recent LaunchDaemon stderr contains warnings/errors"
            tail -20 "$LOG_DIR/launchdaemon.stderr.log"
        else
            check_ok "No obvious recent LaunchDaemon stderr errors"
        fi
    else
        check_warn "launchdaemon.stderr.log not found yet"
    fi

    echo ""
    echo "6. Full Disk Access reminder..."

    check_warn "Please manually verify Full Disk Access for /bin/bash in System Settings"
    echo "Path: System Settings → Privacy & Security → Full Disk Access → /bin/bash"

    echo ""
    echo "Health check summary:"
    echo "Errors: $ERROR_COUNT"
    echo "Warnings: $WARNING_COUNT"

    if [ "$ERROR_COUNT" -gt 0 ]; then
        echo "Doctor result: FAILED"
        exit 1
    fi

    echo "Doctor result: OK"
    exit 0
}

dry_run_toolkit() {
    print_header

    echo "Dry Run Mode"
    echo "No files will be deleted."
    echo ""

    if [ ! -d "/Users/$TARGET_USER" ]; then
        echo "ERROR: Target user home not found: /Users/$TARGET_USER"
        exit 1
    fi

    USER_HOME="/Users/$TARGET_USER"

    echo "Target user: $TARGET_USER"
    echo "Target home: $USER_HOME"
    echo ""

    echo "Would clean user folders:"
    echo "- $USER_HOME/Desktop/*"
    echo "- $USER_HOME/Documents/*"
    echo "- $USER_HOME/Downloads/*"
    echo ""

    echo "Current file counts:"

    DESKTOP_COUNT=$(/usr/bin/find "$USER_HOME/Desktop" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    DOCUMENTS_COUNT=$(/usr/bin/find "$USER_HOME/Documents" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    DOWNLOADS_COUNT=$(/usr/bin/find "$USER_HOME/Downloads" -mindepth 1 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')

    echo "Desktop: $DESKTOP_COUNT"
    echo "Documents: $DOCUMENTS_COUNT"
    echo "Downloads: $DOWNLOADS_COUNT"
    echo ""

    echo "Would clean Safari data:"
    echo "- $USER_HOME/Library/Safari/History.db"
    echo "- $USER_HOME/Library/Safari/Downloads.plist"
    echo "- $USER_HOME/Library/Safari/LastSession.plist"
    echo "- $USER_HOME/Library/Caches/com.apple.Safari"
    echo "- $USER_HOME/Library/WebKit"
    echo "- $USER_HOME/Library/Cookies"
    echo "- Safari container data"
    echo ""

    echo "Would clean Chrome profiles:"

    CHROME_BASE="$USER_HOME/Library/Application Support/Google/Chrome"

    if [ -d "$CHROME_BASE" ]; then
        FOUND_PROFILE="false"

        for PROFILE_DIR in "$CHROME_BASE"/Default "$CHROME_BASE"/Profile\ * "$CHROME_BASE"/Guest\ Profile; do
            if [ -d "$PROFILE_DIR" ]; then
                FOUND_PROFILE="true"
                echo "- $PROFILE_DIR"
            fi
        done

        if [ "$FOUND_PROFILE" = "false" ]; then
            echo "- No Chrome profiles found"
        fi
    else
        echo "- Chrome base directory not found"
    fi

    echo ""
    echo "Would clean logs/cache/recent items:"
    echo "- $USER_HOME/Library/Application Support/com.apple.sharedfilelist"
    echo "- $USER_HOME/Library/Logs"
    echo "- $USER_HOME/Library/Caches"
    echo ""
    echo "Dry run complete."
}

show_help() {
    print_header
    echo "Usage:"
    echo "sudo TARGET_USER=\"user\" $0 install"
    echo "sudo $0 uninstall"
    echo "$0 status"
    echo "sudo $0 test"
    echo "sudo $0 doctor"
    echo "sudo $0 dry-run"
    echo "sudo $0 rotate-logs"
    echo ""
    echo "Environment variables:"
    echo "TARGET_USER=user"
    echo "START_INTERVAL=30"
    echo "AUTO_CONFIRM=true"
    echo "MAX_LOG_SIZE_BYTES=5242880"
}

ACTION="${1:-install}"

case "$ACTION" in
    install)
        install_toolkit
        ;;
    uninstall)
        uninstall_toolkit
        ;;
    status)
        status_toolkit
        ;;
    test)
        test_toolkit
        ;;
    doctor)
        doctor_toolkit
        ;;
    dry-run)
        dry_run_toolkit
        ;;
    rotate-logs)
        rotate_logs
        ;;
    help|--help|-h)
        show_help
        ;;
    *)
        echo "Unknown action: $ACTION"
        show_help
        exit 1
        ;;
esac