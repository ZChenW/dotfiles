#!/usr/bin/env bash
# Two-step buttons for the Waybar power drawer (reboot / logout / lock).
# The first click arms a button: it turns red (its tooltip says what a
# second click will do; no notification). A second click on the same button within WINDOW
# seconds runs the action; otherwise the arm expires on its own. Clicking a
# different button just arms that one instead.
#
#   power-confirm.sh status ACTION   JSON for the custom module (exec)
#   power-confirm.sh click ACTION    on-click
#
# ACTION is reboot, logout or lock. The modules refresh on SIGRTMIN+24.
set -u

WINDOW=4
SIGNAL=24
state="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/waybar-power-confirm"

declare -A label=([reboot]="重启" [logout]="退出登录" [lock]="锁屏")

mode=${1:-}
action=${2:-}
if [[ -z ${label[$action]:-} || ($mode != status && $mode != click) ]]; then
    echo "usage: ${0##*/} {status|click} {reboot|logout|lock}" >&2
    exit 2
fi
name=${label[$action]}

now_ms() { echo $(($(date +%s%N) / 1000000)); }

# Prints the arm time when $action is armed and still inside the window.
armed_at() {
    local armed_action armed_time
    [[ -r $state ]] || return 1
    read -r armed_action armed_time <"$state" || return 1
    [[ $armed_action == "$action" ]] || return 1
    (($(now_ms) - armed_time < WINDOW * 1000)) || return 1
    echo "$armed_time"
}

refresh() { pkill -RTMIN+"$SIGNAL" -x waybar; }

run_action() {
    case $action in
        reboot) systemctl reboot ;;
        logout) niri msg action quit --skip-confirmation ;;
        lock) idlectl lock ;;
    esac
}

case $mode in
    status)
        # The glyph comes from the module's "format"; text only has to be non-empty.
        if armed_at >/dev/null; then
            printf '{"text":"%s","class":"armed","tooltip":"再点一次就%s"}\n' "$action" "$name"
        else
            printf '{"text":"%s","tooltip":"%s（连点两次）"}\n' "$action" "$name"
        fi
        ;;
    click)
        if armed_at >/dev/null; then
            rm -f "$state"
            refresh
            run_action
        else
            stamp=$(now_ms)
            echo "$action $stamp" >"$state"
            refresh
            # Disarm when the window runs out, unless something re-armed since.
            (
                sleep "$WINDOW"
                [[ -r $state ]] || exit 0
                read -r armed_action armed_time <"$state" || exit 0
                if [[ $armed_action == "$action" && $armed_time == "$stamp" ]]; then
                    rm -f "$state"
                    refresh
                fi
            ) >/dev/null 2>&1 &
        fi
        ;;
esac
