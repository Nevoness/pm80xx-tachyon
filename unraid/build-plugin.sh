#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUNDLE="$ROOT/dist/pm80xx-tachyon-6.18.64-Unraid.tar.gz"
FEED_BASE=""
PLUGIN_URL="https://raw.githubusercontent.com/OWNER/REPO/main/unraid/pm80xx-tachyon.plg"
VERSION="$(date +%Y.%m.%d)"
OUT="$ROOT/dist/pm80xx-tachyon.plg"

while [ $# -gt 0 ]; do
    case "$1" in
        --bundle) BUNDLE="$2"; shift 2 ;;
        --feed-base) FEED_BASE="$2"; shift 2 ;;
        --plugin-url) PLUGIN_URL="$2"; shift 2 ;;
        --version) VERSION="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        *) echo "usage: $0 [--bundle PATH] [--feed-base URL] [--plugin-url URL] [--version VER] [--out PATH]" >&2; exit 2 ;;
    esac
done

[ -f "$BUNDLE" ] || { echo "missing bundle: $BUNDLE" >&2; exit 1; }
case "$FEED_BASE$PLUGIN_URL" in
    *"'"*|*'"'*|*'<'*|*'>'*|*'&'*|*$'\n'*) echo "URL contains unsupported characters" >&2; exit 1 ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
tar -xzf "$BUNDLE" -C "$TMP" manifest
KVER="$(sed -n 's/^kernel=//p' "$TMP/manifest" | head -1)"
[ -n "$KVER" ] || { echo "manifest missing kernel=" >&2; exit 1; }
tar -xzf "$BUNDLE" -C "$TMP" pm80xx_tachyon.ko pm80xx_tachyon.ko.sha256
[ "$(modinfo -F vermagic "$TMP/pm80xx_tachyon.ko" | awk '{print $1}')" = "$KVER" ]

python3 - "$ROOT/unraid/boot.sh.in" "$TMP/boot.sh" "$FEED_BASE" <<'PY'
import sys
src, dst, feed = sys.argv[1:4]
s = open(src, encoding="utf-8").read()
s = s.replace("@DEFAULT_FEED_BASE@", feed)
open(dst, "w", encoding="utf-8").write(s)
PY
chmod 0755 "$TMP/boot.sh"
bash -n "$TMP/boot.sh"

BOOT_B64="$(base64 -w0 "$TMP/boot.sh")"
BUNDLE_B64="$(base64 -w0 "$BUNDLE")"

python3 - "$ROOT/unraid/pm80xx-tachyon.plg.in" "$OUT" "$VERSION" "$PLUGIN_URL" "$FEED_BASE" "$KVER" "$BOOT_B64" "$BUNDLE_B64" <<'PY'
import sys, xml.etree.ElementTree as ET
tmpl, out, version, plugin_url, feed, kver, boot_b64, bundle_b64 = sys.argv[1:9]
s = open(tmpl, encoding="utf-8").read()
for k, v in {
    "@PLUGIN_VERSION@": version,
    "@PLUGIN_URL@": plugin_url,
    "@DEFAULT_FEED_BASE@": feed,
    "@BUNDLE_KVER@": kver,
    "@BOOT_B64@": boot_b64,
    "@BUNDLE_B64@": bundle_b64,
}.items():
    s = s.replace(k, v)
open(out, "w", encoding="utf-8").write(s)
ET.parse(out)
PY

chmod 0644 "$OUT"
echo "built $OUT"
echo "  kernel: $KVER"
echo "  version: $VERSION"
echo "  feed: ${FEED_BASE:-<none, local bundles only>}"
echo "  pluginURL: $PLUGIN_URL"
echo "  size: $(stat -c %s "$OUT") bytes"
