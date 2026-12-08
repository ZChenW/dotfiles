#!/usr/bin/env bash
# Fresh Arch Linux install from the live ISO: one whole disk, btrfs, GRUB,
# snapper. The dotfiles install.sh runs on the first tty1 login.
#
#   curl -LO https://raw.githubusercontent.com/ZChenW/dotfiles/main/bootstrap/arch-install.sh
#   bash arch-install.sh --dry-run    # print every step, change nothing
#   bash arch-install.sh
#
# Any question can be answered ahead of time with its ARCH_INSTALL_* variable
# (see ask_questions). Erasing the disk still needs ARCH_INSTALL_CONFIRM=<disk>
# or the disk name typed at the prompt.

set -Eeuo pipefail

DOTFILES_REPO="${DOTFILES_REPO:-https://github.com/ZChenW/dotfiles.git}"
DOTFILES_PUSH_URL="${DOTFILES_PUSH_URL:-git@github.com:ZChenW/dotfiles.git}"
TARGET=/mnt
MAPPER=cryptroot
MOUNT_OPTS="noatime,compress=zstd:3,space_cache=v2"
DRY_RUN=false

# subvolume:mountpoint, in mount order. @snapshots sits beside @ so a
# rollback can replace @ without touching the snapshots.
SUBVOLUMES=(
    "@:/"
    "@home:/home"
    "@snapshots:/.snapshots"
    "@log:/var/log"
    "@pkg:/var/cache/pacman/pkg"
    "@swap:/swap"
)

# fuse3: os-prober only looks inside other disks through grub-mount, which
# needs it; without it Windows is silently left out of the GRUB menu.
BASE_PACKAGES=(
    base base-devel linux linux-firmware
    btrfs-progs dosfstools grub efibootmgr os-prober fuse3
    grub-btrfs inotify-tools snapper snap-pac btrfs-assistant pacman-contrib
    networkmanager bluez sudo git openssh rsync zsh vim python
    pipewire pipewire-alsa pipewire-pulse wireplumber sof-firmware alsa-firmware rtkit
    wireless-regdb
    greetd greetd-tuigreet
    mesa lib32-mesa
)

say() { printf '\n==> %s\n' "$*"; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

run() {
    if $DRY_RUN; then
        printf '+'
        printf ' %q' "$@"
        printf '\n'
    else
        "$@"
    fi
}

# For commands that need a shell (redirections). Prints the string in dry run.
run_sh() {
    if $DRY_RUN; then
        printf '+ %s\n' "$1"
    else
        bash -o pipefail -c "$1"
    fi
}

# run_secret SECRET CMD...: CMD reads SECRET on stdin; it never reaches the output.
run_secret() {
    local secret=$1
    shift
    if $DRY_RUN; then
        printf '+'
        printf ' %q' "$@"
        printf ' <<< [hidden]\n'
    else
        printf '%s' "$secret" | "$@"
    fi
}

in_target() { run arch-chroot "$TARGET" "$@"; }

# write_file PATH MODE: stdin becomes PATH inside the new system.
write_file() {
    local path=$TARGET$1 mode=$2 content
    content=$(cat)
    if $DRY_RUN; then
        printf '+ write %s (mode %s)\n' "$path" "$mode"
        printf '%s\n' "$content" | sed 's/^/    | /'
    else
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "$content" >"$path"
        chmod "$mode" "$path"
    fi
}

uuid_of() {
    if $DRY_RUN; then
        printf 'UUID-OF-%s' "${1##*/}"
    else
        blkid -s UUID -o value "$1"
    fi
}

# part_path DISK N: /dev/sda 1 -> /dev/sda1, /dev/nvme0n1 1 -> /dev/nvme0n1p1
part_path() {
    if [[ $1 =~ [0-9]$ ]]; then
        printf '%sp%s' "$1" "$2"
    else
        printf '%s%s' "$1" "$2"
    fi
}

# ucode_package CPUINFO
ucode_package() {
    case $1 in
        *GenuineIntel*) echo intel-ucode ;;
        *AuthenticAMD*) echo amd-ucode ;;
    esac
}

# gpu_packages LSPCI_N: driver packages for every display controller listed
# by `lspci -n` (class 03xx). nvidia-open needs an RTX 20 / GTX 16 or newer.
gpu_packages() {
    local nvidia=false amd=false intel=false _ class id
    local -a pkgs=()
    while read -r _ class id _; do
        [[ $class == 03* ]] || continue
        case ${id%%:*} in
            10de) nvidia=true ;;
            1002) amd=true ;;
            8086) intel=true ;;
        esac
    done <<<"$1"
    if $nvidia; then pkgs+=(nvidia-open nvidia-utils lib32-nvidia-utils); fi
    if $amd; then pkgs+=(vulkan-radeon lib32-vulkan-radeon); fi
    if $intel; then pkgs+=(vulkan-intel lib32-vulkan-intel intel-media-driver); fi
    if $nvidia && { $amd || $intel; }; then pkgs+=(nvidia-prime); fi
    echo "${pkgs[*]}"
}

# archiso_param NAME: the value of NAME=... on the kernel command line.
archiso_param() {
    local word cmdline=${ARCHISO_CMDLINE_FILE:-/proc/cmdline}
    local -a words=()
    [[ -r $cmdline ]] || return 1
    read -r -a words <"$cmdline" || true
    for word in "${words[@]}"; do
        if [[ $word == "$1="?* ]]; then
            printf '%s\n' "${word#*=}"
            return 0
        fi
    done
    return 1
}

# has_archiso_marker DEV FSTYPE UUID: DEV holds archiso's /boot/UUID.uuid. A
# DEV that is not mounted is mounted read-only on a temporary directory.
has_archiso_marker() {
    local dev=$1 fstype=$2 marker="boot/$3.uuid" mounted dir found=false
    mounted=$(findmnt -rno TARGET --source "$dev" 2>/dev/null) || mounted=
    if [[ -n $mounted ]]; then
        [[ -f ${mounted%%$'\n'*}/$marker ]] && return 0
        return 1
    fi
    dir=$(mktemp -d) || return 1
    if mount -t "$fstype" -o ro "$dev" "$dir" 2>/dev/null; then
        [[ -f $dir/$marker ]] && found=true
        umount "$dir" 2>/dev/null || true
    fi
    rmdir "$dir" 2>/dev/null || true
    $found
}

# live_medium: the device the live ISO booted from, or nothing. With
# copytoram (archiso's default when RAM allows) the medium is unmounted once
# the root image is in RAM, so look it up the way archiso's initramfs did.
live_medium() {
    local src dev_disk=${ARCHISO_DEV_DISK_DIR:-/dev/disk} uuid label name fstype
    src=$(findmnt -no SOURCE "${ARCHISO_RUN_DIR:-/run/archiso}/bootmnt" 2>/dev/null) || src=
    if [[ -n $src ]]; then
        printf '%s\n' "$src"
        return 0
    fi
    if src=$(archiso_param archisodevice); then
        printf '%s\n' "$src"
        return 0
    fi
    if uuid=$(archiso_param archisosearchuuid); then
        # A dd-written ISO has this as its ISO 9660 file system UUID.
        if [[ -e $dev_disk/by-uuid/$uuid ]]; then
            printf '%s\n' "$dev_disk/by-uuid/$uuid"
            return 0
        fi
        # Copied onto a stick, the ISO's files keep the marker file.
        while read -r name fstype; do
            [[ $fstype == vfat || $fstype == iso9660 ]] || continue
            if has_archiso_marker "$name" "$fstype" "$uuid"; then
                printf '%s\n' "$name"
                return 0
            fi
        done < <(lsblk -rpno NAME,FSTYPE 2>/dev/null || true)
    fi
    if label=$(archiso_param archisolabel) && [[ -e $dev_disk/by-label/$label ]]; then
        printf '%s\n' "$dev_disk/by-label/$label"
        return 0
    fi
    return 1
}

# The disk holding the live USB, so it is never offered as a target. The ISO
# may sit on the disk itself, a partition, or Ventoy's device-mapper node, so
# walk up the device chain to the whole disk. Every disk prompt asks, so the
# answer is found once and kept in LIVE_DISK.
LIVE_DISK=
LIVE_DISK_RESOLVED=false
resolve_live_disk() {
    $LIVE_DISK_RESOLVED && return 0
    local src
    LIVE_DISK=
    if src=$(live_medium); then
        LIVE_DISK=$(lsblk -nslpo NAME,TYPE "$src" 2>/dev/null |
            awk '$2 == "disk" { print $1; exit }') || true
    fi
    LIVE_DISK_RESOLVED=true
}

live_disk() {
    resolve_live_disk
    [[ -z $LIVE_DISK ]] || printf '%s\n' "$LIVE_DISK"
}

ram_gib() {
    awk '/^MemTotal:/ { printf "%d", ($2 + 1048575) / 1048576 }' /proc/meminfo
}

valid_disk() {
    resolve_live_disk
    [[ $1 != "$LIVE_DISK" ]] || return 1
    $DRY_RUN || [[ $(lsblk -dno TYPE "$1" 2>/dev/null) == disk ]]
}
valid_hostname() { [[ $1 =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; }
valid_user() { [[ $1 =~ ^[a-z_][a-z0-9_-]{0,31}$ && $1 != root ]]; }
valid_timezone() { [[ -f /usr/share/zoneinfo/$1 ]]; }
valid_profile() { [[ $1 == standard || $1 == lightweight || $1 == personal ]]; }
valid_yes_no() { [[ $1 == yes || $1 == no ]]; }
valid_number() { [[ $1 =~ ^[1-9][0-9]*$ ]]; }
valid_country() { [[ $1 =~ ^[A-Z]{2}$ ]]; }
valid_home() { [[ $1 == /* && $1 != / && $1 != *$'\n'* && $1 != *'|'* ]]; }

# valid_authorized_keys VALUE: one or more OpenSSH public key lines, blank
# lines allowed. A private key or anything else is refused.
valid_authorized_keys() {
    local line keys=0
    while IFS= read -r line; do
        [[ -z ${line//[[:space:]]/} ]] && continue
        [[ $line =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-[a-z0-9-]+|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+([[:space:]].*)?$ ]] ||
            return 1
        keys=$((keys + 1))
    done <<<"$1"
    ((keys > 0))
}

count_keys() { grep -c '[^[:space:]]' <<<"$1"; }

# ask VAR QUESTION DEFAULT CHECK: prompt unless VAR is already set.
ask() {
    local var=$1 question=$2 default=$3 check=$4 reply
    if [[ -n ${!var:-} ]]; then
        "$check" "${!var}" || die "$var=${!var} is not valid"
        return 0
    fi
    while true; do
        read -rp "$question${default:+ [$default]}: " reply </dev/tty
        reply=${reply:-$default}
        if "$check" "$reply"; then break; fi
        echo "  not valid, try again"
    done
    printf -v "$var" '%s' "$reply"
}

# ask_password VAR LABEL [FALLBACK_VAR]: empty input reuses FALLBACK_VAR.
ask_password() {
    local var=$1 label=$2 fallback=${3:-} first second
    if [[ -n ${!var:-} ]]; then return 0; fi
    while true; do
        read -rsp "$label: " first </dev/tty
        echo
        if [[ -z $first && -n $fallback ]]; then
            first=${!fallback}
            break
        fi
        read -rsp "Repeat: " second </dev/tty
        echo
        if [[ -n $first && $first == "$second" ]]; then break; fi
        echo "  empty or different, try again"
    done
    printf -v "$var" '%s' "$first"
}

preflight() {
    [[ $EUID -eq 0 ]] || die "run as root from the Arch live ISO"
    [[ -d /run/archiso ]] || die "this is not the Arch live ISO; nothing was changed"
    [[ -d /sys/firmware/efi/efivars ]] || die "booted in BIOS mode; reboot the USB in UEFI mode"
    curl -fsS --max-time 10 -o /dev/null https://archlinux.org ||
        die "no internet; for Wi-Fi run: iwctl station wlan0 connect <SSID>"
}

ask_questions() {
    say "Disks"
    lsblk -e 7,11 -o NAME,SIZE,TYPE,FSTYPE,LABEL,MODEL
    # Not in a subshell, so the answer is kept for every disk prompt.
    resolve_live_disk
    [[ -z $LIVE_DISK ]] || echo "(the live USB $LIVE_DISK is not an option)"
    echo

    ask ARCH_INSTALL_DISK "Disk to ERASE for Arch, e.g. /dev/nvme0n1" "" valid_disk
    ask ARCH_INSTALL_HOSTNAME "Hostname" "arch" valid_hostname
    ask ARCH_INSTALL_USER "User name" "" valid_user
    ARCH_INSTALL_HOME="${ARCH_INSTALL_HOME:-/home/$ARCH_INSTALL_USER}"
    valid_home "$ARCH_INSTALL_HOME" || die "ARCH_INSTALL_HOME must be an absolute home directory"
    ask_password ARCH_INSTALL_PASSWORD "Password for $ARCH_INSTALL_USER (also used for sudo)"
    ask ARCH_INSTALL_ENCRYPT "Encrypt the disk with LUKS? (yes/no)" "yes" valid_yes_no
    if [[ $ARCH_INSTALL_ENCRYPT == yes ]]; then
        ask_password ARCH_INSTALL_LUKS_PASSWORD \
            "Disk password, asked at every boot (Enter = same as login)" ARCH_INSTALL_PASSWORD
    fi
    ask ARCH_INSTALL_TIMEZONE "Time zone" "America/New_York" valid_timezone
    ask ARCH_INSTALL_PROFILE "Dotfiles profile (standard/lightweight/personal)" "standard" valid_profile
    # Swap as large as RAM so hibernate always fits.
    ARCH_INSTALL_SWAP_GIB=${ARCH_INSTALL_SWAP_GIB:-$(ram_gib)}
    valid_number "$ARCH_INSTALL_SWAP_GIB" || die "ARCH_INSTALL_SWAP_GIB=$ARCH_INSTALL_SWAP_GIB is not valid"
    # Wi-Fi regulatory region (ISO 3166 alpha-2). Never asked for.
    ARCH_INSTALL_WIFI_COUNTRY=${ARCH_INSTALL_WIFI_COUNTRY:-US}
    valid_country "${ARCH_INSTALL_WIFI_COUNTRY^^}" ||
        die "ARCH_INSTALL_WIFI_COUNTRY=$ARCH_INSTALL_WIFI_COUNTRY is not valid (two letters, e.g. US)"
    ARCH_INSTALL_WIFI_COUNTRY=${ARCH_INSTALL_WIFI_COUNTRY^^}
    # Never asked for: only a remote installer passes it. The value is not
    # echoed, since a mistake could be a private key.
    if [[ -n ${ARCH_INSTALL_AUTHORIZED_KEYS:-} ]]; then
        valid_authorized_keys "$ARCH_INSTALL_AUTHORIZED_KEYS" ||
            die "ARCH_INSTALL_AUTHORIZED_KEYS must be OpenSSH public key lines (ssh-ed25519, ssh-rsa, ecdsa-sha2-*, sk-*)"
    fi
}

detect_hardware() {
    UCODE=$(ucode_package "$(grep -m1 '^vendor_id' /proc/cpuinfo || true)")
    GPU_PACKAGES=$(gpu_packages "$(lspci -n 2>/dev/null || true)")
}

show_plan_and_confirm() {
    local disk=$ARCH_INSTALL_DISK about
    about=$(lsblk -dno SIZE,MODEL "$disk" 2>/dev/null | xargs) || about="not found"
    say "Plan"
    cat <<EOF
  Disk:      $disk  ($about) -> ERASED
  Layout:    1 GiB EFI at /boot, rest btrfs: ${SUBVOLUMES[*]%%:*}
  Encrypt:   $ARCH_INSTALL_ENCRYPT
  Swap:      ${ARCH_INSTALL_SWAP_GIB} GiB swap file (hibernate)
  Host/user: $ARCH_INSTALL_HOSTNAME / $ARCH_INSTALL_USER (root is locked; use sudo)
  Time zone: $ARCH_INSTALL_TIMEZONE
  Hardware:  ${UCODE:-no microcode} ${GPU_PACKAGES:-(no GPU driver detected; mesa only)}
  Boot:      GRUB, with Windows or other systems found by os-prober
  Power:     the lid and idle hibernate; suspend is off. Wi-Fi region $ARCH_INSTALL_WIFI_COUNTRY
  Then:      first login on tty1 runs ./install.sh --install-profile $ARCH_INSTALL_PROFILE --yes
EOF
    if [[ -n ${ARCH_INSTALL_AUTHORIZED_KEYS:-} ]]; then
        local keys
        keys=$(count_keys "$ARCH_INSTALL_AUTHORIZED_KEYS")
        printf '  SSH:       key login for %s (%s key%s); passwords off\n' \
            "$ARCH_INSTALL_USER" "$keys" "$( ((keys == 1)) || echo s)"
    fi
    if lsblk -no FSTYPE "$disk" 2>/dev/null | grep -qiE 'ntfs|bitlocker'; then
        echo
        echo "  !! $disk has Windows (NTFS/BitLocker) partitions. They will be destroyed."
    fi
    echo
    $DRY_RUN && return 0
    if [[ ${ARCH_INSTALL_CONFIRM:-} == "$disk" ]]; then return 0; fi
    local reply
    read -rp "Type the disk name (${disk#/dev/}) to erase it and install: " reply </dev/tty
    [[ $reply == "$disk" || $reply == "${disk#/dev/}" ]] || die "not confirmed; nothing was changed"
}

prepare_live_system() {
    say "Preparing the live system"
    # A rerun after a failure starts from a clean slate. A dry run skips this:
    # it inspects the machine it runs on, which may itself use cryptroot.
    if ! $DRY_RUN; then
        if mountpoint -q "$TARGET"; then umount -R "$TARGET"; fi
        if [[ -e /dev/mapper/$MAPPER ]]; then cryptsetup close "$MAPPER"; fi
    fi
    run timeout 120 bash -c 'until systemctl -q is-active pacman-init.service; do sleep 1; done'
    # pacman's signature checks fail when the clock is far off.
    run timedatectl set-ntp true
    # shellcheck disable=SC2016 # expanded by the inner bash on each try
    run timeout 60 bash -c 'until [[ $(timedatectl show -p NTPSynchronized --value) == yes ]]; do sleep 1; done' ||
        echo "warning: the clock is not synchronized yet; continuing"
    run sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
    run pacman -Sy --needed --noconfirm archlinux-keyring
}

partition_disk() {
    local disk=$ARCH_INSTALL_DISK root_type=8304
    [[ $ARCH_INSTALL_ENCRYPT == yes ]] && root_type=8309
    say "Partitioning $disk"
    if ! $DRY_RUN && lsblk -no MOUNTPOINTS "$disk" | grep -q .; then
        die "$disk has mounted partitions; unmount them first"
    fi
    run wipefs -af "$disk"
    run sgdisk --zap-all "$disk"
    run sgdisk -n 1:0:+1G -t 1:ef00 -c 1:EFI -n "2:0:0" -t "2:$root_type" -c 2:arch "$disk"
    run partprobe "$disk"
    run udevadm settle
    ESP=$(part_path "$disk" 1)
    ROOT_PART=$(part_path "$disk" 2)
    ROOT_DEV=$ROOT_PART
}

make_filesystems() {
    say "Creating file systems"
    if [[ $ARCH_INSTALL_ENCRYPT == yes ]]; then
        run_secret "$ARCH_INSTALL_LUKS_PASSWORD" \
            cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$ROOT_PART"
        # --persistent stores allow-discards in the header, so TRIM works at boot too.
        run_secret "$ARCH_INSTALL_LUKS_PASSWORD" \
            cryptsetup open --allow-discards --persistent --key-file=- "$ROOT_PART" "$MAPPER"
        ROOT_DEV=/dev/mapper/$MAPPER
    fi
    run mkfs.fat -F 32 -n EFI "$ESP"
    run mkfs.btrfs -f -L arch "$ROOT_DEV"

    local entry subvol mountpoint
    run mount "$ROOT_DEV" "$TARGET"
    for entry in "${SUBVOLUMES[@]}"; do
        run btrfs subvolume create "$TARGET/${entry%%:*}"
    done
    run umount "$TARGET"
    for entry in "${SUBVOLUMES[@]}"; do
        subvol=${entry%%:*}
        mountpoint=${entry#*:}
        run mount --mkdir -o "$MOUNT_OPTS,subvol=$subvol" "$ROOT_DEV" "$TARGET${mountpoint%/}"
    done
    run mount --mkdir "$ESP" "$TARGET/boot"
    run btrfs filesystem mkswapfile --size "${ARCH_INSTALL_SWAP_GIB}g" --uuid clear "$TARGET/swap/swapfile"
}

install_packages() {
    say "Installing packages"
    local -a packages=("${BASE_PACKAGES[@]}")
    # Unquoted on purpose: both hold space-separated package names.
    # shellcheck disable=SC2206
    packages+=($UCODE $GPU_PACKAGES)
    run pacstrap -K "$TARGET" "${packages[@]}"
    run sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' "$TARGET/etc/pacman.conf"
    run_sh "genfstab -U $TARGET | sed -E 's/,subvolid=[0-9]+//' >>$TARGET/etc/fstab"
    run_sh "printf '/swap/swapfile none swap defaults 0 0\n' >>$TARGET/etc/fstab"
}

configure_system() {
    local user=$ARCH_INSTALL_USER home=$ARCH_INSTALL_HOME
    say "Configuring the new system"
    in_target ln -sf "/usr/share/zoneinfo/$ARCH_INSTALL_TIMEZONE" /etc/localtime
    in_target hwclock --systohc
    run sed -i -E 's/^#((en_US|zh_CN)\.UTF-8 UTF-8)/\1/' "$TARGET/etc/locale.gen"
    in_target locale-gen
    write_file /etc/locale.conf 644 <<<"LANG=en_US.UTF-8"
    write_file /etc/vconsole.conf 644 <<<"KEYMAP=us"
    write_file /etc/hostname 644 <<<"$ARCH_INSTALL_HOSTNAME"

    in_target useradd -m -d "$home" -G wheel -s /usr/bin/zsh "$user"
    run_secret "$user:$ARCH_INSTALL_PASSWORD" arch-chroot "$TARGET" chpasswd
    in_target passwd -l root
    write_file /etc/sudoers.d/10-wheel 440 <<<"%wheel ALL=(ALL:ALL) ALL"

    # nowatchdog on the kernel line does not stop these drivers from loading.
    write_file /etc/modprobe.d/nowatchdog.conf 644 <<'EOF'
blacklist iTCO_wdt
blacklist sp5100_tco
EOF
    # Sleep means hibernate: IdleFlow and the power menu hibernate, and so
    # does the lid. Suspend is off, because an NVIDIA laptop on s2idle may
    # never wake (docs/INSTALL.md); remove this file once a machine passes.
    write_file /etc/systemd/logind.conf.d/10-lid.conf 644 <<'EOF'
[Login]
HandleLidSwitch=hibernate
HandleLidSwitchExternalPower=hibernate
EOF
    write_file /etc/systemd/sleep.conf.d/10-no-suspend.conf 644 <<'EOF'
[Sleep]
AllowSuspend=no
AllowSuspendThenHibernate=no
AllowHybridSleep=no
EOF
    # Without a region the kernel stays on the world domain (fewer channels,
    # lower power).
    run sed -i "s/^#WIRELESS_REGDOM=\"$ARCH_INSTALL_WIFI_COUNTRY\"/WIRELESS_REGDOM=\"$ARCH_INSTALL_WIFI_COUNTRY\"/" \
        "$TARGET/etc/conf.d/wireless-regdom"
    if [[ $ARCH_INSTALL_ENCRYPT == yes ]]; then
        write_file /etc/mkinitcpio.conf.d/10-encrypt.conf 644 <<'EOF'
HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck)
EOF
    fi
    in_target mkinitcpio -P

    # snapper create-config would make its own nested .snapshots; @snapshots
    # is already mounted there, so only the config files are needed.
    run install -Dm640 "$TARGET/usr/share/snapper/config-templates/default" "$TARGET/etc/snapper/configs/root"
    run sed -i 's/^SNAPPER_CONFIGS=.*/SNAPPER_CONFIGS="root"/' "$TARGET/etc/conf.d/snapper"
    run chmod 750 "$TARGET/.snapshots"

    # Enabled by the first-boot script, once niri is installed.
    write_file /etc/greetd/config.toml 644 <<'EOF'
[terminal]
vt = 1

[default_session]
command = "tuigreet --time --remember --remember-session --sessions /usr/share/wayland-sessions --cmd niri-session"
user = "greeter"
EOF
    # Unlock gnome-keyring with the login password; without this every app
    # that stores a secret asks for a separate "Default Keyring" password.
    run_sh "printf 'auth       optional     pam_gnome_keyring.so\nsession    optional     pam_gnome_keyring.so auto_start\n' >>$TARGET/etc/pam.d/greetd"
    in_target systemctl enable NetworkManager.service bluetooth.service systemd-timesyncd.service \
        snapper-timeline.timer snapper-cleanup.timer grub-btrfsd.service paccache.timer

    in_target git clone "$DOTFILES_REPO" "$home/Projects/dotfiles"
    in_target git -C "$home/Projects/dotfiles" remote set-url --push origin "$DOTFILES_PUSH_URL"
    write_first_boot
    local -a owned=("$home/Projects" "$home/.dotfiles-first-boot" "$home/.zprofile")
    if [[ -n ${ARCH_INSTALL_AUTHORIZED_KEYS:-} ]]; then
        configure_ssh_keys
        owned+=("$home/.ssh")
    fi
    in_target chown -R "$user:$user" "${owned[@]}"
}

# Key-only SSH for the new user, so a remote installer can reach the system
# after the reboot. The drop-in sorts before Arch's 99-archlinux.conf, and
# sshd keeps the first value it reads.
configure_ssh_keys() {
    local home=$ARCH_INSTALL_HOME
    run install -d -m 700 "$TARGET$home/.ssh"
    write_file "$home/.ssh/authorized_keys" 600 <<<"$ARCH_INSTALL_AUTHORIZED_KEYS"
    write_file /etc/ssh/sshd_config.d/10-dotfiles-keys-only.conf 644 <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
    in_target systemctl enable sshd.service
}

write_first_boot() {
    local home=$ARCH_INSTALL_HOME
    {
        echo '#!/usr/bin/env bash'
        echo '# Written by arch-install.sh. Runs on the first tty1 login: installs the'
        echo '# dotfiles, turns on the greetd login screen, then removes itself.'
        echo "profile=$ARCH_INSTALL_PROFILE"
        cat <<'EOF'
set -uo pipefail

until nm-online -q -t 15; do
    echo "No network yet. Pick a connection in nmtui, then quit it."
    read -rp "Press Enter to open nmtui. " _
    nmtui
done

if ! "$HOME/Projects/dotfiles/install.sh" --install-profile "$profile" --yes; then
    echo "install.sh failed; it runs again at the next tty1 login."
    echo "To stop that: rm ~/.dotfiles-first-boot"
    exit 1
fi
# Again from the running system, in case the chroot missed another disk.
sudo grub-mkconfig -o /boot/grub/grub.cfg
sudo systemctl enable greetd.service
rm -f "$HOME/.dotfiles-first-boot"
read -rp "Done. Press Enter to reboot into the login screen. " _
sudo systemctl reboot
EOF
    } | write_file "$home/.dotfiles-first-boot" 755
    # Any zsh startup file also skips zsh's new-user wizard. install.sh
    # replaces this with the managed ~/.zprofile, which keeps the same hook.
    write_file "$home/.zprofile" 644 <<'EOF'
if [[ -o interactive && $TTY == /dev/tty1 && -x "$HOME/.dotfiles-first-boot" ]]; then
  "$HOME/.dotfiles-first-boot"
fi
EOF
}

install_bootloader() {
    local cmdline="${ARCH_INSTALL_KERNEL_ARGS:-}"
    say "Installing GRUB"
    if [[ $ARCH_INSTALL_ENCRYPT == yes ]]; then
        # No timeouts: the passphrase prompt would otherwise drop to an
        # emergency shell (root is locked) after 90 s without an answer.
        cmdline="rd.luks.name=$(uuid_of "$ROOT_PART")=$MAPPER rd.luks.options=timeout=0 rootflags=x-systemd.device-timeout=0${cmdline:+ $cmdline}"
    fi
    run sed -i -E \
        -e 's/^#?GRUB_DISABLE_OS_PROBER=.*/GRUB_DISABLE_OS_PROBER=false/' \
        -e 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet nowatchdog"/' \
        -e "s|^GRUB_CMDLINE_LINUX=.*|GRUB_CMDLINE_LINUX=\"$cmdline\"|" \
        "$TARGET/etc/default/grub"
    # GRUB 2.16 lists every firmware boot option; the firmware menu (F12)
    # already does that.
    run_sh "grep -q '^#*GRUB_DISABLE_BOOTNEXT=' $TARGET/etc/default/grub && sed -i -E 's/^#*GRUB_DISABLE_BOOTNEXT=.*/GRUB_DISABLE_BOOTNEXT=true/' $TARGET/etc/default/grub || printf 'GRUB_DISABLE_BOOTNEXT=true\\n' >>$TARGET/etc/default/grub"
    in_target grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB
    # Fallback path for firmware that forgets the boot entry.
    in_target grub-install --target=x86_64-efi --efi-directory=/boot --removable
    in_target snapper --no-dbus -c root create --description "fresh install"
    in_target grub-mkconfig -o /boot/grub/grub.cfg
}

finish() {
    say "Unmounting"
    run umount -R "$TARGET"
    if [[ $ARCH_INSTALL_ENCRYPT == yes ]]; then run cryptsetup close "$MAPPER"; fi
    say "Done"
    cat <<EOF
  Remove the USB stick and reboot. Log in on tty1 as $ARCH_INSTALL_USER;
  the dotfiles install starts by itself and reboots into the login screen.
EOF
    $DRY_RUN && return 0
    ask ARCH_INSTALL_REBOOT "Reboot now? (yes/no)" "yes" valid_yes_no
    if [[ $ARCH_INSTALL_REBOOT == yes ]]; then reboot; fi
}

usage() {
    sed -n '2,12s/^# \{0,1\}//p' "$0"
}

main() {
    case ${1:-} in
        --dry-run) DRY_RUN=true ;;
        -h | --help)
            usage
            return 0
            ;;
        "") ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
    $DRY_RUN || preflight
    trap 'echo "error: failed at line $LINENO: $BASH_COMMAND" >&2; echo "Rerun the script to start over." >&2' ERR
    ask_questions
    detect_hardware
    show_plan_and_confirm
    prepare_live_system
    partition_disk
    make_filesystems
    install_packages
    configure_system
    install_bootloader
    finish
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
