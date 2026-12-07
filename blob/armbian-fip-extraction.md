# U-Boot FIP for the Odroid HC4

`armbian-fip-odroid-hc4.bin` is the U-Boot firmware image package (FIP) that
`sd-image.nix` writes to sector 1 of the SD image. It is taken from Armbian's
U-Boot package for the HC4 and regenerated with `blob/update-fip.sh`.

## Current version

| | |
|---|---|
| Package   | `linux-u-boot-odroidhc4-current` 26.11.4 (apt.armbian.com, 2026-11-26) |
| .deb SHA256 | `c649caedbe8add2f8b4eb7e6cf73761d3fe8b9ee202abfc3d8362d7bfd74f357` |
| U-Boot    | mainline v2026.07, git `ece349ade2973e220f524ce59e59711cc919263f` + Armbian patches |
| Config    | `odroid-hc4` (`CMD_EXT4`, `FS_EXT4`, `CMD_SOURCE`, `BOOTSTD`, `DISTRO_DEFAULTS`) |
| Blob size | 1,346,416 bytes (sectors 1–2630) |
| Blob SHA256 | `0006299653f825c2832de6746ec8e96302bd4cc630284aee0f617cf283b578c2` |

The previous blob (in git history) was extracted from an Armbian SD image
(`20260523-Armbian-working.img.zst`) and contained U-Boot 2023.01.

## Updating

```bash
blob/update-fip.sh                    # re-fetch the pinned version
blob/update-fip.sh <deb-file> <sha256>  # fetch another version
```

Look up the newest version, file name and hash in Armbian's package index:

```bash
curl -sL https://apt.armbian.com/dists/trixie/main/binary-arm64/Packages.gz \
  | gunzip | grep -A20 '^Package: linux-u-boot-odroidhc4-current$' \
  | grep -E '^(Version|Filename|SHA256):'
```

Then update the defaults in `update-fip.sh` and the table above. Armbian
removes old packages from its pool, which is why the extracted blob is
committed rather than fetched at build time.

## Format

Armbian's `u-boot.bin` begins at disk sector 0. Its `platform_install.sh`
writes it like this:

```bash
dd if=u-boot.bin of=$dev bs=1 count=442             # MBR boot-code area
dd if=u-boot.bin of=$dev bs=512 skip=1 seek=1       # sector 1 onward
```

The Amlogic boot ROM loads from sector 1, and our image builds its own MBR,
so `update-fip.sh` keeps only the part from file offset 512 onward
(`tail -c +513`). The MBR boot-code area stays zero; the previous blob
booted the same way.

## Verifying

The first 16 bytes are a per-build hash, not a fixed magic. The Amlogic
boot header `@AML` sits at offset 0x10:

```bash
dd if=blob/armbian-fip-odroid-hc4.bin bs=1 skip=16 count=4 2>/dev/null; echo
# expect: @AML
```
