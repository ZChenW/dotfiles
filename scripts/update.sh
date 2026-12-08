#!/usr/bin/env bash
# Pull dotfiles updates and apply them to this machine.

set -euo pipefail

DOTFILES_UI_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/ui.sh
source "$DOTFILES_UI_SCRIPT_DIR/ui.sh"
# shellcheck source=scripts/repo-sync.sh
source "$DOTFILES_UI_SCRIPT_DIR/repo-sync.sh"

update_repo_has_changes() {
    local repo_root="$1"
    [[ -n "$(git -C "$repo_root" status --porcelain)" ]]
}

update_require_clean_repo() {
    local repo_root="$1"
    if update_repo_has_changes "$repo_root"; then
        ui_error "local repo has uncommitted changes. Update will not stash, reset, merge, or publish them."
        return 1
    fi
}

update_pull() {
    local repo_root="$1"
    local dry_run="$2"

    repo_pull_ff_only "$repo_root" "$dry_run"
}

# What a three-way Update would do with each managed file, without changing
# anything (local changes kept, conflicts, files without a record).
update_preview_drift() {
    local repo_root="$1"
    [[ -f "$repo_root/scripts/sync-configs.sh" && -f "$repo_root/scripts/drift.py" ]] || return 0
    (
        # shellcheck source=scripts/sync-configs.sh
        source "$repo_root/scripts/sync-configs.sh"
        sync_drift_classify "$repo_root" "${ALL_CONFIG_GROUPS[@]}" || true
        sync_drift_report
        ui_ok "Repo changes to apply" "$(sync_count_label "${#SYNC_DRIFT_REPO[@]}" file files)"
    ) || ui_warn "Update preview" "could not compare the managed files"
}

update_apply() {
    local repo_root="$1"
    local dry_run="$2"
    local install_profile="$3"
    local -a args=(--yes --install-profile "$install_profile")
    local confirm=0

    [[ "${FORCE:-false}" == true ]] && args+=(--force)
    # An Update run in a terminal may ask before replacing unrecorded files.
    if [[ "${ASSUME_YES:-false}" != true && -t 0 && -t 1 ]]; then
        confirm=1
    fi

    if [[ "$dry_run" == true ]]; then
        args+=(--dry-run)
        printf '[dry-run] %s/install.sh' "$repo_root"
        printf ' %q' "${args[@]}"
        printf '\n'
        update_preview_drift "$repo_root"
        return 0
    fi

    DOTFILES_THREE_WAY=1 DOTFILES_UPDATE_CONFIRM="$confirm" "$repo_root/install.sh" "${args[@]}"
}

run_update() {
    local repo_root="$1"
    local dry_run="$2"
    local install_profile="$3"

    ui_step "Updating dotfiles repo ($(tr '[:lower:]' '[:upper:]' <<<"${install_profile:0:1}")${install_profile:1})"
    update_require_clean_repo "$repo_root" || return 1

    if [[ "$dry_run" == true ]]; then
        update_pull "$repo_root" true
        update_apply "$repo_root" true "$install_profile"
        ui_success "Update dry run complete. No changes were made."
        return 0
    fi

    update_pull "$repo_root" false || return 1

    ui_step "Applying updated dotfiles"
    update_apply "$repo_root" false "$install_profile"

    ui_success "Update complete."
}
