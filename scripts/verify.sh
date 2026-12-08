#!/usr/bin/env bash
# Post-install verification for dotfiles.

set -euo pipefail

DOTFILES_UI_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/ui.sh
source "$DOTFILES_UI_SCRIPT_DIR/ui.sh"

group_selected() {
    local target_group="$1"
    shift
    local group
    for group in "$@"; do
        [[ "$group" == "$target_group" ]] && return 0
    done
    return 1
}

verify_detail() {
    local label="$1"
    local command="$2"
    verbose_log "$(printf '%-9s %s' "$label" "$command")"
}

verify_installation() {
    local dry_run="${1:-false}"
    shift || true
    local -a selected_groups=("$@")
    local status=0

    if ((${#selected_groups[@]} == 0)); then
        selected_groups=(shell desktop terminal apps editors local-bin)
    fi

    if [[ "$dry_run" == true ]]; then
        if group_selected shell "${selected_groups[@]}"; then
            ui_ok "zsh syntax"
            verify_detail "zsh" "zsh -n ~/.zshrc"
            debug_log "[dry-run] verify: zsh -n \$HOME/.zshrc"
        fi
        if group_selected desktop "${selected_groups[@]}"; then
            ui_ok "niri config"
            verify_detail "niri" "niri validate -c ~/.config/niri/config.kdl"
            debug_log "[dry-run] verify: niri validate -c \${XDG_CONFIG_HOME:-$HOME/.config}/niri/config.kdl"
            ui_ok "waybar available"
            verify_detail "waybar" "waybar --version"
            debug_log "[dry-run] verify: waybar --version"
        fi
        if group_selected terminal "${selected_groups[@]}"; then
            ui_ok "fastfetch available"
            verify_detail "fastfetch" "fastfetch --version"
            debug_log "[dry-run] verify: fastfetch --version"
            ui_ok "kitty available"
            verify_detail "kitty" "kitty --version"
            debug_log "[dry-run] verify: kitty --version"
        fi
        ui_ok "symlink safety"
        verify_detail "symlink" "restored paths are not symlinks"
        debug_log "[dry-run] verify restored paths are not symlinks"
        return 0
    fi

    if group_selected shell "${selected_groups[@]}"; then
        if command -v zsh >/dev/null 2>&1; then
            verify_detail "zsh" "zsh -n ~/.zshrc"
            debug_log "verify: zsh -n $HOME/.zshrc"
            if zsh -n "$HOME/.zshrc"; then
                ui_ok "zsh syntax"
            else
                ui_fail "zsh syntax" "validation failed"
                status=1
            fi
        else
            ui_warn "zsh syntax" "zsh not installed"
        fi
        # niri-session imports the login-shell environment; without
        # ~/.local/bin on it, niri and Waybar cannot start kitty-mode,
        # idlectl, waywallen and the other user tools.
        if command -v zsh >/dev/null 2>&1 &&
            [[ -f "$HOME/.zprofile" && -x "$HOME/.local/bin/kitty-mode" ]]; then
            verify_detail "login" "zsh -lc 'command -v kitty-mode'"
            debug_log "verify: zsh -lc 'command -v kitty-mode'"
            if zsh -lc 'command -v kitty-mode' </dev/null >/dev/null 2>&1; then
                ui_ok "login PATH"
            else
                ui_warn "login PATH" "the login shell niri-session imports lacks ~/.local/bin"
            fi
        fi
    fi

    if group_selected desktop "${selected_groups[@]}"; then
        if command -v niri >/dev/null 2>&1; then
            if [[ -f "${XDG_CONFIG_HOME:-$HOME/.config}/niri/config.kdl" ]]; then
                verify_detail "niri" "niri validate -c ~/.config/niri/config.kdl"
                debug_log "verify: niri validate -c ${XDG_CONFIG_HOME:-$HOME/.config}/niri/config.kdl"
                if niri validate -c "${XDG_CONFIG_HOME:-$HOME/.config}/niri/config.kdl"; then
                    ui_ok "niri config"
                else
                    ui_fail "niri config" "validation failed"
                    status=1
                fi
            else
                ui_warn "niri config" "missing"
            fi
        else
            ui_warn "niri config" "niri not installed"
        fi
    fi

    if group_selected terminal "${selected_groups[@]}"; then
        for cmd_label in "fastfetch:fastfetch --version" "kitty:kitty --version"; do
            local cmd="${cmd_label%%:*}"
            local check="${cmd_label#*:}"
            if command -v "$cmd" >/dev/null 2>&1; then
                verify_detail "$cmd" "$check"
                debug_log "verify: $check"
                # shellcheck disable=SC2086
                if $check >/dev/null; then
                    ui_ok "$cmd available"
                else
                    ui_fail "$cmd available" "command failed"
                    status=1
                fi
            else
                ui_warn "$cmd available" "not installed"
            fi
        done
    fi

    if group_selected desktop "${selected_groups[@]}"; then
        if command -v waybar >/dev/null 2>&1; then
            verify_detail "waybar" "waybar --version"
            debug_log "verify: waybar --version"
            if waybar --version >/dev/null; then
                ui_ok "waybar available"
            else
                ui_fail "waybar available" "command failed"
                status=1
            fi
        else
            ui_warn "waybar available" "not installed"
        fi
    fi

    local -a paths=()
    if group_selected shell "${selected_groups[@]}"; then
        paths+=("$HOME/.zshrc" "$HOME/.zprofile")
    fi
    if group_selected desktop "${selected_groups[@]}"; then
        paths+=(
            "${XDG_CONFIG_HOME:-$HOME/.config}/niri"
            "${XDG_CONFIG_HOME:-$HOME/.config}/waybar"
            "${XDG_CONFIG_HOME:-$HOME/.config}/wlogout"
            "${XDG_CONFIG_HOME:-$HOME/.config}/waywallen-theme"
            "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/waywallen-theme-sync.service"
            "${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5"
            "${XDG_CONFIG_HOME:-$HOME/.config}/mako"
            "${XDG_CONFIG_HOME:-$HOME/.config}/environment.d"
            "${XDG_CONFIG_HOME:-$HOME/.config}/qt5ct"
            "${XDG_CONFIG_HOME:-$HOME/.config}/qt6ct"
        )
    fi
    if group_selected terminal "${selected_groups[@]}"; then
        paths+=(
            "${XDG_CONFIG_HOME:-$HOME/.config}/kitty"
            "${XDG_CONFIG_HOME:-$HOME/.config}/fastfetch"
            "${XDG_CONFIG_HOME:-$HOME/.config}/cava"
        )
    fi
    if group_selected apps "${selected_groups[@]}"; then
        paths+=(
            "${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
            "${XDG_CONFIG_HOME:-$HOME/.config}/user-dirs.dirs"
            "${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
        )
    fi
    if group_selected editors "${selected_groups[@]}"; then
        paths+=(
            "${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/settings.json"
            "${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/keybindings.json"
            "${XDG_CONFIG_HOME:-$HOME/.config}/Cursor/User/settings.json"
            "${XDG_CONFIG_HOME:-$HOME/.config}/Cursor/User/keybindings.json"
        )
    fi
    if group_selected local-bin "${selected_groups[@]}"; then
        paths+=(
            "$HOME/.local/bin/toggle-wlsunset"
            "$HOME/.local/bin/power-menu"
            "$HOME/.local/bin/kitty-mode"
            "$HOME/.local/bin/waywallen-theme-sync"
        )
    fi

    local path_item
    for path_item in "${paths[@]}"; do
        if [[ -L "$path_item" ]]; then
            ui_error "restored path is a symlink: $path_item"
            status=1
        elif [[ ! -e "$path_item" ]]; then
            ui_error "restored path missing: $path_item"
            status=1
        fi
    done
    ui_ok "symlink safety"

    if group_selected editors "${selected_groups[@]}"; then
        for path_item in \
            "${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/snippets" \
            "${XDG_CONFIG_HOME:-$HOME/.config}/Cursor/User/snippets"; do
            local display_path="$path_item"
            if [[ "$display_path" == "$HOME"* ]]; then
                display_path="~${display_path#"$HOME"}"
            fi
            if [[ -L "$path_item" ]]; then
                ui_error "restored path is a symlink: $path_item"
                status=1
            elif [[ -e "$path_item" ]]; then
                debug_log "verify: $path_item is a real file or directory"
            else
                ui_warn "Optional path" "$display_path missing"
            fi
        done
    fi

    return "$status"
}
