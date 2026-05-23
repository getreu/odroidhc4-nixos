# Self-contained NixOS overlay for Odroid C4/HC4 U-Boot FIP
#
# Uses a prebuilt FIP extracted from the working Armbian SD image.
# This FIP was assembled using the LibreELEC/amlogic-boot-fip pipeline:
#   1. LibreELEC firmware blobs (BL2, BL30, BL31)
#   2. U-Boot v2025.04 with odroid-c4_defconfig (enables ext4)
#   3. aml_encrypt_g12a binary
#   4. Assembly via aml_encrypt_g12a --bootmk
#
# The FIP has magic bytes f0 f1 2e ef (mainline U-Boot FIP format)
# and supports ext4 filesystem in U-Boot — enabling direct boot from ext4.
#
# See blob/armbian-fip-extraction.md for detailed reproduction steps.

let
  # Path to the prebuilt Armbian FIP binary extracted from the working
  # Armbian SD image. This FIP has the correct magic bytes (f0 f1 2e ef)
  # and boots on HC4 hardware with ext4 root filesystem.
  #
  # See blob/armbian-fip-extraction.md for detailed reproduction steps.
  armbianFipPath = ../blob/armbian-fip-odroid-hc4.bin;
in
final: prev: {
  # ================================================================
  # u-boot-odroid-c4 — Prebuilt Armbian FIP for Odroid HC4/C4
  # ================================================================
  # This is the exact same FIP that Armbian uses, extracted from a
  # working Armbian SD image and verified to boot on HC4 hardware.
  #
  # Magic bytes: f0 f1 2e ef (mainline U-Boot FIP format)
  # Size: 1,323,520 bytes (1.3 MB)
  u-boot-odroid-c4 = final.stdenv.mkDerivation {
    pname = "u-boot-odroid-c4";
    version = "armbian-extracted";

    dontConfigure = true;
    dontBuild = true;
    dontUnpack = true;
    dontFixup = true;

    # Copy the FIP binary into output. Using string interpolation
    # ensures the path resolves correctly in the build context.
    installPhase = ''
      mkdir -p $out/bin
      cp ${armbianFipPath} $out/bin/u-boot.bin
    '';

    meta = {
      description = "U-Boot FIP for Odroid HC4/C4 with ext4 support";
      longDescription = ''
        Firmware Image Package (FIP) for the Hardkernel ODROID-C4/HC4.

        This FIP was extracted from the working Armbian SD image
        (20260523-Armbian-working.img.zst). It was assembled using the
        same LibreELEC/amlogic-boot-fip pipeline that Armbian uses:
        - LibreELEC firmware blobs (BL2, BL30, BL31)
        - U-Boot v2025.04 with odroid-c4_defconfig (enables ext4)
        - aml_encrypt_g12a binary
        - Assembly via aml_encrypt_g12a --bootmk

        The FIP supports ext4 filesystem in U-Boot, enabling direct boot
        from the ext4 root partition — no FAT32 workaround needed.

        Magic bytes: f0 f1 2e ef (mainline U-Boot FIP format)
      '';
      license = final.lib.licenses.unfreeRedistributableFirmware;
      # Build host can be any architecture since this is a prebuilt binary
      platforms = final.lib.platforms.all;
    };
  };
}
