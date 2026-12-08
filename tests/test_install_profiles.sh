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
fake_bin="$tmp_dir/bin"
fake_pacman_db="$tmp_dir/pacman-local"
mkdir -p "$fake_home" "$fake_bin" "$fake_pacman_db"

cat >"$fake_bin/pacman" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -Slq)
        {
            sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' \
                "$DOTFILES_TEST_REPO/packages/arch-lightweight.txt" |
                grep -Ev '^(rime-ice-pinyin-git|visual-studio-code-bin)$'
            sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' \
                "$DOTFILES_TEST_REPO/packages/arch-personal.txt" |
                grep -Ev -e '-(bin|git)$' \
                    -e '^(clipse|ddcutil-service|maplemono-.*|swaylock-effects|wechat|whitesur-icon-theme|wlogout)$'
        } | sort -u
        ;;
    -Qq)
        printf '%s\n' git firefox
        ;;
    *)
        exit 0
        ;;
esac
EOF
chmod +x "$fake_bin/pacman"
cat >"$fake_bin/sudo" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$fake_bin/sudo"

# Present coding agents keep install.sh from downloading their installers.
for cmd in claude codex; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$fake_bin/$cmd"
    chmod +x "$fake_bin/$cmd"
done

echo "==> lightweight profile is selectable through the public installer"
output="$(
    HOME="$fake_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" \
        --install-profile lightweight --yes --dry-run --no-aur \
        --ascii --no-color 2>&1
)"

if [[ "$output" != *"Installation profile"*"Lightweight"* ]]; then
    echo "Expected dry-run plan to identify the Lightweight installation profile" >&2
    printf '%s\n' "$output" >&2
    exit 1
fi

profile_state="$fake_home/.local/state/dotfiles/install-profile"
if [[ -e "$profile_state" ]]; then
    echo "Dry-run must not save installation profile state" >&2
    exit 1
fi

echo "==> lightweight package scope keeps daily tools and excludes heavy apps"
package_output="$(
    HOME="$fake_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    DOTFILES_PACMAN_DB_ROOT="$fake_pacman_db" \
    PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" \
        --install-profile lightweight --packages-only --yes --dry-run \
        --debug --ascii --no-color 2>&1
)"

for required in firefox kitty neovim vim visual-studio-code-bin "[OK] codex"; do
    if [[ "$package_output" != *"$required"* ]]; then
        echo "Expected Lightweight package plan to include: $required" >&2
        printf '%s\n' "$package_output" >&2
        exit 1
    fi
done
# Codex comes from OpenAI's installer, never the third-party pacman build.
if [[ "$package_output" == *"openai-codex"* ]]; then
    echo "Expected Lightweight package plan to exclude openai-codex" >&2
    exit 1
fi

echo "==> successful real install persists the profile and later runs reuse it"
HOME="$fake_home" \
DOTFILES_TEST_REPO="$REPO_ROOT" \
DOTFILES_PACMAN_DB_ROOT="$fake_pacman_db" \
PATH="$fake_bin:$PATH" \
    "$REPO_ROOT/install.sh" \
    --install-profile lightweight --packages-only --yes --no-aur \
    --ascii --no-color >/dev/null

if [[ "$(<"$profile_state")" != lightweight ]]; then
    echo "Expected successful install to save the Lightweight profile" >&2
    exit 1
fi

saved_output="$(
    HOME="$fake_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    DOTFILES_PACMAN_DB_ROOT="$fake_pacman_db" \
    PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" --packages-only --yes --dry-run --no-aur \
        --ascii --no-color 2>&1
)"
if [[ "$saved_output" != *"Installation profile"*"Lightweight"* ]]; then
    echo "Expected unattended install to reuse the saved profile" >&2
    printf '%s\n' "$saved_output" >&2
    exit 1
fi

if command -v script >/dev/null 2>&1; then
    echo "==> interactive install is profile-first and offers Automatic"
    interactive_home="$tmp_dir/interactive-home"
    mkdir -p "$interactive_home"
    pty_command="HOME=\"$interactive_home\" DOTFILES_TEST_REPO=\"$REPO_ROOT\" DOTFILES_PACMAN_DB_ROOT=\"$fake_pacman_db\" PATH=\"$fake_bin:$PATH\" TERM=xterm DOTFILES_COLOR=never \"$REPO_ROOT/install.sh\" --menu --dry-run --no-aur --ascii --no-color"
    interactive_output="$(
        printf '1\n2\n1\n1\n' |
            script -qec "$pty_command" /dev/null
    )"
    if [[ "$interactive_output" != *"Installation profile"* \
        || "$interactive_output" != *"Lightweight"* \
        || "$interactive_output" != *"Automatic"* \
        || "$interactive_output" != *"Preview complete"* ]]; then
        echo "Expected profile-first Automatic interactive workflow" >&2
        printf '%q\n' "$interactive_output" >&2
        exit 1
    fi
    if [[ -e "$interactive_home/.local/state/dotfiles/install-profile" ]]; then
        echo "Interactive dry-run must not persist profile state" >&2
        exit 1
    fi

    echo "==> saved profile is the interactive default"
    saved_menu_home="$tmp_dir/saved-menu-home"
    mkdir -p "$saved_menu_home/.local/state/dotfiles"
    printf 'lightweight\n' \
        >"$saved_menu_home/.local/state/dotfiles/install-profile"
    saved_menu_command="HOME=\"$saved_menu_home\" DOTFILES_TEST_REPO=\"$REPO_ROOT\" DOTFILES_PACMAN_DB_ROOT=\"$fake_pacman_db\" PATH=\"$fake_bin:$PATH\" TERM=xterm DOTFILES_COLOR=never \"$REPO_ROOT/install.sh\" --menu --dry-run --no-aur --ascii --no-color"
    saved_menu_output="$(
        printf '1\n\n1\n3\n' |
            script -qec "$saved_menu_command" /dev/null
    )"
    if [[ "$saved_menu_output" != *"Installation profile"*"Lightweight"* \
        || "$saved_menu_output" != *"Cancelled"* ]]; then
        echo "Expected Enter to accept the saved Lightweight profile default" >&2
        printf '%q\n' "$saved_menu_output" >&2
        exit 1
    fi

    echo "==> a saved Personal profile is the interactive default"
    personal_menu_home="$tmp_dir/personal-menu-home"
    mkdir -p "$personal_menu_home/.local/state/dotfiles"
    printf 'personal\n' \
        >"$personal_menu_home/.local/state/dotfiles/install-profile"
    personal_menu_command="HOME=\"$personal_menu_home\" DOTFILES_TEST_REPO=\"$REPO_ROOT\" DOTFILES_PACMAN_DB_ROOT=\"$fake_pacman_db\" PATH=\"$fake_bin:$PATH\" TERM=xterm DOTFILES_COLOR=never \"$REPO_ROOT/install.sh\" --menu --dry-run --no-aur --ascii --no-color"
    personal_menu_output="$(
        printf '1\n\n1\n3\n' |
            script -qec "$personal_menu_command" /dev/null
    )"
    if ! grep -Eq 'Installation profile:? +Personal' <<<"$personal_menu_output" \
        || [[ "$personal_menu_output" != *"Cancelled"* ]]; then
        echo "Expected Enter to accept the saved Personal profile default" >&2
        printf '%q\n' "$personal_menu_output" >&2
        exit 1
    fi

    echo "==> Customize remains reachable and cancellation is non-persistent"
    customize_home="$tmp_dir/customize-home"
    mkdir -p "$customize_home"
    customize_command="HOME=\"$customize_home\" DOTFILES_TEST_REPO=\"$REPO_ROOT\" DOTFILES_PACMAN_DB_ROOT=\"$fake_pacman_db\" PATH=\"$fake_bin:$PATH\" TERM=xterm DOTFILES_COLOR=never \"$REPO_ROOT/install.sh\" --menu --dry-run --no-aur --ascii --no-color"
    customize_output="$(
        {
            printf '1\n'
            sleep 0.1
            printf '2\n'
            sleep 0.1
            printf '2\n'
            sleep 0.1
            printf '4\n'
            sleep 0.1
            printf 'y\n'
            sleep 0.1
            printf 'all\n'
            sleep 0.1
            printf '3\n'
        } |
            script -qec "$customize_command" /dev/null
    )"
    if [[ "$customize_output" != *"Installation mode"* \
        || "$customize_output" != *"Configuration groups"* \
        || "$customize_output" != *"Cancelled"* ]]; then
        echo "Expected Customize to retain detailed controls and cancellation" >&2
        printf '%q\n' "$customize_output" >&2
        exit 1
    fi
    if [[ -e "$customize_home/.local/state/dotfiles/install-profile" ]]; then
        echo "Cancelled Customize flow must not persist profile state" >&2
        exit 1
    fi
else
    echo "script(1) unavailable; interactive profile check skipped"
fi

for excluded in quickshell steam libreoffice-still chromium cursor-bin; do
    if [[ "$package_output" == *"$excluded"* ]]; then
        echo "Expected Lightweight package plan to exclude: $excluded" >&2
        printf '%s\n' "$package_output" >&2
        exit 1
    fi
done

if [[ "$package_output" != *"No packages will be removed"* ]]; then
    echo "Expected package plan to state the no-removal guarantee" >&2
    printf '%s\n' "$package_output" >&2
    exit 1
fi
if ! grep -Eq 'Lightweight excludes [0-9]+ Standard packages' \
    <<<"$package_output"; then
    echo "Expected Lightweight plan to quantify the Standard package reduction" >&2
    printf '%s\n' "$package_output" >&2
    exit 1
fi

echo "==> disabling AUR explains degraded Lightweight capabilities"
no_aur_output="$(
    HOME="$fake_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    DOTFILES_PACMAN_DB_ROOT="$fake_pacman_db" \
    PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" \
        --install-profile lightweight --packages-only --yes --dry-run \
        --no-aur --ascii --no-color 2>&1
)"
if [[ "$no_aur_output" != *"Unavailable without AUR"* \
    || "$no_aur_output" != *"visual-studio-code-bin"* ]]; then
    echo "Expected --no-aur to list degraded Lightweight capabilities" >&2
    printf '%s\n' "$no_aur_output" >&2
    exit 1
fi

echo "==> Personal profile keeps personal apps and drops the Standard test bench"
personal_home="$tmp_dir/personal-home"
mkdir -p "$personal_home"
personal_output="$(
    HOME="$personal_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    DOTFILES_PACMAN_DB_ROOT="$fake_pacman_db" \
    PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" \
        --install-profile Personal --packages-only --yes --dry-run \
        --debug --ascii --no-color 2>&1
)"
if ! grep -Eq 'Installation profile:? +Personal' <<<"$personal_output"; then
    echo "Expected dry-run plan to identify the Personal installation profile" >&2
    printf '%s\n' "$personal_output" >&2
    exit 1
fi
for required in chromium firefox microsoft-edge-beta-bin obsidian-bin wechat \
    kitty niri "[OK] codex"; do
    if [[ "$personal_output" != *"$required"* ]]; then
        echo "Expected Personal package plan to include: $required" >&2
        printf '%s\n' "$personal_output" >&2
        exit 1
    fi
done
for excluded in steam libreoffice-still hyprland wezterm ghostty kwallet-pam \
    texlive-meta openai-codex; do
    if [[ "$personal_output" == *"$excluded"* ]]; then
        echo "Expected Personal package plan to exclude: $excluded" >&2
        printf '%s\n' "$personal_output" >&2
        exit 1
    fi
done
if ! grep -Eq 'Personal excludes [0-9]+ Standard packages' \
    <<<"$personal_output"; then
    echo "Expected Personal plan to quantify the Standard package reduction" >&2
    printf '%s\n' "$personal_output" >&2
    exit 1
fi
if [[ -e "$personal_home/.local/state/dotfiles/install-profile" ]]; then
    echo "Personal dry-run must not save installation profile state" >&2
    exit 1
fi

echo "==> allowlist profiles reject machine-local packages, and the desktop-shell option is gone"
invalid_combinations=(
    "--install-profile lightweight --full-packages"
    "--install-profile personal --full-packages"
    "--install-profile lightweight --desktop-shell waybar"
    "--install-profile workstation"
    "--desktop-shell dual"
)
for flags in "${invalid_combinations[@]}"; do
    # shellcheck disable=SC2086
    if HOME="$fake_home" PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" $flags --yes --dry-run >/dev/null 2>&1; then
        echo "Expected invalid profile combination to fail: $flags" >&2
        exit 1
    fi
done

echo "==> failed install preserves the previously saved profile"
failure_home="$tmp_dir/failure-home"
failure_bin="$tmp_dir/failure-bin"
failure_db="$tmp_dir/failure-pacman-local"
mkdir -p "$failure_home/.local/state/dotfiles" "$failure_bin" "$failure_db"
printf 'standard\n' >"$failure_home/.local/state/dotfiles/install-profile"
cp "$fake_bin/pacman" "$failure_bin/pacman"
cat >"$failure_bin/sudo" <<'EOF'
#!/usr/bin/env bash
exit 23
EOF
chmod +x "$failure_bin/pacman" "$failure_bin/sudo"
set +e
failure_output="$(
    HOME="$failure_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    DOTFILES_PACMAN_DB_ROOT="$failure_db" \
    PATH="$failure_bin:$PATH" \
        "$REPO_ROOT/install.sh" \
        --install-profile lightweight --packages-only --yes --no-aur \
        --ascii --no-color 2>&1
)"
failure_rc=$?
set -e
if ((failure_rc == 0)); then
    echo "Expected simulated package installation failure" >&2
    printf '%s\n' "$failure_output" >&2
    exit 1
fi
if [[ "$(<"$failure_home/.local/state/dotfiles/install-profile")" != standard ]]; then
    echo "Failed install changed the previously saved profile" >&2
    exit 1
fi

echo "==> Standard remains the default portable package scope"
standard_home="$tmp_dir/standard-home"
mkdir -p "$standard_home"
standard_output="$(
    HOME="$standard_home" \
    DOTFILES_TEST_REPO="$REPO_ROOT" \
    DOTFILES_PACMAN_DB_ROOT="$fake_pacman_db" \
    PATH="$fake_bin:$PATH" \
        "$REPO_ROOT/install.sh" --packages-only --yes --dry-run --debug \
        --ascii --no-color 2>&1
)"
if [[ "$standard_output" != *"Installation profile"*"Standard"* \
    || "$standard_output" != *"steam"* \
    || "$standard_output" != *"libreoffice-still"* ]]; then
    echo "Expected default Standard profile to preserve portable packages" >&2
    printf '%s\n' "$standard_output" >&2
    exit 1
fi

echo "Installation profile tests passed."
