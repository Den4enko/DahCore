ARG FEDORA_VERSION=45

# Build context: scripts and rootfs overlays. Bind-mounted into the build
# step below, so none of it is left in the image layers.
FROM scratch AS ctx
COPY build /build
COPY rootfs /rootfs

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

RUN --mount=type=bind,from=ctx,src=/,dst=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=tmpfs,dst=/tmp \
    --mount=type=tmpfs,dst=/run \
    VARIANT="${VARIANT}" /ctx/build/build.sh

RUN bootc container lint --fatal-warnings
