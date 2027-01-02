# shellcheck shell=bash
#
# Packages and settings shared by all DahCore variants.
# Sourced by build/build.sh.

# Base system & containers
BASE_PKGS=(
    openssh-server
    podman
    systemd-resolved
    systemd-container
)

# Firewall: installed in every variant, but off by default (see common_post)
FIREWALL_PKGS=(
    firewalld
)

# Automatic rollback: GRUB counts failed boots after an update and goes back
# to the previous image. greenboot-default-health-checks is left out on
# purpose: its DNS check fails without /etc/ostree/remotes.d, which would roll
# back a good image. Our check is in rootfs/common/usr/lib/greenboot.
ROLLBACK_PKGS=(
    greenboot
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
    traceroute
    tcpdump
    git-core
    nano
    micro
    fish
    fastfetch
    bash-completion
    ncdu
    wireguard-tools
)

# Optional microVM runtime for Podman (libkrun + KVM). Unused until a
# container asks for it with --runtime=krun; needs /dev/kvm, so nested
# virtualization in virt. libkrun itself comes from the Containerfile's
# libkrun stage, rebuilt without GPU and sound (see build/libkrun.sh).
KRUN_PKGS=(
    crun-krun
)
LIBKRUN_RPM_DIR=/libkrun

install_krun() {
    local rpms=("${LIBKRUN_RPM_DIR}"/libkrun-*.rpm)
    [[ -e "${rpms[0]}" ]] || { echo "build.sh: no libkrun RPM in ${LIBKRUN_RPM_DIR}" >&2; exit 1; }
    REQUIRED_PKGS+=(libkrun "${KRUN_PKGS[@]}")
    "${DNF[@]}" install "${rpms[@]}" "${KRUN_PKGS[@]}"

    # Make sure the stock Fedora build (and Mesa with it) did not sneak in
    if ldd /usr/lib64/libkrun.so.1 | grep -qE 'virglrenderer|pipewire'; then
        echo "build.sh: libkrun was installed with GPU/sound support" >&2
        exit 1
    fi
}

# Proxmox Backup client: not packaged by Fedora, so it comes from the
# Containerfile's pbs-client stage (see build/pbs-client.sh). Installed in
# every variant: it backs up a host or a VM to a Proxmox Backup Server.
PBS_CLIENT_DIR=/pbs-client

install_pbs_client() {
    [[ -x "${PBS_CLIENT_DIR}/usr/bin/proxmox-backup-client" ]] \
        || { echo "build.sh: no proxmox-backup-client in ${PBS_CLIENT_DIR}" >&2; exit 1; }
    cp -a --no-preserve=ownership "${PBS_CLIENT_DIR}/." /
    proxmox-backup-client help > /dev/null
}

common_install() {
    "${DNF[@]}" upgrade
    install_pkgs \
        "${BASE_PKGS[@]}" \
        "${FIREWALL_PKGS[@]}" \
        "${ROLLBACK_PKGS[@]}" \
        "${COCKPIT_PKGS[@]}" \
        "${SYSTEM_PKGS[@]}" \
        "${CLI_PKGS[@]}"
    install_krun
    install_pbs_client
}

common_post() {
    systemctl enable \
        sshd.service \
        systemd-resolved.service \
        greenboot-healthcheck.service \
        greenboot-set-rollback-trigger.service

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
