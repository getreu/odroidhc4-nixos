#!/usr/bin/env bash
# Fetch Armbian's U-Boot package for the Odroid HC4 and extract the FIP
# into blob/armbian-fip-odroid-hc4.bin (the format sd-image.nix writes at
# sector 1).
#
# Usage:  blob/update-fip.sh [VERSION SHA256]
#
# Without arguments the pinned version below is fetched. To upgrade, look up
# the newest linux-u-boot-odroidhc4-current entry (Version, Filename, SHA256)
# in Armbian's package index, e.g.:
#   curl -sL https://apt.armbian.com/dists/trixie/main/binary-arm64/Packages.gz \
#     | gunzip | grep -A20 '^Package: linux-u-boot-odroidhc4-current$' \
#     | grep -E '^(Version|Filename|SHA256):'
# then update PKG_FILE and PKG_SHA256 below and re-run.
set -euo pipefail

PKG_FILE="${1:-linux-u-boot-odroidhc4-current_26.11.4_arm64__2026.07-Sece3-P5860-H3861-V6f6f-Bd800-R448a.deb}"
PKG_SHA256="${2:-c649caedbe8add2f8b4eb7e6cf73761d3fe8b9ee202abfc3d8362d7bfd74f357}"
PKG_URL="https://apt.armbian.com/pool/main/l/linux-u-boot-odroidhc4-current/$PKG_FILE"

BLOB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="$BLOB_DIR/armbian-fip-odroid-hc4.bin"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

echo "Downloading $PKG_URL"
curl -fsSL -o "$work/uboot.deb" "$PKG_URL"
echo "$PKG_SHA256  $work/uboot.deb" | sha256sum -c -

# A .deb is an ar archive; extract data.tar.* without needing dpkg.
(cd "$work" && ar x uboot.deb)
mkdir "$work/root"
tar -xf "$work"/data.tar.* -C "$work/root"

src="$(find "$work/root/usr/lib" -path '*linux-u-boot-*odroidhc4*/u-boot.bin' | head -n1)"
[ -n "$src" ] || { echo "u-boot.bin not found in package" >&2; exit 1; }

# Armbian's u-boot.bin starts at disk sector 0 (its platform_install.sh writes
# bytes 0..441 into the MBR boot-code area and the rest from sector 1).
# The boot ROM loads from sector 1, and our image builds its own MBR, so we
# keep only the part from sector 1 onward.
tail -c +513 "$src" > "$work/fip.bin"

# Sanity check: Amlogic boot header "@AML" at offset 0x10.
magic="$(dd if="$work/fip.bin" bs=1 skip=16 count=4 2>/dev/null)"
[ "$magic" = "@AML" ] || { echo "Unexpected FIP header: '$magic'" >&2; exit 1; }

mv "$work/fip.bin" "$OUT"
echo "Wrote $OUT ($(stat -c %s "$OUT") bytes)"
sha256sum "$OUT"
