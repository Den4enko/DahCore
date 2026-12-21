#!/usr/bin/env bash
#
# Fetches the Proxmox Backup client from Proxmox's own client-only Debian
# repository. Run in the "pbs-client" stage of the Containerfile (a Debian
# image); the files to install land in /out.
#
# Fedora does not package the client. Proxmox ships a statically linked
# build (proxmox-backup-client-static) that runs on any distribution, so the
# image gets the official binaries, always the latest stable release.
#
# The repository is verified as Proxmox documents it: the archive keyring is
# checked against its published SHA-256, then apt checks the repository
# signature and the package hash.
#
set -euo pipefail

SUITE=trixie
KEYRING_URL="https://enterprise.proxmox.com/debian/proxmox-archive-keyring-${SUITE}.gpg"
# https://pve.proxmox.com/wiki/Package_Repositories ("Secure APT")
KEYRING_SHA256=136673be77aba35dcce385b28737689ad64fd785a797e57897589aed08db6e45
REPO_URL=http://download.proxmox.com/debian/pbs-client
PKG=proxmox-backup-client-static

export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -q -y --no-install-recommends ca-certificates curl

keyring=/usr/share/keyrings/proxmox-archive-keyring.gpg
curl -fsSL -o "$keyring" "$KEYRING_URL"
echo "${KEYRING_SHA256}  ${keyring}" | sha256sum -c -

cat > /etc/apt/sources.list.d/pbs-client.sources <<EOF
Types: deb
URIs: ${REPO_URL}
Suites: ${SUITE}
Components: main
Signed-By: ${keyring}
EOF
apt-get update -q

work="$(mktemp -d)"
cd "$work"
apt-get download "$PKG"
dpkg-deb -x "${PKG}"_*.deb /out

# Debian packaging leftovers that mean nothing on Fedora. zsh looks for
# completions in site-functions, not in Debian's vendor-completions.
rm -rf /out/usr/share/lintian
mkdir -p /out/usr/share/zsh/site-functions
mv /out/usr/share/zsh/vendor-completions/* /out/usr/share/zsh/site-functions/
rmdir /out/usr/share/zsh/vendor-completions

# The whole point of the static build: nothing to resolve at runtime
for bin in /out/usr/bin/*; do
    if grep -q '=>' < <(ldd "$bin" 2>/dev/null); then
        echo "pbs-client.sh: ${bin} is dynamically linked" >&2
        exit 1
    fi
done

dpkg-deb -f "${PKG}"_*.deb Version
find /out -type f | sort
