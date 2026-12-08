#!/usr/bin/env bash
# The Waybar colour picker copies the hex value niri reports, and nothing
# when the pick is cancelled.
set -euo pipefail
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
script="$REPO_ROOT/configs/config/waybar/scripts/pick-color.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin"
cat >"$tmp/bin/niri" <<'EOF'
#!/bin/sh
cat "$NIRI_REPLY"
EOF
cat >"$tmp/bin/wl-copy" <<'EOF'
#!/bin/sh
cat >"$CLIPBOARD"
EOF
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/notify-send"
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" CLIPBOARD="$tmp/clipboard" NIRI_REPLY="$tmp/reply"

printf 'Picked color: rgb(26, 43, 60)\nHex: #1a2b3c\n' >"$NIRI_REPLY"
sh "$script"
[[ "$(cat "$CLIPBOARD")" == "#1a2b3c" ]] || { echo "copied: $(cat "$CLIPBOARD")" >&2; exit 1; }

rm -f "$CLIPBOARD"
printf 'No color was picked.\n' >"$NIRI_REPLY"
sh "$script"
[[ ! -e "$CLIPBOARD" ]] || { echo "a cancelled pick copied something" >&2; exit 1; }

# The Waybar module runs this script, not hyprpicker (niri lacks its protocol).
grep -Fq 'waybar/scripts/pick-color.sh' "$REPO_ROOT/configs/config/waybar/modules.jsonc"
if grep -q hyprpicker "$REPO_ROOT/configs/config/waybar/modules.jsonc"; then
    echo "modules.jsonc still runs hyprpicker" >&2
    exit 1
fi
echo "colour picker tests passed"
