#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a per-kernel Unraid bundle for pm80xx_tachyon.
# Usage: scripts/build-unraid-bundle.sh <unraid-version> [output-dir]
# Example: scripts/build-unraid-bundle.sh 7.4.1 dist
#
# Requirements: bash, curl, jq, 7z (p7zip), tar, xz, make, gcc, python3,
#               kmod (modinfo), binutils (nm), sha256sum.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UNRAID_VERSION="${1:?usage: $0 <unraid-version> [output-dir]}"
OUTDIR="${2:-$ROOT/dist}"
WORK="${PM80XX_WORKDIR:-/tmp/opencode/pm80xx-build}"
mkdir -p "$WORK" "$OUTDIR"

log() { printf '[build-unraid] %s\n' "$*" >&2; }
die() { printf '[build-unraid] ERROR: %s\n' "$*" >&2; exit 1; }

log "resolving Unraid $UNRAID_VERSION"
curl -fsSL --retry 3 https://releases.unraid.net/json -o "$WORK/releases.json"
ENTRY="$(jq -c --arg v "$UNRAID_VERSION" '.[] | select(.version == $v)' "$WORK/releases.json" | head -1)"
[ -n "$ENTRY" ] || die "Unraid version $UNRAID_VERSION not found in release feed"
URL="$(jq -r .url <<<"$ENTRY")"
ZIP_SHA="$(jq -r .sha256 <<<"$ENTRY")"
ZIP="$WORK/unRAIDServer-$UNRAID_VERSION-x86_64.zip"
if [ ! -f "$ZIP" ]; then
    log "downloading $URL"
    curl -fL --retry 3 -o "$ZIP.part" "$URL"
    mv "$ZIP.part" "$ZIP"
fi
echo "$ZIP_SHA  $ZIP" | sha256sum -c - >/dev/null || die "Unraid zip checksum mismatch"
log "Unraid zip checksum OK"

BZM="$WORK/bzmodules-$UNRAID_VERSION"
if [ ! -f "$BZM" ]; then
    EXDIR="$WORK/extract-$UNRAID_VERSION"
    rm -rf "$EXDIR"
    mkdir -p "$EXDIR"
    log "extracting bzmodules"
    7z e -y "$ZIP" bzmodules -o"$EXDIR" >/dev/null
    mv "$EXDIR/bzmodules" "$BZM"
    rm -rf "$EXDIR"
fi

KREL="$(7z l "$BZM" | grep -o 'src/linux-[^/]*' | head -1 | sed 's#src/linux-##')"
[ -n "$KREL" ] || die "could not determine kernel release from bzmodules"
BASE="${KREL%-Unraid}"
log "Unraid $UNRAID_VERSION kernel: $KREL"

EX="$WORK/unraid-$UNRAID_VERSION"
rm -rf "$EX"
mkdir -p "$EX/root"
7z x -y "$BZM" "src/linux-$KREL/config" "src/linux-$KREL/System.map" -o"$EX/root" >/dev/null
CONFIG="$EX/root/src/linux-$KREL/config"
SYSMAP="$EX/root/src/linux-$KREL/System.map"
[ -f "$CONFIG" ] || die "missing kernel config in bzmodules"
[ -f "$SYSMAP" ] || die "missing System.map in bzmodules"

KS="${PM80XX_KERNEL_TREE:-$WORK/linux-$BASE-build}"
if [ ! -f "$KS/Makefile" ]; then
    TARBALL="$WORK/linux-$BASE.tar.xz"
    MAJOR="${BASE%%.*}"
    if [ ! -f "$TARBALL" ]; then
        log "downloading linux-$BASE.tar.xz"
        curl -fL --retry 3 -o "$TARBALL" "https://cdn.kernel.org/pub/linux/kernel/v${MAJOR}.x/linux-$BASE.tar.xz"
    fi
    if curl -fsSL --retry 2 https://cdn.kernel.org/pub/linux/kernel/v${MAJOR}.x/sha256sums.asc -o "$WORK/sha256sums.asc" 2>/dev/null; then
        WANT="$(grep "  linux-$BASE.tar.xz$" "$WORK/sha256sums.asc" | awk '{print $1}' | head -1)"
        if [ -n "$WANT" ]; then
            echo "$WANT  $TARBALL" | sha256sum -c - >/dev/null || die "kernel tarball checksum mismatch"
        fi
    fi
    rm -rf "$KS"
    mkdir -p "$KS"
    log "extracting linux-$BASE"
    tar -xJf "$TARBALL" -C "$KS" --strip-components=1
fi

if [ ! -f "$KS/.config" ] || ! cmp -s "$CONFIG" "$KS/.config"; then
    log "preparing kernel tree with official Unraid config"
    cp "$CONFIG" "$KS/.config"
    make -C "$KS" -s olddefconfig
    make -C "$KS" -s -j"$(nproc)" modules_prepare
fi
[ "$(make -s -C "$KS" kernelrelease)" = "$KREL" ] || die "prepared tree kernelrelease does not match $KREL"

BD="$WORK/module-build-$KREL"
rm -rf "$BD"
mkdir -p "$BD/driver"
cp "$KS"/drivers/scsi/pm8001/*.c "$KS"/drivers/scsi/pm8001/*.h "$KS"/drivers/scsi/pm8001/Makefile "$BD/driver/"

python3 - "$BD/driver" <<'PY'
import pathlib, sys
d = pathlib.Path(sys.argv[1])
mk = d / "Makefile"
s = mk.read_text()
s = s.replace("obj-$(CONFIG_SCSI_PM8001) += pm80xx.o", "obj-m += pm80xx_tachyon.o")
s = s.replace("pm80xx-y += pm8001_init.o", "pm80xx_tachyon-y += pm8001_init.o")
if "obj-m += pm80xx_tachyon.o" not in s or "pm80xx_tachyon-y +=" not in s:
    raise SystemExit("failed to patch Makefile")
mk.write_text(s)

hdr = d / "pm8001_sas.h"
s = hdr.read_text()
s = s.replace('#define DRV_NAME\t\t"pm80xx"', '#define DRV_NAME\t\t"pm80xx_tachyon"')
if '#define DRV_NAME\t\t"pm80xx_tachyon"' not in s:
    raise SystemExit("failed to patch DRV_NAME")
hdr.write_text(s)

init = d / "pm8001_init.c"
s = init.read_text()
needle = "\t{ PCI_VDEVICE(PMC_Sierra, 0x8077), chip_8077 },\n"
entry = "\t/* Generic PMC-Sierra PM8072 ID (e.g. Dell/Microsemi ASA-80165H) */\n\t{ PCI_VDEVICE(PMC_Sierra, 0x8072), chip_8072 },\n"
if "0x8072), chip_8072" not in s:
    if needle not in s:
        raise SystemExit("failed to find PM8077 table anchor in pm8001_init.c")
    s = s.replace(needle, needle + entry, 1)
    init.write_text(s)
if "0x8072), chip_8072" not in s:
    raise SystemExit("failed to add generic PM8072 PCI ID")
PY

log "building module for $KREL"
BUILD_LOG="$WORK/build-$KREL.log"
make -C "$KS" M="$BD/driver" CC=gcc KBUILD_MODPOST_WARN=1 modules >"$BUILD_LOG" 2>&1 || {
    tail -80 "$BUILD_LOG" >&2
    die "module build failed (see $BUILD_LOG)"
}
MOD="$BD/driver/pm80xx_tachyon.ko"
[ -f "$MOD" ] || die "module was not produced"
VERMAGIC="$(modinfo -F vermagic "$MOD" | awk '{print $1}')"
[ "$VERMAGIC" = "$KREL" ] || die "vermagic '$VERMAGIC' does not match '$KREL'"
modinfo -F alias "$MOD" | grep -q 'pci:v000011F8d00008072' || die "generic 8072 alias missing"

nm -u "$MOD" | awk '{print $NF}' | sort -u > "$WORK/undef-$KREL.txt"
awk '{print $3}' "$SYSMAP" | sort -u > "$WORK/sysmap-$KREL.txt"
MISSING="$(comm -23 "$WORK/undef-$KREL.txt" "$WORK/sysmap-$KREL.txt" || true)"
if [ -n "$MISSING" ]; then
    printf '%s\n' "$MISSING" >&2
    die "module references symbols absent from official Unraid System.map"
fi
log "vermagic and symbols verified against official $KREL System.map"

STAGE="$WORK/bundle-$KREL"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp "$MOD" "$STAGE/pm80xx_tachyon.ko"
( cd "$STAGE" && sha256sum pm80xx_tachyon.ko > pm80xx_tachyon.ko.sha256 )
{
    echo "kernel=$KREL"
    echo "module=pm80xx_tachyon"
    echo "vermagic=$(modinfo -F vermagic "$MOD")"
    echo "alias=$(modinfo -F alias "$MOD" | grep 'v000011F8d00008072')"
    echo "source=linux-$BASE drivers/scsi/pm8001 + generic PM8072 PCI ID"
    echo "unraid_version=$UNRAID_VERSION"
} > "$STAGE/manifest"
OUT="$OUTDIR/pm80xx-tachyon-$KREL.tar.gz"
tar -czf "$OUT" -C "$STAGE" pm80xx_tachyon.ko pm80xx_tachyon.ko.sha256 manifest
( cd "$OUTDIR" && sha256sum "pm80xx-tachyon-$KREL.tar.gz" > "pm80xx-tachyon-$KREL.tar.gz.sha256" )
log "wrote $OUT"
log "sha256 $(cut -d' ' -f1 "$OUT.sha256")"
