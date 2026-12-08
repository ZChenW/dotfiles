#!/usr/bin/env bash
# Config sync helpers for dotfiles install.

set -euo pipefail

DOTFILES_UI_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/ui.sh
source "$DOTFILES_UI_SCRIPT_DIR/ui.sh"
# shellcheck source=scripts/portability.sh
source "$DOTFILES_UI_SCRIPT_DIR/portability.sh"

SYNC_MANIFEST_FILE=".restore-manifest"

ALL_CONFIG_GROUPS=(shell desktop terminal apps editors local-bin media)
SYNC_MAPPINGS=()

SYNC_BACKUP_COUNT=0
SYNC_DIR_COUNT=0
SYNC_FILE_COUNT=0
SYNC_TEMPLATE_COUNT=0
SYNC_SKIPPED_COUNT=0

sync_display_path() {
    local path="$1"
    if [[ "$path" == "$HOME"* ]]; then
        printf '~%s\n' "${path#"$HOME"}"
    else
        printf '%s\n' "$path"
    fi
}

sync_count_label() {
    local count="$1"
    local singular="$2"
    local plural="$3"
    if [[ "$count" == 1 ]]; then
        printf '1 %s\n' "$singular"
    else
        printf '%s %s\n' "$count" "$plural"
    fi
}

sync_mapping_entry() {
    local group src dest mode required
    IFS='|' read -r group src dest mode required <<<"$4"
    # Direct/test mappings outside configs keep the same behavior.
    if [[ "$src" != */configs/* ]]; then
        sync_mapping_apply "$@"
        return
    fi
    local root="${src%/configs/*}"
    local relative="${src#"$root/configs/"}"
    local stage host result=0
    host="$(dotfiles_hostname)" || return 1
    if [[ ! -e "$src" && ! -e "$root/configs/hosts/$host/$relative" ]]; then
        sync_mapping_apply "$@"
        return
    fi
    stage="$(mktemp -d)" || return 1
    if python3 -B "$DOTFILES_PORTABILITY_PY" prepare "$src" \
        "$root/configs/hosts/$host/$relative" "$stage/content" "$relative"; then
        # Three-way Update: leave local changes and files the dotfiles never
        # installed exactly as they are.
        if [[ "${SYNC_THREE_WAY:-false}" == true ]]; then
            SYNC_EXTRA_EXCLUDES="$(sync_drift_protected "$stage/content" "$dest" "$mode" "$relative")" ||
                result=$?
        fi
        if ((result == 0)); then
            sync_mapping_apply "$1" "$2" "$3" \
                "$group|$stage/content|$dest|$mode|$required" || result=$?
        fi
        SYNC_EXTRA_EXCLUDES=""
        if ((result == 0)) && [[ "$2" != true && -n "${SYNC_RECORDS:-}" && -e "$stage/content" ]]; then
            sync_drift_set_excludes "$dest"
            sync_drift record --records "$SYNC_RECORDS" --rendered "$stage/content" \
                --dest "$dest" --mode "$(sync_drift_mode "$mode")" --relative "$relative" \
                "${SYNC_DRIFT_EXCLUDE_ARGS[@]}" || result=$?
        fi
    else
        result=$?
    fi
    rm -rf -- "$stage"
    return "$result"
}

# --- Three-way state (scripts/drift.py) -------------------------------------
# SYNC_THREE_WAY=true: Update rules (keep local changes, stop on conflicts).
# SYNC_RECORDS=<file>: a real sync appends what it installed, and the caller
# writes ${XDG_STATE_HOME:-~/.local/state}/dotfiles/applied.json at the end.
DOTFILES_DRIFT_PY="$DOTFILES_UI_SCRIPT_DIR/drift.py"
SYNC_EXTRA_EXCLUDES=""
SYNC_DRIFT_EXCLUDE_ARGS=()
SYNC_DRIFT_CONFLICTS=()
SYNC_DRIFT_LOCAL=()
SYNC_DRIFT_DIFFERS=()
SYNC_DRIFT_REPO=()
SYNC_DRIFT_UNTRACKED=0

sync_drift() {
    python3 -B "$DOTFILES_DRIFT_PY" "$@"
}

sync_drift_mode() {
    [[ "$1" == dir ]] && printf 'dir\n' || printf 'file\n'
}

# Sets SYNC_DRIFT_EXCLUDE_ARGS for a destination: generated files are never
# compared, captured or overwritten.
sync_drift_set_excludes() {
    local dest="$1" pattern
    SYNC_DRIFT_EXCLUDE_ARGS=()
    while IFS= read -r pattern; do
        [[ -n "$pattern" ]] && SYNC_DRIFT_EXCLUDE_ARGS+=(--exclude "$pattern")
    done < <(sync_runtime_excludes "$dest")
}

# Prints the paths (relative to the mapping; "." for a single file) that a
# three-way Update must not touch: local changes and untracked files, plus
# conflicts and unrecorded differences unless SYNC_FORCE=true.
sync_drift_protected() {
    local rendered="$1" dest="$2" mode="$3" relative="$4"
    local status rel _key _host
    sync_drift_set_excludes "$dest"
    while IFS=$'\t' read -r status rel _key _host; do
        case "$status" in
            local | untracked) ;;
            conflict | differs) [[ "${SYNC_FORCE:-false}" == true ]] && continue ;;
            *) continue ;;
        esac
        printf '%s\n' "${rel:-.}"
    done < <(sync_drift plan --rendered "$rendered" --dest "$dest" \
        --mode "$(sync_drift_mode "$mode")" --relative "$relative" "${SYNC_DRIFT_EXCLUDE_ARGS[@]}")
}

# rsync treats * ? [ ] and \ in --exclude as patterns.
sync_rsync_literal() {
    # shellcheck disable=SC2001 # one class of characters, escaped in one pass
    sed 's/[][*?\\]/\\&/g' <<<"$1"
}

# Renders one configs/ mapping into <stage>/content. Prints its repo-relative
# path (config/waybar, home/.zshrc, ...); fails for other mappings.
sync_render_mapping() {
    local src="$1" stage="$2" root relative host
    [[ "$src" == */configs/* ]] || return 1
    root="${src%/configs/*}"
    relative="${src#"$root/configs/"}"
    host="$(dotfiles_hostname)" || return 1
    [[ -e "$src" || -e "$root/configs/hosts/$host/$relative" ]] || return 1
    python3 -B "$DOTFILES_PORTABILITY_PY" prepare "$src" \
        "$root/configs/hosts/$host/$relative" "$stage/content" "$relative" >/dev/null || return 1
    printf '%s\n' "$relative"
}

# Classifies every managed file of the selected groups (Update view) into
# SYNC_DRIFT_* without changing anything. Returns 0 when Update can go on,
# 3 when files changed on both sides, 4 when there is no record yet and some
# live files differ from the repo.
sync_drift_classify() {
    local repo_root="$1"
    shift
    local -a selected_groups=("$@")
    local mapping group src dest mode _required stage relative status rel key _host

    SYNC_DRIFT_CONFLICTS=() SYNC_DRIFT_LOCAL=() SYNC_DRIFT_DIFFERS=() SYNC_DRIFT_REPO=()
    SYNC_DRIFT_UNTRACKED=0
    build_sync_mappings "$repo_root"
    for mapping in "${SYNC_MAPPINGS[@]}"; do
        IFS='|' read -r group src dest mode _required <<<"$mapping"
        group_selected "$group" "${selected_groups[@]}" || continue
        stage="$(mktemp -d)" || return 1
        if relative="$(sync_render_mapping "$src" "$stage")"; then
            sync_drift_set_excludes "$dest"
            while IFS=$'\t' read -r status rel key _host; do
                [[ "$key" == /* ]] || key=\~/"$key"
                case "$status" in
                    conflict) SYNC_DRIFT_CONFLICTS+=("$key") ;;
                    local) SYNC_DRIFT_LOCAL+=("$key") ;;
                    differs) SYNC_DRIFT_DIFFERS+=("$key") ;;
                    apply) SYNC_DRIFT_REPO+=("$key") ;;
                    untracked) ((++SYNC_DRIFT_UNTRACKED)) ;;
                esac
            done < <(sync_drift plan --rendered "$stage/content" --dest "$dest" \
                --mode "$(sync_drift_mode "$mode")" --relative "$relative" "${SYNC_DRIFT_EXCLUDE_ARGS[@]}")
        fi
        rm -rf -- "$stage"
    done
    if ((${#SYNC_DRIFT_CONFLICTS[@]})); then
        return 3
    fi
    if ((${#SYNC_DRIFT_DIFFERS[@]})); then
        return 4
    fi
    return 0
}

# --status (read only): every managed file of every group against the
# install record and the repo. With --summary, one line for Doctor.
sync_drift_status() {
    local repo_root="$1"
    local summary="${2:-}"
    local mapping group src dest mode _required stage relative status rel key host label
    local entry _g dir file _s applied head generated=0
    local -A counts=()
    local -a rows=()

    build_sync_mappings "$repo_root"
    for mapping in "${SYNC_MAPPINGS[@]}"; do
        IFS='|' read -r group src dest mode _required <<<"$mapping"
        stage="$(mktemp -d)" || return 1
        if relative="$(sync_render_mapping "$src" "$stage")"; then
            sync_drift_set_excludes "$dest"
            while IFS=$'\t' read -r status rel key host; do
                case "$status" in
                    in-sync) label="in sync" ;;
                    apply) label="repo change" ;;
                    local) label="local change" ;;
                    conflict) label="conflict" ;;
                    differs) label="differs (no record)" ;;
                    *) label="untracked" ;;
                esac
                counts[$label]=$((${counts[$label]:-0} + 1))
                [[ "$label" == "in sync" || "$label" == untracked ]] && continue
                [[ "$key" == /* ]] || key=\~/"$key"
                [[ "$host" == 1 ]] && key+=" (host fragment)"
                rows+=("$label|$key")
            done < <(sync_drift plan --rendered "$stage/content" --dest "$dest" \
                --mode "$(sync_drift_mode "$mode")" --relative "$relative" "${SYNC_DRIFT_EXCLUDE_ARGS[@]}")
        fi
        rm -rf -- "$stage"
    done
    for entry in "${DOTFILES_GENERATED_FILES[@]}"; do
        IFS='|' read -r _g dir file _s <<<"$entry"
        [[ -e "${XDG_CONFIG_HOME:-$HOME/.config}/$dir/$file" ]] && ((++generated))
    done
    local recorded=true
    applied="$(sync_drift commit)" || recorded=false
    head="$(git -C "$repo_root" rev-parse HEAD 2>/dev/null || true)"

    if [[ "$summary" == --summary ]]; then
        local line="${counts[in sync]:-0} in sync"
        for label in "local change" "repo change" conflict "differs (no record)"; do
            ((${counts[$label]:-0})) && line+=", ${counts[$label]} $label"
        done
        if [[ "$recorded" != true ]]; then
            line+="; no install record yet"
        elif [[ "$applied" != "$head" ]]; then
            line+="; applied ${applied:0:7}, repo at ${head:0:7}"
        fi
        if ((${counts[conflict]:-0} || ${counts[differs (no record)]:-0})); then
            ui_warn "Managed files" "$line (./install.sh --status)"
        else
            ui_ok "Managed files" "$line"
        fi
        return 0
    fi

    ui_section "Managed files"
    local row
    for row in "${rows[@]}"; do
        printf '  %-20s %s\n' "${row%%|*}" "${row#*|}"
    done
    ((${#rows[@]})) || ui_ok "Every managed file matches the repo and the install record"
    for label in "in sync" "local change" "repo change" conflict "differs (no record)" untracked; do
        ((${counts[$label]:-0})) && printf '  %-20s %s\n' "$label:" "${counts[$label]}"
    done
    printf '  %-20s %s\n' "generated:" "$generated (follow the wallpaper; never compared)"
    if [[ "$recorded" != true ]]; then
        ui_note "No install record yet: the next Update lists differences and asks first."
    else
        ui_note "Applied commit ${applied:0:7}; repo HEAD ${head:0:7}"
        [[ -n "$head" ]] || ui_note "(the repo is not a git checkout, so no commit was recorded)"
    fi
    ui_note "local change: ./install.sh --snapshot; repo change: ./install.sh --update"
}

sync_drift_report() {
    local path
    if ((${#SYNC_DRIFT_LOCAL[@]})); then
        ui_warn "Local changes kept" "$(sync_count_label "${#SYNC_DRIFT_LOCAL[@]}" file files), not snapshotted yet"
        for path in "${SYNC_DRIFT_LOCAL[@]}"; do ui_note "  local change: $path"; done
    fi
    if ((${#SYNC_DRIFT_CONFLICTS[@]})); then
        ui_fail "Conflicts" "$(sync_count_label "${#SYNC_DRIFT_CONFLICTS[@]}" file files) changed both here and in the repo"
        for path in "${SYNC_DRIFT_CONFLICTS[@]}"; do ui_note "  conflict: $path"; done
        ui_note "Compare with: ./install.sh --status, then git diff <applied commit> -- configs/"
    fi
    if ((${#SYNC_DRIFT_DIFFERS[@]})); then
        ui_warn "No install record" "$(sync_count_label "${#SYNC_DRIFT_DIFFERS[@]}" file files) differ from the repo"
        for path in "${SYNC_DRIFT_DIFFERS[@]}"; do ui_note "  differs: $path"; done
    fi
}

sync_mapping_apply() {
    local backup_root="$1"
    local dry_run="$2"
    local manifest="$3"
    local mapping="$4"

    local group src dest mode required existed_before
    IFS='|' read -r group src dest mode required <<<"$mapping"
    required="${required:-required}"

    if [[ ! -e "$src" ]]; then
        if [[ "$required" == optional ]]; then
            ui_warn "SKIP optional source: $src"
            return 0
        fi
        ui_error "missing required repo config source: $src"
        return 1
    fi

    # A single file a three-way Update must keep (local change).
    if [[ "$mode" != dir ]] && grep -qxF . <<<"$SYNC_EXTRA_EXCLUDES"; then
        ((++SYNC_SKIPPED_COUNT))
        verbose_log "keep     $(sync_display_path "$dest") (local change)"
        return 0
    fi

    if sync_mapping_is_current "$src" "$dest" "$mode"; then
        ((++SYNC_SKIPPED_COUNT))
        verbose_log "current  $(sync_display_path "$dest")"
        debug_log "skip unchanged mapping: $src -> $dest"
        return 0
    fi

    if path_existed "$dest"; then
        existed_before=true
    else
        existed_before=false
    fi

    if path_existed "$dest"; then
        ((++SYNC_BACKUP_COUNT))
        verbose_log "backup   $(sync_display_path "$dest")"
    fi

    backup_path "$dest" "$backup_root" "$dry_run" || return 1
    remove_symlink_dest "$dest" "$dry_run" || return 1

    if [[ "$dry_run" == true ]]; then
        local action="created"
        [[ "$existed_before" == true ]] && action="backed_up"
        debug_log "[dry-run] manifest: $dest|$action"
        if [[ "$mode" == dir ]]; then
            ((++SYNC_DIR_COUNT))
            verbose_log "rsync    $(sync_display_path "$dest")/"
            local runtime_excludes
            runtime_excludes="$(sync_runtime_excludes "$dest" | sed 's/^/--exclude=/' | tr '\n' ' ')"
            debug_log "[dry-run] rsync -a ${runtime_excludes}$src/ -> $dest/"
        else
            ((++SYNC_FILE_COUNT))
            verbose_log "install  $(sync_display_path "$dest")"
            debug_log "[dry-run] install -Dm$mode $src -> $dest"
        fi
        return 0
    fi

    record_manifest_entry "$manifest" "$dest" "$existed_before"
    if [[ "$mode" == dir ]]; then
        ((++SYNC_DIR_COUNT))
        mkdir -p "$dest"
        local -a rsync_args=(-a --checksum --delete)
        local runtime_file
        while IFS= read -r runtime_file; do
            rsync_args+=(--exclude="$runtime_file")
        done < <(sync_runtime_excludes "$dest")
        sync_add_protected_excludes rsync_args
        rsync "${rsync_args[@]}" -- "$src/" "$dest/" || return 1
        verbose_log "rsync    $(sync_display_path "$dest")/"
        debug_log "rsync ${rsync_args[*]} $src/ -> $dest/"
    else
        ((++SYNC_FILE_COUNT))
        install -Dm"$mode" -- "$src" "$dest" || return 1
        verbose_log "install  $(sync_display_path "$dest")"
        debug_log "install -Dm$mode $src -> $dest"
    fi
}

# Generated files (DOTFILES_GENERATED_FILES) inside a restored directory:
# a restore never overwrites or deletes them; a snapshot never captures them.
sync_runtime_excludes() {
    local dest="$1"
    local config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
    local entry _group dir file _seed
    for entry in "${DOTFILES_GENERATED_FILES[@]}"; do
        IFS='|' read -r _group dir file _seed <<<"$entry"
        [[ "$dest" == "$config_home/$dir" ]] && printf '/%s\n' "$file"
    done
    return 0
}

# Adds an rsync --exclude for each path in SYNC_EXTRA_EXCLUDES to the named
# array: excluded files are neither overwritten nor deleted.
sync_add_protected_excludes() {
    local -n _rsync_args="$1"
    local protected
    while IFS= read -r protected; do
        [[ -n "$protected" && "$protected" != . ]] || continue
        _rsync_args+=(--exclude="/$(sync_rsync_literal "$protected")")
    done <<<"$SYNC_EXTRA_EXCLUDES"
}

sync_mapping_is_current() {
    local src="$1"
    local dest="$2"
    local mode="$3"

    [[ -e "$dest" && ! -L "$dest" ]] || return 1

    if [[ "$mode" == dir ]]; then
        [[ -d "$dest" ]] || return 1
        local -a rsync_args=(-ani --checksum --delete --omit-dir-times)
        local runtime_file
        while IFS= read -r runtime_file; do
            rsync_args+=(--exclude="$runtime_file")
        done < <(sync_runtime_excludes "$dest")
        sync_add_protected_excludes rsync_args
        [[ -z "$(rsync "${rsync_args[@]}" -- "$src/" "$dest/")" ]]
        return
    fi

    [[ -f "$dest" ]] || return 1
    cmp -s -- "$src" "$dest" || return 1
    [[ "$(stat -c '%a' "$dest")" == "$mode" ]]
}

# Generated files need an initial copy so the bar, power menu, terminal and
# input method have colours before the first wallpaper change.
sync_generated_seeds_if_missing() {
    local repo_root="$1"
    local dry_run="$2"
    local manifest="$3"
    shift 3
    local -a selected_groups=("$@")
    local entry group dir file seed src dest

    for entry in "${DOTFILES_GENERATED_FILES[@]}"; do
        IFS='|' read -r group dir file seed <<<"$entry"
        [[ "$seed" == seed ]] || continue
        group_selected "$group" "${selected_groups[@]}" || continue
        src="$repo_root/configs/config/$dir/$file"
        dest="${XDG_CONFIG_HOME:-$HOME/.config}/$dir/$file"

        [[ -e "$dest" ]] && continue
        [[ -f "$src" ]] || continue

        ((++SYNC_FILE_COUNT))
        if [[ "$dry_run" == true ]]; then
            verbose_log "seed     $(sync_display_path "$dest")"
            debug_log "[dry-run] install -Dm644 $src -> $dest (initial colors only)"
            continue
        fi

        install -Dm644 -- "$src" "$dest"
        record_manifest_entry "$manifest" "$dest" false
        verbose_log "seed     $(sync_display_path "$dest")"
    done
}

# xdg-user-dirs-update runs at every login and resets an entry to $HOME when
# its directory is missing, so create each directory user-dirs.dirs names.
sync_create_user_dirs() {
    local repo_root="$1"
    local dry_run="$2"
    local file="$repo_root/configs/config/user-dirs.dirs"
    local line value dir

    [[ -f "$file" ]] || return 0
    while IFS= read -r line; do
        [[ "$line" =~ ^XDG_[A-Z]+_DIR=\"(.*)\"$ ]] || continue
        value="${BASH_REMATCH[1]}"
        # shellcheck disable=SC2016 # matching the literal text $HOME/
        [[ "$value" == '$HOME/'?* ]] || continue
        # shellcheck disable=SC2016
        dir="$HOME/${value#'$HOME/'}"
        dir="${dir%/}"
        [[ -d "$dir" ]] && continue
        if [[ "$dry_run" == true ]]; then
            debug_log "[dry-run] mkdir -p $dir"
        else
            mkdir -p -- "$dir"
            verbose_log "mkdir    $(sync_display_path "$dir")"
        fi
    done <"$file"
}

group_selected() {
    local target_group="$1"
    shift
    local group
    for group in "$@"; do
        [[ "$group" == "$target_group" ]] && return 0
    done
    return 1
}

sync_zshrc_local() {
    local repo_root="$1"
    local backup_root="$2"
    local dry_run="$3"
    local manifest="$4"

    local zshrc_local="$HOME/.zshrc.local"
    local zshrc_local_template="$repo_root/templates/zshrc.local.example"
    if path_existed "$zshrc_local"; then
        if [[ -L "$zshrc_local" ]]; then
            backup_path "$zshrc_local" "$backup_root" "$dry_run"
            ((++SYNC_BACKUP_COUNT))
            ((++SYNC_TEMPLATE_COUNT))
            verbose_log "backup   $(sync_display_path "$zshrc_local")"
            remove_symlink_dest "$zshrc_local" "$dry_run"
            if [[ "$dry_run" == true ]]; then
                debug_log "[dry-run] manifest: $zshrc_local|backed_up"
                verbose_log "create   $(sync_display_path "$zshrc_local")"
                debug_log "[dry-run] install -Dm644 $zshrc_local_template -> $zshrc_local (replace symlink)"
            else
                record_manifest_entry "$manifest" "$zshrc_local" true
                install -Dm644 -- "$zshrc_local_template" "$zshrc_local"
                verbose_log "create   $(sync_display_path "$zshrc_local")"
                debug_log "install -Dm644 $zshrc_local_template -> $zshrc_local (replace symlink)"
            fi
        else
            ((++SYNC_SKIPPED_COUNT))
            verbose_log "current  $(sync_display_path "$zshrc_local")"
            debug_log "keep existing private config: $zshrc_local"
            ui_warn "Keeping existing" "$(sync_display_path "$zshrc_local")"
        fi
    elif [[ "$dry_run" == true ]]; then
        ((++SYNC_TEMPLATE_COUNT))
        debug_log "[dry-run] manifest: $zshrc_local|created"
        verbose_log "create   $(sync_display_path "$zshrc_local")"
        debug_log "[dry-run] install -Dm644 $zshrc_local_template -> $zshrc_local (new file)"
    else
        ((++SYNC_TEMPLATE_COUNT))
        install -Dm644 -- "$zshrc_local_template" "$zshrc_local"
        record_manifest_entry "$manifest" "$zshrc_local" false
        verbose_log "create   $(sync_display_path "$zshrc_local")"
        debug_log "install -Dm644 $zshrc_local_template -> $zshrc_local (new file)"
    fi
}

remove_retired_desktop_shell_paths() {
    local backup_root="$1"
    local dry_run="$2"
    local manifest="$3"
    local path
    local -a retired_paths=(
        "$HOME/.local/bin/inir"
        "$HOME/.local/bin/toggle-niri-shell"
        "$HOME/.local/bin/desktop-shell"
        "$HOME/.local/share/zsh/site-functions/_desktop-shell"
        "$HOME/.local/bin/wcr-post-apply-waybar.sh"
    )

    for path in "${retired_paths[@]}"; do
        [[ -e "$path" || -L "$path" ]] || continue
        if [[ -d "$path" && ! -L "$path" ]]; then
            ui_warn "Retired launcher kept" "$(sync_display_path "$path") is a directory"
            continue
        fi

        ((++SYNC_BACKUP_COUNT))
        backup_path "$path" "$backup_root" "$dry_run"
        verbose_log "retire   $(sync_display_path "$path")"
        if [[ "$dry_run" == true ]]; then
            debug_log "[dry-run] retire managed launcher: $path"
            continue
        fi

        record_manifest_entry "$manifest" "$path" true
        rm -f -- "$path"
    done
}

# Populate SYNC_MAPPINGS for the given repo root.
# Format: group|src|dest|mode|required
build_sync_mappings() {
    local repo_root="$1"
    local config_root="$repo_root/configs/config"
    SYNC_MAPPINGS=(
        "shell|$repo_root/configs/home/.zshrc|$HOME/.zshrc|644|required"
        "shell|$repo_root/configs/home/.zprofile|$HOME/.zprofile|644|required"
        "desktop|$config_root/niri|${XDG_CONFIG_HOME:-$HOME/.config}/niri|dir|required"
        "desktop|$config_root/waybar|${XDG_CONFIG_HOME:-$HOME/.config}/waybar|dir|required"
        "desktop|$config_root/wlogout|${XDG_CONFIG_HOME:-$HOME/.config}/wlogout|dir|required"
        "desktop|$config_root/waywallen-theme|${XDG_CONFIG_HOME:-$HOME/.config}/waywallen-theme|dir|required"
        "desktop|$config_root/systemd/user/waywallen-theme-sync.service|${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/waywallen-theme-sync.service|644|required"
        "desktop|$config_root/idle-control/config.toml|${XDG_CONFIG_HOME:-$HOME/.config}/idle-control/config.toml|644|optional"
        "desktop|$config_root/fcitx5|${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5|dir|required"
        "desktop|$config_root/mako|${XDG_CONFIG_HOME:-$HOME/.config}/mako|dir|required"
        "desktop|$config_root/environment.d|${XDG_CONFIG_HOME:-$HOME/.config}/environment.d|dir|required"
        "desktop|$config_root/qt5ct|${XDG_CONFIG_HOME:-$HOME/.config}/qt5ct|dir|required"
        "desktop|$config_root/qt6ct|${XDG_CONFIG_HOME:-$HOME/.config}/qt6ct|dir|required"
        "desktop|$config_root/autostart/waywallen.desktop|${XDG_CONFIG_HOME:-$HOME/.config}/autostart/waywallen.desktop|644|required"
        "desktop|$config_root/gtk-3.0/gtk.css|${XDG_CONFIG_HOME:-$HOME/.config}/gtk-3.0/gtk.css|644|required"
        "desktop|$config_root/gtk-4.0/gtk.css|${XDG_CONFIG_HOME:-$HOME/.config}/gtk-4.0/gtk.css|644|required"
        "desktop|$config_root/fontconfig/conf.d/50-cjk-sc.conf|${XDG_CONFIG_HOME:-$HOME/.config}/fontconfig/conf.d/50-cjk-sc.conf|644|required"
        "terminal|$config_root/kitty|${XDG_CONFIG_HOME:-$HOME/.config}/kitty|dir|required"
        "terminal|$config_root/fastfetch|${XDG_CONFIG_HOME:-$HOME/.config}/fastfetch|dir|required"
        "terminal|$config_root/cava|${XDG_CONFIG_HOME:-$HOME/.config}/cava|dir|required"
        "apps|$config_root/mimeapps.list|${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list|644|required"
        "apps|$config_root/user-dirs.dirs|${XDG_CONFIG_HOME:-$HOME/.config}/user-dirs.dirs|644|required"
        "apps|$config_root/git/ignore|${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore|644|required"
        "apps|$config_root/chromium-flags.conf|${XDG_CONFIG_HOME:-$HOME/.config}/chromium-flags.conf|644|required"
        "apps|$config_root/xdg-terminals.list|${XDG_CONFIG_HOME:-$HOME/.config}/xdg-terminals.list|644|required"
        "editors|$config_root/Code/User/settings.json|${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/settings.json|644|required"
        "editors|$config_root/Code/User/keybindings.json|${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/keybindings.json|644|required"
        "editors|$config_root/Code/User/snippets|${XDG_CONFIG_HOME:-$HOME/.config}/Code/User/snippets|dir|optional"
        "editors|$config_root/Cursor/User/settings.json|${XDG_CONFIG_HOME:-$HOME/.config}/Cursor/User/settings.json|644|required"
        "editors|$config_root/Cursor/User/keybindings.json|${XDG_CONFIG_HOME:-$HOME/.config}/Cursor/User/keybindings.json|644|required"
        "editors|$config_root/Cursor/User/snippets|${XDG_CONFIG_HOME:-$HOME/.config}/Cursor/User/snippets|dir|optional"
        "local-bin|$repo_root/configs/local-bin/toggle-wlsunset|$HOME/.local/bin/toggle-wlsunset|755|required"
        "local-bin|$repo_root/configs/local-bin/power-menu|$HOME/.local/bin/power-menu|755|required"
        "local-bin|$repo_root/configs/local-bin/kitty-mode|$HOME/.local/bin/kitty-mode|755|required"
        "local-bin|$repo_root/configs/local-bin/waywallen-theme-sync|$HOME/.local/bin/waywallen-theme-sync|755|required"
        "media|$repo_root/configs/Pictures/wallpapers|$HOME/Pictures/wallpapers|dir|required"
    )
}

# Print managed destination paths (one per line), optionally filtered by groups.
# Does not include ~/.zshrc.local (private overlay — never uninstall-managed).
list_managed_dest_paths() {
    local repo_root="$1"
    shift || true
    local -a selected_groups=("$@")
    local mapping group dest

    if ((${#selected_groups[@]} == 0)); then
        selected_groups=("${ALL_CONFIG_GROUPS[@]}")
    fi

    build_sync_mappings "$repo_root"
    for mapping in "${SYNC_MAPPINGS[@]}"; do
        IFS='|' read -r group _ dest _ _ <<<"$mapping"
        if group_selected "$group" "${selected_groups[@]}"; then
            printf '%s\n' "$dest"
        fi
    done
}

sync_configs() {
    local repo_root="$1"
    local backup_root="$2"
    local dry_run="${3:-false}"
    shift 3 || true
    local -a selected_groups=("$@")

    if ((${#selected_groups[@]} == 0)); then
        selected_groups=("${ALL_CONFIG_GROUPS[@]}")
    fi

    SYNC_BACKUP_COUNT=0
    SYNC_DIR_COUNT=0
    SYNC_FILE_COUNT=0
    SYNC_TEMPLATE_COUNT=0
    SYNC_SKIPPED_COUNT=0

    # shellcheck source=scripts/backup.sh
    source "$repo_root/scripts/backup.sh"

    build_sync_mappings "$repo_root"
    local -a mappings=("${SYNC_MAPPINGS[@]}")

    local manifest="$backup_root/$SYNC_MANIFEST_FILE"
    if [[ "$dry_run" != true ]]; then
        : >"$manifest"
    fi

    local mapping group
    for mapping in "${mappings[@]}"; do
        IFS='|' read -r group _ _ _ _ <<<"$mapping"
        if group_selected "$group" "${selected_groups[@]}"; then
            sync_mapping_entry "$backup_root" "$dry_run" "$manifest" "$mapping"
        fi
    done

    sync_generated_seeds_if_missing "$repo_root" "$dry_run" "$manifest" "${selected_groups[@]}"

    if group_selected shell "${selected_groups[@]}"; then
        sync_zshrc_local "$repo_root" "$backup_root" "$dry_run" "$manifest"
    fi

    if group_selected apps "${selected_groups[@]}"; then
        sync_create_user_dirs "$repo_root" "$dry_run"
    fi

    if group_selected local-bin "${selected_groups[@]}"; then
        remove_retired_desktop_shell_paths \
            "$backup_root" "$dry_run" "$manifest"
        local -a executable_paths=(
            "$HOME/.local/bin/toggle-wlsunset"
            "$HOME/.local/bin/power-menu"
            "$HOME/.local/bin/kitty-mode"
            "$HOME/.local/bin/waywallen-theme-sync"
        )
        if [[ "$dry_run" == true ]]; then
            debug_log "[dry-run] chmod +x ${executable_paths[*]}"
        else
            chmod +x "${executable_paths[@]}"
            verbose_log "chmod    profile-managed local-bin scripts"
        fi
    fi

    write_rollback_script "$backup_root" "$dry_run"

    ui_ok "Existing paths to back up" "$(sync_count_label "$SYNC_BACKUP_COUNT" path paths)"
    ui_ok "Directories to sync" "$(sync_count_label "$SYNC_DIR_COUNT" dir dirs)"
    ui_ok "Files to install" "$(sync_count_label "$SYNC_FILE_COUNT" file files)"
    ui_ok "Templates to create" "$(sync_count_label "$SYNC_TEMPLATE_COUNT" file files)"
    ui_ok "Unchanged paths skipped" "$(sync_count_label "$SYNC_SKIPPED_COUNT" path paths)"
    ui_ok "Rollback script planned"
}

# GTK/libadwaita appearance the desktop is designed for. Values are GVariant
# text (strings quoted). The portal reads color-scheme, so browsers and
# Electron apps follow it too.
DESKTOP_GSETTINGS=(
    "color-scheme|'prefer-dark'"
    "gtk-theme|'adw-gtk3'"
    "icon-theme|'WhiteSur-dark'"
    "cursor-theme|'Adwaita'"
    "cursor-size|27"
    "font-name|'Roboto Flex 12'"
)

# gsettings needs a session bus. The first-boot install runs on tty1 without
# one, so start a private bus there; dconf writes the same user database.
apply_desktop_settings() {
    local dry_run="${1:-false}"
    local entry
    local -a pairs=() runner=()

    for entry in "${DESKTOP_GSETTINGS[@]}"; do
        pairs+=("${entry%%|*}" "${entry#*|}")
    done
    if ! command -v gsettings >/dev/null 2>&1; then
        ui_warn "Desktop appearance" "gsettings not installed; skipped"
        return 0
    fi
    if [[ "$dry_run" == true ]]; then
        for entry in "${DESKTOP_GSETTINGS[@]}"; do
            debug_log "[dry-run] gsettings set org.gnome.desktop.interface ${entry%%|*} ${entry#*|}"
        done
        ui_ok "Desktop appearance" "would be set (dark, adw-gtk3, WhiteSur-dark)"
        return 0
    fi
    if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
        if ! command -v dbus-run-session >/dev/null 2>&1; then
            ui_warn "Desktop appearance" "no session bus; log in and run ./install.sh --update"
            return 0
        fi
        runner=(dbus-run-session --)
    fi
    # shellcheck disable=SC2016 # expanded by the inner shell
    if "${runner[@]}" bash -c '
        status=0
        while (($#)); do
            gsettings set org.gnome.desktop.interface "$1" "$2" || status=1
            shift 2
        done
        exit "$status"' bash "${pairs[@]}" >/dev/null 2>&1; then
        ui_ok "Desktop appearance" "dark, adw-gtk3, WhiteSur-dark, Roboto Flex"
    else
        ui_warn "Desktop appearance" "some gsettings keys could not be set"
    fi
}

# Desktop colours follow the wallpaper through a user service that ships with
# the desktop group. Idle and lock are owned by IdleFlow, installed separately.
enable_desktop_services() {
    local dry_run="${1:-false}"
    local unit="waywallen-theme-sync.service"

    if [[ ! -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit" ]]; then
        ui_warn "Theme sync service" "unit file is not installed"
        return 0
    fi
    if [[ "$dry_run" == true ]]; then
        debug_log "[dry-run] systemctl --user enable --now $unit"
        ui_ok "Theme sync service" "would be enabled"
        return 0
    fi
    if ! command -v systemctl >/dev/null 2>&1 \
        || ! systemctl --user daemon-reload >/dev/null 2>&1 \
        || ! systemctl --user enable --now "$unit" >/dev/null 2>&1; then
        ui_warn "Theme sync service" "could not be enabled; run: systemctl --user enable --now $unit"
        return 0
    fi
    ui_ok "Theme sync service" "enabled"
}
