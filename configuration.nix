{
  config,
  lib,
  pkgs,
  sdImageModule,
  ...
}:

let
  dtbFile = "meson-sm1-odroid-hc4.dtb";

  kernelAddr = "0x10000000";
  fdtAddr = "0x11000000";
  ramdiskAddr = "0x11800000";

  # Generate boot.scr from boot.cmd using mkimage
  # runCommandLocal ensures this builds on the build machine (no sandbox)
  # where mkimage is available from ubootTools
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
            setenv bootargs "console=ttyS0,115200n8 console=tty0 root=/dev/mmcblk0p2 rw rootwait rootfstype=ext4"
            load mmc 0:1 ${kernelAddr} Image
            load mmc 0:1 ${fdtAddr} ${dtbFile}
            load mmc 0:1 ${ramdiskAddr} initrd
            booti ${kernelAddr} ${ramdiskAddr} ${fdtAddr}
          ''} $out
      '';

in

{
  system.stateVersion = "25.11";

  # Boot loader
  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = true;

  boot.kernelParams = [
    "console=ttyS0,115200n8"
    "console=tty0"
    "root=/dev/mmcblk0p2"
    "rootfstype=ext4"
    "rootwait"
  ];

  # Hardware
  hardware.deviceTree.filter = dtbFile;

  # Fan control (pwm-fan)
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

  # Watchdog
  systemd.settings.Manager.RuntimeWatchdogSec = lib.mkDefault 60;

  # File systems
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
  };

  # SD image module (imported via specialArgs from flake.nix)
  imports = [
    sdImageModule
  ];

  # SD image configuration
  sdImage = {
    populateFirmwareCommands = ''
      # Copy U-Boot from the buildable derivation
      cp ${pkgs.u-boot-odroid-c4}/u-boot.bin firmware/u-boot.bin

      # Copy boot script
      cp ${bootScript} firmware/boot.scr

      # Copy kernel Image
      cp ${config.boot.kernelPackages.kernel}/Image firmware/Image

      # Copy device tree
      cp ${config.boot.kernelPackages.kernel}/dtbs/amlogic/${dtbFile} firmware/${dtbFile}

      # Copy initial RAM disk
      cp ${config.system.build.initialRamdisk}/initrd firmware/initrd
    '';

    populateRootCommands = ''
      mkdir -p ./files/boot
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} \
        -c ${config.system.build.toplevel} \
        -d ./files/boot
    '';

    # Hardkernel official Odroid HC4 partition layout:
    #   BL1/MBR    sector 0     (512B)
    #   U-Boot     sectors 1-1919  (959.5KB FIP image)
    #   U-Boot Env sectors 1920-2047 (64KB)
    #   FAT32 boot  sector 2048+    (128MB)
    #   EXT4 root   sector 264192+
    firmwarePartitionOffset = 1;
    firmwareSize = 256;
    firmwarePartitionName = "FIRMWARE";
    compressImage = true;
    expandOnBoot = true;

    # Write the Hardkernel U-Boot FIP image to sectors 1-1919.
    # The FIP (872304 bytes) contains BL2, SCP, and u-boot.itb concatenated.
    # It must be written at byte offset 512 (sector 1) to match the Amlogic
    # Boot ROM which loads from there. The FIP is ~852 sectors, fitting within
    # the allocated 1919 sectors.
    postBuildCommands = ''
      # Write the complete Hardkernel FIP to pre-partition area (sectors 1-1919)
      # ./firmware/u-boot.bin is the populated firmware directory from populateFirmwareCommands
      dd if=./firmware/u-boot.bin of=$img bs=512 seek=1 conv=notrunc
    '';
  };

  # Networking
  networking.useDHCP = true;

  # Users
  users.users.root.initialPassword = "nixos";
  services.openssh.enable = true;
  services.openssh.settings.PermitRootLogin = "yes";

  # Time
  time.timeZone = "UTC";
}
