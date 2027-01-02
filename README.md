# OpenBLT2

English | [简体中文](README.zh-CN.md)

Native macOS viewer for BLT2 bioluminescence images and raw single-channel unsigned 16-bit TIFFs. All image processing, ROI quantification, and export run strictly offline on Apple silicon and Intel Macs with macOS 14 or later, with full English and Simplified Chinese interfaces (automatic system language detection plus live switching in **View → Language**).

Overlay luminescence signals onto brightfield anatomy, switch between linear and Log₁₀ color scales, quantify rectangular or elliptical ROIs on raw 16-bit counts, and batch export 300 DPI PNG, lossless LZW 300 DPI TIFF, raw 16-bit TIFF, and Excel-ready UTF-8 CSV tables.

## Download and Installation

[Download OpenBLT2 1.0.6 (Universal DMG)](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.6/OpenBLT2-1.0.6-macOS-universal-unsigned.dmg) · [SHA-256 Checksums](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.6/SHA256SUMS.txt)

- **GitHub Community Build**: Free with all features unlocked, no trial, no StoreKit dependency, and no in-app purchases. Open the DMG and drag OpenBLT2 to **Applications**. Because this community build is ad-hoc signed without a Developer ID certificate or notarization, macOS may prompt on first launch; verify the download source and SHA-256 checksum and see [Apple’s Gatekeeper guide](https://support.apple.com/en-us/102445).
- **Mac App Store Build**: Distributed and verified through Apple’s StoreKit (connecting to Apple is required only for initial trial activation, purchase, and Restore Purchases). Starting the 3-day free trial unlocks all features for 72 hours with **no automatic billing** when it ends. Lifetime Unlock is a one-time purchase (¥38 in Mainland China; local pricing shown in other storefronts), with no subscription and full Restore Purchases support.

Both builds process all images, ROI calculations, and exports strictly offline on your Mac.

## Usage

1. **Import**: Open or drop `.blt2` files, raw single-channel unsigned 16-bit luminescence TIFFs, or an experiment folder (scans up to two nested subfolder levels; prefers `.blt2` when present, and otherwise discovers TIFFs whose names contain `-raw` or end with `_luminescence_raw16`—open individual files directly for arbitrary TIFF filenames). Reorder samples by dragging in the sidebar, via the context menu, or with `⌥⌘↑` / `⌥⌘↓`; figure grids and batch exports follow the updated order.
2. **Paired TIFFs & Reloading**: Select raw 16-bit unsigned monochrome (`BlackIsZero`) luminescence TIFFs. To overlay brightfield anatomy, select the companion brightfield file together or open the containing folder. Re-opening the same path refreshes pixels; if dimensions change, incompatible per-sample ROIs and their undo entries are automatically cleared.
3. **Scale, Colormaps & Export**: Adjust linear or Log₁₀ scales and colormaps in the right inspector. Grid view always uses the unified group scale without overwriting your Single view preference. Single and batch exports support 300 DPI PNG and lossless 300 DPI LZW TIFF (composites, overlays, luminescence, transparent cutouts, brightfield, standalone colorbars, and multi-sample grids), plus raw uncropped 16-bit TIFFs and UTF-8 BOM CSV metadata tables.
4. **ROI Quantification**: Open the **ROI** inspector tab (`⇧⌘R`) to draw elliptical or rectangular ROIs by dragging on the image, move an existing ROI by whole source pixels by dragging inside it, or use the numeric X/Y/W/H fields and arrow nudge controls for keyboard and VoiceOver access. Shared ROIs use source-image coordinates without performing image registration. Copy measurements as a TSV table for Excel or GraphPad Prism (`⇧⌘C`). Crop, sample order, and ROI edits support `⌘Z` / `⇧⌘Z` undo/redo while preserving standard text-field typing undo.
5. **Interactive Crop**: Click **Adjust Crop** (`⇧⌘K`) in the **Export** tab to drag edges/corners on the uncropped image, drag inside to reposition, or enter exact edge pixel insets. All samples are cropped proportionally; raw 16-bit TIFF exports and ROI quantification are unaffected by crop.

### Interpreting Measurements

Total Counts, Mean, Max, and Population SD are computed strictly from raw 16-bit luminescence pixel values using pixel-center half-open bounds. **Net Above Min** is the sum of `max(raw − scaleMin, 0)` across ROI pixels and changes with the lower display threshold. Unified scales do not calibrate exposure time, gain, or instrument response. Colormaps are display approximations. Grid preview thumbnails preserve local peak pixels when downsampled; exported figure grids use high-quality scaling (which may attenuate single-pixel highlights—always verify fine peaks in Single view and raw data).

## Privacy

OpenBLT2 reads and processes only the files and folders you explicitly choose on your Mac. Images, filenames, and ROI measurements are never uploaded to the developer. Exported files are saved solely to the location you choose. OpenBLT2 contains no ads, analytics, or user tracking.

The Mac App Store build uses Apple’s StoreKit to verify trials, purchases, and purchase restoration. Access state is stored locally on device; the developer does not collect your payment details or purchase history. See [Apple’s Privacy Policy](https://www.apple.com/legal/privacy/).

For support or privacy inquiries, contact [support@lancet.studio](mailto:support@lancet.studio) with your macOS version and reproduction steps (please avoid sending sensitive or unpublished data).

## Format Limits

The BLT2 reader targets the observed GV6000 Plus binary layout (1,012-byte global header, 376-byte frame headers, one luminescence frame of type 12, and an optional brightfield frame of type 1). Unknown or duplicate channel types and truncated files are rejected. Compatibility with other instruments or firmware revisions is unverified.

Quantitative TIFF inputs must be upright (`Orientation = 1`), single-page, single-channel, native 16-bit (`BitsPerSample = 16`), unsigned (`SampleFormat = 1`), `BlackIsZero` (`PhotometricInterpretation = 1`), uncompressed or lossless-compressed, and completely in-bounds with no truncated strips or tiles. Frames may contain up to 32 million pixels, with a 1 GiB shared decoded image cache budget.

OpenBLT2 is an independent scientific viewer for raw pixel measurements. It does not perform radiometric calibration, automated segmentation, or clinical/diagnostic evaluation.

## Build and Test

Open `OpenBLT2.xcodeproj` in Xcode 26 or newer (macOS 26 SDK, deployment target macOS 14.0+) and run the `OpenBLT2` scheme. To build a local Release app from the terminal:

```sh
xcodebuild -project OpenBLT2.xcodeproj -scheme OpenBLT2 -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/dd CODE_SIGN_IDENTITY=- build
```

The built app is at `build/dd/Build/Products/Release/OpenBLT2.app`. Run the standalone regression suites with synthetic fixtures:

```sh
mkdir -p build
xcrun swiftc -swift-version 6 -O Sources/Localization.swift Sources/BLT2Parser.swift \
  Sources/Colormaps.swift Sources/Exporter.swift Sources/ImageRenderer.swift \
  Tests/VerifyCore.swift -o build/VerifyCore
build/VerifyCore

xcrun swiftc -swift-version 6 -O Sources/Localization.swift Sources/AppState.swift \
  Sources/BLT2Parser.swift Sources/Colormaps.swift Sources/ContentView.swift \
  Sources/CropEditor.swift Sources/Exporter.swift Sources/ImageRenderer.swift \
  Sources/WorkspaceStyle.swift Tests/VerifyWorkspace.swift -o build/VerifyWorkspace
build/VerifyWorkspace

xcrun swiftc -swift-version 6 -O -D OPENBLT2_APPSTORE Sources/StoreAccess.swift \
  Tests/VerifyStore.swift -o build/VerifyStore
build/VerifyStore
```

The default channel is `community`. Mac App Store builds use `OPENBLT2_CHANNEL=store` with publisher signing; the local StoreKit test catalog is in `Tests/OpenBLT2.storekit`.

## License & Trademarks

[GNU General Public License v3.0 (`GPL-3.0-only`)](LICENSE)

- **Trademarks & Brand Assets (GPLv3 § 7(e))**: `GPL-3.0-only` applies **only to the source code**. It does **not** grant permission to use the **Lancet Studio** name/logo, the **OpenBLT2** product name, official app icons, screenshots, or bundle identifiers. Third-party builds, forks, or redistributions must replace these brand assets — see [TRADEMARKS.md](TRADEMARKS.md).
- **App Store Releases & Contributions**: Copyright © 2026–2027 Lancet Studio. The official Mac App Store release is distributed separately by Lancet Studio as sole copyright holder. External pull requests containing copyrightable code will not be merged into official Mac App Store commercial releases without a separate written Contributor License Agreement (CLA) — see [CONTRIBUTING.md](CONTRIBUTING.md).
