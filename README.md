# NixOS SD Image — Odroid HC4

Reproducible NixOS image for the Odroid HC4 (Amlogic S905X3 / SM1 / G12A, aarch64).
Cross-compiled on x86_64; no QEMU emulation needed.

## Prerequisites

- x86_64 Linux with [Nix](https://nixos.org/download) and flakes enabled
- SD card ≥ 8 GB

## Build

```bash
cd build/odroidhc4
nix build .#sdImage
# result/odroid-hc4-nixos.img.zst
```

Other targets:

```bash
nix build .#u-boot          # U-Boot FIP only
nix build .#checks.x86_64-linux.nixosConfig   # fast config-eval check (no image)
```

## Flash

```bash
# Identify your SD card first
lsblk

# Decompress and write (replace /dev/sdX)
zstd -d result/odroid-hc4-nixos.img.zst -o /tmp/hc4.img
sudo dd if=/tmp/hc4.img of=/dev/sdX bs=4M conv=fsync status=progress oflag=sync
```

## First Boot

Insert the SD card, connect Ethernet, power on.

**First boot takes longer** — the root filesystem is expanded to fill the SD card before
the system comes up. On a 32 GB card this adds roughly 2–3 minutes on top of the normal
~30s boot time. Subsequent boots are fast.

**SSH:** `ssh root@192.168.12.120` (password: `nixos`)
**Serial:** `ttyAML0` at 115200 baud 8N1

The static IP `192.168.12.120/24` is always assigned; DHCP also runs alongside it.

## Managing the Device

After first boot `/etc/nixos/` is ready on the device — edit there and apply changes
without reflashing:

```bash
ssh root@192.168.12.120

# Edit the configuration
vi /etc/nixos/configuration.nix

# Apply changes
nixos-rebuild switch
```

`hardware.nix` contains kernel parameters, modules, fans, and filesystem definitions.
Edit it only for hardware-level changes; day-to-day customisation goes in `configuration.nix`.

`nixos-rebuild --rollback` works: the SD image creates a system profile at
`/nix/var/nix/profiles/system`, and boot loads via `init=/nix/var/nix/profiles/system/init`.
An `update-boot-files` activation script (in `hardware.nix`) copies `/Image`, `/initrd`, and
`/dtb/meson-sm1-odroid-hc4.dtb` to the ext4 root on every `nixos-rebuild switch` so U-Boot
always finds the correct kernel/initrd for the active generation.

## Post-Flash Installs

Some tools cannot be cross-compiled (OCaml-based packages) so they are not baked into
the image. Install them once on the device after first boot — they survive reboots but
must be reinstalled after a reflash:

```bash
ssh root@192.168.12.120

# Unison file synchroniser (OCaml — fetches pre-built aarch64 binary from cache.nixos.org)
nix --extra-experimental-features "nix-command flakes" profile install nixpkgs#unison
```

## Image Layout

```
Sector 0:        MBR  (partition type 0x83, signature 0x55aa)
Sectors 1–2586:  U-Boot FIP  (~1.3 MB, magic: f0 f1 2e ef)
Sectors 8192+:   ext4 root  (LABEL=NIXOS_SD)
```

No FAT32 partition. Boot files live at the ext4 root (not `/boot/`):

| Path                                | Contents          |
|-------------------------------------|-------------------|
| `/Image`                            | aarch64 kernel    |
| `/initrd`                           | NixOS initramfs   |
| `/dtb/meson-sm1-odroid-hc4.dtb`     | Device tree (GPU node disabled — see below) |
| `/boot.scr`                         | U-Boot boot script|
| `/nix/var/nix/profiles/system`      | Symlink → active NixOS generation (enables rollback) |

**DTB modification:** The Odroid HC4 DTB is patched at build time (and on every
`nixos-rebuild switch`) to set `status = "disabled"` on the GPU node
(`/soc/gpu@ffe40000`). Without this, the kernel's Panfrost DRM driver tries to
find a `mali` voltage regulator that does not exist on the HC4 — the GPU shares
the VDDEE rail and has no dedicated regulator in the device tree.

## Project Structure

```
build/odroidhc4/
├── flake.nix               # Outputs: sdImage, u-boot, nixosConfigurations, checks
├── configuration.nix       # NixOS config → /etc/nixos/configuration.nix on device
├── hardware.nix            # Hardware config → /etc/nixos/hardware.nix on device
├── sd-image.nix            # SD image build only (boot script, FIP assembly) — not on device
├── overlay/
│   └── odroid-c4.nix      # u-boot-odroid-c4 derivation (prebuilt FIP)
└── blob/
    └── armbian-fip-odroid-hc4.bin   # Prebuilt U-Boot FIP extracted from Armbian
```

`configuration.nix` and `hardware.nix` are baked into the image at `/etc/nixos/`.
`sd-image.nix` is build-host only and is not present on the device.

## Customising

Edit `/etc/nixos/configuration.nix` on the device, then `nixos-rebuild switch`.
Or edit locally, rebuild the image, and reflash.

Common changes in `configuration.nix`:

```nix
# Root password
users.users.root.initialPassword = "changeme";

# SSH authorised key
users.users.root.openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAA..." ];

# Timezone
time.timeZone = "Europe/Berlin";

# Extra packages
environment.systemPackages = with pkgs; [ mdadm cryptsetup e2fsprogs mc htop tmux ];
```

Hardware-specific overrides in `hardware.nix`:

```nix
# Fan thresholds (°C)
hardware.fancontrol.config = ''
  MINTEMP=hwmon2/pwm1=45
  MAXTEMP=hwmon2/pwm1=65
'';
```

## USB Keyboard Detail

QMK split keyboards (e.g. cheapino, VID `FEE3:0000`) are unstable for ~2.8s during cold
boot. Linux's connect-debounce fails and the USB port stays stuck. The `usb-rebind` service
fires after udevd is up (keyboard has settled by then) and rebinds the dwc3 controller,
causing a fresh enumeration. Verify after flashing:

```bash
systemctl status usb-rebind
lsusb | grep FEE3
```

## Verify Image (optional)

```bash
zstd -d result/odroid-hc4-nixos.img.zst -o /tmp/hc4.img

# MBR signature (expect: 55 aa)
dd if=/tmp/hc4.img bs=512 count=1 2>/dev/null | tail -c 2 | hexdump -C

# FIP magic (expect: f0 f1 2e ef)
dd if=/tmp/hc4.img bs=512 skip=1 count=1 2>/dev/null | head -c 4 | hexdump -C

# Boot files and /etc/nixos at partition root
sudo losetup -fP /tmp/hc4.img
sudo mount /dev/loop0p1 /mnt
ls -lh /mnt/Image /mnt/initrd /mnt/boot.scr /mnt/dtb/
ls -lh /mnt/etc/nixos/
sudo umount /mnt && sudo losetup -d /dev/loop0
```
