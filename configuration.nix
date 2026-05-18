{
  config,
  lib,
  pkgs,
  sdImageModule,
  ...
}:

let
  dtbFile = "meson-sm1-odroid-hc4.dtb";

  # Memory addresses matching Armbian's working setup
  kernelAddr = "0x34000000";
  fdtAddr = "0x4080000";
  ramdiskAddr = "0x32000000";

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
            # Load from ext4 partition 2 (not FAT32) — Hardkernel FIP's U-Boot
            # can't read FAT32 filesystem, so we must load from the ext4 root.
            load mmc 0:2 ${kernelAddr} /boot/Image
            load mmc 0:2 ${fdtAddr} /boot/dtb/${dtbFile}
            load mmc 0:2 ${ramdiskAddr} /boot/initrd
            booti ${kernelAddr} ${ramdiskAddr} ${fdtAddr}
          ''} $out
      '';

in

{
  system.stateVersion = "25.11";

  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = true;

  boot.kernelParams = [
    "console=ttyS0,115200n8"
    "console=tty0"
    "root=/dev/mmcblk0p2"
    "rootfstype=ext4"
    "rootwait"
  ];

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

  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
  };

  imports = [
    sdImageModule
  ];

  sdImage = {
    populateFirmwareCommands = ''
      cp ${pkgs.u-boot-odroid-c4}/u-boot.bin firmware/u-boot.bin
      cp ${bootScript} firmware/boot.scr
    '';

    populateRootCommands = ''
      mkdir -p ./files/boot/dtb
      # Copy boot files directly from their Nix store paths into the root partition
      cp ${config.boot.kernelPackages.kernel}/Image ./files/boot/Image
      cp ${config.system.build.initialRamdisk}/initrd ./files/boot/initrd
      cp ${config.boot.kernelPackages.kernel}/dtbs/amlogic/${dtbFile} ./files/boot/dtb/${dtbFile}
      cp ${bootScript} ./files/boot/boot.scr
      # extlinux config
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} \
        -c ${config.system.build.toplevel} \
        -d ./files/boot
    '';

    # Partition layout:
    #   FAT32   sector 2048+      (256 MB — contains U-Boot FIP)
    #   ext4    sector 526336+    (rest — root + /boot/Image, /boot/initrd, /boot/dtb/)
    #
    # boot.scr loads from mmc 0:2 (ext4 root), NOT mmc 0:1 (FAT32),
    # because Hardkernel FIP's U-Boot has ext4 but no FAT32 support.
    firmwareSize = 256;
    compressImage = true;
    expandOnBoot = true;

    postBuildCommands = ''
      # Write U-Boot FIP to pre-partition area (sectors 1-1919)
      dd if=./firmware/u-boot.bin of=$img bs=512 seek=1 conv=notrunc
    '';
  };

  networking.useDHCP = true;

  users.users.root.initialPassword = "nixos";
  services.openssh.enable = true;
  services.openssh.settings.PermitRootLogin = "yes";

  time.timeZone = "UTC";
}
