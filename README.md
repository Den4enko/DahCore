# DahCore

Minimal, immutable image-based OS for homelab servers based on [Fedora bootc](https://github.com/containers/bootc) (Fedora 45).

The whole OS is a signed container image, `ghcr.io/den4enko/dahcore`. Machines
pull updates with `bootc`, apply them on reboot and can roll back to the
previous image at any time.

---

## Variants

| | `metal` | `virt` |
|---|---|---|
| For | bare-metal servers | VMs on KVM/QEMU (Proxmox VE) |
| Tags | `latest`, `45`, `45.YYYYMMDD` | `virt`, `virt-45`, `virt-45.YYYYMMDD` |
| Delivered as | installer ISO | qcow2 disk with cloud-init |
| Firmware, microcode, fwupd | ✔ | — |
| SMART, sensors, NVMe/USB tools | ✔ (`smartd` on) | — |
| PCP metrics (Cockpit metrics history) | ✔ | — (Cockpit shows live graphs only) |
| KVM host (libvirt + QEMU, `cockpit-machines`) | ✔ | — |
| cloud-init, `qemu-guest-agent` | — | ✔ |
| Cockpit (`:9090`) | on | installed, **off** by default |
| firewalld | installed, **off** by default | installed, **off** by default |
| tuned | ✔ (profile auto-detected) | — (kernel defaults) |
| Kernel console | default | `tty0` + `ttyS0,115200` (Proxmox `serial0`) |

**Both variants** contain: Podman (plus the optional `krun` microVM runtime), Cockpit (files, networking, ostree updates,
podman, storage, SELinux), OpenSSH, systemd-resolved, zram swap, Btrfs/LVM tools, WireGuard,
[`proxmox-backup-client`](#backups-to-proxmox-backup-server) and CLI tools (`htop`, `btop`, `tmux`,
`micro`, `nano`, `fish`, `fastfetch`, `jq`, `ncdu`, `git`, `rsync`, …), plus
[`user-migrate`](rootfs/common/usr/bin/user-migrate), which moves a rootless
user with their containers/quadlets to another host.

Updates are applied automatically by `bootc-fetch-apply-updates.timer`;
the machine reboots into the new image only if there is one:
- `metal`: checks **every day at 03:00** local time (+ up to 30 min);
- `virt`: checks **every day at 22:00 UTC** (+ up to 30 min), after the daily image build.

Images are built every day, but `latest` and `virt` move to a new build, and
machines reboot, only when there is a reason
([`build/release-check.sh`](build/release-check.sh)):
- the current release is 30 days old;
- the build fixes a security advisory in a key package (kernel, Podman and its
  runtime and network stack, OpenSSH, OpenSSL, Cockpit, GnuTLS, glibc, systemd),
  or a Critical one in any package;
- the *Build DahCore images* workflow was started by hand
  (`gh workflow run build.yml`).

A push to `main` is only published under its date (`45.YYYYMMDD`,
`virt-45.YYYYMMDD`) and reaches machines with the next release.

Manually: `sudo bootc upgrade --apply` installs the current release. To get
newer packages before the next one, start the workflow by hand as above (this
releases to all machines), then upgrade. Back to the previous image:
`sudo bootc rollback && sudo systemctl reboot`.

### Automatic rollback

If an updated image does not boot, the machine returns to the previous one by
itself ([greenboot](https://github.com/fedora-iot/greenboot-rs) + a boot
counter in GRUB):

- a kernel panic or a failure in the initramfs reboots the machine instead of
  hanging; after 3 failed boots GRUB starts the previous image;
- after boot, a health check waits for `sshd` (skipped if you disabled it);
  if it keeps failing, the machine rolls back too. Add your own checks as
  executable scripts in `/etc/greenboot/check/required.d/`.

The update timer may install the same broken image again at its next run; the
machine then rolls back again, until a fixed image is published. To stop that:
`sudo systemctl disable --now bootc-fetch-apply-updates.timer`.

**Machines installed from an ISO or qcow2 older than `45.20261217`** need one
manual step, because image updates do not change the GRUB config. Run it once,
after updating to an image that has greenboot (it does nothing if the counter
is already there):

```bash
sudo mount -o remount,rw /boot
sudo grep -q boot_counter /boot/grub2/grub.cfg /boot/grub2/custom.cfg 2>/dev/null ||
  sudo tee -a /boot/grub2/custom.cfg > /dev/null < /usr/lib/bootupd/grub2-static/configs.d/08_greenboot.cfg
```

The rollback protects updates installed after that.

### Containers in a microVM (krun)

`crun-krun` is installed in both variants but used only when asked for: each
such container runs in its own lightweight KVM virtual machine (libkrun) with
its own kernel. It works rootless, with SELinux, volumes, published ports and
`--memory`; a container gets 1 GiB of RAM unless `--memory` says otherwise and
starts in about half a second.

```bash
podman run --rm --runtime=krun alpine uname -r
```

In a quadlet: `PodmanArgs=--runtime=krun`. It needs `/dev/kvm`, so on `virt`
enable nested virtualization for the VM (Proxmox: CPU type `host`).

libkrun is Fedora's own package rebuilt without GPU and sound support for the
guest ([`build/libkrun.sh`](build/libkrun.sh)): the stock build pulls in
Mesa, LLVM and PipeWire, ~290 MB the image does not need. The version follows
Fedora's.

### Backups to Proxmox Backup Server

`proxmox-backup-client` (with `pxar`) is installed in both variants. Fedora
does not package it, so the image takes Proxmox's statically linked build
(`proxmox-backup-client-static`) from Proxmox's client repository, verified
with their release key ([`build/pbs-client.sh`](build/pbs-client.sh)). Every
image build picks up the latest stable release.

```bash
export PBS_REPOSITORY='backup@pbs@pbs.example.lan:datastore'
export PBS_PASSWORD='...'          # or an API token: user@pbs!token@host:store
proxmox-backup-client backup etc.pxar:/etc home.pxar:/var/home
proxmox-backup-client snapshot list
```

On `virt` this is for file-level backups from inside the guest; Proxmox VE
itself backs up whole VMs.

### Firewall

`firewalld` is installed in both variants but disabled, so nothing is
filtered until you turn it on. Its default zone (`public`) only allows SSH,
mDNS and DHCPv6; allow Cockpit before enabling it, or `:9090` becomes
unreachable:

```bash
sudo firewall-offline-cmd --add-service=cockpit   # works while firewalld is stopped
sudo systemctl enable --now firewalld
```

Once it runs, Cockpit's *Networking* page manages the zones and services.

---

## Bare metal: install from ISO

👉 **[DahCore installer ISO (metal)](https://nightly.link/Den4enko/DahCore/workflows/build-disks.yml/main/dahcore-metal-iso.zip)**

1. Download the zip and unpack it (`dahcore-metal-45.YYYYMMDD.iso` + `.sha256`).
   Check it: `sha256sum -c dahcore-metal-*.iso.sha256`.
2. Write the ISO to a USB drive:
   - [Ventoy](https://www.ventoy.net/) (copy the `.iso` onto the drive)
   - [Rufus](https://rufus.ie/) (Windows)
   - [BalenaEtcher](https://etcher.balena.io/) or `dd` (Linux/macOS):
     ```bash
     sudo dd if=dahcore-metal-45.YYYYMMDD.iso of=/dev/sdX bs=4M status=progress conv=fsync
     ```
3. Boot the server from the drive. The Anaconda installer is interactive:
   choose the disk and partitioning, create an admin user (tick
   *administrator*) and add an SSH key or password.
4. After the reboot the system follows `ghcr.io/den4enko/dahcore:latest`.
   Cockpit is at `https://<server>:9090`.

## Switching between variants

Any DahCore machine can move to another tag or variant; `/etc` and `/var`
are kept:

```bash
sudo bootc switch ghcr.io/den4enko/dahcore:virt     # e.g. a metal install running in a VM
sudo bootc switch ghcr.io/den4enko/dahcore:latest   # back to metal
sudo systemctl reboot
```

Pin a date with `:45.YYYYMMDD` / `:virt-45.YYYYMMDD`. Machines installed from
the old Fedora 44 image move to 45 by themselves: `latest` now points at 45.

## Proxmox VE (virt)

👉 **[DahCore qcow2 (virt)](https://nightly.link/Den4enko/DahCore/workflows/build-disks.yml/main/dahcore-virt-qcow2.zip)**

Create a template once (on the Proxmox host; adjust the VM id, storage
`local-lvm` and bridge `vmbr0`):

```bash
unzip dahcore-virt-qcow2.zip && sha256sum -c dahcore-virt-*.qcow2.sha256

qm create 9000 --name dahcore-virt --ostype l26 \
  --memory 2048 --cores 2 --cpu host \
  --scsihw virtio-scsi-single \
  --net0 virtio,bridge=vmbr0 \
  --serial0 socket --vga serial0 \
  --agent enabled=1
qm disk import 9000 dahcore-virt-45.*.qcow2 local-lvm   # `qm importdisk` on older PVE
qm set 9000 --scsi0 local-lvm:vm-9000-disk-0,discard=on,ssd=1
qm set 9000 --ide2 local-lvm:cloudinit
qm set 9000 --boot order=scsi0
qm disk resize 9000 scsi0 32G
qm template 9000
```

Then create VMs from it:

```bash
qm clone 9000 101 --name srv1 --full
qm set 101 --ciuser admin --sshkeys ~/.ssh/id_ed25519.pub \
  --ipconfig0 ip=192.168.1.50/24,gw=192.168.1.1 \
  --nameserver 192.168.1.1 --searchdomain lan
qm start 101
qm terminal 101      # serial console (Ctrl+O to leave)
```

What the image does with this:

- cloud-init reads the Proxmox NoCloud drive (ConfigDrive works too). The user
  (default `dahcore`, or `--ciuser`) is created in `/var/home`, gets the SSH
  keys and passwordless `sudo` (group `wheel`). SSH password login is off.
- Network settings (`--ipconfig0`, DNS, search domain) are written as
  NetworkManager profiles.
- The root filesystem grows to the disk size on every boot, so
  `qm disk resize` followed by a reboot is enough.
- SSH host keys are generated on first boot and kept afterwards. Proxmox
  changes the cloud-init instance-id whenever a Cloud-Init setting of the VM
  is edited; cloud-init then re-applies the user, keys, hostname and network
  (and runs `runcmd` again), but no longer replaces the host keys. Clone only
  from a template that was never booted; otherwise remove the keys before
  converting a VM to a template: `sudo rm /etc/ssh/ssh_host_*`.
- `qemu-guest-agent` runs, so Proxmox shows the IPs and can shut down cleanly.
- Package-installing cloud-init modules (`package_upgrade`, `packages`,
  `yum_repos`, …) are disabled. Software comes with the image; run apps as
  Podman containers/quadlets.

> `cloud-init status` reports `degraded done` on Proxmox. The reason is a
> deprecation warning about the `user:` key that Proxmox itself writes into
> user-data; nothing failed.

### Enabling Cockpit

Cockpit is installed but `cockpit.socket` is disabled. It logs in with a
password, so set one with `--cipassword` (SSH still only accepts keys).
Enable the socket on first boot with a vendor-data snippet. Proxmox merges it
with its own user-data, so users and keys keep working:

```bash
# on the Proxmox host; the storage must allow the "snippets" content type
cat > /var/lib/vz/snippets/dahcore-cockpit.yaml <<'EOF'
#cloud-config
runcmd:
  - [systemctl, enable, --now, cockpit.socket]
EOF
qm set 101 --cicustom "vendor=local:snippets/dahcore-cockpit.yaml" --cipassword 'change-me'
```

On a running VM, simply run `sudo systemctl enable --now cockpit.socket`.

## Image signatures

Images are signed with [cosign](https://github.com/sigstore/cosign) by
digest. The public key is [`dahcore.pub`](rootfs/common/etc/pki/containers/dahcore.pub).
DahCore machines enforce it: `/etc/containers/policy.json` accepts
`ghcr.io/den4enko/dahcore` only with a valid signature (sigstore attachments
are enabled in `/etc/containers/registries.d/ghcr.yaml`), so `bootc upgrade`
and `bootc switch` refuse unsigned or foreign images from that repository.

Check an image yourself:

```bash
cosign verify --key rootfs/common/etc/pki/containers/dahcore.pub \
  --insecure-ignore-tlog=true ghcr.io/den4enko/dahcore:latest
```

`--insecure-ignore-tlog` is needed because signatures are not uploaded to the
public Rekor transparency log. The same policy rejects every source that is
not listed (default `reject`), including local archives. Use
`skopeo copy --insecure-policy …` for one-off imports, e.g. `podman load`
of a tarball.

## Building locally

Requirements: Fedora with `podman`, [`just`](https://github.com/casey/just),
and for test VMs `libvirt`, `virt-install` and `cloud-utils` (`cloud-localds`).
Images are built in rootful podman storage (`sudo podman`); nothing else
needs root.

```bash
just build virt      # build localhost/dahcore:virt-build (metal is the default)
just rechunk virt    # split into package-grouped layers -> localhost/dahcore:virt
just qcow2           # output/virt/qcow2/disk.qcow2 (bootc-image-builder)
just iso             # output/metal/bootiso/install.iso (interactive installer)

just run-vm          # boot the qcow2 in libvirt (qemu:///system, network "default")
                     # with a cloud-init seed: static IP 192.168.122.50, your ~/.ssh/*.pub
just ssh-vm          # ssh dahcore@192.168.122.50
virsh -c qemu:///system console dahcore-test   # serial console
just clean-vm        # remove the VM; `just clean` also removes output/ and images
```

Settings can be overridden through environment variables, e.g.
`SSH_PUBKEY=~/.ssh/other.pub VM_IP=192.168.122.60 just run-vm`
(see the top of the [`Justfile`](Justfile)).

### Layout

| Path | Purpose |
|---|---|
| `Containerfile` | `FEDORA_VERSION` / `VARIANT` build args; runs `build/build.sh` and `bootc container lint` |
| `build/build.sh` | entry point: `common.sh` + `<variant>.sh`, rootfs overlay, `/var` → tmpfiles.d |
| `build/{common,metal,virt}.sh` | package lists and service setup per variant |
| `build/{libkrun,pbs-client}.sh` | separate Containerfile stages: libkrun without GPU/sound, Proxmox Backup client |
| `build/rechunk.sh` | rechunking with `rpm-ostree compose build-chunked-oci` |
| `build/release-check.sh` | decides whether a daily build is released to `latest` / `virt` |
| `rootfs/{common,metal,virt}/` | files copied into the image |
| `installer/config.toml` | bootc-image-builder config for the interactive ISO |
| `.github/workflows/` | `build.yml` (images, signing), `build-disks.yml` (ISO, qcow2, monthly) |

Rechunking groups files by RPM package into reproducible layers (up to 96) and
reuses the layer plan of the published image. After a typical rebuild, only
the layers of changed packages are downloaded: in testing, an update needed
4 of 97 layers.
