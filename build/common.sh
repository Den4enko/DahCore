# shellcheck shell=bash
#
# Packages and settings shared by all DahCore variants.
# Sourced by build/build.sh.

# Base system & containers
BASE_PKGS=(
    openssh-server
    podman
    # Optional microVM runtime for Podman (libkrun + KVM). Unused until a
    # container asks for it with --runtime=krun; needs /dev/kvm, so nested
    # virtualization in virt.
    crun-krun
    systemd-resolved
    systemd-container
)

# Firewall: installed in every variant, but off by default (see common_post)
FIREWALL_PKGS=(
    firewalld
)

# Cockpit web management (cockpit-machines is metal-only)
COCKPIT_PKGS=(
    cockpit
    cockpit-files
    cockpit-networkmanager
    cockpit-ostree
    cockpit-podman
    cockpit-storaged
    cockpit-selinux
)

# Storage & generic hardware tools that also make sense in a VM
SYSTEM_PKGS=(
    pciutils
    ethtool
    btrfs-progs
    udisks2-btrfs
    duperemove
    lvm2
    udisks2-lvm2
    zram-generator-defaults
)

# CLI utilities
CLI_PKGS=(
    htop
    btop
    tmux
    curl
    wget2-wget
    rsync
    tar
    zstd
    jq
    tree
    bind-utils
    git-core
    nano
    micro
    fish
    fastfetch
    bash-completion
    ncdu
    wireguard-tools
)

common_install() {
    "${DNF[@]}" upgrade
    install_pkgs \
        "${BASE_PKGS[@]}" \
        "${FIREWALL_PKGS[@]}" \
        "${COCKPIT_PKGS[@]}" \
        "${SYSTEM_PKGS[@]}" \
        "${CLI_PKGS[@]}"
}

common_post() {
    systemctl enable \
        sshd.service \
        systemd-resolved.service

    # firewalld is shipped but not started: Fedora's presets enable it, and
    # the image must not filter traffic unless the admin asks for it. The
    # preset in rootfs/common keeps it off if presets are applied again.
    systemctl disable firewalld.service

    # rpcbind is pulled in as a dependency but nothing here needs it.
    # systemd-remount-fs fails on every boot of Anaconda installs: their
    # /etc/fstab has a "/" entry, and "/" is a composefs overlay that cannot
    # be reconfigured ("overlay: No changes allowed in reconfigure"). The
    # real root is /sysroot, handled by ostree-remount. Still the case on 45.
    systemctl mask \
        rpcbind.service \
        rpcbind.socket \
        systemd-remount-fs.service
}
