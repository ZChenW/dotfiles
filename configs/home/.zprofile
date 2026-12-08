# Login-shell environment (Linux; managed by the dotfiles, shell group).
#
# The greeter starts `niri-session`, which re-runs itself through `$SHELL -l`
# and imports this environment into the systemd user session. So this PATH is
# what niri, Waybar and everything they launch see; it overrides
# ~/.config/environment.d. Machine-local additions go in ~/.zprofile.local.

typeset -U path PATH
path=("$HOME/.local/bin" "$HOME/.npm-global/bin" $path)
export PATH

[[ -r "$HOME/.zprofile.local" ]] && source "$HOME/.zprofile.local"

# First tty1 login after bootstrap/arch-install.sh: finish the dotfiles install.
# The script removes itself when done. Interactive only, so `zsh -lc` checks
# never start it.
if [[ -o interactive && $TTY == /dev/tty1 && -x "$HOME/.dotfiles-first-boot" ]]; then
  "$HOME/.dotfiles-first-boot"
fi
