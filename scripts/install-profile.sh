#!/usr/bin/env bash
# Installation profile state and policy.

set -euo pipefail

install_profile_state_file() {
    printf '%s/dotfiles/install-profile\n' \
        "${XDG_STATE_HOME:-$HOME/.local/state}"
}

normalize_install_profile() {
    case "${1,,}" in
        standard | lightweight | personal)
            printf '%s\n' "${1,,}"
            ;;
        *)
            return 1
            ;;
    esac
}

# Lightweight and Personal are allowlist profiles: each owns one manifest that
# is both its install list and its Snapshot output. Standard owns the split
# manifests instead, so it has no single manifest and this fails for it.
install_profile_manifest() {
    case "$1" in
        lightweight) printf 'arch-lightweight.txt\n' ;;
        personal) printf 'arch-personal.txt\n' ;;
        *) return 1 ;;
    esac
}

install_profile_manifest_header() {
    case "$1" in
        lightweight)
            printf '# Lightweight daily development machine packages (official and AUR).\n'
            ;;
        personal)
            printf '# Personal machine packages (official and AUR).\n'
            ;;
        *) return 1 ;;
    esac
}

install_profile_exclusions() {
    case "$1" in
        lightweight)
            printf 'games, Office, duplicate browsers, communication clients, KDE apps, heavyweight media and specialist toolchains.\n'
            ;;
        personal)
            printf 'extra terminals and compositors, KDE apps and keyring, games, Office, meeting and remote-desktop clients, and specialist toolchains.\n'
            ;;
        *) return 1 ;;
    esac
}

load_saved_install_profile() {
    local state_file profile
    state_file="$(install_profile_state_file)"
    [[ -f "$state_file" ]] || return 1
    IFS= read -r profile <"$state_file"
    normalize_install_profile "$profile"
}

resolve_install_profile() {
    local explicit="${1:-}"

    if [[ -n "$explicit" ]]; then
        normalize_install_profile "$explicit"
        return
    fi

    load_saved_install_profile 2>/dev/null || printf 'standard\n'
}

save_install_profile() {
    local profile
    profile="$(normalize_install_profile "$1")" || return 1
    local state_file
    state_file="$(install_profile_state_file)"
    mkdir -p "$(dirname "$state_file")"
    printf '%s\n' "$profile" >"$state_file"
}

install_profile_label() {
    case "$1" in
        lightweight) printf 'Lightweight\n' ;;
        personal) printf 'Personal\n' ;;
        *) printf 'Standard\n' ;;
    esac
}
