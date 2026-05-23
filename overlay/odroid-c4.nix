# Self-contained NixOS overlay for Odroid C4/HC4 U-Boot support
#
# Uses a prebuilt FIP from Armbian that has been verified to work on the HC4.
# This FIP (magic bytes f0 f1 2e ef) is upstream U-Boot with ext4 support,
# assembled from LibreELEC amlogic-boot-fip blobs — the same method Armbian uses.
#
# We use the prebuilt binary directly to avoid the acs_tool.py compatibility
# problem: that tool is a decompiled Python 2.7 .pyc file that cannot run on
# Python 3 because isinstance(x, str) behaves completely differently (bytes in
# Python 2, Unicode in 3).

let
  # Copy blob at evaluation time to a stable store path — avoids cross-compile
  # path resolution issues where ../blob resolves differently in pkgs vs
  # buildPackages contexts.
  armbianFip = builtins.toFile "armbian-u-boot.bin" (builtins.readFile ../blob/armbian-u-boot.bin);
in
final: prev: {
  # Prebuilt U-Boot FIP for Odroid C4/HC4 with ext4 support.
  # This is the same binary that Armbian uses — upstream U-Boot with
  # properly encrypted/signed BL2/BL30/BL31/BL33 from LibreELEC blobs.
  #
  # Magic bytes at offset 0: f0 f1 2e ef (mainline U-Boot FIP format)
  # Size: 1,323,888 bytes (0x144000)
  #
  # This binary is stored locally to avoid upstream dependencies that change.
  # It boots correctly on HC4 hardware with ext4 root filesystem.
  u-boot-odroid-c4 = final.stdenv.mkDerivation {
    pname = "u-boot-odroid-c4";
    version = "armbian-prebuilt";

    # Prebuilt FIP from Armbian distribution — raw binary, not an archive
    src = armbianFip;

    # Skip unpack and build phases since this is a raw binary, not a tarball/zip
    dontConfigure = true;
    dontBuild = true;
    dontUnpack = true;
    dontFixup = true;

    installPhase = ''
      mkdir -p $out
      cp $src u-boot.bin
    '';

    meta = {
      description = "U-Boot FIP for Odroid HC4 with ext4 support";
      longDescription = ''
        Prebuilt Firmware Image Package (FIP) for the Hardkernel ODROID-C4/HC4.

        This FIP is assembled from upstream U-Boot 2025.10 and LibreELEC
        amlogic-boot-fip blobs (G12A/S905X3). It includes:
        - Encrypted BL2 (bootloader stage 2)
        - Encrypted BL30 (trusted RAM)
        - Encrypted BL31 (ARM Trusted Firmware)
        - U-Boot main binary (BL33)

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
