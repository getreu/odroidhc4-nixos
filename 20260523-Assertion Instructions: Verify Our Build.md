## Assertion Instructions: Verify Our SD Image Reproduces Armbian Boot Flow

### 1. FIP Binary — Magic Bytes & Format

**Goal:** Confirm our FIP has the same format as Armbian's (mainline U-Boot, magic `f0 f1 2e ef`).

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Check our built FIP
nix build .#u-boot
head -c 4 result/u-boot.bin | hexdump -C
# Expected: f0 f1 2e ef

# Compare against the source from Armbian image
dd if=~/Armbian2Nixos-migration/blob/armbian-fip-odroid-hc4.bin bs=512 skip=1 count=4 2>/dev/null | hexdump -C
# Expected: f0 f1 2e ef

# Both should match — same mainline U-Boot FIP format
```

### 2. Partition Layout

**Goal:** Confirm the image has the exact same sector layout as Armbian.

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Build the full SD image
nix build .#sdImage

# Check image size and sector count
ls -la result/odroid-hc4-nixos.img.zst
zstd -d result/odroid-hc4-nixos.img.zst -o /tmp/compare.img

# Sector 0: MBR (first 512 bytes should end with 0x55 0xaa)
dd if=/tmp/compare.img bs=512 count=1 | tail -c 2 | hexdump -C
# Expected: 55 aa

# Sector 1: FIP — should contain magic f0 f1 2e ef
dd if=/tmp/compare.img bs=512 skip=1 count=1 | head -c 4 | hexdump -C
# Expected: f0 f1 2e ef

# Sector 2048: Start of first (and only) partition — should be ext4 superblock
dd if=/tmp/compare.img bs=512 skip=2048 count=1 | head -c 2 | hexdump -C
# Expected: 53 ef (ext4 magic at offset 0x438, but check sector start is reasonable)

# Verify partition table
fdisk -l /tmp/compare.img
# Should show exactly ONE partition starting at sector 2048
```

### 3. Compare Against Working Armbian Image

**Goal:** Cross-reference with the known-working Armbian image.

```bash
# The Armbian image is at:
# ~/Armbian2Nixos-migration/20260523-Armbian-working.img.zst (or similar)

# Decompress if needed
cd ~/Armbian2Nixos-migration
zstd -d 20260523-Armbian-working.img.zst -o /tmp/armbian-compare.img

# Check Armbian's partition layout
fdisk -l /tmp/armbian-compare.img

# Check Armbian's FIP location and magic
dd if=/tmp/armbian-compare.img bs=512 skip=1 count=1 | head -c 4 | hexdump -C
# Expected: f0 f1 2e ef (same as ours)

# Both should have identical layout: MBR → FIP at sector 1 → partition at 2048
```

### 4. Device Tree Blob

**Goal:** Verify the correct Meson SM1 DTB is used.

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Check our DTB exists and matches Armbian's
ls -la blob/meson-sm1-odroid-hc4.dtb

# Verify configuration.nix references the correct DTB filename
grep "dtbFile" configuration.nix
# Expected: dtbFile = "meson-sm1-odroid-hc4.dtb";

# Check hardware.deviceTree.filter matches
grep -A1 "deviceTree.filter" configuration.nix
# Expected: filter = dtbFile; (where dtbFile = "meson-sm1-odroid-hc4.dtb")
```

### 5. Boot Script (boot.scr)

**Goal:** Verify the boot.cmd → boot.scr has the same behavior as Armbian's boot script.

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Check boot.cmd contents — should load from ext4 partition 1
grep -A20 "boot.cmd" configuration.nix

# Verify it:
# 1. Sets bootargs with correct console (ttyS0,115200n8)
# 2. Loads kernel from: load mmc 0:1 ${kernelAddr} /boot/Image
# 3. Loads DTB from:   load mmc 0:1 ${fdtAddr} /boot/dtb/meson-sm1-odroid-hc4.dtb
# 4. Loads initrd from: load mmc 0:1 ${ramdiskAddr} /boot/initrd
# 5. Boots with: booti ${kernelAddr} ${ramdiskAddr} ${fdtAddr}

# Compare with Armbian's boot.cmd from the working image
# Armbian typically has /boot/boot.cmd or /boot/boot.scr on the FAT partition
# Mount the Armbian image and check
mkdir -p /tmp/armbian-mount
losetup -fP /tmp/armbian-compare.img
fdisk -l /dev/loop0  # find partition numbers
# Mount first partition (FAT or ext4 depending on Armbian layout)
mount /dev/loop0p1 /tmp/armbian-mount
cat /tmp/armbian-mount/boot/boot.cmd 2>/dev/null || cat /tmp/armbian-mount/boot.cmd 2>/dev/null
# Verify our boot.cmd matches Armbian's logic (same load addresses, same paths)
umount /tmp/armbian-mount
losetup -d /dev/loop0
```

### 6. Kernel Command Line Parameters

**Goal:** Verify bootargs match Armbian's.

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Check our kernel params in configuration.nix
grep -A5 "kernelParams" configuration.nix

# Should include:
#   console=ttyS0,115200n8
#   console=tty0
#   root=LABEL=NIXOS_SD
#   rootfstype=ext4
#   rootwait

# Compare with Armbian's cmdline.txt or bootargs
# Armbian typically uses /boot/armbianEnv.txt or /boot/cmdline.txt
grep -r "console\|root\|rootfstype" /tmp/armbian-mount/boot/ 2>/dev/null
# Verify our params are compatible (same console, ext4 root, rootwait)
```

### 7. Filesystem Type

**Goal:** Confirm we use ext4 root (not FAT32 like some Hardkernel images).

```bash
# Our partition at sector 2048 should be ext4
dd if=/tmp/compare.img bs=1 skip=1052672 count=2 2>/dev/null | hexdump -C
# ext4 superblock magic 0x53EF appears at offset 0x438 (1080) in the superblock
# So at sector start + 0x438 = 512*2048 + 1080 = 1053752
dd if=/tmp/compare.img bs=1 skip=1053752 count=2 2>/dev/null | hexdump -C
# Expected: ef 53 (little-endian 0x53ef — ext4 magic)

# Armbian also uses ext4 root — verify both match
dd if=/tmp/armbian-compare.img bs=1 skip=1053752 count=2 2>/dev/null | hexdump -C
# Both should show ef 53
```

### 8. Root Filesystem Content

**Goal:** Verify our NixOS rootfs has the expected boot files at the right paths.

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Extract rootfs from our image
zstd -d result/odroid-hc4-nixos.img.zst -o /tmp/our-full.img
truncate -s -512 /tmp/our-full.img  # remove trailing padding if any
dd if=/tmp/our-full.img bs=1 skip=1048576 of=/tmp/our-rootfs.img  # skip 2048*512
mkdir -p /tmp/our-rootfs
mount -o loop /tmp/our-rootfs.img /tmp/our-rootfs

# Check expected boot files exist
ls -la /tmp/our-rootfs/boot/Image
ls -la /tmp/our-rootfs/boot/initrd
ls -la /tmp/our-rootfs/boot/boot.scr
ls -la /tmp/our-rootfs/boot/dtb/meson-sm1-odroid-hc4.dtb

# Verify all four are present: Image, initrd, boot.scr, dtb
umount /tmp/our-rootfs
```

### 9. Memory Addresses

**Goal:** Verify kernel/initrd/FDT addresses don't conflict with FIP in low memory.

```bash
cd /home/jgetreu/dev2/Armbian2Nixos-migration/build/odroidhc4

# Check configuration.nix — FIP is ~1.3MB (at sector 1 = 512KB)
# Kernel at 0x34000000 (54MB) — safely above FIP
# DTB at 0x04080000 (64.5MB) — safely above FIP
# Initrd at 0x32000000 (52MB) — safely above FIP

grep -E "kernelAddr|fdtAddr|ramdiskAddr" configuration.nix
# Expected:
#   kernelAddr = "0x34000000";  (~54 MB)
#   fdtAddr = "0x04080000";     (~64 MB)
#   ramdiskAddr = "0x32000000"; (~52 MB)
# All >> 1.3MB (FIP size) — no overlap
```

### 10. Final Checklist Summary

| Check | Expected | Status |
|-------|----------|--------|
| FIP magic bytes | `f0 f1 2e ef` | ☐ |
| FIP at sector 1 | Yes | ☐ |
| Partition starts at sector 2048 | Yes | ☐ |
| Single ext4 partition | One partition | ☐ |
| Root fs is ext4 | Magic `53 ef` | ☐ |
| DTB filename | `meson-sm1-odroid-hc4.dtb` | ☐ |
| Boot args: ttyS0 console | Yes | ☐ |
| Boot args: root=LABEL=NIXOS_SD | Yes | ☐ |
| Boot args: rootfstype=ext4 | Yes | ☐ |
| Boot args: rootwait | Yes | ☐ |
| Boot script loads from mmc 0:1 | Yes | ☐ |
| Boot script loads /boot/Image | Yes | ☐ |
| Boot script loads /boot/initrd | Yes | ☐ |
| Boot script loads /boot/dtb/*.dtb | Yes | ☐ |
| Boot script uses booti | Yes | ☐ |
| Memory addresses don't overlap FIP | All > 1 MB | ☐ |

---

If all checks pass, we can assert that our NixOS build reproduces the Armbian boot flow exactly.

