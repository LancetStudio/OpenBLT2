# OpenBLT2

Native macOS viewer for BLT2 luminescence images and single-channel 16-bit TIFFs. OpenBLT2 runs offline on Apple silicon and Intel Macs with macOS 14 or later. The current interface is in Simplified Chinese.

OpenBLT2 用于查看小动物活体成像数据。可在明场上叠加发光信号，选择线性或对数色标，绘制矩形或椭圆 ROI，并导出 PNG、16 位 TIFF 和 CSV。图像处理在本机完成。

## 下载与安装

[下载 OpenBLT2 1.0.0（通用 DMG）](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.0/OpenBLT2-1.0.0-macOS-universal-unsigned.dmg) · [SHA-256 校验值](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.0/SHA256SUMS.txt)

**GitHub 版**免费开放全部功能，无试用期、无内购。打开 DMG 后将 OpenBLT2 拖到“应用程序”。此版本仅作本地签名，未使用 Apple 开发者证书，也未经公证。macOS 可能会阻止首次打开。请核对下载来源和校验值，并参阅 [Apple 的安全提示](https://support.apple.com/zh-cn/102445)。

**Mac App Store 版**通过 Apple 验证购买。确认领取试用后，全部功能可用 72 小时，到期不自动扣费。中国大陆定价为一次性 ¥68，其他地区以当地商店显示为准。已购买的用户可恢复购买。两种版本均在本机处理图像。

The GitHub build is free, with no StoreKit dependency, Developer ID certificate or notarization. The separate Mac App Store build uses a 72-hour trial and a one-time purchase. No subscription is required.

## 使用

1. 打开或拖入 `.blt2` 文件，也可选中实验文件夹。同一目录有 BLT2 时优先读取 BLT2，文件夹扫描向下两层。
2. 使用 TIFF 时，选择原始的单通道 16 位发光图。要叠加明场，请同时选中配对文件，或打开所在目录。仅选择发光图时，macOS 沙盒可能限制访问同目录下的其他文件。
3. 在右侧调整标尺和配色。拼图使用统一范围。批量导出的拼图使用明场叠加模式，单独导出的拼图跟随当前显示模式。
4. 在单图下选择 ROI 工具并拖动。共用 ROI 使用相同的原图坐标，不执行图像配准。裁切和缩放只改变显示范围。

**如何解释读数**　总计数与均值来自原始像素。超阈值和为 ROI 内各像素 `max(原始值 − 标尺下限, 0)` 之和，随下限变化。统一标尺不会校正曝光时间、增益或仪器响应。配色是近似显示方案。拼图预览缩小时保留局部峰值，请用单图和原始数据核对细节。

## Format limits

The reader targets the observed GV6000 Plus layout with a 1,012-byte header, 376-byte frame headers, one luminescence frame (type 12) and an optional brightfield frame (type 1). Unknown or duplicate channels are rejected. Compatibility with other instruments or firmware is unverified. TIFF input must be upright and single-page. A file can contain up to 32 million pixels per frame. The shared decoded input limit is 1 GiB.

This independent viewer provides raw pixel measurements. It does not perform radiometric calibration, segment tumors or provide diagnostic results.

## Build and test

Open `OpenBLT2.xcodeproj` in Xcode and run the OpenBLT2 scheme. To build a local macOS app from a terminal with Xcode 16 or newer, use

```sh
xcodebuild -project OpenBLT2.xcodeproj -scheme OpenBLT2 -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/dd CODE_SIGN_IDENTITY=- build
```

The app is at `build/dd/Build/Products/Release/OpenBLT2.app`. The command below runs the core regression suite with synthetic data only. The tests use a temporary directory and clean up their fixtures.

```sh
mkdir -p build
xcrun swiftc -swift-version 6 -O Sources/BLT2Parser.swift Sources/Colormaps.swift \
  Sources/Exporter.swift Sources/ImageRenderer.swift Tests/VerifyCore.swift -o build/VerifyCore
build/VerifyCore
```

The default build uses the community channel. Store builds use the separate Xcode build setting `OPENBLT2_CHANNEL=store` and require the publisher’s signing configuration. The StoreKit test catalog is in `Tests/OpenBLT2.storekit`. To verify trial expiry, clock changes, refunds and purchase recovery locally, run

```sh
xcrun swiftc -swift-version 6 -O -D OPENBLT2_APPSTORE Sources/StoreAccess.swift \
  Tests/VerifyStore.swift -o build/VerifyStore
build/VerifyStore
```

## License

[MIT License](LICENSE)
