# shellcheck shell=bash
#
# metal: DahCore for bare-metal servers.
# Sourced by build/build.sh after common.sh.

# Hardware, firmware & diagnostics
HARDWARE_PKGS=(
    linux-firmware
    fwupd
    smartmontools
    lm_sensors
    nvme-cli
    usbutils
    mdadm
    kernel-tools
    tuned
)

# Performance metrics; Cockpit uses them for its metrics history
METRICS_PKGS=(
    pcp-zeroconf
)

# Virtualization host: KVM with modular libvirt daemons, managed by Cockpit.
# This mirrors what used to arrive as (weak) dependencies of cockpit-machines.
# libvirt-daemon-kvm is deliberately not used: it requires the full qemu-kvm
# meta package, which drags in GTK, SDL, audio backends, glusterfs and ceph.
VIRT_HOST_PKGS=(
    cockpit-machines
    libvirt-client
    libvirt-dbus
    libvirt-daemon-config-network
    libvirt-daemon-driver-qemu
    libvirt-daemon-driver-network
    libvirt-daemon-driver-nodedev
    libvirt-daemon-driver-storage-core
    libvirt-daemon-driver-storage-disk
    libvirt-daemon-log
    virt-install
    qemu-kvm-core
    qemu-img
    qemu-block-curl
    qemu-device-usb-host
    qemu-device-usb-redirect
    qemu-device-display-virtio-gpu
    qemu-device-display-virtio-vga
    qemu-ui-spice-core
    qemu-char-spice
    qemu-audio-spice
    edk2-ovmf
    swtpm-tools
)

variant_install() {
    install_pkgs \
        "${HARDWARE_PKGS[@]}" \
        "${METRICS_PKGS[@]}" \
        "${VIRT_HOST_PKGS[@]}"
}

variant_post() {
    systemctl enable \
        cockpit.socket \
        tuned.service \
        smartd.service \
        dahcore-pcp-zeroconf.service
}
