#!/usr/bin/env bash
#
# Decide whether a new build should be released to the machines, i.e. whether
# the tags they follow (latest, virt) should move to it. Every release reboots
# the machines, so this is not done for every daily build.
#
# Usage: build/release-check.sh RELEASED_IMAGE NEW_IMAGE
#
#   RELEASED_IMAGE  the image the machines run, e.g. ghcr.io/den4enko/dahcore:virt
#   NEW_IMAGE       the new build in containers-storage, e.g. localhost/dahcore:virt
#
# Released if one of these is true:
#   - RELEASED_IMAGE is at least MAX_AGE_DAYS old;
#   - NEW_IMAGE fixes a security advisory of any severity in KEY_PKGS (Fedora
#     rates most kernel advisories only "Moderate", so severity is no filter);
#   - NEW_IMAGE fixes a Critical security advisory in any package.
#
# Prints "true" or "false" on stdout, the reason on stderr.
#
# Environment:
#   PODMAN         podman command to use (default: "sudo podman")
#   MAX_AGE_DAYS   default: 30
#
set -euo pipefail

if [[ $# -ne 2 ]]; then
    sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
fi

RELEASED="$1"
NEW="$2"
MAX_AGE_DAYS="${MAX_AGE_DAYS:-30}"
read -r -a PODMAN <<< "${PODMAN:-sudo podman}"

# What a container host depends on
KEY_PKGS=(
    kernel-core
    podman crun crun-krun conmon netavark aardvark-dns containers-common passt
    openssh openssh-server openssl-libs
    cockpit cockpit-ws cockpit-bridge gnutls
    glibc systemd
)

# Urgent advisories an image still lacks, one "ADVISORY SEVERITY PACKAGE" per line
urgent_advisories() {
    "${PODMAN[@]}" run --rm --entrypoint /usr/bin/dnf "$1" \
        -q advisory list --updates --security --json \
        | jq -r --arg keys "${KEY_PKGS[*]}" '
            ($keys | split(" ")) as $keys
            | .[]
            | (.nevra | sub("-[^-]+-[^-]+$"; "")) as $pkg
            | select(.severity == "Critical" or ($keys | index($pkg)))
            | "\(.name) \(.severity) \($pkg)"' \
        | LC_ALL=C sort -u
}

"${PODMAN[@]}" pull -q "$RELEASED" > /dev/null

# Compare calendar days: scheduled CI runs start at a different hour every day
created="$("${PODMAN[@]}" image inspect --format '{{.Created.Unix}}' "$RELEASED")"
age=$(( $(date +%s) / 86400 - created / 86400 ))
if (( age >= MAX_AGE_DAYS )); then
    echo "Release: the released image is ${age} days old" >&2
    echo true
    exit 0
fi

# Only count what the new build really fixes. An advisory that cannot be
# installed would otherwise cause a release every day.
missing_released="$(urgent_advisories "$RELEASED")"
missing_new="$(urgent_advisories "$NEW")"
fixed="$(LC_ALL=C comm -23 <(echo "$missing_released") <(echo "$missing_new"))"
if [[ -n "$fixed" ]]; then
    echo "Release: the new build fixes urgent security advisories:" >&2
    echo "$fixed" >&2
    echo true
else
    echo "No release: no urgent security fixes, the released image is ${age} days old" >&2
    echo false
fi
