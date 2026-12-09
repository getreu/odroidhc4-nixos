# Build-only module — NOT copied to /etc/nixos on the device.
# Contains SD image layout, boot script, and U-Boot FIP assembly.
# Imported only by flake.nix when building the SD image.
{
  config,
  lib,
  pkgs,
  sdImageModule,
  ...
}:
let
  dtbFile = "meson-sm1-odroid-hc4.dtb";

  # Memory addresses — high enough to avoid U-Boot FIP in lower memory.
  kernelAddr = "0x34000000";
  fdtAddr = "0x04080000";
  ramdiskAddr = "0x32000000";

  # Boot script — loads from ext4 partition (partition 1 = rootfs).
  # boot.scr must be at the root of the first partition so U-Boot finds it.
  # U-Boot's load command uses paths relative to the filesystem root.
  bootScript =
    pkgs.runCommand "boot.scr"
      {
        nativeBuildInputs = [ pkgs.ubootTools ];
      }
      ''
        mkimage -A arm64 -O linux -T script -C none \
          -a 0 -e 0 \
          -n "NixOS Odroid HC4" \
          -d ${pkgs.writeText "boot.cmd" ''
            echo ============================================
            echo NixOS Odroid HC4 boot (boot.scr)
            echo ============================================
            echo --------------------------------------------
            # bootargs is the single source of truth: all kernel params come from
            # boot.kernelParams in this file. boot.scr has no hardcoded params of its own.
            setenv bootargs "${lib.concatStringsSep " " config.boot.kernelParams} init=/nix/var/nix/profiles/system/init"
            echo Loading kernel...
            load mmc 0:1 ${kernelAddr} /Image
            echo Loading device tree...
            load mmc 0:1 ${fdtAddr} /dtb/${dtbFile}
            echo Loading initrd...
            load mmc 0:1 ${ramdiskAddr} /initrd
            setenv initrd_size ''${filesize}
            echo ============================================
            echo Booting at kernel=${kernelAddr} initrd=${ramdiskAddr} fdt=${fdtAddr}
            echo initrd_size=''${initrd_size}
            booti ${kernelAddr} ${ramdiskAddr}:''${initrd_size} ${fdtAddr}
          ''} $out;
      '';

  # Prebuilt Armbian FIP (U-Boot v2026.07, "@AML" header at offset 0x10)
  # (mainline U-Boot with ext4 support, not Hardkernel FAT32-only)
  # Use buildPackages so it resolves to the native x86_64 path during
  # cross-compilation (pkgs.u-boot-odroid-c4 gets a broken cross-suffix).
  uBootFip = pkgs.buildPackages.u-boot-odroid-c4;
in
{
  imports = [ sdImageModule ];

  # ===== Grow the root partition on first boot (fix for nixpkgs 26.11) =====
  # The upstream script derives the partition number from `lsblk -o MAJ:MIN`
  # and awk. util-linux 2.42 pads that column ("179:1  "), so sfdisk fails with
  # "failed to parse partition number: '1  '" and the root partition stays at
  # its image size. Read the number from sysfs instead, which is not padded.
  systemd.services.expand-root-partition.script = lib.mkForce ''
    set -eu
    rootPart=$(${lib.getExe' pkgs.util-linux "findmnt"} -n -o SOURCE /)
    bootDevice=$(${lib.getExe' pkgs.util-linux "lsblk"} -npo PKNAME "$rootPart")
    partNum=$(cat "/sys/class/block/$(basename "$rootPart")/partition")
    # Strip any whitespace, so a padded value can never reach sfdisk again.
    bootDevice=''${bootDevice//[[:space:]]/}
    partNum=''${partNum//[[:space:]]/}

    # Resize the root partition and the filesystem to fit the disk
    echo ",+," | ${lib.getExe' pkgs.util-linux "sfdisk"} -N"$partNum" --no-reread "$bootDevice"
    ${lib.getExe' pkgs.parted "partprobe"}
    ${lib.getExe' pkgs.e2fsprogs "resize2fs"} "$rootPart"
  '';

  # ===== SD Image module =====
  # We use sd-image for root filesystem generation, but create a
  # separate derivation (finalSdImage) for the single-partition layout.
  sdImage = {
    rootVolumeLabel = "NIXOS_SD";
    compressImage = true;
    expandOnBoot = true;

    # ===== Populate root filesystem with NixOS closure + boot files =====
    # The sd-image module creates ./files/ and copies ./files/* to the root of
    # the ext4 image at build time. U-Boot needs boot files at the partition
    # root (/, not /boot/) since its 'load' command uses fs-relative paths.
    populateRootCommands = ''
      mkdir -p ./files/dtb

      cp ${config.boot.kernelPackages.kernel}/Image              ./files/Image
      cp ${config.hardware.deviceTree.package}/amlogic/${dtbFile} ./files/dtb/${dtbFile}
      chmod +w ./files/dtb/${dtbFile}
      # Remove operating-points-v2 from the GPU node so Panfrost does not try to
      # find a "mali" voltage regulator that does not exist on the HC4 (the GPU
      # shares VDDEE and has no dedicated regulator).  fdtput -d deletes the
      # property in-place without requiring __symbols__ in the base DTB.
      ${pkgs.buildPackages.dtc}/bin/fdtput -t s ./files/dtb/${dtbFile} /soc/gpu@ffe40000 status disabled
      # Power-cycle the SD card when Linux starts (see hardware.nix, same patch).
      ${pkgs.buildPackages.dtc}/bin/fdtput -d ./files/dtb/${dtbFile} /regulator-tflash-vdd regulator-always-on
      ${pkgs.buildPackages.dtc}/bin/fdtput -t u ./files/dtb/${dtbFile} /regulator-tflash-vdd off-on-delay-us 200000
      cp ${config.system.build.initialRamdisk}/initrd           ./files/initrd
      cp ${bootScript}                                           ./files/boot.scr

      # Populate /etc/nixos so the device can be managed with nixos-rebuild switch
      mkdir -p ./files/etc/nixos
      cp ${./configuration.nix} ./files/etc/nixos/configuration.nix
      cp ${./hardware.nix}      ./files/etc/nixos/hardware.nix

      # Create the system profile symlink so init=/nix/var/nix/profiles/system/init resolves on boot.
      # nixos-rebuild switch updates this symlink, enabling generation rollback via reboot.
      mkdir -p ./files/nix/var/nix/profiles
      ln -s ${config.system.build.toplevel} ./files/nix/var/nix/profiles/system

      echo "Root boot files:"
      ls -la ./files/
      ls -la ./files/dtb/
    '';
  };

  # ===== Final SD image: single ext4 partition, FIP at sector 1 =====
  # The sd-image module always creates a 2-partition layout (FAT32 + ext4).
  # We reuse its rootfs but assemble a custom single-partition image.
  #
  # Partition layout (matching Armbian reference):
  #   Sector 0:     MBR (dos partition table, type 0x83 Linux, sig 0x55aa)
  #   Sectors 1-2630: U-Boot FIP (~1.3 MB, "@AML" at offset 0x10)
  #   Sectors 8192+:  Single ext4 partition (root filesystem)
  #
  # No FAT32 partition. All boot files live on ext4 at /boot/.
  #
  # Fixes:
  #   1. MBR now has valid partition table (type 0x83 Linux, sig 0x55aa)
  #      (was entirely zeros — no boot code, no partition table)
  #   2. Partition starts at sector 8192 (was 2048) — avoids FIP overlap
  #      FIP occupies sectors 1..2630 (~1.3MB); partition at 8192 is clear.
  system.build.finalSdImage = pkgs.stdenv.mkDerivation {
    name = "odroid-hc4-final-sd-image";
    src = null;
    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    nativeBuildInputs = with pkgs; [
      zstd
      nix
    ];

    # Disable sandbox — $out is read-only in sandboxed builds.
    # This is safe since we're only writing image data, not executing anything.
    dontSandbox = true;

    # All work happens in installPhase where $out is writable.
    # We do everything in installPhase to avoid TMPDIR → $out path issues.
    installPhase = ''
      set -e

      # Get the compressed rootfs from sd-image
      zstd -d --no-progress "${config.sdImage.rootFilesystemImage}" -o ./root-fs.img

      # Determine rootfs size
      rootSizeBytes=$(wc -c < ./root-fs.img)
      rootSizeBlocks=$(( (rootSizeBytes + 511) / 512 ))

      # Constants
      # Changed from 2048 to 8192 to avoid FIP overlap (FIP occupies ~2630 sectors)
      partitionStart=8192
      totalSectors=$(( rootSizeBlocks + partitionStart ))
      imageSize=$(( totalSectors * 512 ))

      echo "Rootfs: $rootSizeBlocks sectors ($rootSizeBytes bytes)"
      echo "Image:  $totalSectors sectors ($imageSize bytes)"

      img=./odroid-hc4-nixos.img

      # Create image file (all zeros)
      truncate -s $imageSize $img

      # === Write MBR to sector 0 ===
      # Builds the 512-byte MBR binary using printf and dd.
      # Layout:
      #   0x000-0x1BD: Boot code padding (446 bytes, zeros)
      #   0x1BE-0x1CD: Partition entry (16 bytes, type 0x83 Linux)
      #   0x1CE-0x1FD: Unused entries (48 bytes, zeros)
      #   0x1FE-0x1FF: MBR signature 0x55 0xAA
      #
      # Partition entry (at offset 0x1BE = 446):
      #   [0]:    0x80 — active / bootable (offset 446)
      #   [1-3]:  CHS start (zeros, offset 447-449)
      #   [4]:    0x83 — Linux (ext4) (offset 450)
      #   [5-7]:  CHS end (zeros, offset 451-453)
      #   [8-11]: LBA start (little-endian, offset 454-457)
      #   [12-15]: Partition size (little-endian, offset 458-461)

      # Zero out entire sector first
      dd if=/dev/zero of=$img bs=512 seek=0 count=1 conv=notrunc

      # Active byte + CHS start (3 bytes) + partition type (0x83) = 5 bytes at offset 446
      printf '\x80\x00\x00\x00\x83' | dd of=$img bs=1 seek=446 conv=notrunc 2>/dev/null

      # CHS end (3 zeros at offset 451-453)
      dd if=/dev/zero bs=1 count=3 of=$img seek=451 conv=notrunc 2>/dev/null

      # LBA start (little-endian at offset 454-457)
      printf "\x$(printf '%02x' $(( (partitionStart / 1) % 256 )))\x$(printf '%02x' $(( (partitionStart / 256) % 256 )))\x$(printf '%02x' $(( (partitionStart / 65536) % 256 )))\x$(printf '%02x' $(( (partitionStart / 16777216) % 256 )))" | dd of=$img bs=1 seek=454 conv=notrunc 2>/dev/null

      # Partition size (little-endian at offset 458-461)
      printf "\x$(printf '%02x' $(( (rootSizeBlocks / 1) % 256 )))\x$(printf '%02x' $(( (rootSizeBlocks / 256) % 256 )))\x$(printf '%02x' $(( (rootSizeBlocks / 65536) % 256 )))\x$(printf '%02x' $(( (rootSizeBlocks / 16777216) % 256 )))" | dd of=$img bs=1 seek=458 conv=notrunc 2>/dev/null

      # MBR signature at offset 510-511
      printf '\x55\xAA' | dd of=$img bs=1 seek=510 conv=notrunc 2>/dev/null

      # Write U-Boot FIP to sector 1 (right after MBR)
      # Mainline U-Boot FIP with ext4 support ("@AML" header at offset 0x10)
      dd if=${uBootFip}/bin/u-boot.bin of=$img bs=512 seek=1 conv=notrunc

      # Write root filesystem into partition area
      dd if=./root-fs.img of=$img bs=512 seek=$partitionStart conv=notrunc

      # Prepare output directory and compress
      mkdir -p $out
      zstd -f $img -o $out/odroid-hc4-nixos.img.zst

      echo "=========================================="
      echo "SD image built successfully"
      echo "  FIP   at sector 1 (U-Boot v2026.07)"
      echo "  Root  at sector 8192 (ext4)"
      echo "  Size  : $(ls -lh $out | awk '{print $5}')"
      echo "=========================================="
    '';
  };
}
