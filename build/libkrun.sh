#!/usr/bin/env bash
#
# Rebuilds Fedora's own libkrun source RPM without GPU and sound support.
# Run in the "libkrun" stage of the Containerfile; the RPM lands in /out.
#
# Fedora builds libkrun with GPU (virglrenderer) and sound (PipeWire) for the
# guest, so the stock package pulls in Mesa, LLVM and PipeWire: ~290 MB for
# features a server never uses. The spec already has switches for both, so
# the version keeps following Fedora and stays matched with its libkrunfw
# and crun-krun.
#
set -euo pipefail

DNF=(dnf -y --setopt=install_weak_deps=False)
BUILD_OPTS=(--without gpu --without snd)

work="$(mktemp -d)"
cd "$work"

"${DNF[@]}" install rpm-build dnf5-plugins
dnf download --source libkrun

# builddep ignores --without on a source RPM, so read the spec instead
rpm2cpio libkrun-*.src.rpm | cpio -i --quiet '*.spec'
"${DNF[@]}" builddep "${BUILD_OPTS[@]}" ./libkrun.spec

rpmbuild --rebuild "${BUILD_OPTS[@]}" \
    --define "_topdir ${work}/rpmbuild" \
    ./libkrun-*.src.rpm

mkdir -p /out
# Only the runtime library; skip -devel and -debuginfo
find "${work}/rpmbuild/RPMS" -name 'libkrun-[0-9]*.rpm' -exec cp {} /out/ \;
ls /out/libkrun-*.rpm
