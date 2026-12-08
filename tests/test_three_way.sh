#!/usr/bin/env bash
# Update keeps local changes, stops on conflicts and never guesses without an
# install record; --status reports the same three-way view.
set -euo pipefail
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
test_root="$(mktemp -d)"
trap 'rm -rf -- "$test_root"' EXIT
repo="$test_root/repo"
mkdir -p "$repo"
rsync -a --exclude=/.git --exclude=/.jj --exclude=/.tmp --exclude=/.review \
    --exclude=/configs/Pictures "$REPO_ROOT/" "$repo/"
mkdir -p "$repo/configs/Pictures/wallpapers"
fake_bin="$test_root/bin"
mkdir -p "$fake_bin"
for name in sudo pacman waybar systemctl gsettings; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$fake_bin/$name"
    chmod +x "$fake_bin/$name"
done
export PATH="$fake_bin:$PATH"
export HOME="$test_root/home"
export XDG_CONFIG_HOME="$HOME/.config" XDG_STATE_HOME="$HOME/.local/state"
export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
export DOTFILES_HOSTNAME=fresh-host
mkdir -p "$HOME"
state="$XDG_STATE_HOME/dotfiles/applied.json"
log="$test_root/log"

install() {
    bash "$repo/install.sh" --yes --restore-only --ascii --no-color "$@" >"$log" 2>&1
}
update() {
    DOTFILES_THREE_WAY=1 bash "$repo/install.sh" --yes --restore-only --ascii --no-color "$@" >"$log" 2>&1
}
fail() {
    echo "$*" >&2
    cat "$log" >&2
    exit 1
}
contains() {
    grep -Fq -- "$2" "$1" || fail "expected '$2' in $1"
}

echo '==> a real install records what it installed'
install || fail "install failed"
[[ -f "$state" ]] || fail "no applied.json after install"
python3 - "$state" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
files = data['files']
assert '.config/waybar/style.css' in files, sorted(files)[:5]
assert '.zshrc' in files
for generated in ('.config/waybar/colors.css', '.config/wlogout/colors.css',
                  '.config/kitty/matugen.conf', '.config/cava/config',
                  '.config/gtk-3.0/waywallen-colors.css', '.config/gtk-4.0/waywallen-colors.css'):
    assert generated not in files, 'generated file recorded: ' + generated
assert data['profile'] and data['host'] == 'fresh-host'
PY
style="$XDG_CONFIG_HOME/waybar/style.css"
mako="$XDG_CONFIG_HOME/mako/config"

echo '==> the GTK colour files are seeded once, then left to waywallen'
# gtk.css imports waywallen-colors.css; until waywallen-theme-sync writes it,
# an empty seed keeps GTK from warning about a missing import.
for gtk in gtk-3.0 gtk-4.0; do
    cmp -s "$repo/configs/config/$gtk/waywallen-colors.css" "$XDG_CONFIG_HOME/$gtk/waywallen-colors.css" ||
        fail "$gtk/waywallen-colors.css was not seeded"
    printf '@define-color accent_color #123456;\n' >"$XDG_CONFIG_HOME/$gtk/waywallen-colors.css"
done
update || fail "update after the seed failed"
for gtk in gtk-3.0 gtk-4.0; do
    grep -Fq '#123456' "$XDG_CONFIG_HOME/$gtk/waywallen-colors.css" ||
        fail "update overwrote the generated $gtk colours"
done
(
    # shellcheck source=scripts/snapshot.sh
    source "$repo/scripts/snapshot.sh"
    for mapping in "${SNAPSHOT_MAPPINGS[@]}"; do
        IFS='|' read -r mode src _dest _required <<<"$mapping"
        case "$mode|$src" in
            dir\|*/gtk-[34].0 | *waywallen-colors.css) echo "Snapshot captures $src" >&2; exit 1 ;;
        esac
    done
) || fail "Snapshot would capture the generated GTK colours"

echo '==> local change kept, repo change applied, untracked file kept'
printf '/* mine */\n' >>"$style"
printf '# repo change\n' >>"$repo/configs/config/mako/config"
printf 'mine\n' >"$XDG_CONFIG_HOME/waybar/mine.css"
printf 'palette\n' >"$XDG_CONFIG_HOME/kitty/matugen.conf"
update || fail "three-way update failed"
grep -Fq '/* mine */' "$style" || fail "local change was overwritten"
grep -Fq '# repo change' "$mako" || fail "repo change not applied"
[[ -f "$XDG_CONFIG_HOME/waybar/mine.css" ]] || fail "untracked file deleted"
[[ "$(cat "$XDG_CONFIG_HOME/kitty/matugen.conf")" == palette ]] || fail "generated file replaced"
contains "$log" "Local changes kept"
contains "$log" "local change: ~/.config/waybar/style.css"

echo '==> --status shows the same view'
bash "$repo/install.sh" --status --ascii --no-color >"$log" 2>&1 || fail "--status failed"
contains "$log" "local change"
# shellcheck disable=SC2088 # literal text in the output
contains "$log" "~/.config/waybar/style.css"
contains "$log" "Applied commit"

echo '==> a conflict stops before anything changes'
printf '/* repo */\n' >>"$repo/configs/config/waybar/style.css"
printf '# second repo change\n' >>"$repo/configs/config/mako/config"
if update; then fail "conflict did not stop the update"; fi
contains "$log" "conflict: ~/.config/waybar/style.css"
grep -Fq '# second repo change' "$mako" && fail "update changed files before stopping"
grep -Fq '/* repo */' "$style" && fail "conflict was overwritten"

echo '==> --force overwrites the conflict after a backup'
update --force || fail "forced update failed"
grep -Fq '/* repo */' "$style" || fail "--force did not apply the repo version"
grep -Fq '/* mine */' "$style" && fail "--force kept the local version"
grep -rqF '/* mine */' "$HOME/.dotfiles-backups" || fail "no backup of the overwritten file"

echo '==> without a record nothing is guessed'
rm -f -- "$state"
printf '# hand edit\n' >>"$mako"
if update; then fail "update without a record replaced a differing file"; fi
contains "$log" "differs: ~/.config/mako/config"
grep -Fq '# hand edit' "$mako" || fail "file changed although the update stopped"
update --force || fail "forced update without a record failed"
grep -Fq '# hand edit' "$mako" && fail "--force did not replace the file"
[[ -f "$state" ]] || fail "no record written after the forced update"

echo '==> snapshot: capture live changes, keep repo-newer files, stop on conflicts'
git -C "$repo" init -q
git -C "$repo" add -A
git -C "$repo" -c user.name=t -c user.email=t@t commit -qm base
bar="$repo/configs/config/waybar/bar-common.jsonc"
snapshot() {
    (
        # shellcheck source=scripts/snapshot.sh
        source "$repo/scripts/snapshot.sh"
        ui_init
        SNAPSHOT_MAPPINGS=("dir|$XDG_CONFIG_HOME/waybar|configs/config/waybar|required")
        SNAPSHOT_HOST_ONLY="${HOST_ONLY:-false}"
        if [[ "$SNAPSHOT_HOST_ONLY" != true ]]; then
            snapshot_three_way_check "$repo" "${FORCE:-false}" false || exit 1
        fi
        snapshot_capture_configs "$repo" false
    ) >"$log" 2>&1
}
printf '/* live edit */\n' >>"$style"
printf '// repo newer\n' >>"$bar"
printf 'echo new\n' >"$repo/configs/config/waybar/scripts/new-in-repo.sh"
snapshot || fail "snapshot failed"
grep -Fq '/* live edit */' "$repo/configs/config/waybar/style.css" || fail "live change not captured"
grep -Fq '// repo newer' "$bar" || fail "snapshot reverted a repo-newer file"
[[ -f "$repo/configs/config/waybar/scripts/new-in-repo.sh" ]] || fail "snapshot deleted a file the repo added"

printf '/* live again */\n' >>"$style"
printf '/* repo again */\n' >>"$repo/configs/config/waybar/style.css"
cp "$repo/configs/config/waybar/style.css" "$test_root/style.before"
if snapshot; then fail "snapshot captured over a conflict"; fi
contains "$log" "conflict: ~/.config/waybar/style.css"
cmp -s "$repo/configs/config/waybar/style.css" "$test_root/style.before" || fail "conflict changed the repo"
FORCE=true snapshot || fail "snapshot --force failed"
grep -Fq '/* live again */' "$repo/configs/config/waybar/style.css" || fail "--force did not capture live"

echo '==> snapshot without a record refuses deletes and reverts'
rm -f -- "$state"
if snapshot; then fail "snapshot without a record deleted a repo file"; fi
contains "$log" "refused: ~/.config/waybar/scripts/new-in-repo.sh"
[[ -f "$repo/configs/config/waybar/scripts/new-in-repo.sh" ]] || fail "repo file deleted"

echo '==> snapshot --host-only writes only this host'"'"'s fragments'
cp "$repo/configs/config/waybar/style.css" "$test_root/shared.before"
printf '{"output":"eDP-9"}\n' >"$XDG_CONFIG_HOME/waybar/config.jsonc"
printf '/* not shared */\n' >>"$style"
HOST_ONLY=true snapshot || fail "host-only snapshot failed"
grep -Fq 'eDP-9' "$repo/configs/hosts/fresh-host/config/waybar/config.jsonc" || fail "host fragment not captured"
cmp -s "$repo/configs/config/waybar/style.css" "$test_root/shared.before" || fail "--host-only changed a shared file"

echo "three-way update and snapshot tests passed"
