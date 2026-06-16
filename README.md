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
sudo dd if=/tmp/odroid-hc4-nixos.img of=/dev/sdX bs=4M conv=fsync status=progress oflag=sync
```

## First Boot

Insert the SD card, connect Ethernet, power on.

**First boot takes longer** — the root filesystem is expanded to fill the SD card before
the system comes up. On a 32 GB card this adds roughly 2–3 minutes on top of the normal
~30s boot time. Subsequent boots are fast.

**SSH:** `ssh root@192.168.12.120` (password: `nixos`)
**Serial:** `ttyAML0` at 115200 baud 8N1

The static IP `192.168.12.120/24` is always assigned; DHCP also runs alongside it.

## Post-flash installs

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
| `/dtb/meson-sm1-odroid-hc4.dtb`     | Device tree       |
| `/boot.scr`                         | U-Boot boot script|

## Project Structure

```
build/odroidhc4/
├── flake.nix             # Outputs: sdImage, u-boot, nixosConfig check
├── configuration.nix     # NixOS config: kernel, boot, networking, services
├── overlay/
│   └── odroid-c4.nix    # u-boot-odroid-c4 derivation (prebuilt FIP)
└── blob/
    └── armbian-fip-odroid-hc4.bin   # Prebuilt U-Boot FIP extracted from Armbian
```

## Customising

Edit `configuration.nix`, then rebuild and reflash.

Common changes:

```nix
# Root password
users.users.root.initialPassword = "changeme";

# SSH authorised key
users.users.root.openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAA..." ];

# Timezone
time.timeZone = "Europe/Berlin";

# Fan thresholds (°C)
hardware.fancontrol.config = ''
  MINTEMP=hwmon2/pwm1=45
  MAXTEMP=hwmon2/pwm1=65
'';

# Extra packages
environment.systemPackages = with pkgs; [ htop tmux ];
```


### USB keyboard detail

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

# Boot files at partition root
sudo losetup -fP /tmp/hc4.img
sudo mount /dev/loop0p1 /mnt
ls -lh /mnt/Image /mnt/initrd /mnt/boot.scr /mnt/dtb/
sudo umount /mnt && sudo losetup -d /dev/loop0
```
