# dotfiles

My Arch Linux desktop dotfiles.

## New machine

Boot the Arch ISO in UEFI mode, connect to the network (`iwctl` for Wi-Fi),
then:

```bash
curl -LO https://raw.githubusercontent.com/ZChenW/dotfiles/main/bootstrap/arch-install.sh
bash arch-install.sh
```

It erases one whole disk, installs the base system (btrfs, GRUB, snapper,
drivers for the detected CPU and GPU), and runs `./install.sh` on the first
tty1 login. Other disks, such as a Windows disk, are left alone and appear in
the GRUB menu. See `docs/INSTALL.md` (Fresh Arch Install).

## macOS

On a Mac, `./install.sh` sets up OmniWM and kitty with the niri keys on top of
stock macOS instead, and `./install.sh rollback` undoes all of it. See
`docs/MACOS.md`.

## Install

```bash
git clone git@github.com:ZChenW/dotfiles.git ~/Projects/dotfiles
cd ~/Projects/dotfiles
./install.sh
```

Preview first:

```bash
./install.sh --dry-run
```

## Commands

```bash
./install.sh                         # interactive operation menu
./install.sh --menu                  # force the operation menu
./install.sh --yes                   # non-interactive install
./install.sh --dry-run               # preview install
./install.sh --install-profile standard --yes
./install.sh --install-profile lightweight --yes
./install.sh --install-profile personal --yes
./install.sh --skip-packages         # restore configs only
./install.sh --packages-only         # install packages only
./install.sh --no-aur                # skip AUR packages
./install.sh --full-packages         # include machine-local packages

./install.sh --snapshot              # capture this machine, then ask commit+push
./install.sh --snapshot --no-commit  # capture only
./install.sh --snapshot --commit     # capture and commit
./install.sh --snapshot --push       # capture, ask, then commit+push
./install.sh --snapshot --host-only  # new machine: capture only its hardware fragments

./install.sh --update                # pull and apply saved profile + configs
./install.sh --update --yes          # non-interactive update
./install.sh --update --force        # also replace files changed on both sides (backed up)
./install.sh --status                # which managed files changed here / in the repo

./install.sh --export-packages       # refresh package manifests only
```

## Notes

The desktop is niri with Waybar. Each job has one owner:

| Job | Owner |
| --- | --- |
| Idle timeouts, locking, idle hibernate | [IdleFlow](https://github.com/ZChenW/IdleFlow) (`idled`, `idlectl`), installed separately; the lock screen is `swaylock-effects` |
| Power menu | `power-menu` (wlogout), opened from the rightmost Waybar button |
| Wallpaper | waywallen, installed separately |
| Colours | `waywallen-theme-sync`: matugen renders `~/.config/waywallen-theme/templates` from the wallpaper on the focused display |
| File managers | Nautilus and yazi |

Every lock goes through `idlectl lock`; sleep means hibernate, and suspend is
turned off (see `docs/INSTALL.md`).
Do not add a second idle daemon, locker or theme hook beside these.

- Arch Linux only; macOS gets the separate layer in `docs/MACOS.md`.
- Installs real files, not symlinks.
- Existing files are backed up to `~/.dotfiles-backups/`.
- Private local values belong in `~/.zshrc.local`.
- Shared configs use native `$HOME`/`~`/PATH where possible. Literal `@HOME@`
  (and `@CONFIG_HOME@`) paths are rendered during install/update and encoded
  again by Snapshot; only text files are transformed.
- `configs/hosts/<hostname>/` supplies only machine fragments for that exact
  host (`uname -n`, case sensitive): niri outputs/GPU and Waybar bar/brightness
  settings. Main niri config, Waybar modules and the patched taskbar library
  stay shared. New hosts get automatic outputs and brightness discovery.
  Configure a new machine, then run `./install.sh --snapshot --host-only` to
  capture its hardware settings.
- Machines converge through the repo only: Snapshot a change, then
  `./install.sh --update` everywhere. Never copy config files between machines
  by hand. Update keeps local changes, stops on conflicts, and uses an install
  record (`~/.local/state/dotfiles/applied.json`) to tell them apart.
- Standard is the default complete portable scope; Lightweight is the
  X230-friendly Waybar daily-development scope; Personal is the personal
  main-machine scope: personal apps and browsers without Standard's test-bench
  terminals, compositors and specialist toolchains.
- The selected installation profile is saved only after a successful real
  install and is reused by Update and Snapshot.
- Update only consumes repository state. Snapshot is the explicit publication
  flow and updates only the active profile's package manifests.
- Profile switching never removes installed packages.
- Full details: `docs/INSTALL.md`.
