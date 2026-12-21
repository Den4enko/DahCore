ARG FEDORA_VERSION=45

# Build context: scripts and rootfs overlays. Bind-mounted into the build
# step below, so none of it is left in the image layers.
FROM scratch AS ctx
COPY build /build
COPY rootfs /rootfs

# libkrun without GPU and sound support (see build/libkrun.sh). Only the RPM
# in /out is used by the image.
FROM registry.fedoraproject.org/fedora:${FEDORA_VERSION} AS libkrun
RUN --mount=type=bind,from=ctx,src=/,dst=/ctx \
    /ctx/build/libkrun.sh

# Proxmox Backup client, Proxmox's statically linked build (see
# build/pbs-client.sh). Only the files in /out are used by the image.
FROM docker.io/library/debian:trixie-slim AS pbs-client
RUN --mount=type=bind,from=ctx,src=/,dst=/ctx \
    /ctx/build/pbs-client.sh

FROM quay.io/fedora/fedora-bootc:${FEDORA_VERSION}

ARG FEDORA_VERSION
ARG VARIANT=metal
ARG VERSION=${FEDORA_VERSION}

LABEL org.opencontainers.image.title="DahCore" \
      org.opencontainers.image.description="Minimal, immutable image-based OS for homelab servers (${VARIANT})" \
      org.opencontainers.image.source="https://github.com/Den4enko/DahCore" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.version="${VERSION}" \
      containers.bootc=1

# /tmp must not be a tmpfs here: when dnf upgrades the kernel, rpm-ostree
# writes the new initramfs to /tmp and renames it into /usr/lib/modules, which
# fails across filesystems and leaves the image without an initramfs.
# build.sh empties /tmp at the end instead.
RUN --mount=type=bind,from=ctx,src=/,dst=/ctx \
    --mount=type=bind,from=libkrun,src=/out,dst=/libkrun \
    --mount=type=bind,from=pbs-client,src=/out,dst=/pbs-client \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/run \
    VARIANT="${VARIANT}" /ctx/build/build.sh

RUN bootc container lint --fatal-warnings
