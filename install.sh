#!/bin/bash

# Interactive Disk Selection
echo "Select the disk to install on (e.g. /dev/sda)"
read DISK

echo "You selected: $DISK"
# Add logic to format and partition the disk

# PipeWire low-latency configuration
sudo pacman -S pipewire pipewire-alsa pipewire-jack pipewire-pulse --noconfirm
sudo cp /etc/pipewire/pipewire.conf /etc/pipewire/pipewire.conf.backup
# Add low latency configuration
echo "systemd.daemon_max_pending=1024" | sudo tee -a /etc/systemd/system/pipewire.service

# Steam configuration
sudo pacman -S steam --noconfirm
# Add any additional Steam configuration steps here

echo "Installation complete!"