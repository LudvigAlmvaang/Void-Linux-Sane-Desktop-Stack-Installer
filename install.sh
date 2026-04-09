#!/bin/bash
set -e

========================================

Void Linux: Sane Desktop Stack Installer

========================================

===== USER INPUT =====

read -p "Enter username: " USER_NAME
read -s -p "Enter password for $USER_NAME: " USER_PASS
echo
read -s -p "Enter root password: " ROOT_PASS
echo

===== DISK SELECTION =====

echo "== Available disks =="
lsblk -d -n -o NAME,SIZE,TYPE | grep disk
echo ""
read -p "Enter disk to use (e.g., sda, nvme0n1): " DISK_INPUT
DISK="/dev/$DISK_INPUT"

if [ ! -b "$DISK" ]; then
    echo "Error: $DISK is not a valid block device"
    exit 1
fi

echo ""
echo "WARNING: All data on $DISK will be PERMANENTLY DELETED"
lsblk "$DISK"
echo ""
read -p "Type 'yes' to confirm disk selection: " CONFIRM

if [ "$CONFIRM" != "yes" ]; then
    echo "Installation cancelled"
    exit 1
fi

echo "== Wiping disk =="
wipefs -a $DISK

parted -s $DISK mklabel gpt
parted -s $DISK mkpart ESP fat32 1MiB 513MiB
parted -s $DISK set 1 esp on
parted -s $DISK mkpart primary 513MiB 100%

EFI="${DISK}1"
ROOT="${DISK}2"

echo "== Formatting partitions =="
mkfs.vfat -F32 $EFI
mkfs.btrfs -f $ROOT

echo "== Creating Btrfs subvolumes =="
mount $ROOT /mnt
btrfs subvolume create /mnt/@
btrfs subvolume create /mnt/@home
umount /mnt

echo "== Mounting filesystem =="
mount -o subvol=@,compress=zstd,noatime $ROOT /mnt
mkdir -p /mnt/home
mount -o subvol=@home,compress=zstd,noatime $ROOT /mnt/home
mkdir -p /mnt/boot/efi
mount $EFI /mnt/boot/efi

echo "== Installing base system =="
xbps-install -Sy -R https://repo-default.voidlinux.org/current -r /mnt base-system
cp /etc/resolv.conf /mnt/etc/

cat << 'EOF' > /mnt/root/configure.sh
#!/bin/bash
set -e

USER_NAME="$1"
USER_PASS="$2"
ROOT_PASS="$3"

echo "== Users =="
echo "root:$ROOT_PASS" | chpasswd
useradd -m -G wheel,audio,video,input $USER_NAME
echo "$USER_NAME:$USER_PASS" | chpasswd
echo "%wheel ALL=(ALL) ALL" >> /etc/sudoers

echo "== Swedish locale =="
echo "sv_SE.UTF-8 UTF-8" >> /etc/default/libc-locales
xbps-reconfigure -f glibc-locales
echo "LANG=sv_SE.UTF-8" > /etc/locale.conf
echo "KEYMAP=sv-latin1" > /etc/vconsole.conf

echo "== Update system =="
xbps-install -Syu

echo "== Fish shell =="
xbps-install -y fish
chsh -s /usr/bin/fish root
chsh -s /usr/bin/fish $USER_NAME

echo "== GNOME + Wayland =="
xbps-install -y gnome gdm ptyxis gnome-control-center gnome-keyring gvfs gvfs-mtp

echo "== PipeWire audio =="
xbps-install -y pipewire wireplumber pipewire-pulse rtkit

mkdir -p /etc/pipewire/pipewire.conf.d

# Default low-latency profile (balanced for all use cases)
cat << 'PIPEWIRE' > /etc/pipewire/pipewire.conf.d/low-latency.conf
context.properties = {
    # Default audio configuration
    # Latency: ~2.7ms at 48kHz with 128 quantum
    # CPU usage: Moderate (recommended for most systems)
    default.clock.rate = 48000
    default.clock.quantum = 128
    default.clock.min-quantum = 64
    default.clock.max-quantum = 256
}
PIPEWIRE

# Ultra-low-latency profile (optional, high CPU usage)
cat << 'PIPEWIRE_ULTRA' > /etc/pipewire/pipewire.conf.d/ultra-low-latency.conf.disabled
context.properties = {
    # Ultra-low latency profile
    # Latency: ~1.3ms at 48kHz with 64 quantum
    # CPU usage: High (only use if you have good hardware)
    # To enable: rename this to ultra-low-latency.conf and disable low-latency.conf
    default.clock.rate = 48000
    default.clock.quantum = 64
    default.clock.min-quantum = 32
    default.clock.max-quantum = 128
}
PIPEWIRE_ULTRA

echo "@audio   -  rtprio     95" >> /etc/security/limits.conf
echo "@audio   -  memlock    unlimited" >> /etc/security/limits.conf

echo "== Core services =="
xbps-install -y NetworkManager udisks2 upower polkit elogind dbus

echo "== Intel GPU tweaks =="
echo "options i915 enable_guc=3" > /etc/modprobe.d/i915.conf

echo "== NVIDIA drivers =="
xbps-install -y nvidia nvidia-libs nvidia-dkms
echo "blacklist nouveau" > /etc/modprobe.d/blacklist-nouveau.conf

cat << 'NVIDIA' > /etc/modprobe.d/nvidia.conf
options nvidia-drm modeset=1 fbdev=1
options nvidia NVreg_UsePageAttributeTable=1
options nvidia NVreg_RegistryDwords="OverrideMaxPerf=0x1"
options nvidia NVreg_PreserveVideoMemoryAllocations=1
options nvidia NVreg_RegistryDwords=EnableBrightnessControl=1
options nvidia NVreg_EnableS0ixPowerManagement=1
options nvidia NVreg_EnableGpuFirmware=0
NVIDIA

echo "== Multimedia & codecs =="
xbps-install -y mesa-dri mesa-dri-32bit vulkan-loader vulkan-loader-32bit
xbps-install -y linux-firmware ffmpeg libva libva-utils mesa-vdpau

echo "== Security =="
xbps-install -y apparmor apparmor-utils

echo "== Storage & snapshots =="
xbps-install -y btrfs-progs snapper

echo "== Bootloader =="
xbps-install -y refind

echo "== Enable services =="
for svc in dbus elogind gdm NetworkManager udisksd upower pipewire wireplumber apparmor; do
    if [ -d "/etc/sv/$svc" ]; then
        ln -s /etc/sv/$svc /var/service 2>/dev/null || true
    else
        echo "Warning: Service $svc not found in /etc/sv/"
    fi
done

echo "== Configure Snapper snapshots =="
snapper -c root create-config /
snapper -c root set-config "NUMBER_CLEANUP=3" "ALLOW_USERS=$USER_NAME"
snapper -c root create -d "Initial snapshot"

# Enable snapper cleanup services if available
for svc in snapper-timeline snapper-cleanup; do
    if [ -d "/etc/sv/$svc" ]; then
        ln -s /etc/sv/$svc /var/service 2>/dev/null || true
    fi
done

echo "== Setup ZRAM swap =="
mkdir -p /etc/sv/zram-init/{log,supervise}

cat << 'ZRAM_RUN' > /etc/sv/zram-init/run
#!/bin/sh
exec 2>&1

# Wait for system startup
sleep 2

# Calculate ZRAM size (50% of RAM)
RAM_TOTAL=$(grep MemTotal /proc/meminfo | awk '{print $2}')
ZRAM_SIZE=$((RAM_TOTAL/2))

echo "Initializing ZRAM (size: ${ZRAM_SIZE}K)..."

modprobe zram num_devices=1 || true
echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || echo lzo > /sys/block/zram0/comp_algorithm
echo $((ZRAM_SIZE*1024)) > /sys/block/zram0/disksize
mkswap /dev/zram0 2>/dev/null || true
swapon -p 32767 /dev/zram0 2>/dev/null || true

echo "ZRAM initialized"
exec sleep 999999
ZRAM_RUN

chmod +x /etc/sv/zram-init/run

echo '#!/bin/sh' > /etc/sv/zram-init/log/run
echo 'exec chpst -u root svlogd -tt ./main' >> /etc/sv/zram-init/log/run
chmod +x /etc/sv/zram-init/log/run

ln -s /etc/sv/zram-init /var/service

echo "== GNOME configuration =="
mkdir -p /home/$USER_NAME/.config/autostart
mkdir -p /home/$USER_NAME/.local/bin

cat << 'AUTOSTART' > /home/$USER_NAME/.config/autostart/gnome-tweaks.desktop
[Desktop Entry]
Type=Application
Exec=/home/$USER_NAME/.local/bin/gnome-firstboot-tweaks.sh
X-GNOME-Autostart-enabled=true
Name=GNOME Tweaks
Hidden=false
Autostart=true
AUTOSTART

cat << 'SCRIPT' > /home/$USER_NAME/.local/bin/gnome-firstboot-tweaks.sh
#!/bin/bash
CONFIG_DIR="/home/$USER_NAME/.config"

sleep 5

if [ ! -f "$CONFIG_DIR/.gnome_tweaks_done" ]; then
    # Enable Wayland features
    gsettings set org.gnome.mutter experimental-features "['scale-monitor-framebuffer', 'variable-refresh-rate']"
    gsettings set org.gnome.mutter check-alive-timeout 60000
    
    # Apply mouse settings for better responsiveness
    gsettings set org.gnome.desktop.peripherals.mouse accel-profile 'flat'
    
    touch "$CONFIG_DIR/.gnome_tweaks_done"
fi
SCRIPT

chmod +x /home/$USER_NAME/.local/bin/gnome-firstboot-tweaks.sh
chown -R $USER_NAME:$USER_NAME /home/$USER_NAME

echo "== Rebuild initramfs and DKMS modules =="
xbps-reconfigure -fa
dkms autoinstall 2>/dev/null || echo "Note: DKMS modules will be built on next reboot"

echo "== Install bootloader =="
refind-install

echo "== Configuration complete =="
echo "System is ready. Type 'exit' to exit chroot, then 'reboot' to start your new system."
EOF

chmod +x /mnt/root/configure.sh
xchroot /mnt /root/configure.sh "$USER_NAME" "$USER_PASS" "$ROOT_PASS"

echo ""
echo "========================================"
echo "== INSTALLATION COMPLETE =="
echo "========================================"
echo ""
echo "Next steps:"
echo "  1. Type 'exit' to exit the chroot environment"
echo "  2. Type 'reboot' to restart your system"
echo "  3. Select 'Void Linux' from the rEFInd boot menu"
echo "  4. Login with your user credentials"
echo ""
echo "First boot will take a few minutes as GNOME initializes."
echo ""
