# Self-contained NixOS overlay for Odroid C4/HC4 U-Boot FIP
#
# Uses a prebuilt FIP taken from Armbian's U-Boot package for the HC4
# (linux-u-boot-odroidhc4-current 26.11.4): mainline U-Boot v2026.07 with
# Armbian patches and the odroid-hc4 config, ext4 support enabled.
#
# The FIP carries the Amlogic boot header "@AML" at offset 0x10 and lets
# U-Boot boot directly from the ext4 root partition.
#
# See blob/armbian-fip-extraction.md for provenance and blob/update-fip.sh
# to regenerate it.

let
  # Prebuilt FIP, written by sd-image.nix to sector 1 of the SD image.
  armbianFipPath = ../blob/armbian-fip-odroid-hc4.bin;
in
final: prev: {
  # ================================================================
  # u-boot-odroid-c4 — Prebuilt Armbian FIP for Odroid HC4/C4
  # ================================================================
  # U-Boot v2026.07 FIP from Armbian package linux-u-boot-odroidhc4-current
  # 26.11.4. Header "@AML" at offset 0x10. Size: 1,346,416 bytes.
  u-boot-odroid-c4 = final.stdenv.mkDerivation {
    pname = "u-boot-odroid-c4";
    version = "2026.07-armbian-26.11.4";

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

        Taken from Armbian's linux-u-boot-odroidhc4-current 26.11.4
        package: mainline U-Boot v2026.07 with Armbian patches and the
        odroid-hc4 config, packaged with the Amlogic firmware blobs
        (BL2, BL30, BL31) into a FIP.

        The FIP supports ext4 in U-Boot, enabling direct boot from the
        ext4 root partition — no FAT32 workaround needed.
      '';
      license = final.lib.licenses.unfreeRedistributableFirmware;
      # Build host can be any architecture since this is a prebuilt binary
      platforms = final.lib.platforms.all;
    };
  };
}
