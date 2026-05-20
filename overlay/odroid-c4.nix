# Self-contained NixOS overlay for Odroid C4/HC4 U-Boot support
#
# Uses mainline U-Boot 2026.01 from Armbian (1,323,888 bytes) with full
# ext4, FAT32, and Btrfs filesystem support. Replaces the Hardkernel FIP
# which was an Amlogic-signed blob with minimal drivers.
#
# The Armbian u-boot.bin is written to SD card at sector 1 (byte offset 512).
# Magic bytes: ed 77 11 68 (mainline U-Boot) vs c8 e6 c3 d7 (Amlogic FIP).

let
  overlayDir = ./.;
  ubootBin = overlayDir + "/../blob/armbian-u-boot.bin";
  dtbFile = overlayDir + "/../blob/meson-sm1-odroid-hc4.dtb";
in
final: prev: {
  # U-Boot package — produces u-boot.bin ready for SD card flashing.
  #
  # Mainline U-Boot 2026.01 (1,323,888 bytes) with full filesystem support.
  u-boot-odroid-c4 = final.stdenv.mkDerivation {
    pname = "u-boot-odroid-c4";
    version = "mainline-2026.01";

    # Use buildCommand to completely bypass Nix's unpack logic for .bin files
    buildCommand = ''
      mkdir -p $out
      # Concatenate U-Boot + DTB — Amlogic SoCs require the DTB embedded
      # in the early-boot binary for proper hardware initialization
      cat ${ubootBin} ${dtbFile} > $out/u-boot.bin
    '';

    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
  };
}
