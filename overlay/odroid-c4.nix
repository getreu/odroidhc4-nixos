# Self-contained NixOS overlay for Odroid C4/HC4 U-Boot support
#
# Uses Hardkernel's prebuilt u-boot.bin from their official firmware package.
# This is the binary format that the Amlogic ROM bootloader expects — a
# properly assembled FIP with BL2 + encrypted BL30/BL31 + U-Boot + DDR firmware.
#
# The binary at sector 1 has magic bytes: c8 e6 c3 d7 (Amlogic FIP format)
# This is REQUIRED — mainline U-Boot (ed 77 11 68) causes the ROM bootloader
# to reject it entirely (no blue light at all).

let
  overlayDir = ./.;
  blobTarball = overlayDir + "/../blob/u-boot-odroidc4-189.tar.gz";
in
final: prev: {
  # U-Boot package — produces u-boot.bin ready for SD card flashing.
  #
  # Extracts the prebuilt FIP image (872,304 bytes) from Hardkernel's
  # official tarball (stored locally in blob/). Already properly assembled —
  # no download or encryption required.
  u-boot-odroid-c4 = final.stdenv.mkDerivation {
    pname = "u-boot-odroid-c4";
    version = "189";

    # Use local tarball directly as source
    src = blobTarball;

    # Unpack the tarball before copying
    unpackPhase = "tar xzf $src";

    installPhase = ''
      mkdir -p $out
      cp sd_fuse/u-boot.bin $out/u-boot.bin
    '';

    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
  };
}
