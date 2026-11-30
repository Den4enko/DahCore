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

# shellcheck source=build/common.sh
source "${BUILD_DIR}/common.sh"
# shellcheck source=/dev/null
source "${BUILD_DIR}/${VARIANT}.sh"

common_install
variant_install

copy_rootfs common
copy_rootfs "$VARIANT"

common_post
variant_post

verify_packages

dnf clean all
finalize_var
