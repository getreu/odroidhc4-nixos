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

**First boot takes longer** — the root file system is expanded to fill the SD
card before the system comes up. On a 32 GB card this adds roughly 2–3 minutes
on top of the normal ~30s boot time. Subsequent boots are fast.

- **SSH:** `sshroot@192.168.12.119` (password: `nixos`)
- **Serial:** `ttyAML0` at 115200 baud 8N1 (needs board access)

The static IP `192.168.12.119/24` is always assigned; DHCP also runs alongside
it.

If network is not available, connect an HDMI screen and an USB keyboard to your
Odroid HC4 and login is root (password `nixos`).

## Managing the Device

After first boot `/etc/nixos/` is ready on the device — edit there and apply
changes without reflashing:

```bash
ssh root@192.168.12.119

# Edit the configuration
nano /etc/nixos/configuration.nix

# Apply changes
nixos-rebuild switch
```

`hardware.nix` contains kernel parameters, modules, fans, and file system
definitions. Edit it only for hardware-level changes; day-to-day customization
goes in `configuration.nix`.

### Rollback

If a `nixos-rebuild switch` breaks the running system (wrong packages, bad
config), roll back while the device is still reachable over SSH:

```bash
nixos-rebuild --rollback switch
```

This switches back to the previous generation **and** re-runs the activation
scripts, so `/Image`, `/initrd`, and `/dtb/meson-sm1-odroid-hc4.dtb` at the ext4
root are restored to the previous generation's kernel and `initrd`. The device
is safe to reboot immediately after.

**How it works:** U-Boot always loads `/Image`, `/initrd`, and the DTB
from fixed paths at the ext4 root — it has no concept of generations.
The `update-boot-files` activation script (in `hardware.nix`) copies the
active generation's kernel, initrd, and DTB to those fixed paths on every
`nixos-rebuild switch` or `--rollback switch`. The NixOS profile symlink
`/nix/var/nix/profiles/system` → `system-N-link` is updated in the same
activation, so `init=/nix/var/nix/profiles/system/init` in the kernel cmdline
always points to the correct user space generation.

**If the device no longer boots** (kernel hung at "Starting kernel"),
**reflash** — it is the only reliable fix. The U-Boot FIP lives in sectors
1–2630 of the raw device, outside the ext4 partition. SD card corruption in that
region is invisible to file system tools but fatal to boot, and no amount of
copying files into the ext4 partition will fix it.

```bash
zstd -d result/odroid-hc4-nixos.img.zst -o /tmp/hc4.img
sudo dd if=/tmp/hc4.img of=/dev/sdX bs=4M conv=fsync status=progress oflag=sync
```

Verify the flash is bit-perfect before reinserting:

```bash
SIZE=$(stat -c%s /tmp/hc4.img) && md5sum /tmp/hc4.img && \
  sudo bash -c "dd if=/dev/sdX bs=4M 2>/dev/null" | head -c $SIZE | md5sum
# Both MD5s must match
```

After reflashing (gen 1), run `nixos-rebuild switch` again to restore gen 2 —
all packages are already in the Nix store so it completes in seconds without
downloading anything.


## Customizing

Some tools cannot be cross-compiled (OCaml-based packages) so they are not baked
into the image.

Edit `/etc/nixos/configuration.nix` on the device, then `nixos-rebuild switch`.

**First `nixos-rebuild switch` takes longer.** The image was cross-compiled on
x86_64, so the Nix store contains x86_64-built closures for aarch64 targets.
The first native rebuild replaces those with natively compiled packages — this
requires downloading substitutes from the NixOS cache. Subsequent rebuilds are
fast because only changed packages need to be fetched.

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

## Verify Image integrity (optional)

```bash
zstd -d result/odroid-hc4-nixos.img.zst -o /tmp/hc4.img

# Verify flash is bit-perfect (run after dd, replace /dev/sdX)
SIZE=$(stat -c%s /tmp/hc4.img) && md5sum /tmp/hc4.img && \
  sudo bash -c "dd if=/dev/sdX bs=4M 2>/dev/null" | head -c $SIZE | md5sum
# Both MD5s must match
```


## Verify some image properties

```bash
# MBR signature (expect: 55 aa)
dd if=/tmp/hc4.img bs=512 count=1 2>/dev/null | tail -c 2 | hexdump -C

# FIP header (expect: @AML)
dd if=/tmp/hc4.img bs=1 skip=$((512 + 16)) count=4 2>/dev/null; echo

# Boot files and /etc/nixos at partition root
sudo losetup -fP /tmp/hc4.img
sudo mount /dev/loop0p1 /mnt
ls -lh /mnt/Image /mnt/initrd /mnt/boot.scr /mnt/dtb/
ls -lh /mnt/etc/nixos/
sudo umount /mnt && sudo losetup -d /dev/loop0

```

# Technical details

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
    ├── armbian-fip-odroid-hc4.bin   # Prebuilt U-Boot FIP from Armbian's HC4 U-Boot package
    ├── armbian-fip-extraction.md    # Provenance and update procedure
    └── update-fip.sh                # Regenerates the FIP from Armbian's package
```

`configuration.nix` and `hardware.nix` are baked into the image at `/etc/nixos/`.
`sd-image.nix` is build-host only and is not present on the device.

## Image Layout

```
Sector 0:        MBR  (partition type 0x83, signature 0x55aa)
Sectors 1–2630:  U-Boot FIP  (~1.3 MB, "@AML" at offset 0x10)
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

**U-Boot memory map** — `boot.scr` loads the three boot files at fixed addresses:

| Address      | Contents  | Size (typical) |
|--------------|-----------|----------------|
| `0x04080000` | DTB       | ~76 KB         |
| `0x32000000` | initrd    | ~25 MB         |
| `0x34000000` | kernel    | ~62 MB         |

The gap between initrd end and kernel load address is ~11 MB with the current
image. The kernel `text_offset` is 0 (position-independent, 2 MB-aligned
placement); `booti` handles this correctly. If the initrd ever grows past ~31
MB, move the kernel load address up (e.g. to `0x36000000`) in `sd-image.nix`.

**DTB modification:** The Odroid HC4 DTB is patched at build time (and on
every `nixos-rebuild switch`) to set `status = "disabled"` on the GPU node
(`/soc/gpu@ffe40000`). Without this, the kernel's Panfrost DRM driver tries to
find a `mali` voltage regulator that does not exist on the HC4 — the GPU shares
the VDDEE rail and has no dedicated regulator in the device tree. The patch
is applied with `fdtput -t s`; both the cross-compiled and native `dtc` 1.7.2
produce a byte-identical DTB from the same source.


## USB Keyboard Detail

Some USB keyboards (e.g. QMK split keyboards such as the Cheapino, VID
`FEE3:0000`) are not detected after a cold boot. The exact timing was not
measured, but the observed failure is consistent with the following race:
`dwc3-meson-g12a` probes at ~1.76 s and asserts VBUS; a QMK split keyboard then
takes ~2.8 s to stabilize D+. Linux's hub connect-debounce requires D+ to be
stable for 100 ms within 1500 ms — this window expires first, the port enters
Disabled state, and once the keyboard settles the hub has already stopped
monitoring it. The keyboard stays invisible to the OS forever.

I first tried delaying VBUS via a DT `startup-delay-us` overlay, but it
does not work here for two independent reasons. First, the Amlogic S905X3 has a
single shared `regulator-usb-pwr-en` for all USB ports (confirmed in the device
tree: one `vbus-supply` on `usb@ffe09000`, no per-port entries), so VBUS cannot
be delayed for one port without affecting all others. Second, even if per-port
power control were available, xHCI initialization sends a USB bus reset (SE0)
to all ports. During cold boot the keyboard's firmware is still in its slow
cold-boot phase (establishing split-half comms), so the bus reset forces it
through that phase again — the debounce failure would just shift later in time.

The finally implemented workaround is a `usb-rebind` service. It waits until
udevd is fully up (`after = systemd-udevd.service`, plus an 8 s sleep), at
which point the keyboard has been powered for ~50 s and has long since completed
its cold-boot initialization. Unbinding and rebinding the `dwc3-meson-g12a`
controller triggers a fresh xHCI init and hub scan; the keyboard enumerates in
~261 ms — well within the debounce window. Why the full controller reset
succeeds where a VBUS delay or physical hot-plug does not is not fully
understood; it may be a `dwc3-meson-g12a` driver or hardware quirk. The
workaround applies to any USB device that loses the connect-debounce race on
early boot, not just QMK keyboards.

`usbcore.autosuspend=-1` is also set in the kernel command line to prevent the
`dwc3-meson-g12a` controller from idle-suspending USB devices (they do not wake
from autosuspend on this SoC).

Verify after flashing:

```bash
systemctl status usb-rebind

● usb-rebind.service - Rebind dwc3 USB controller to recover keyboard after debounce failure
     Loaded: loaded (/etc/systemd/system/usb-rebind.service; enabled; preset: ignored)
     Active: active (exited) since Sat 2026-06-20 17:56:54 CEST; 2 days ago
 Invocation: a65e1e9fea76498387112aa85a66379b
    Process: 1045 ExecStart=/nix/store/bvababzixk6vzy7j4hirhv4yk7z7v1k6-usb-rebind (code=exited, status=0/SUCCESS)
   Main PID: 1045 (code=exited, status=0/SUCCESS)
         IP: 0B in, 0B out
         IO: 132K read, 0B written
   Mem peak: 1.9M
        CPU: 106ms

Jun 17 18:45:01 odroidhc4 systemd[1]: Starting Rebind dwc3 USB controller to recover keyboard after debounce failure...
Jun 20 17:56:54 odroidhc4 systemd[1]: Finished Rebind dwc3 USB controller to recover keyboard after debounce failure.
```



