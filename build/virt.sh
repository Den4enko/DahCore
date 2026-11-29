# shellcheck shell=bash
#
# virt: DahCore as a KVM/QEMU guest (target: Proxmox VE).
# Sourced by build/build.sh after common.sh.

# Hardware-only bits, most of which ship in the fedora-bootc base image.
# A VM has no use for firmware blobs, microcode, sensors or SMART.
REMOVE_PKGS=(
    'linux-firmware*'
    '*-firmware'
    microcode_ctl
    'fwupd*'
    smartmontools
    lm_sensors
    nvme-cli
    usbutils
    # Not installed by common.sh, listed to keep the variant honest
    cockpit-machines
    'libvirt*'
    'qemu-kvm*'
    'qemu-system-*'
    # Drivers for physical hardware; virtio lives in kernel-modules-core
    kernel-modules-extra
    kernel-modules
)

# mdadm stays: udisks2 (cockpit-storaged) hard-requires it through
# libblockdev-mdraid. Its RAID monitoring units are disabled below.

# Kernel bits that must survive the removal above
KERNEL_PKGS=(
    kernel-core
    kernel-modules-core
)

GUEST_PKGS=(
    cloud-init
    qemu-guest-agent
    cloud-utils-growpart
)

# Modules a Proxmox guest needs (virtio-blk is built into the kernel)
VIRTIO_MODULES=(
    virtio_net
    virtio_scsi
    virtio_balloon
)

variant_install() {
    # dnf5 treats arguments that match nothing as "nothing to do", so the
    # whole list can be passed even if some entries are absent.
    "${DNF[@]}" remove "${REMOVE_PKGS[@]}"

    REQUIRED_PKGS+=("${KERNEL_PKGS[@]}")
    install_pkgs "${GUEST_PKGS[@]}"

    check_kernel
}

check_kernel() {
    local kver mod
    kver="$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core | tail -n1)"
    if [[ ! -f "/usr/lib/modules/${kver}/vmlinuz" ]]; then
        echo "virt.sh: kernel ${kver} has no vmlinuz after package removal" >&2
        exit 1
    fi
    for mod in "${VIRTIO_MODULES[@]}"; do
        if ! modinfo -k "$kver" "$mod" &>/dev/null; then
            echo "virt.sh: kernel module ${mod} missing for ${kver}" >&2
            exit 1
        fi
    done
    if compgen -G '/usr/lib/firmware/*' > /dev/null; then
        echo "virt.sh: /usr/lib/firmware is not empty:" >&2
        find /usr/lib/firmware -mindepth 1 -maxdepth 2 >&2
        exit 1
    fi
}

variant_post() {
    systemctl enable \
        qemu-guest-agent.service \
        cloud-init.target \
        cloud-init-main.service \
        cloud-init-local.service \
        cloud-init-network.service \
        cloud-config.service \
        cloud-final.service

    # Installed, but off by default; enable via cloud-init (see README).
    systemctl disable cockpit.socket

    # No software RAID inside a VM
    systemctl disable mdmonitor.service raid-check.timer

    # Keep the idle footprint small for small VMs:
    # - udisks2 is only needed by Cockpit's Storage page and is started
    #   on demand over D-Bus, so it does not have to run from boot;
    # - rpm-ostree-countme only reports an anonymous install count to Fedora.
    # tuned is not installed in virt (see build/metal.sh).
    systemctl disable udisks2.service rpm-ostree-countme.timer
}
