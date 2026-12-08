#!/bin/sh
# Waybar colour picker: niri's own picker, the hex value to the clipboard.
# hyprpicker needs ext-image-copy-capture-v1, which niri does not offer.
# `niri msg pick-color` prints "Hex: #rrggbb" after a click and
# "No color was picked." when the pick is cancelled.
color=$(niri msg pick-color 2>/dev/null |
    sed -n 's/^Hex: \(#[0-9A-Fa-f]\{6,8\}\).*/\1/p' | head -n 1)
[ -n "$color" ] || exit 0
printf '%s' "$color" | wl-copy
if command -v notify-send >/dev/null 2>&1; then
    notify-send -a niri -h string:x-canonical-private-synchronous:pick-color \
        "Colour copied" "$color"
fi
exit 0
