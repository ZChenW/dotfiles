#!/usr/bin/env bash

set -euo pipefail
# Each fixture supplies its own HOME; its XDG defaults must follow that HOME.
unset XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
INSTALLER="$REPO_ROOT/bootstrap/arch-install.sh"

# shellcheck source=bootstrap/arch-install.sh
source "$INSTALLER"

expect_eq() {
    if [[ "$1" != "$2" ]]; then
        echo "Expected '$2', got '$1'" >&2
        exit 1
    fi
}

expect_contains() {
    if [[ "$1" != *"$2"* ]]; then
        echo "Expected output to contain: $2" >&2
        exit 1
    fi
}

expect_absent() {
    if [[ "$1" == *"$2"* ]]; then
        echo "Expected output not to contain: $2" >&2
        exit 1
    fi
}

dry_run() {
    env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:?}" \
        ARCH_INSTALL_HOSTNAME=newbox \
        ARCH_INSTALL_USER=tester \
        ARCH_INSTALL_PASSWORD='login secret' \
        ARCH_INSTALL_TIMEZONE=America/New_York \
        ARCH_INSTALL_PROFILE=lightweight \
        ARCH_INSTALL_SWAP_GIB=8 \
        "$@" bash "$INSTALLER" --dry-run 2>&1
}

echo "==> test 1: partition paths"
expect_eq "$(part_path /dev/sda 1)" /dev/sda1
expect_eq "$(part_path /dev/nvme0n1 2)" /dev/nvme0n1p2
expect_eq "$(part_path /dev/mmcblk0 1)" /dev/mmcblk0p1

echo "==> test 2: microcode follows the CPU vendor"
expect_eq "$(ucode_package 'vendor_id	: GenuineIntel')" intel-ucode
expect_eq "$(ucode_package 'vendor_id	: AuthenticAMD')" amd-ucode
expect_eq "$(ucode_package '')" ""

echo "==> test 3: GPU drivers follow lspci"
hybrid=$'00:02.0 0300: 8086:a7a0 (rev 04)\n01:00.0 0300: 10de:2860 (rev a1)\n00:1f.3 0403: 8086:51ca'
expect_eq "$(gpu_packages "$hybrid")" \
    "nvidia-open nvidia-utils lib32-nvidia-utils vulkan-intel lib32-vulkan-intel intel-media-driver nvidia-prime"
expect_eq "$(gpu_packages '03:00.0 0300: 1002:744c (rev c8)')" "vulkan-radeon lib32-vulkan-radeon"
expect_eq "$(gpu_packages '00:01.0 0300: 1234:1111 (rev 02)')" ""
# An Intel audio device alone is not a GPU.
expect_eq "$(gpu_packages '00:1f.3 0403: 8086:51ca')" ""

echo "==> test 4: the live USB is found behind Ventoy and never offered"
findmnt() { echo /dev/mapper/ventoy; }
lsblk() { printf '%s\n' '/dev/mapper/ventoy dm' '/dev/sdb1 part' '/dev/sdb disk'; }
expect_eq "$(live_disk)" /dev/sdb
DRY_RUN=true
if valid_disk /dev/sdb; then
    echo "Expected the live USB to be rejected as a target" >&2
    exit 1
fi
valid_disk /dev/nvme0n1
DRY_RUN=false
unset -f findmnt lsblk
LIVE_DISK_RESOLVED=false

fixture_dir="$(mktemp -d)"
trap 'rm -rf "$fixture_dir"' EXIT
archiso_uuid=2026-12-01-16-10-24-00
mount_log="$fixture_dir/mount.log"
ARCHISO_DEV_DISK_DIR="$fixture_dir/dev-disk"
ARCHISO_CMDLINE_FILE="$fixture_dir/cmdline"
ARCHISO_RUN_DIR="$fixture_dir/run-archiso"
mkdir -p "$ARCHISO_DEV_DISK_DIR/by-uuid" "$ARCHISO_DEV_DISK_DIR/by-label"
copytoram_cmdline="initrd=\\arch\\boot\\x86_64\\initramfs-linux.img archisobasedir=arch archisosearchuuid=$archiso_uuid"

# Stubs for a machine with a Windows disk, a btrfs disk and the stick on sda.
lsblk() {
    case "$*" in
        "-rpno NAME,FSTYPE")
            printf '%s\n' '/dev/nvme0n1p1 vfat' '/dev/nvme0n1p3 ntfs' \
                '/dev/nvme1n1p2 btrfs' '/dev/zram0 ' '/dev/sda1 vfat'
            ;;
        "-nslpo NAME,TYPE /dev/sda1" | "-nslpo NAME,TYPE $ARCHISO_DEV_DISK_DIR/"*)
            printf '%s\n' '/dev/sda1 part' '/dev/sda disk'
            ;;
        "-nslpo NAME,TYPE /dev/sr0")
            printf '%s\n' '/dev/sr0 rom'
            ;;
        *)
            return 1
            ;;
    esac
}
# mount -t TYPE -o ro DEV DIR; only sda1 carries the archiso marker file.
mount() {
    local dev="${*: -2:1}" dir="${*: -1}"
    printf 'mount %s\n' "$*" >>"$mount_log"
    if [[ $dev == /dev/sda1 ]]; then
        mkdir -p "$dir/boot"
        : >"$dir/boot/$archiso_uuid.uuid"
    fi
}
umount() {
    printf 'umount %s\n' "$1" >>"$mount_log"
    rm -rf "${1:?}/boot"
}
reset_live_disk() {
    LIVE_DISK_RESOLVED=false
    LIVE_DISK=
    rm -f "$mount_log" "$ARCHISO_DEV_DISK_DIR"/by-uuid/* "$ARCHISO_DEV_DISK_DIR"/by-label/*
    : >"$mount_log"
}

echo "==> test 4b: a mounted bootmnt wins over the kernel command line"
reset_live_disk
findmnt() { [[ $* == "-no SOURCE $ARCHISO_RUN_DIR/bootmnt" ]] && echo /dev/sda1; }
printf 'archisodevice=/dev/sr0 archisosearchuuid=%s\n' "$archiso_uuid" >"$ARCHISO_CMDLINE_FILE"
expect_eq "$(live_disk)" /dev/sda
expect_eq "$(<"$mount_log")" ""

echo "==> test 4c: copytoram with a dd-written ISO is found by filesystem UUID"
reset_live_disk
findmnt() { return 1; }
printf '%s\n' "$copytoram_cmdline" >"$ARCHISO_CMDLINE_FILE"
: >"$ARCHISO_DEV_DISK_DIR/by-uuid/$archiso_uuid"
expect_eq "$(live_disk)" /dev/sda
expect_eq "$(<"$mount_log")" ""

echo "==> test 4d: copytoram from a FAT copy is found by its UUID marker file"
reset_live_disk
DRY_RUN=true
if valid_disk /dev/sda; then
    echo "Expected the live USB found through its marker file to be rejected" >&2
    exit 1
fi
expect_eq "$LIVE_DISK" /dev/sda
mounts_after_first_prompt="$(grep -c '^mount ' "$mount_log")"
valid_disk /dev/nvme0n1
valid_disk /dev/nvme1n1
expect_eq "$(grep -c '^mount ' "$mount_log")" "$mounts_after_first_prompt"
DRY_RUN=false
expect_contains "$(<"$mount_log")" "mount -t vfat -o ro /dev/sda1 "
expect_absent "$(<"$mount_log")" "ntfs"
expect_absent "$(<"$mount_log")" "btrfs"
expect_absent "$(<"$mount_log")" "zram"
expect_eq "$(grep -c '^mount ' "$mount_log")" "$(grep -c '^umount ' "$mount_log")"
while read -r _ mounted_dir; do
    if [[ -e $mounted_dir ]]; then
        echo "Temporary mount directory was left behind: $mounted_dir" >&2
        exit 1
    fi
done < <(grep '^umount ' "$mount_log")

echo "==> test 4e: an already mounted stick is checked where it is mounted"
reset_live_disk
mkdir -p "$fixture_dir/automount/boot"
: >"$fixture_dir/automount/boot/$archiso_uuid.uuid"
findmnt() { [[ $* == "-rno TARGET --source /dev/sda1" ]] && echo "$fixture_dir/automount"; }
expect_eq "$(live_disk)" /dev/sda
expect_absent "$(<"$mount_log")" "/dev/sda1"
findmnt() { return 1; }

echo "==> test 4f: archisodevice and archisolabel name the medium too"
reset_live_disk
printf 'archisobasedir=arch archisodevice=/dev/sda1\n' >"$ARCHISO_CMDLINE_FILE"
expect_eq "$(live_disk)" /dev/sda
reset_live_disk
printf 'archisobasedir=arch archisolabel=ARCH_202612\n' >"$ARCHISO_CMDLINE_FILE"
: >"$ARCHISO_DEV_DISK_DIR/by-label/ARCH_202612"
expect_eq "$(live_disk)" /dev/sda

echo "==> test 4g: nothing found means no disk is held back"
reset_live_disk
printf 'BOOT_IMAGE=/vmlinuz-linux root=UUID=1234 rw quiet\n' >"$ARCHISO_CMDLINE_FILE"
expect_eq "$(live_disk)" ""
reset_live_disk
printf 'archisosearchuuid=1999-01-01-00-00-00-00\n' >"$ARCHISO_CMDLINE_FILE"
expect_eq "$(live_disk)" ""
DRY_RUN=true
valid_disk /dev/sda
DRY_RUN=false
reset_live_disk
rm -f "$ARCHISO_CMDLINE_FILE"
expect_eq "$(live_disk)" ""
unset -f findmnt lsblk mount umount
unset ARCHISO_DEV_DISK_DIR ARCHISO_CMDLINE_FILE ARCHISO_RUN_DIR
LIVE_DISK_RESOLVED=false

echo "==> test 5: plain install on a SATA disk"
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no)"
expect_contains "$out" "sgdisk -n 1:0:+1G -t 1:ef00 -c 1:EFI -n 2:0:0 -t 2:8304 -c 2:arch /dev/sdz"
expect_contains "$out" "mkfs.fat -F 32 -n EFI /dev/sdz1"
expect_contains "$out" "mkfs.btrfs -f -L arch /dev/sdz2"
expect_contains "$out" "btrfs filesystem mkswapfile --size 8g"
# os-prober needs grub-mount, and grub-mount needs fuse3, to find Windows.
expect_contains "$out" " os-prober fuse3 "
# The clone's push URL is SSH.
expect_contains "$out" " openssh "
expect_contains "$out" "timedatectl set-ntp true"
expect_contains "$out" "blacklist sp5100_tco"
expect_contains "$out" "paccache.timer"
expect_contains "$out" "pam_gnome_keyring.so auto_start"
expect_contains "$out" "sudo grub-mkconfig -o /boot/grub/grub.cfg"
expect_contains "$out" 'GRUB_CMDLINE_LINUX=\"\"'
expect_contains "$out" "profile=lightweight"
expect_absent "$out" "cryptsetup"
expect_absent "$out" "sd-encrypt"
expect_absent "$out" "error:"
# Without ARCH_INSTALL_AUTHORIZED_KEYS nothing about SSH login changes.
expect_absent "$out" "SSH:"
expect_absent "$out" "authorized_keys"
expect_absent "$out" "sshd"

echo "==> test 6: encrypted install hides both passwords"
out="$(dry_run ARCH_INSTALL_DISK=/dev/nvme7n1 ARCH_INSTALL_ENCRYPT=yes ARCH_INSTALL_LUKS_PASSWORD='disk secret')"
expect_contains "$out" "cryptsetup luksFormat --type luks2 --batch-mode --key-file=- /dev/nvme7n1p2 <<< [hidden]"
expect_contains "$out" "mkfs.btrfs -f -L arch /dev/mapper/cryptroot"
expect_contains "$out" "block sd-encrypt filesystems"
expect_contains "$out" 'rd.luks.name=UUID-OF-nvme7n1p2=cryptroot\ rd.luks.options=timeout=0\ rootflags=x-systemd.device-timeout=0'
expect_contains "$out" "chpasswd <<< [hidden]"
expect_absent "$out" "login secret"
expect_absent "$out" "disk secret"

echo "==> test 7: a bad preset answer stops before any command"
if out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no ARCH_INSTALL_USER=Root)"; then
    echo "Expected an invalid user name to fail" >&2
    exit 1
fi
expect_contains "$out" "ARCH_INSTALL_USER=Root is not valid"
expect_absent "$out" "+ "

echo "==> test 8: unknown option"
if bash "$INSTALLER" --wipe-everything >/dev/null 2>&1; then
    echo "Expected an unknown option to fail" >&2
    exit 1
fi

echo "==> test 9: a nonstandard home is passed to useradd and first boot"
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no ARCH_INSTALL_HOME=/srv/people/tester)"
expect_contains "$out" 'useradd -m -d /srv/people/tester'
expect_contains "$out" '/srv/people/tester/Projects/dotfiles'
expect_contains "$out" '/srv/people/tester/.dotfiles-first-boot'
expect_absent "$out" '/home/tester'

echo "==> test 10: every dotfiles installation profile is accepted"
for profile in standard lightweight personal; do
    if ! valid_profile "$profile"; then
        echo "Expected installation profile to be valid: $profile" >&2
        exit 1
    fi
done
if valid_profile workstation; then
    echo "Expected an unknown installation profile to be rejected" >&2
    exit 1
fi
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no ARCH_INSTALL_PROFILE=personal)"
expect_contains "$out" "profile=personal"
expect_contains "$out" "install.sh --install-profile personal --yes"

echo "==> test 11: only OpenSSH public key lines are accepted as authorized keys"
for keys in \
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKey me@laptop" \
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQ" \
    "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTY" \
    "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29t" \
    "sk-ecdsa-sha2-nistp256@openssh.com AAAAInNrLWVjZHNh" \
    $'ssh-ed25519 AAAAone a@b\n\nssh-rsa AAAAtwo c@d\n'; do
    if ! valid_authorized_keys "$keys"; then
        echo "Expected public keys to be accepted: $keys" >&2
        exit 1
    fi
done
for keys in \
    "hello" \
    "-----BEGIN OPENSSH PRIVATE KEY-----" \
    $'ssh-ed25519 AAAAone a@b\nnot a key' \
    "ssh-ed25519" \
    $'\n\n'; do
    if valid_authorized_keys "$keys"; then
        echo "Expected a non-public-key value to be rejected: $keys" >&2
        exit 1
    fi
done

echo "==> test 12: a bad ARCH_INSTALL_AUTHORIZED_KEYS stops before any command"
if out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no \
    ARCH_INSTALL_AUTHORIZED_KEYS='-----BEGIN OPENSSH PRIVATE KEY-----')"; then
    echo "Expected a private key to be rejected" >&2
    exit 1
fi
expect_contains "$out" "ARCH_INSTALL_AUTHORIZED_KEYS"
expect_absent "$out" "+ "
expect_absent "$out" "PRIVATE KEY"

echo "==> test 13: authorized keys give key-only SSH login after reboot"
keys=$'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOne one@host\nssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQTwo two@host'
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no ARCH_INSTALL_AUTHORIZED_KEYS="$keys")"
expect_contains "$out" "SSH:       key login for tester (2 keys); passwords off"
expect_contains "$out" "+ install -d -m 700 /mnt/home/tester/.ssh"
expect_contains "$out" "+ write /mnt/home/tester/.ssh/authorized_keys (mode 600)"
expect_contains "$out" "    | ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOne one@host"
expect_contains "$out" "    | ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQTwo two@host"
expect_contains "$out" "+ write /mnt/etc/ssh/sshd_config.d/10-dotfiles-keys-only.conf (mode 644)"
expect_contains "$out" "    | PasswordAuthentication no"
expect_contains "$out" "    | KbdInteractiveAuthentication no"
expect_contains "$out" "    | PermitRootLogin no"
expect_contains "$out" "+ arch-chroot /mnt systemctl enable sshd.service"
expect_contains "$out" "chown -R tester:tester /home/tester/Projects /home/tester/.dotfiles-first-boot /home/tester/.zprofile /home/tester/.ssh"
expect_absent "$out" "login secret"

out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no \
    ARCH_INSTALL_AUTHORIZED_KEYS="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOne one@host")"
expect_contains "$out" "SSH:       key login for tester (1 key); passwords off"

echo "==> test 14: audio, Wi-Fi region, lid and sleep policy, boot menu"
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no)"
# PipeWire wants RealtimeKit; the kernel wants a regulatory database.
expect_contains "$out" " rtkit "
expect_contains "$out" " wireless-regdb "
expect_contains "$out" 's/\^#WIRELESS_REGDOM=\"US\"/WIRELESS_REGDOM=\"US\"/'
expect_contains "$out" "+ write /mnt/etc/systemd/logind.conf.d/10-lid.conf (mode 644)"
expect_contains "$out" "    | HandleLidSwitch=hibernate"
expect_contains "$out" "    | HandleLidSwitchExternalPower=hibernate"
expect_contains "$out" "+ write /mnt/etc/systemd/sleep.conf.d/10-no-suspend.conf (mode 644)"
expect_contains "$out" "    | AllowSuspend=no"
expect_contains "$out" "    | AllowSuspendThenHibernate=no"
expect_contains "$out" "    | AllowHybridSleep=no"
expect_contains "$out" "GRUB_DISABLE_BOOTNEXT=true"
# Unencrypted: nothing to wait for, so no LUKS timeout options.
expect_absent "$out" "rd.luks.options"
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no ARCH_INSTALL_WIFI_COUNTRY=de)"
expect_contains "$out" 's/\^#WIRELESS_REGDOM=\"DE\"/WIRELESS_REGDOM=\"DE\"/'
if out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no ARCH_INSTALL_WIFI_COUNTRY=USA)"; then
    echo "a three-letter Wi-Fi country must be rejected" >&2
    exit 1
fi
expect_contains "$out" "ARCH_INSTALL_WIFI_COUNTRY=USA is not valid"

echo "==> test 15: first boot keeps its hook in the managed .zprofile"
out="$(dry_run ARCH_INSTALL_DISK=/dev/sdz ARCH_INSTALL_ENCRYPT=no)"
# shellcheck disable=SC2016 # the literal zsh text
expect_contains "$out" '-o interactive && $TTY == /dev/tty1'
expect_absent "$out" "sed -i '/dotfiles-first-boot/d'"

echo "All arch-install tests passed."
