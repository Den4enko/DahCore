#!/usr/bin/env bash
#
# Build entry point, executed inside the Containerfile.
# The build context (this directory and rootfs/) is bind-mounted at /ctx,
# so nothing from here ends up in the image layers.
#
set -euo pipefail

CTX="${CTX:-/ctx}"
VARIANT="${VARIANT:?VARIANT must be set (metal or virt)}"
BUILD_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

case "$VARIANT" in
    metal|virt) ;;
    *) echo "build.sh: unknown VARIANT '${VARIANT}' (expected metal or virt)" >&2; exit 1 ;;
esac

# Weak dependencies are never pulled in: everything we need is listed
# explicitly, so the package set is deterministic.
DNF=(dnf -y --setopt=install_weak_deps=False)

# Packages that must be present at the end of the build. Each variant
# script appends to this list; see verify_packages below.
REQUIRED_PKGS=()

install_pkgs() {
    REQUIRED_PKGS+=("$@")
    "${DNF[@]}" install "$@"
}

copy_rootfs() {
    local src="${CTX}/rootfs/$1"
    [[ -d "$src" ]] || return 0
    cp -a --no-preserve=ownership "${src}/." /
}

# fedora-bootc keeps the SELinux policy store in /etc/selinux (rpm-ostree
# relocates it there and sets store-root=/etc/selinux in semanage.conf), but
# selinux-policy-* RPMs ship their module store under /var/lib/selinux. When
# such a package is upgraded or installed, its payload lands in /var while
# the scriptlets rebuild the policy from the old store in /etc, so the new
# policy is never applied and /var fills with ~1300 stray files.
#
# For the duration of the build put the store back where the RPMs expect it,
# and move it to /etc again at the end, as rpm-ostree does.
SEMANAGE_CONF=/etc/selinux/semanage.conf

selinux_store_to_var() {
    grep -qx 'store-root=/etc/selinux' "$SEMANAGE_CONF" || return 0
    local store
    for store in /etc/selinux/*/active; do
        [[ -d "$store" ]] || continue
        mkdir -p "/var/lib/selinux/$(basename "$(dirname "$store")")"
        mv "$store" "/var/lib/selinux/$(basename "$(dirname "$store")")/"
    done
    cp -a "$SEMANAGE_CONF" "${SEMANAGE_CONF}.dahcore-orig"
    sed -i '/^store-root=\/etc\/selinux$/d' "$SEMANAGE_CONF"

    # rpm-ostree also adapts file_contexts.subs_dist to its layout (homes in
    # /var/home, ...), and upgrading selinux-policy-targeted resets it. Files
    # of new users then get default_t and sshd cannot read authorized_keys.
    local subs
    for subs in /etc/selinux/*/contexts/files/file_contexts.subs_dist; do
        cp -a "$subs" "${subs}.dahcore-orig"
    done
}

selinux_store_to_etc() {
    [[ -f "${SEMANAGE_CONF}.dahcore-orig" ]] || return 0
    local store
    for store in /var/lib/selinux/*/active; do
        [[ -d "$store" ]] || continue
        mv "$store" "/etc/selinux/$(basename "$(dirname "$store")")/"
    done
    rm -rf /var/lib/selinux
    mv "${SEMANAGE_CONF}.dahcore-orig" "$SEMANAGE_CONF"

    # Put back rpm-ostree's path rules, see selinux_store_to_var
    local subs
    for subs in /etc/selinux/*/contexts/files/file_contexts.subs_dist.dahcore-orig; do
        mv "$subs" "${subs%.dahcore-orig}"
    done
    if [[ "$(matchpathcon -n /var/home/user/.ssh/authorized_keys)" != *:ssh_home_t:* ]]; then
        echo "build.sh: wrong SELinux label for files in /var/home" >&2
        exit 1
    fi

    # Sanity check: the policy store must be readable from its final place.
    semodule -l > /dev/null
}

# bootc only populates /var from the image on the very first install; later
# updates never touch it. Anything a package needs in /var must therefore be
# (re)created by systemd-tmpfiles. This turns the remaining /var content into
# tmpfiles.d entries and drops state that is regenerated at runtime, so that
# `bootc container lint --fatal-warnings` passes.
finalize_var() {
    # Transient package manager state
    rm -rf /var/lib/dnf /var/log/dnf5.log*

    # systemd: regenerated at boot by systemd-journal-catalog-update.service
    # and systemd-random-seed.service. A random seed must never be baked into
    # an image anyway, since every machine would share it.
    rm -f /var/lib/systemd/catalog/database /var/lib/systemd/random-seed

    # PCP: pmcd rebuilds the PMNS on start when pmns/root is missing.
    rm -f /var/lib/pcp/pmns/root /var/lib/pcp/pmns/root.prev \
          /var/lib/pcp/pmns/stdpmid /var/log/pcp/pmlogger/.NeedRewrite

    # PCP zeroconf: the RPM scriptlet leaves .NeedInstall markers so that pmcd
    # installs these PMDAs on its first start. Record them and let
    # dahcore-pcp-zeroconf.service recreate the markers on first boot.
    local marker
    for marker in /var/lib/pcp/pmdas/*/.NeedInstall; do
        [[ -e "$marker" ]] || continue
        mkdir -p /usr/share/dahcore
        basename "$(dirname "$marker")" >> /usr/share/dahcore/pcp-zeroconf-pmdas
        rm -f "$marker"
    done

    # Generate tmpfiles.d entries for directories and symlinks under /var
    # that no existing tmpfiles.d configuration covers.
    local conf=/usr/lib/tmpfiles.d/dahcore-var.conf
    local known path
    known="$(systemd-tmpfiles --cat-config 2>/dev/null \
        | awk '$1 !~ /^#/ && NF >= 2 { print $2 }')"
    : > "$conf.tmp"
    while IFS= read -r -d '' path; do
        grep -qxF "$path" <<< "$known" && continue
        if [[ -L "$path" ]]; then
            printf 'L %s - - - - %s\n' "$path" "$(readlink "$path")" >> "$conf.tmp"
        else
            stat -c 'd %n %a %U %G - -' "$path" >> "$conf.tmp"
        fi
    done < <(find /var -xdev -mindepth 1 \
                \( -path /var/cache -o -path /var/tmp \) -prune \
                -o \( -type d -o -type l \) -print0 | sort -z)

    # /var/cache is a build cache mount, so directories that packages ship
    # there never reach the image. Take them from the RPM database instead.
    local mode user group
    while read -r mode user group path; do
        [[ "$path" == /var/cache/libdnf5* ]] && continue
        grep -qxF "$path" <<< "$known" && continue
        printf 'd %s %o %s %s - -\n' "$path" "$(( 8#$mode & 8#7777 ))" "$user" "$group" >> "$conf.tmp"
    done < <(rpm -qa --qf '[%{FILEMODES:octal} %{FILEUSERNAME} %{FILEGROUPNAME} %{FILENAMES}\n]' \
                | awk '$4 ~ "^/var/cache/" && $1 ~ /^40/' | sort -u -k4,4)
    {
        echo "# Generated at build time by build/build.sh (finalize_var)."
        echo "# Ensures /var content shipped by packages exists after bootc upgrades."
        cat "$conf.tmp"
    } > "$conf"
    rm -f "$conf.tmp"
}

verify_packages() {
    local missing=()
    local p
    for p in "${REQUIRED_PKGS[@]}"; do
        rpm -q --whatprovides "$p" &>/dev/null || missing+=("$p")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "build.sh: required packages missing from the final image: ${missing[*]}" >&2
        exit 1
    fi
}

# The kernel-core scriptlet ignores kernel-install errors, so a failed dracut
# run does not fail dnf. Without an initramfs the image panics on boot
# ("Unable to mount root fs"), so catch it here.
verify_initramfs() {
    local dir found=0
    for dir in /usr/lib/modules/*/; do
        [[ -f "${dir}vmlinuz" ]] || continue
        found=1
        if [[ ! -s "${dir}initramfs.img" ]]; then
            echo "build.sh: no initramfs.img in ${dir}" >&2
            exit 1
        fi
    done
    if [[ "$found" -eq 0 ]]; then
        echo "build.sh: no kernel found in /usr/lib/modules" >&2
        exit 1
    fi
}

# shellcheck source=build/common.sh
source "${BUILD_DIR}/common.sh"
# shellcheck source=/dev/null
source "${BUILD_DIR}/${VARIANT}.sh"

selinux_store_to_var

common_install
variant_install

copy_rootfs common
copy_rootfs "$VARIANT"

common_post
variant_post

verify_packages
verify_initramfs

dnf clean all
selinux_store_to_etc
finalize_var

# The kernel-core scriptlet copies symvers to /boot, which must be empty in a
# bootc image; the original stays in /usr/lib/modules.
rm -f /boot/symvers-*

# /tmp is part of the image layer during the build (see Containerfile)
find /tmp -xdev -mindepth 1 -delete
