# PM8072 Tachyon HBA driver work

Target card: Dell/Microsemi ASA-80165H (`0HHJD7`), PCI `11f8:8072`, PM8072 Tachyon SPCv 16-PHY SAS/SATA controller.

## Status

- Local CachyOS `7.4.0-rc5-2-cachyos-rc` test: **passed**.
- Unraid build/test: **pending**.

## What was tested locally

The in-tree `pm80xx` driver already contains `chip_8072` support but only matches ATTO-branded `117c:8072` PCI IDs. A temporary out-of-tree module named `pm80xx_tachyon` was built from the matching `v7.4-rc5` source with:

- one added PCI ID: `11f8:8072 -> chip_8072`;
- a unique module/driver name so it cannot collide with the stock `pm80xx` module.

Results:

- probe succeeded; firmware `03.09.39.00` initialized;
- 16 SAS PHYs started successfully;
- two Seagate SAS disks behind the enclosure expander enumerated as `sda` and `sdb`;
- direct read, bounded write, and read-back hash verification passed on both disks;
- SMART health: OK on both disks;
- unload, reload with disks attached, and re-enumeration passed;
- no persistent changes were made; the module and dependencies were unloaded afterward.

Detailed test evidence is kept locally and is not published in this repository.

## Local build

The project path contains a space, which Kbuild rejects for external modules. Build from a copy under a space-free path:

```sh
rm -rf /tmp/opencode/tachyon-hba-build
mkdir -p /tmp/opencode/tachyon-hba-build
cp -a driver /tmp/opencode/tachyon-hba-build/
make -C "/lib/modules/$(uname -r)/build" \
  M=/tmp/opencode/tachyon-hba-build/driver LLVM=1 modules
cp /tmp/opencode/tachyon-hba-build/driver/pm80xx_tachyon.ko .
```

Temporary load (after `sudo modprobe libsas`):

```sh
sudo insmod ./pm80xx_tachyon.ko
sudo rmmod pm80xx_tachyon
```

Do not install this test module into `/lib/modules`; it is built for one exact kernel.

## Unraid build

- Unraid 7.4.1 uses kernel `6.18.64-Unraid`; `pm80xx` is built into that kernel.
- `dist/pm80xx_tachyon-6.18.64-Unraid.ko` has vermagic `6.18.64-Unraid` and all undefined symbols are present in the official Unraid `System.map`.
- `scripts/build-unraid-bundle.sh <unraid-version>` rebuilds a bundle from the official Unraid release image and kernel source.
- `.github/workflows/build-unraid.yml` can publish per-kernel bundles and the plugin to GitHub Releases.

## Unraid plugin

`dist/pm80xx-tachyon.plg` is a self-contained Unraid plugin with the 6.18.64 bundle embedded. It:

- loads `pm80xx_tachyon` at boot before the array starts;
- skips itself if a future stock kernel already supports `11f8:8072`;
- fails open when no matching bundle exists, so boot is never blocked;
- fetches a matching bundle for a new kernel from `FEED_BASE` in `/boot/config/plugins/pm80xx-tachyon/pm80xx-tachyon.cfg`;
- uses a unique module/driver name so it coexists with built-in `pm80xx`.

For automatic new-kernel bundles, host the per-kernel bundles at a URL layout of:

```text
$FEED_BASE/<kernel-release>/pm80xx-tachyon-<kernel-release>.tar.gz
$FEED_BASE/<kernel-release>/pm80xx-tachyon-<kernel-release>.tar.gz.sha256
```

## Flash-drive write budget

Steady-state boot writes are **zero**. The plugin reads and compares files in RAM; it only writes to `/boot` when content changes.

One-time / occasional writes:

- plugin install: boot helper (~4 KB) and embedded bundle (~95 KB), plus tiny config file;
- new kernel with feed available: one bundle (~95 KB) cached to flash, once per kernel;
- Unraid plugin update: the `.plg` itself (~134 KB).

All logs go to `/var/log` (RAM), not flash.

## License

GPL-2.0-only. See [LICENSE](LICENSE). The driver source retains the upstream Linux kernel SPDX headers and attribution.

## Files

- `driver/` — v7.4-rc5 `drivers/scsi/pm8001` source with the PM8072 ID patch.
- `driver-unraid/` — 6.18.64 source with the same patch.
- `driver/pm8072-generic-id.patch` — exact diff against upstream v7.4-rc5.
- `unraid/` — plugin template, boot helper, and plugin build script.
- `scripts/build-unraid-bundle.sh` — reproducible per-kernel Unraid bundle builder.
- `dist/` — local build output (not tracked; produced by the build scripts).
