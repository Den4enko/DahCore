# DahCore local workflow. Run `just` to list recipes.
#
# Images live in rootful podman storage (bootc-image-builder needs it), so
# podman runs through sudo. Nothing else needs root: VM disks are uploaded
# through libvirt (qemu:///system) and BIB output is chowned back to you.

set shell := ["bash", "-euo", "pipefail", "-c"]

podman := env("PODMAN", "sudo podman")
image := "localhost/dahcore"
registry_image := "ghcr.io/den4enko/dahcore"
bib_image := env("BIB_IMAGE", "quay.io/centos-bootc/bootc-image-builder:latest")
output := justfile_directory() / "output"

# Test VM (virt variant by default)
libvirt_uri := env("LIBVIRT_DEFAULT_URI", "qemu:///system")
vm_name := env("VM_NAME", "dahcore-test")
vm_pool := env("VM_POOL", "default")
vm_network := env("VM_NETWORK", "default")
vm_mac := env("VM_MAC", "52:54:00:da:c0:01")
vm_ip := env("VM_IP", "192.168.122.50")
vm_prefix := env("VM_PREFIX", "24")
vm_gateway := env("VM_GATEWAY", "192.168.122.1")
vm_dns := env("VM_DNS", "192.168.122.1")
vm_search := env("VM_SEARCH", "dahcore.test")
vm_user := env("VM_USER", "dahcore")
vm_memory := env("VM_MEMORY", "2048")
vm_vcpus := env("VM_VCPUS", "2")
# Public key to put into the VM; defaults to the first ~/.ssh/*.pub
ssh_pubkey := env("SSH_PUBKEY", "")
# Optional cloud-init vendor-data file (like Proxmox `--cicustom vendor=...`)
vm_vendor_data := env("VM_VENDOR_DATA", "")

default:
    @just --list

# Build an image variant (metal or virt) as localhost/dahcore:<variant>-build
build variant="metal":
    @[[ "{{ variant }}" =~ ^(metal|virt)$ ]] || { echo "variant must be metal or virt" >&2; exit 1; }
    {{ podman }} build --pull=newer \
        --build-arg VARIANT={{ variant }} \
        -t {{ image }}:{{ variant }}-build .

# Rechunk <variant>-build into localhost/dahcore:<variant> (reuses the published layer plan)
rechunk variant="metal":
    PODMAN="{{ podman }}" build/rechunk.sh \
        {{ image }}:{{ variant }}-build \
        {{ image }}:{{ variant }} \
        docker://{{ registry_image }}:{{ if variant == "virt" { "virt" } else { "latest" } }}

# Build a qcow2 disk image with bootc-image-builder (output/<variant>/qcow2/disk.qcow2)
qcow2 variant="virt": (_bib variant "qcow2")

# Build an interactive Anaconda installer ISO (output/<variant>/bootiso/install.iso)
iso variant="metal": (_bib variant "anaconda-iso" "-v " + justfile_directory() / "installer/config.toml" + ":/config.toml:ro")

_bib variant type extra="":
    mkdir -p "{{ output }}/{{ variant }}"
    {{ podman }} run --rm --privileged --pull=newer \
        --security-opt label=type:unconfined_t \
        -v "{{ output }}/{{ variant }}:/output" \
        -v /var/lib/containers/storage:/var/lib/containers/storage \
        {{ extra }} \
        {{ bib_image }} \
        --type {{ type }} \
        --rootfs xfs \
        --use-librepo=True \
        --chown "$(id -u):$(id -g)" \
        {{ image }}:{{ variant }}

# Boot output/<variant>/qcow2/disk.qcow2 in libvirt with a cloud-init seed (static IP)
run-vm variant="virt":
    #!/usr/bin/env bash
    set -euo pipefail
    export LIBVIRT_DEFAULT_URI="{{ libvirt_uri }}"
    disk="{{ output }}/{{ variant }}/qcow2/disk.qcow2"
    [[ -f "$disk" ]] || { echo "missing $disk, run: just qcow2 {{ variant }}" >&2; exit 1; }
    pubkey="{{ ssh_pubkey }}"
    if [[ -z "$pubkey" ]]; then
        pubkey="$(compgen -G "$HOME/.ssh/*.pub" | head -n1 || true)"
    fi
    [[ -n "$pubkey" && -f "$pubkey" ]] || { echo "no SSH public key; set SSH_PUBKEY=/path/key.pub" >&2; exit 1; }
    if virsh dominfo "{{ vm_name }}" &>/dev/null; then
        echo "VM {{ vm_name }} already exists; run: just clean-vm" >&2; exit 1
    fi

    seed="$(mktemp -d)"; trap 'rm -rf "$seed"' EXIT
    # Same shape as the NoCloud data Proxmox VE generates
    cat > "$seed/meta-data" <<EOF
    instance-id: {{ vm_name }}-$(date +%s)
    local-hostname: {{ vm_name }}
    EOF
    cat > "$seed/user-data" <<EOF
    #cloud-config
    hostname: {{ vm_name }}
    manage_etc_hosts: true
    user: {{ vm_user }}
    ssh_authorized_keys:
      - $(cat "$pubkey")
    chpasswd:
      expire: false
    users:
      - default
    package_upgrade: true
    EOF
    cat > "$seed/network-config" <<EOF
    version: 1
    config:
      - type: physical
        name: eth0
        mac_address: '{{ vm_mac }}'
        subnets:
          - type: static
            address: '{{ vm_ip }}/{{ vm_prefix }}'
            gateway: '{{ vm_gateway }}'
      - type: nameserver
        address:
          - '{{ vm_dns }}'
        search:
          - '{{ vm_search }}'
    EOF
    vendor=()
    [[ -n "{{ vm_vendor_data }}" ]] && vendor=(-V "{{ vm_vendor_data }}")
    cloud-localds -N "$seed/network-config" "${vendor[@]}" "$seed/seed.iso" "$seed/user-data" "$seed/meta-data"

    # Upload through libvirt so no root access to the pool directory is needed
    upload() {
        local name="$1" file="$2" format="$3"
        virsh vol-delete --pool "{{ vm_pool }}" "$name" &>/dev/null || true
        virsh vol-create-as "{{ vm_pool }}" "$name" "$(stat -c %s "$file")" --format "$format" >/dev/null
        virsh vol-upload --pool "{{ vm_pool }}" "$name" "$file"
    }
    upload "{{ vm_name }}.qcow2" "$disk" qcow2
    upload "{{ vm_name }}-seed.iso" "$seed/seed.iso" raw
    virsh pool-refresh "{{ vm_pool }}" >/dev/null

    # Mirrors a Proxmox VM: SeaBIOS, virtio-scsi disk, virtio NIC, serial0, agent
    virt-install \
        --name "{{ vm_name }}" \
        --memory "{{ vm_memory }}" --vcpus "{{ vm_vcpus }}" \
        --os-variant fedora-unknown \
        --import \
        --controller type=scsi,model=virtio-scsi \
        --disk "vol={{ vm_pool }}/{{ vm_name }}.qcow2,format=qcow2,bus=scsi" \
        --disk "vol={{ vm_pool }}/{{ vm_name }}-seed.iso,device=cdrom,bus=sata" \
        --network "network={{ vm_network }},model=virtio,mac={{ vm_mac }}" \
        --channel unix,target.type=virtio,target.name=org.qemu.guest_agent.0 \
        --memballoon virtio \
        --graphics none \
        --console pty,target.type=serial \
        --noautoconsole
    echo "VM {{ vm_name }} started: 'virsh -c {{ libvirt_uri }} console {{ vm_name }}' or 'just ssh-vm'"

# SSH into the test VM (arguments are passed to ssh as the remote command)
[positional-arguments]
ssh-vm *args:
    #!/usr/bin/env bash
    set -euo pipefail
    pubkey="{{ ssh_pubkey }}"
    [[ -n "$pubkey" ]] || pubkey="$(compgen -G "$HOME/.ssh/*.pub" | head -n1 || true)"
    key=()
    [[ -n "$pubkey" && -f "${pubkey%.pub}" ]] && key=(-i "${pubkey%.pub}")
    exec ssh "${key[@]}" \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
        "{{ vm_user }}@{{ vm_ip }}" "$@"

# Remove the test VM and its volumes
clean-vm:
    #!/usr/bin/env bash
    export LIBVIRT_DEFAULT_URI="{{ libvirt_uri }}"
    virsh destroy "{{ vm_name }}" &>/dev/null || true
    virsh undefine "{{ vm_name }}" --nvram &>/dev/null || virsh undefine "{{ vm_name }}" &>/dev/null || true
    for v in "{{ vm_name }}.qcow2" "{{ vm_name }}-seed.iso"; do
        virsh vol-delete --pool "{{ vm_pool }}" "$v" &>/dev/null || true
    done

# Remove the test VM, build output and local DahCore images
clean: clean-vm
    rm -rf "{{ output }}"
    {{ podman }} images --format '{{{{.Repository}}:{{{{.Tag}}' \
        | grep -E '^{{ image }}:' | xargs -r {{ podman }} rmi -f
