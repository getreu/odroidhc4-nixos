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
            setenv bootargs "${lib.concatStringsSep " " config.boot.kernelParams} init=${config.system.build.toplevel}/init"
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

  # Prebuilt Armbian FIP — magic bytes f0 f1 2e ef
  # (mainline U-Boot with ext4 support, not Hardkernel FAT32-only)
  # Use buildPackages so it resolves to the native x86_64 path during
  # cross-compilation (pkgs.u-boot-odroid-c4 gets a broken cross-suffix).
  uBootFip = pkgs.buildPackages.u-boot-odroid-c4;
in
{
  system.stateVersion = "26.05";

  # ===== Boot loader =====
  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = false;

  # ===== Kernel parameters =====
  # ttyAML0 = Amlogic meson_uart driver (mainline kernel); tty0 for HDMI once DRM is up
  boot.kernelParams = [
    "console=ttyAML0,115200"
    "root=LABEL=NIXOS_SD"
    "rootfstype=ext4"
    "rootwait"
    "loglevel=7"
    "console=tty0"
    # ASMedia ASM1061 SATA via PCIe loses link ~40s after boot due to ASPM L1
    # putting the Amlogic meson-pcie controller to sleep non-recoverably.
    "pcie_aspm=off"
    # Prevent keyboards from autosuspending on dwc3-meson-g12a (they don't wake).
    "usbcore.autosuspend=-1"
  ];

  # ===== Hardware =====
  hardware.deviceTree.filter = dtbFile;



  # Ethernet: stmmac + dwmac_meson8b (Amlogic glue layer) needed for HC4 ethernet
  # dwmac_meson8b has no dependencies — it's the Amlogic-specific driver
  # that probes the device tree node "amlogic,meson-g12a-dwmac".
  # stmmac is the generic Synopsys DesignWare MAC framework.
  # Both are needed — stmmac alone is NOT enough.
  # ext4 must be included so the initrd can mount the root filesystem.
  boot.initrd.kernelModules = [
    "stmmac"
    "dwmac_meson8b"
    "ext4"
  ];

  # Amlogic meson DRM + HDMI — must be explicit; meson-canvas is a hard dep of
  # meson-drm and was missing from prior initrd attempts, causing silent failure.
  # modprobe resolves dw-hdmi, cec, drm_dma_helper, drm_display_helper automatically.
  boot.kernelModules = [
    "mdio-mux-meson-g12a" # MDIO mux for RTL8211F PHY — sits behind amlogic,g12a-mdio-mux
    "meson-canvas"
    "meson-drm"
    "meson_dw_hdmi"
  ];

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
    # The sd-image module creates ./files/ and copies ./files/* to the root of
    # the ext4 image at build time. U-Boot needs boot files at the partition
    # root (/, not /boot/) since its 'load' command uses fs-relative paths.
    populateRootCommands = ''
      mkdir -p ./files/dtb

      cp ${config.boot.kernelPackages.kernel}/Image              ./files/Image
      cp ${config.hardware.deviceTree.package}/amlogic/${dtbFile} ./files/dtb/${dtbFile}
      cp ${config.system.build.initialRamdisk}/initrd           ./files/initrd
      cp ${bootScript}                                           ./files/boot.scr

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
  #   Sectors 1-2586: U-Boot FIP (~1.3 MB, magic bytes f0 f1 2e ef)
  #   Sectors 8192+:  Single ext4 partition (root filesystem)
  #
  # No FAT32 partition. All boot files live on ext4 at /boot/.
  #
  # Fixes:
  #   1. MBR now has valid partition table (type 0x83 Linux, sig 0x55aa)
  #      (was entirely zeros — no boot code, no partition table)
  #   2. Partition starts at sector 8192 (was 2048) — avoids FIP overlap
  #      FIP occupies sectors 1..2586 (~1.3MB); partition at 8192 is clear.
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
      # Changed from 2048 to 8192 to avoid FIP overlap (FIP occupies ~2586 sectors)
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
      # Magic bytes: f0 f1 2e ef (mainline U-Boot FIP with ext4 support)
      dd if=${uBootFip}/bin/u-boot.bin of=$img bs=512 seek=1 conv=notrunc

      # Write root filesystem into partition area
      dd if=./root-fs.img of=$img bs=512 seek=$partitionStart conv=notrunc

      # Prepare output directory and compress
      mkdir -p $out
      zstd -f $img -o $out/odroid-hc4-nixos.img.zst

      echo "=========================================="
      echo "SD image built successfully"
      echo "  FIP   at sector 1 (magic: f0 f1 2e ef)"
      echo "  Root  at sector 8192 (ext4)"
      echo "  Size  : $(ls -lh $out | awk '{print $5}')"
      echo "=========================================="
    '';
  };

  # ===== Networking and SSH =====
  # Single network file — systemd-networkd applies only the FIRST matching .network
  # file per interface, so DHCP and static must live together.
  networking.useNetworkd = true;
  systemd.network.enable = true;
  systemd.network.networks."10-eth" = {
    matchConfig.Type = "ether"; # matches any Ethernet regardless of interface name
    networkConfig = {
      DHCP = "yes";
      Gateway = "192.168.12.1";
      DNS = "192.168.12.1";
    };
    # Static address always assigned regardless of DHCP outcome.
    addresses = [ { Address = "192.168.12.120/24"; } ];
    linkConfig.RequiredForOnline = "yes";
  };

  users.users.root.initialPassword = "nixos";
  services.openssh.enable = true;
  services.openssh.settings.PermitRootLogin = "yes";


  # ===== Network debug log — written to SD card, readable by mounting on host =====
  systemd.services.net-debug = {
    enable = true;
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-networkd.service" "network.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "net-debug" ''
        exec > /net-debug.txt 2>&1
        echo "=== ip link ==="
        ${pkgs.iproute2}/bin/ip link show
        echo "=== ip addr ==="
        ${pkgs.iproute2}/bin/ip addr show
        echo "=== ip route ==="
        ${pkgs.iproute2}/bin/ip route show
        echo "=== networkd status ==="
        ${pkgs.systemd}/bin/networkctl status || true
        echo "=== dmesg eth/phy/stmmac ==="
        ${pkgs.util-linux}/bin/dmesg | grep -iE 'eth|phy|stmmac|dwmac|meson|rtl|link' || true
        echo "=== lsmod ==="
        ${pkgs.kmod}/bin/lsmod
      '';
    };
  };

  # ===== Print IP config after network comes up =====
  systemd.services.print-ip = {
    enable = true;
    after = [
      "network-online.target"
      "systemd-networkd.service"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "print-ip" ''
        echo "=== Network Configuration ==="
        echo
        ${pkgs.iproute2}/bin/ip addr show
        ${pkgs.iproute2}/bin/ip -6 addr show || true
        echo
        ${pkgs.iproute2}/bin/ip route show
        echo
        echo "=== All IP Addresses ==="
        for iface in $(${pkgs.iproute2}/bin/ip link show type ether | ${pkgs.gnugrep}/bin/grep -oP '^\d+: \K\w+'); do
          echo "$iface:"
          ${pkgs.iproute2}/bin/ip -4 addr show dev $iface
        done
        echo "==========================="
      ''}";
    };
  };

  # ===== USB keyboard workaround =====
  # The cheapino keyboard (QMK) briefly disconnects during its own init,
  # causing a connect-debounce failure on usb1-port2 at ~4.5s boot.
  # Rebinding the dwc3 controller after 8s (keyboard is stable by then)
  # re-enumerates all USB devices cleanly.
  systemd.services.usb-rebind = {
    description = "Rebind dwc3 USB controller to recover keyboard after debounce failure";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udevd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "usb-rebind" ''
        sleep 8
        echo ffe09000.usb > /sys/bus/platform/drivers/dwc3-meson-g12a/unbind
        sleep 0.5
        echo ffe09000.usb > /sys/bus/platform/drivers/dwc3-meson-g12a/bind
      '';
    };
  };

  # ===== Local console login =====
  # HDMI display login via agetty on tty1
  systemd.services."getty@tty1" = {
    enable = true;
  };

  # Serial console at 115200 baud on ttyAML0 (Amlogic meson_uart driver)
  systemd.services."getty@ttyAML0" = {
    enable = true;
    serviceConfig.ExecStart = lib.mkForce [
      "" # clear upstream default
      "${pkgs.util-linux}/bin/agetty --login-program ${pkgs.shadow}/bin/login 115200 ttyAML0 vt102"
    ];
  };

  # ===== Display console parameters on login screen =====
  environment.etc."issue".text = ''
    ========================================
    Odroid HC4  |  NixOS
    Serial:   ttyAML0  115200 baud  8N1
    Display:  tty1            (HDMI)
    Network:  192.168.12.120 + DHCP
    ========================================
  '';

  # ===== Packages =====
  # Note: unison (OCaml) cannot be cross-compiled x86_64→aarch64; install natively on device:
  #   nix-env -iA nixpkgs.unison   (run on the HC4 itself)
  environment.systemPackages = with pkgs; [
    mdadm
    cryptsetup
    e2fsprogs
    mc
  ];

  # ===== Timezone =====
  time.timeZone = "UTC";
}
