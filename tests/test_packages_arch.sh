#!/usr/bin/env bash

set -euo pipefail
# Each fixture supplies its own HOME; its XDG defaults must follow that HOME.
unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"

# shellcheck source=scripts/packages-arch.sh
source "$REPO_ROOT/scripts/packages-arch.sh"

tmp_dir="$(mktemp -d)"
cleanup() {
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

packages_dir="$tmp_dir/repo/packages"
fakebin="$tmp_dir/bin"
mkdir -p "$packages_dir" "$fakebin"

cat >"$packages_dir/arch-essential.txt" <<'EOF'
git
EOF
cat >"$packages_dir/arch-desktop.txt" <<'EOF'
EOF
cat >"$packages_dir/arch-apps.txt" <<'EOF'
EOF
cat >"$packages_dir/arch-aur.txt" <<'EOF'
aur-only
EOF
cat >"$packages_dir/arch-machine-local.txt" <<'EOF'
EOF
cat >"$packages_dir/arch-exclude.txt" <<'EOF'
EOF

cat >"$fakebin/pacman" <<'EOF'
#!/usr/bin/bash
case "${1:-}" in
    -Si)
        if [[ "${2:-}" == git ]]; then
            exit 0
        fi
        exit 1
        ;;
    -Qi|-Qq|-Q)
        exit 0
        ;;
    *)
        exit 1
        ;;
esac
EOF
chmod +x "$fakebin/pacman"
ln -s /usr/bin/awk "$fakebin/awk"
ln -s /usr/bin/sort "$fakebin/sort"
ln -s /usr/bin/wc "$fakebin/wc"
ln -s /usr/bin/tr "$fakebin/tr"

output="$(
    PATH="$fakebin" install_package_files true true false true "$tmp_dir/repo"
)"

if [[ "$output" == *"[dry-run] bootstrap AUR helper: paru"* || "$output" == *"[dry-run] paru -S --needed aur-only"* ]]; then
    echo "Expected default package dry-run output to hide raw commands" >&2
    printf '%s\n' "$output" >&2
    exit 1
fi

if [[ "$output" != *"Pacman packages"* || "$output" != *"AUR packages"* || "$output" != *"AUR helper bootstrap"* ]]; then
    echo "Expected default package dry-run summary" >&2
    printf '%s\n' "$output" >&2
    exit 1
fi

debug_output="$(
    PATH="$fakebin" UI_DEBUG=1 UI_VERBOSE=1 install_package_files true true false true "$tmp_dir/repo"
)"

if [[ "$debug_output" != *"[dry-run] bootstrap AUR helper: paru"* ]]; then
    echo "Expected debug output to include dry-run paru bootstrap plan" >&2
    printf '%s\n' "$debug_output" >&2
    exit 1
fi

if [[ "$debug_output" != *"[dry-run] paru -S --needed aur-only"* ]]; then
    echo "Expected debug output to include AUR package raw command" >&2
    printf '%s\n' "$debug_output" >&2
    exit 1
fi

echo "==> test 2: snapshot removes uninstalled AUR packages"
cat >"$packages_dir/arch-aur.txt" <<'EOF'
installed-aur
removed-aur
EOF
cat >"$fakebin/pacman" <<'EOF'
#!/usr/bin/bash
case "${1:-}" in
    -Qqen)
        printf '%s\n' git
        ;;
    -Qqem)
        printf '%s\n' installed-aur
        ;;
    -Slq)
        printf '%s\n' git
        ;;
    -Si)
        [[ "${2:-}" == git ]]
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$fakebin/pacman"

PATH="$fakebin:/usr/bin" export_package_snapshot "$tmp_dir/repo" >/dev/null
if grep -Fxq removed-aur "$packages_dir/arch-aur.txt"; then
    echo "Snapshot retained an AUR package that is no longer installed" >&2
    exit 1
fi
if ! grep -Fxq installed-aur "$packages_dir/arch-aur.txt"; then
    echo "Snapshot lost a currently installed AUR package" >&2
    exit 1
fi

echo "==> test 3: official package index is loaded once"
pacman_log="$tmp_dir/pacman.log"
cat >"$fakebin/pacman" <<EOF
#!/usr/bin/bash
printf '%s\n' "\$*" >>"$pacman_log"
case "\${1:-}" in
    -Slq)
        printf '%s\n' git niri waybar
        ;;
    -Si)
        exit 1
        ;;
esac
EOF
chmod +x "$fakebin/pacman"
unset OFFICIAL_PACKAGE_LIST OFFICIAL_PACKAGE_INDEX_READY OFFICIAL_PACKAGE_INDEX_INITIALIZED
PATH="$fakebin:/usr/bin" package_available_in_pacman git
PATH="$fakebin:/usr/bin" package_available_in_pacman niri
PATH="$fakebin:/usr/bin" package_available_in_pacman waybar
if [[ "$(grep -c '^-Slq$' "$pacman_log" || true)" != 1 ]]; then
    echo "Expected one pacman repo-index query for all package classifications" >&2
    cat "$pacman_log" >&2
    exit 1
fi
if grep -q '^-Si ' "$pacman_log"; then
    echo "Expected cached package classification, not one pacman process per package" >&2
    cat "$pacman_log" >&2
    exit 1
fi

echo "==> test 4: the standard profile installs every manifest entry, with no shell filtering"
cat >"$packages_dir/arch-essential.txt" <<'EOF'
git
waybar
EOF
cat >"$packages_dir/arch-apps.txt" <<'EOF'
wlogout
EOF
cat >"$packages_dir/arch-aur.txt" <<'EOF'
waybar-cava-git
EOF
cat >"$fakebin/pacman" <<'EOF'
#!/usr/bin/bash
case "${1:-}" in
    -Slq)
        printf '%s\n' git waybar wlogout
        ;;
    -Si)
        exit 1
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$fakebin/pacman"

build_installed_package_index() {
    declare -gA INSTALLED_NAMES=()
    declare -gA PROVIDES_INDEX=()
    declare -g INSTALLED_PACKAGE_INDEX_INITIALIZED=true
}

unset OFFICIAL_PACKAGE_LIST OFFICIAL_PACKAGE_INDEX_READY OFFICIAL_PACKAGE_INDEX_INITIALIZED
standard_output="$(
    PATH="$fakebin:/usr/bin" UI_DEBUG=1 UI_VERBOSE=1 \
        install_package_files true true false true "$tmp_dir/repo" standard
)"
if [[ "$standard_output" != *"pacman -S --needed"*"waybar"* \
    || "$standard_output" != *"pacman -S --needed"*"wlogout"* \
    || "$standard_output" != *"waybar-cava-git"* ]]; then
    echo "Standard profile did not plan every manifest entry" >&2
    printf '%s\n' "$standard_output" >&2
    exit 1
fi

echo "==> test 5: AUR fuzzy search never substitutes another package"
_aur_rpc_search() {
    printf '%s\n' '{"results":[{"Name":"requested-bin"},{"Name":"different"}]}'
}
resolved="$(resolve_aur_package_name requested)"
if [[ "$resolved" != requested ]]; then
    echo "Fuzzy AUR search replaced requested with $resolved" >&2
    exit 1
fi

_aur_rpc_search() {
    printf '%s\n' '{"results":[]}'
}
resolved="$(resolve_aur_package_name requested)"
if [[ "$resolved" != requested ]]; then
    echo "Empty AUR search did not preserve the requested package" >&2
    exit 1
fi

echo "==> test 6: allowlist profile snapshots update only their owned manifest"
cat >"$fakebin/pacman" <<'EOF'
#!/usr/bin/bash
case "${1:-}" in
    -Qqen)
        printf '%s\n' base firefox git linux steam
        ;;
    -Qqem)
        printf '%s\n' cursor-bin visual-studio-code-bin
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$fakebin/pacman"

for allowlist_profile in lightweight personal; do
    owned_manifest="arch-$allowlist_profile.txt"
    profile_repo="$tmp_dir/profile-repo-$allowlist_profile"
    mkdir -p "$profile_repo/packages"
    for manifest in arch-essential arch-desktop arch-apps arch-aur arch-machine-local arch-exclude arch-lightweight arch-personal; do
        printf '# %s\nkeep-%s\n' "$manifest" "$manifest" \
            >"$profile_repo/packages/$manifest.txt"
    done
    others_before="$(
        find "$profile_repo/packages" -type f ! -name "$owned_manifest" \
            -exec sha256sum {} + | sort
    )"

    unset INSTALLED_NAMES PROVIDES_INDEX INSTALLED_PACKAGE_INDEX_INITIALIZED
    PATH="$fakebin:/usr/bin" \
        export_package_snapshot "$profile_repo" "$allowlist_profile" >/dev/null

    others_after="$(
        find "$profile_repo/packages" -type f ! -name "$owned_manifest" \
            -exec sha256sum {} + | sort
    )"
    if [[ "$others_before" != "$others_after" ]]; then
        echo "$allowlist_profile snapshot changed a manifest it does not own" >&2
        exit 1
    fi
    for expected in firefox git steam visual-studio-code-bin cursor-bin; do
        if ! grep -Fxq "$expected" "$profile_repo/packages/$owned_manifest"; then
            echo "Expected $allowlist_profile snapshot to include explicit package: $expected" >&2
            exit 1
        fi
    done
    for excluded in base linux keep-"arch-$allowlist_profile"; do
        if grep -Fxq "$excluded" "$profile_repo/packages/$owned_manifest"; then
            echo "Expected $allowlist_profile snapshot to filter: $excluded" >&2
            exit 1
        fi
    done
done

echo "==> test 6b: Personal manifest keeps personal apps and drops the test bench"
for expected in chromium firefox microsoft-edge-beta-bin obsidian-bin wechat \
    kitty niri waybar swaylock-effects wlogout nautilus; do
    if ! grep -Fxq "$expected" "$REPO_ROOT/packages/arch-personal.txt"; then
        echo "Personal manifest is missing: $expected" >&2
        exit 1
    fi
done
for excluded in alacritty ghostty wezterm konsole hyprland sway \
    kwallet-pam kwalletmanager steam discord zoom libreoffice-still \
    texlive-meta ghc r jupyterlab qemu-base; do
    if grep -Fxq "$excluded" "$REPO_ROOT/packages/arch-personal.txt"; then
        echo "Personal manifest should not include: $excluded" >&2
        exit 1
    fi
done
if [[ "$(head -n 1 "$REPO_ROOT/packages/arch-personal.txt")" != \
    "# Personal machine packages (official and AUR)." ]]; then
    echo "Personal manifest header changed" >&2
    exit 1
fi

echo "==> test 7: package manifests use current Maple Mono AUR names"
obsolete_maplemono_references="$(
    rg -n \
        '^(ttf-maplemono|ttf-maplemono-nf-cn-unhinted|ttf-maplemono-nf-unhinted)$' \
        "$REPO_ROOT/packages" \
        || true
)"
if [[ -n "$obsolete_maplemono_references" ]]; then
    echo "Package manifests still reference retired Maple Mono AUR names" >&2
    printf '%s\n' "$obsolete_maplemono_references" >&2
    exit 1
fi
for expected in maplemono-ttf maplemono-nf-cn-unhinted; do
    if ! grep -Fxq "$expected" "$REPO_ROOT/packages/arch-lightweight.txt"; then
        echo "Lightweight manifest is missing current package: $expected" >&2
        exit 1
    fi
done
for expected in maplemono-ttf maplemono-nf-cn-unhinted maplemono-nf-unhinted; do
    if ! grep -Fxq "$expected" "$REPO_ROOT/packages/arch-aur.txt"; then
        echo "Standard AUR manifest is missing current package: $expected" >&2
        exit 1
    fi
done

echo "==> test 8: AUR helper output is copied to the install log"
package_log="$tmp_dir/package-install.log"
: >"$package_log"
DOTFILES_LOG_FILE="$package_log"
export DOTFILES_LOG_FILE

build_installed_package_index() {
    declare -gA INSTALLED_NAMES=()
    declare -gA PROVIDES_INDEX=()
    declare -g INSTALLED_PACKAGE_INDEX_INITIALIZED=true
}
_aur_rpc_search() {
    printf '%s\n' '{"results":[{"Name":"broken-aur-package"}]}'
}
_aur_get_provides() {
    return 1
}
failing_aur_helper() {
    printf 'AUR-HELPER-STDOUT: resolving target\n'
    printf 'AUR-HELPER-STDERR: target not found\n' >&2
    return 23
}

unset INSTALLED_NAMES PROVIDES_INDEX INSTALLED_PACKAGE_INDEX_INITIALIZED
if package_output="$(
    install_packages_batch false true failing_aur_helper broken-aur-package 2>&1
)"; then
    echo "Expected the fixture AUR helper to fail" >&2
    exit 1
fi
for marker in AUR-HELPER-STDOUT AUR-HELPER-STDERR; do
    if [[ "$package_output" != *"$marker"* ]]; then
        echo "AUR helper output disappeared from the terminal stream: $marker" >&2
        exit 1
    fi
    if ! grep -Fq "$marker" "$package_log"; then
        echo "AUR helper output is missing from the install log: $marker" >&2
        printf '%s\n' "$package_output" >&2
        printf '%s\n' "--- install log ---" >&2
        sed -n '1,80p' "$package_log" >&2
        exit 1
    fi
done

echo "==> test 9: missing AUR packages fail before package writes"
preflight_repo="$tmp_dir/preflight-repo"
mkdir -p "$preflight_repo/packages"
cat >"$preflight_repo/packages/arch-essential.txt" <<'EOF'
git
EOF
for manifest in arch-desktop arch-apps arch-machine-local arch-exclude; do
    : >"$preflight_repo/packages/$manifest.txt"
done
cat >"$preflight_repo/packages/arch-aur.txt" <<'EOF'
retired-aur-package
EOF

package_command_log="$tmp_dir/package-commands.log"
: >"$package_command_log"
cat >"$fakebin/pacman" <<EOF
#!/usr/bin/bash
printf 'pacman %s\n' "\$*" >>"$package_command_log"
case "\${1:-}" in
    -Slq) printf '%s\n' git ;;
    -Qqen|-Qqem) exit 0 ;;
    *) exit 0 ;;
esac
EOF
cat >"$fakebin/sudo" <<EOF
#!/usr/bin/bash
printf 'sudo %s\n' "\$*" >>"$package_command_log"
exit 0
EOF
cat >"$fakebin/paru" <<EOF
#!/usr/bin/bash
printf 'paru %s\n' "\$*" >>"$package_command_log"
exit 1
EOF
chmod +x "$fakebin/pacman" "$fakebin/sudo" "$fakebin/paru"

_aur_rpc_info_many() {
    printf '%s\n' '{"resultcount":0,"results":[],"type":"multiinfo","version":5}'
}
unset INSTALLED_NAMES PROVIDES_INDEX INSTALLED_PACKAGE_INDEX_INITIALIZED
if preflight_output="$(
    PATH="$fakebin:/usr/bin" \
        install_package_files false true false true "$preflight_repo" 2>&1
)"; then
    echo "Expected an unavailable AUR package to fail pre-install validation" >&2
    exit 1
fi
if [[ "$preflight_output" != *"retired-aur-package"* ]]; then
    echo "Expected pre-install validation to name the unavailable AUR package" >&2
    printf '%s\n' "$preflight_output" >&2
    exit 1
fi
if grep -Eq '^(sudo|paru) ' "$package_command_log"; then
    echo "Package writes started before AUR manifests were validated" >&2
    cat "$package_command_log" >&2
    exit 1
fi

echo "==> test 10: Snapshot exports retired package names canonically"
migration_repo="$tmp_dir/migration-repo"
mkdir -p "$migration_repo/packages"
for manifest in \
    arch-essential \
    arch-desktop \
    arch-apps \
    arch-aur \
    arch-machine-local \
    arch-exclude \
    arch-lightweight \
    arch-personal; do
    printf '# %s\n' "$manifest" >"$migration_repo/packages/$manifest.txt"
done
cat >"$fakebin/pacman" <<'EOF'
#!/usr/bin/bash
case "${1:-}" in
    -Qqen)
        printf '%s\n' \
            git \
            ttf-maplemono \
            ttf-maplemono-nf-cn-unhinted \
            ttf-maplemono-nf-unhinted
        ;;
    -Qqem)
        printf '%s\n' maplemono-ttf
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$fakebin/pacman"

for profile in standard lightweight personal; do
    unset INSTALLED_NAMES PROVIDES_INDEX INSTALLED_PACKAGE_INDEX_INITIALIZED
    PATH="$fakebin:/usr/bin" \
        export_package_snapshot "$migration_repo" "$profile" >/dev/null

    if rg -n \
        '^(ttf-maplemono|ttf-maplemono-nf-cn-unhinted|ttf-maplemono-nf-unhinted)$' \
        "$migration_repo/packages"; then
        echo "$profile Snapshot reintroduced a retired Maple Mono name" >&2
        exit 1
    fi

    if [[ "$profile" == standard ]]; then
        exported_manifest="$migration_repo/packages/arch-aur.txt"
    else
        exported_manifest="$migration_repo/packages/arch-$profile.txt"
    fi
    for expected in \
        maplemono-ttf \
        maplemono-nf-cn-unhinted \
        maplemono-nf-unhinted; do
        if ! grep -Fxq "$expected" "$exported_manifest"; then
            echo "$profile Snapshot did not canonicalize package: $expected" >&2
            exit 1
        fi
    done
done

echo "==> debug split packages never reach a manifest"
for pkg in herdcat-git-debug paru-debug yay; do
    if ! is_default_excluded_pkg "$pkg"; then
        echo "Expected $pkg to be excluded from export" >&2
        exit 1
    fi
done
if is_default_excluded_pkg herdcat-git; then
    echo "Expected herdcat-git itself to be left to arch-exclude.txt" >&2
    exit 1
fi

echo "==> paru bootstrap gives a fresh rustup a toolchain before building"
stub_bin="$tmp_dir/paru-stubs"
mkdir -p "$stub_bin"
export STUB_CALLS="$tmp_dir/paru-calls"
cat >"$stub_bin/rustup" <<'EOS'
#!/usr/bin/env bash
echo "rustup $*" >>"$STUB_CALLS"
if [[ "$*" == default && ! -e "$STUB_CALLS.toolchain" ]]; then exit 1; fi
if [[ "$*" == "default stable" ]]; then touch "$STUB_CALLS.toolchain"; fi
exit 0
EOS
cat >"$stub_bin/sudo" <<'EOS'
#!/usr/bin/env bash
echo "sudo $*" >>"$STUB_CALLS"
EOS
cat >"$stub_bin/git" <<'EOS'
#!/usr/bin/env bash
echo "git $*" >>"$STUB_CALLS"
mkdir -p "${@: -1}"
EOS
cat >"$stub_bin/makepkg" <<'EOS'
#!/usr/bin/env bash
echo "makepkg $*" >>"$STUB_CALLS"
EOS
printf '#!/bin/sh\n' >"$stub_bin/paru"
chmod +x "$stub_bin"/*
for state in fresh configured; do
    : >"$STUB_CALLS"
    rm -f "$STUB_CALLS.toolchain"
    [[ "$state" == configured ]] && touch "$STUB_CALLS.toolchain"
    PATH="$stub_bin:$PATH" bootstrap_paru false true >/dev/null 2>&1
    calls="$(cat "$STUB_CALLS")"
    if [[ "$state" == fresh ]]; then
        expected=$'rustup default\nrustup default stable\ngit clone'
        if [[ "$calls" != *"$expected"* ]]; then
            echo "Expected a toolchain to be chosen before cloning paru" >&2
            printf '%s\n' "$calls" >&2
            exit 1
        fi
    elif [[ "$calls" == *"default stable"* ]]; then
        echo "Expected a configured rustup to be left alone" >&2
        exit 1
    fi
done

echo "All package helper tests passed."
