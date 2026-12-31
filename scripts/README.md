# Build scripts

- `build-unraid-bundle.sh <unraid-version> [output-dir]` downloads the official Unraid release image, extracts its kernel config and `System.map`, builds `pm80xx_tachyon` against the matching kernel source, verifies vermagic and symbols, and writes a per-kernel bundle.
- `../unraid/build-plugin.sh` embeds a bundle and the boot helper into `dist/pm80xx-tachyon.plg`.
- `.github/workflows/build-unraid.yml` runs the bundle build for the latest stable Unraid release and publishes the bundle and plugin as GitHub release assets.
