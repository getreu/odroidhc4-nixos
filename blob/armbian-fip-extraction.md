Starting Armbian FIP extraction from Armbian SD image.

**Source:**
- Armbian image: `20260523-Armbian-working.img.zst` (parent directory)
- Armbian version: 24.x with kernel 6.18.10 (meson64)

**Steps:**

1. **Decompress the Armbian image:**
   ```bash
   zstd -d --no-progress -T0 20260523-Armbian-working.img.zst -o /tmp/armbian-working.img
   ```
   Result: 31,927,042,048 bytes (~30 GB)

2. **Extract the FIP from sector 1:**
   ```bash
   dd if=/tmp/armbian-working.img bs=512 skip=1 count=2585 of=blob/armbian-fip-odroid-hc4.bin
   ```
   Result: 1,323,520 bytes (1.3 MB)

3. **Verify magic bytes:**
   ```bash
   od -A x -t x1 -N 16 blob/armbian-fip-odroid-hc4.bin
   ```
   Expected: `f0 f1 2e ef` (mainline U-Boot FIP format)
   Actual: `f0 f1 2e ef 5e 01 61 fb 17 e3 41 fd 5c 95 ae 69` ✅

**Why sector 1?**
The Armbian SD image has this layout:
- Sector 0: MBR (1 sector, 512 bytes)
- Sector 1-2585: U-Boot FIP (1,323,520 bytes, ~1.3 MB)
- Sector 2586+: Root filesystem (ext4)

The FIP starts immediately after the MBR at offset 512 bytes.

**What the FIP contains:**
The Armbian FIP is assembled using the same LibreELEC/amlogic-boot-fip pipeline:
1. LibreELEC firmware blobs (BL2, BL30, BL31)
2. U-Boot v2025.04 with `odroid-c4_defconfig` (enables ext4)
3. `aml_encrypt_g12a` binary from LibreELEC
4. Assembly via `aml_encrypt_g12a --bootmk`

The result is a mainline U-Boot FIP with ext4 support — no FAT32 needed.

**Reproducibility:**
To reproduce this exact FIP:
1. Build U-Boot v2025.04 with `odroid-c4_defconfig`
2. Get LibreELEC/amlogic-boot-fip (odroid-hc4 directory)
3. Run `aml_encrypt_g12a --bootmk` with the same parameters

The overlay `overlay/odroid-c4.nix` implements this build from source.
However, the extracted FIP (`blob/armbian-fip-odroid-hc4.bin`) is used
as a fallback for faster builds.