#!/usr/bin/env bash
# Shared portable/live boundary. Staging always obeys the caller's TMPDIR.
# shellcheck disable=SC2034 # consumed by the sync and snapshot callers
DOTFILES_PORTABILITY_PY="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/portability.py"

# Files the running desktop writes itself: waywallen-theme-sync renders them
# from the wallpaper and fcitx5 caches its keyboard layouts. Update never
# overwrites or deletes them and Snapshot never captures them. A committed
# copy marked "seed" is installed only where the file is still missing.
# Format: <group>|<directory under the XDG config home>|<file in it>|[seed]
DOTFILES_GENERATED_FILES=(
    "desktop|waybar|colors.css|seed"
    "desktop|waybar|brightness-module.json|"
    "desktop|waybar|scripts/longshot-sh/venv/|"
    "desktop|wlogout|colors.css|seed"
    "desktop|niri|theme-colors.kdl|"
    "desktop|fcitx5|conf/cached_layouts|seed"
    "desktop|gtk-3.0|waywallen-colors.css|seed"
    "desktop|gtk-4.0|waywallen-colors.css|seed"
    "terminal|kitty|matugen.conf|seed"
    "terminal|cava|config|seed"
)

dotfiles_hostname() {
    local name="${DOTFILES_HOSTNAME:-$(uname -n)}"
    if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ || "$name" == . || "$name" == .. ]]; then
        printf 'Invalid dotfiles hostname: %s\n' "$name" >&2
        return 1
    fi
    printf '%s\n' "$name"
}
