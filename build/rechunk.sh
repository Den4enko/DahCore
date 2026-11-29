#!/usr/bin/env bash
#
# Rechunk a built DahCore image: split it into reproducible layers grouped by
# package, so that `bootc upgrade` only downloads the parts that changed.
#
# Usage: build/rechunk.sh SOURCE_IMAGE TARGET_IMAGE [PREVIOUS_BUILD]
#
#   SOURCE_IMAGE    image in (rootful) containers-storage, e.g. localhost/dahcore:virt-build
#   TARGET_IMAGE    name to tag the result with, e.g. localhost/dahcore:virt
#   PREVIOUS_BUILD  optional reference of the previously published image, e.g.
#                   docker://ghcr.io/den4enko/dahcore:virt; reusing its layer
#                   plan keeps unchanged packages in byte-identical layers.
#                   A missing or non-chunked image is fine (a new plan is made).
#
# Environment:
#   PODMAN       podman command to use (default: "sudo podman")
#   MAX_LAYERS   maximum number of layers (default: 96)
#
# The tool is rpm-ostree's `compose build-chunked-oci`, run from the source
# image itself (fedora-bootc ships it; `bootc-base-imagectl rechunk` is a thin
# wrapper around the same command). The image rootfs is mounted read-only and
# the result is written to an OCI directory, so the container never touches
# the host's containers-storage directly; this keeps it working with older
# podman releases on CI runners.
#
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
    sed -n '3,17p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
fi

SRC="$1"
DST="$2"
PREV="${3:-}"
MAX_LAYERS="${MAX_LAYERS:-96}"
read -r -a PODMAN <<< "${PODMAN:-sudo podman}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/dahcore-rechunk.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Empty OCI layout for rpm-ostree to write into.
mkdir -p "$WORK/oci"
printf '{"imageLayoutVersion":"1.0.0"}\n' > "$WORK/oci/oci-layout"
printf '{"schemaVersion":2,"manifests":[]}\n' > "$WORK/oci/index.json"

# The image's own policy.json only trusts signed ghcr.io/den4enko/dahcore
# and rejects the oci: transport used here; this policy only applies inside
# the rechunk container.
printf '{"default":[{"type":"insecureAcceptAnything"}]}\n' > "$WORK/policy.json"

# Carry the source image labels (OCI metadata, containers.bootc) over.
LABEL_ARGS=()
while IFS= read -r label; do
    LABEL_ARGS+=("--label=${label}")
done < <("${PODMAN[@]}" image inspect --format '{{json .Config.Labels}}' "$SRC" \
            | jq -r 'to_entries[]
                     | select(.key | test("^(io\\.buildah\\.|ostree\\.|rpmostree\\.)") | not)
                     | "\(.key)=\(.value)"')

RPM_OSTREE=(
    rpm-ostree compose build-chunked-oci
    --bootc
    --format-version=1
    "--max-layers=${MAX_LAYERS}"
    --rootfs=/rootfs
    "${LABEL_ARGS[@]}"
    --output=oci:/work/oci:dahcore-rechunk-tmp
)
[[ -n "$PREV" ]] && RPM_OSTREE+=("--previous-build=${PREV}")

echo "==> Rechunking ${SRC} -> ${DST}${PREV:+ (previous build: ${PREV})}"
# shellcheck disable=SC2016  # expanded by bash inside the container
"${PODMAN[@]}" run --rm --privileged --security-opt label=disable \
    --mount "type=image,src=${SRC},dst=/rootfs" \
    -v "$WORK:/work" \
    -v "$WORK/policy.json:/etc/containers/policy.json:ro" \
    -e "WORK_OWNER=$(id -u):$(id -g)" \
    --entrypoint /bin/bash \
    "$SRC" -c '"$@"; rc=$?; chown -R "$WORK_OWNER" /work; exit $rc' _ "${RPM_OSTREE[@]}"

IMAGE_ID="$("${PODMAN[@]}" pull -q "oci:${WORK}/oci:dahcore-rechunk-tmp")"
"${PODMAN[@]}" tag "$IMAGE_ID" "$DST"
# podman names images pulled from an oci: layout after the reference; drop it
while IFS= read -r name; do
    [[ "$name" == *dahcore-rechunk-tmp* ]] && "${PODMAN[@]}" untag "$IMAGE_ID" "$name"
done < <("${PODMAN[@]}" image inspect --format '{{range .RepoTags}}{{println .}}{{end}}' "$IMAGE_ID")
echo "==> ${DST} ($("${PODMAN[@]}" image inspect --format '{{len .RootFS.Layers}}' "$DST") layers)"
