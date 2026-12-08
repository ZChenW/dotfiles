#!/usr/bin/env bash

set -euo pipefail
# Each fixture supplies its own HOME; its XDG defaults must follow that HOME.
unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

tmp_dir="$(mktemp -d)"
cleanup() {
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

fake_home="$tmp_dir/home"
fake_repo="$tmp_dir/repo"
fake_bin="$tmp_dir/bin"
mkdir -p "$fake_home" "$fake_bin"
rsync -a --exclude=/.tmp --exclude=/.review --exclude=/.git --exclude=/.jj "$REPO_ROOT/" "$fake_repo/"

# Stub only optional tools; core host tools stay from the real PATH.
for cmd in zsh niri waybar kitty fastfetch paru yay claude codex; do
    cat >"$fake_bin/$cmd" <<EOF
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$fake_bin/$cmd"
done

# State left behind by the retired Waybar/QuickShell switcher; uninstall removes it.
mkdir -p "$fake_home/.local/state/dotfiles" "$fake_home/.local/bin"
printf 'dual\n' >"$fake_home/.local/state/dotfiles/desktop-shell-profile"

assert_contains() {
    local haystack="$1"
    local needle="$2"
    if [[ "$haystack" != *"$needle"* ]]; then
        echo "Expected output to contain: $needle" >&2
        printf '%s\n' "$haystack" >&2
        exit 1
    fi
}

# --- preflight ---
# shellcheck source=scripts/ui.sh
source "$REPO_ROOT/scripts/ui.sh"
ui_init
# shellcheck source=scripts/preflight.sh
source "$REPO_ROOT/scripts/preflight.sh"

if ! run_preflight install >/dev/null; then
    echo "Expected preflight install to succeed on this host" >&2
    exit 1
fi

missing_output="$(preflight_missing_cmds definitely-not-a-real-cmd-xyz 2>/dev/null || true)"
if [[ "$missing_output" != *definitely-not-a-real-cmd-xyz* ]]; then
    echo "Expected preflight_missing_cmds to report the missing command" >&2
    exit 1
fi

# --- doctor ---
doctor_output="$(
    HOME="$fake_home" PATH="$fake_bin:$PATH" \
        "$fake_repo/install.sh" --doctor --ascii --no-color 2>&1 || true
)"
assert_contains "$doctor_output" "Doctor"
assert_contains "$doctor_output" "Preflight"
assert_contains "$doctor_output" "Tool"
assert_contains "$doctor_output" "Desktop tool"
assert_contains "$doctor_output" "waybar"
assert_contains "$doctor_output" "External tool"
assert_contains "$doctor_output" "idled"
# One line of the three-way --status view; this home has no install record.
assert_contains "$doctor_output" "Managed files"
assert_contains "$doctor_output" "no install record yet"
if [[ "$doctor_output" == *quickshell* ]]; then
    echo "Doctor must not look for QuickShell any more" >&2
    printf '%s\n' "$doctor_output" >&2
    exit 1
fi

echo "==> doctor warns for 8 GB or less without swap/zram"
facts_root="$tmp_dir/facts"
mkdir -p "$facts_root/proc" "$facts_root/sys-block"
cat >"$facts_root/proc/meminfo" <<'EOF'
MemTotal:        8192000 kB
SwapTotal:             0 kB
EOF
low_memory_output="$(
    HOME="$fake_home" PATH="$fake_bin:$PATH" \
    DOTFILES_PROC_ROOT="$facts_root/proc" \
    DOTFILES_SYS_BLOCK_ROOT="$facts_root/sys-block" \
        "$fake_repo/install.sh" --doctor --ascii --no-color 2>&1 || true
)"
assert_contains "$low_memory_output" "Memory pressure"
assert_contains "$low_memory_output" "Firefox, VS Code, and Codex"

echo "==> doctor suppresses memory warning with swap or more than 8 GB"
cat >"$facts_root/proc/meminfo" <<'EOF'
MemTotal:        8192000 kB
SwapTotal:       1048576 kB
EOF
with_swap_output="$(
    HOME="$fake_home" PATH="$fake_bin:$PATH" \
    DOTFILES_PROC_ROOT="$facts_root/proc" \
    DOTFILES_SYS_BLOCK_ROOT="$facts_root/sys-block" \
        "$fake_repo/install.sh" --doctor --ascii --no-color 2>&1 || true
)"
if [[ "$with_swap_output" == *"Memory pressure"* ]]; then
    echo "Doctor warned despite available swap" >&2
    exit 1
fi

cat >"$facts_root/proc/meminfo" <<'EOF'
MemTotal:        8192000 kB
SwapTotal:             0 kB
EOF
mkdir -p "$facts_root/sys-block/zram0"
with_zram_output="$(
    HOME="$fake_home" PATH="$fake_bin:$PATH" \
    DOTFILES_PROC_ROOT="$facts_root/proc" \
    DOTFILES_SYS_BLOCK_ROOT="$facts_root/sys-block" \
        "$fake_repo/install.sh" --doctor --ascii --no-color 2>&1 || true
)"
if [[ "$with_zram_output" == *"Memory pressure"* ]]; then
    echo "Doctor warned despite available zram" >&2
    exit 1
fi
rm -rf "$facts_root/sys-block/zram0"

cat >"$facts_root/proc/meminfo" <<'EOF'
MemTotal:       16777216 kB
SwapTotal:             0 kB
EOF
high_memory_output="$(
    HOME="$fake_home" PATH="$fake_bin:$PATH" \
    DOTFILES_PROC_ROOT="$facts_root/proc" \
    DOTFILES_SYS_BLOCK_ROOT="$facts_root/sys-block" \
        "$fake_repo/install.sh" --doctor --ascii --no-color 2>&1 || true
)"
if [[ "$high_memory_output" == *"Memory pressure"* ]]; then
    echo "Doctor warned above the 8 GB threshold" >&2
    exit 1
fi

# --- uninstall dry-run (safe) ---
mkdir -p "$fake_home/.config/niri" "$fake_home/.local/bin"
printf 'niri\n' >"$fake_home/.config/niri/config.kdl"
printf '#!/usr/bin/env bash\n' >"$fake_home/.local/bin/toggle-wlsunset"
printf 'private\n' >"$fake_home/.zshrc.local"

uninstall_output="$(
    HOME="$fake_home" DOTFILES_BACKUP_BASE="$tmp_dir/backups" \
        "$fake_repo/install.sh" --uninstall safe --dry-run --ascii --no-color --verbose 2>&1
)"
assert_contains "$uninstall_output" "Safe uninstall"
assert_contains "$uninstall_output" "Dry-run uninstall planned"
assert_contains "$uninstall_output" "zshrc.local"

# Managed path must still exist after dry-run.
if [[ ! -f "$fake_home/.config/niri/config.kdl" ]]; then
    echo "Dry-run uninstall must not remove managed paths" >&2
    exit 1
fi
if [[ ! -f "$fake_home/.zshrc.local" ]]; then
    echo "\$HOME/.zshrc.local must be preserved" >&2
    exit 1
fi
if [[ ! -f "$fake_home/.local/state/dotfiles/desktop-shell-profile" ]]; then
    echo "Dry-run uninstall must not remove retired switcher state" >&2
    exit 1
fi

# --- uninstall safe (real, isolated HOME) ---
uninstall_real="$(
    HOME="$fake_home" DOTFILES_BACKUP_BASE="$tmp_dir/backups" \
        "$fake_repo/install.sh" --uninstall safe --yes --ascii --no-color 2>&1
)"
assert_contains "$uninstall_real" "Safe uninstall complete"

if [[ -e "$fake_home/.config/niri" ]]; then
    echo "Expected managed niri config to be removed" >&2
    exit 1
fi
if [[ ! -f "$fake_home/.zshrc.local" ]]; then
    echo "Expected ~/.zshrc.local to survive uninstall" >&2
    exit 1
fi
if [[ -e "$fake_home/.local/state/dotfiles/desktop-shell-profile" ]]; then
    echo "Expected retired switcher state to be removed" >&2
    exit 1
fi

archive="$(find "$tmp_dir/backups" -name 'uninstall-archive-*.tar.gz' | head -n 1 || true)"
if [[ -z "$archive" ]]; then
    echo "Expected uninstall archive under backup base" >&2
    exit 1
fi

echo "==> desktop appearance is set through gsettings, with a private bus on tty1"
gs_bin="$tmp_dir/gsbin"
gs_log="$tmp_dir/gsettings.log"
mkdir -p "$gs_bin"
cat >"$gs_bin/gsettings" <<EOF
#!/usr/bin/env bash
printf '%s|%s\n' "\${DBUS_SESSION_BUS_ADDRESS:-none}" "\$*" >>"$gs_log"
EOF
cat >"$gs_bin/dbus-run-session" <<'EOF'
#!/usr/bin/env bash
[[ $1 == -- ]] && shift
DBUS_SESSION_BUS_ADDRESS=private exec "$@"
EOF
chmod +x "$gs_bin/gsettings" "$gs_bin/dbus-run-session"
(
    # shellcheck source=scripts/sync-configs.sh
    source "$REPO_ROOT/scripts/sync-configs.sh"
    ui_init
    PATH="$gs_bin:$PATH"
    unset DBUS_SESSION_BUS_ADDRESS
    apply_desktop_settings true >/dev/null
    [[ ! -e "$gs_log" ]] || { echo "dry run must not call gsettings" >&2; exit 1; }
    apply_desktop_settings false >/dev/null
)
expected="private|set org.gnome.desktop.interface color-scheme 'prefer-dark'
private|set org.gnome.desktop.interface gtk-theme 'adw-gtk3'
private|set org.gnome.desktop.interface icon-theme 'WhiteSur-dark'
private|set org.gnome.desktop.interface cursor-theme 'Adwaita'
private|set org.gnome.desktop.interface cursor-size 27
private|set org.gnome.desktop.interface font-name 'Roboto Flex 12'"
if [[ "$(cat "$gs_log")" != "$expected" ]]; then
    echo "unexpected gsettings calls:" >&2
    cat "$gs_log" >&2
    exit 1
fi
# Without gsettings the step warns and carries on.
gs_out="$(
    # shellcheck source=scripts/sync-configs.sh
    source "$REPO_ROOT/scripts/sync-configs.sh"
    ui_init
    PATH="$tmp_dir/empty-path" apply_desktop_settings false 2>&1 && echo returned-ok
)"
assert_contains "$gs_out" "returned-ok"

echo "preflight/doctor/uninstall tests passed"
