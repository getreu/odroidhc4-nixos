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

  # Boot script — loads from ext4 partition at /boot/.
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
            setenv bootargs "console=ttyS0,115200n8 console=tty0 root=LABEL=NIXOS_SD rw rootwait rootfstype=ext4"
            echo Loading kernel...
            load mmc 0:1 ${kernelAddr} /boot/Image
            echo Loading device tree...
            load mmc 0:1 ${fdtAddr} /boot/dtb/${dtbFile}
            echo Loading initrd...
            load mmc 0:1 ${ramdiskAddr} /boot/initrd
            setenv ramdisk_size ''${filesize}
            echo ============================================
            echo Booting at kernel=${kernelAddr} initrd=${ramdiskAddr} fdt=${fdtAddr}
            booti ${kernelAddr} ${ramdiskAddr}:''${ramdisk_size} ${fdtAddr}
          ''} $out;
      '';

  # Prebuilt Armbian FIP — magic bytes f0 f1 2e ef
  # (mainline U-Boot with ext4 support, not Hardkernel FAT32-only)
  # Use buildPackages so it resolves to the native x86_64 path during
  # cross-compilation (pkgs.u-boot-odroid-c4 gets a broken cross-suffix).
  uBootFip = pkgs.buildPackages.u-boot-odroid-c4;
in
{
  system.stateVersion = "25.11";

  # ===== Boot loader =====
  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = false;

  # ===== Kernel parameters =====
  boot.kernelParams = [
    "console=ttyS0,115200n8"
    "console=tty0"
    "root=LABEL=NIXOS_SD"
    "rootfstype=ext4"
    "rootwait"
  ];

  # ===== Hardware =====
  hardware.deviceTree.filter = dtbFile;

  hardware.fancontrol.enable = lib.mkDefault true;
  hardware.fancontrol.config = lib.mkDefault ''
    INTERVAL=10
    DEVPATH=hwmon0=devices/virtual/thermal/thermal_zone0 hwmon2=devices/platform/pwm-fan
    DEVNAME=hwmon0=cpu_thermal hwmon2=pwmfan
    FCTEMPS=hwmon2/pwm1=hwmon0/temp1_input
    MINTEMP=hwmon2/pwm1=50
    MAXTEMP=hwmon2/pwm1=60
    MINSTART=hwmon2/pwm1=20
    MINSTOP=hwmon2/pwm1=28
    MINPWM=hwmon2/pwm1=0
    MAXPWM=hwmon2/pwm1=255
  '';

  systemd.settings.Manager.RuntimeWatchdogSec = lib.mkDefault 60;

  # ===== File systems =====
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
  };

  # ===== SD Image module =====
  # We use sd-image for root filesystem generation, but create a
  # separate derivation (finalSdImage) for the single-partition layout.
  imports = [ sdImageModule ];

  sdImage = {
    rootVolumeLabel = "NIXOS_SD";
    compressImage = true;
    expandOnBoot = true;

    # ===== Populate root filesystem with NixOS closure + boot files =====
    populateRootCommands = ''
      mkdir -p ./files/boot/dtb

      cp ${config.boot.kernelPackages.kernel}/Image           ./files/boot/Image
      cp ${config.boot.kernelPackages.kernel}/dtbs/amlogic/${dtbFile} ./files/boot/dtb/${dtbFile}
      cp ${config.system.build.initialRamdisk}/initrd        ./files/boot/initrd
      cp ${bootScript}                                        ./files/boot/boot.scr

      echo "Root boot files:"
      ls -la ./files/boot/
      ls -la ./files/boot/dtb/
    '';
  };

  # ===== Final SD image: single ext4 partition, FIP at sector 1 =====
  # The sd-image module always creates a 2-partition layout (FAT32 + ext4).
  # We reuse its rootfs but assemble a custom single-partition image.
  #
  # Partition layout:
  #   Sector 0:     MBR (1 sector)
  #   Sectors 1+:   U-Boot FIP (132 KB, magic bytes f0 f1 2e ef)
  #   Sectors 2048+: Single ext4 partition (root filesystem)
  #
  # No FAT32 partition. All boot files live on ext4 at /boot/.
  system.build.finalSdImage = pkgs.stdenv.mkDerivation {
    name = "odroid-hc4-final-sd-image";
    src = null;
    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    nativeBuildInputs = with pkgs; [ zstd ];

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
      partitionStart=2048
      totalSectors=$(( rootSizeBlocks + partitionStart ))
      imageSize=$(( totalSectors * 512 ))

      echo "Rootfs: $rootSizeBlocks sectors ($rootSizeBytes bytes)"
      echo "Image:  $totalSectors sectors ($imageSize bytes)"

      img=./odroid-hc4-nixos.img

      # Create image file
      truncate -s $imageSize $img

      # Write U-Boot FIP to sector 1 (right after MBR)
      # Magic bytes: f0 f1 2e ef (mainline U-Boot FIP with ext4 support)
      dd if=${uBootFip}/u-boot.bin of=$img bs=512 seek=1 conv=notrunc

      # Write root filesystem into partition area
      dd if=./root-fs.img of=$img bs=512 seek=$partitionStart conv=notrunc

      # Prepare output directory and compress
      mkdir -p $out
      zstd -f $img -o $out/odroid-hc4-nixos.img.zst

      echo "=========================================="
      echo "SD image built successfully"
      echo "  FIP   at sector 1 (magic: f0 f1 2e ef)"
      echo "  Root  at sector 2048 (ext4)"
      echo "  Size  : $(ls -lh $out | awk '{print $5}')"
      echo "=========================================="
    '';
  };

  # ===== Networking and SSH =====
  networking.useDHCP = true;

  users.users.root.initialPassword = "nixos";
  services.openssh.enable = true;
  services.openssh.settings.PermitRootLogin = "yes";

  # ===== Timezone =====
  time.timeZone = "UTC";
}
