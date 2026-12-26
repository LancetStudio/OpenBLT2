# OpenBLT2

Native macOS viewer for BLT2 luminescence images and single-channel 16-bit TIFFs. OpenBLT2 runs offline on Apple silicon and Intel Macs with macOS 14 or later. The current interface is in Simplified Chinese.

OpenBLT2 用于查看小动物活体成像数据。可在明场上叠加发光信号，选择线性或对数色标，绘制矩形或椭圆 ROI，并导出 PNG、16 位 TIFF 和 CSV。图像处理在本机完成。

## 下载与安装

[下载 OpenBLT2 1.0.3（通用 DMG）](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.3/OpenBLT2-1.0.3-macOS-universal-unsigned.dmg) · [SHA-256 校验值](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.3/SHA256SUMS.txt)

**GitHub 版**免费开放全部功能，无试用期、无内购。打开 DMG 后将 OpenBLT2 拖到“应用程序”。此版本仅作本地签名，未使用 Apple 开发者证书，也未经公证。macOS 可能会阻止首次打开。请核对下载来源和校验值，并参阅 [Apple 的安全提示](https://support.apple.com/zh-cn/102445)。

**Mac App Store 版**通过 Apple 验证购买。确认领取试用后，全部功能可用 72 小时，到期不自动扣费。中国大陆定价为一次性 ¥38，其他地区以当地商店显示为准。已购买的用户可恢复购买。两种版本均在本机处理图像。

The GitHub build is free, with no StoreKit dependency, Developer ID certificate or notarization. The separate Mac App Store build uses a 72-hour trial and a one-time purchase. No subscription is required.

## 使用

1. 打开或拖入 `.blt2` 文件，也可选中实验文件夹。同一目录有 BLT2 时优先读取 BLT2，文件夹扫描向下两层。左侧样本列表支持上下拖动、右键或 `⌥⌘↑`/`⌥⌘↓` 手动调整顺序，拼图与导出顺序会同步更新。
2. 使用 TIFF 时，选择原始的单通道无符号 16 位发光图。要补充明场，可同时选中配对文件，或打开所在目录。重新打开同一路径会刷新数据。图像尺寸改变时会清除该样本的单图 ROI。
3. 在右侧调整标尺和配色。拼图使用全组统一标尺且不覆盖单图设置。单图与批量导出均支持 300 DPI PNG 与无损 TIFF（覆盖叠图、发光图、透明层、明场图、标尺与可选模式拼图）；缺少明场时可导出组合图（发光 + 标尺）、发光图、透明层和发光/透明拼图。
4. 在右侧「定量」页签（或按 `⇧⌘R`）选择椭圆或矩形工具后在单图上拖动框选，拖框内可按整像素平移已有 ROI；裁切、样本排序与 ROI 调整均支持 `⌘Z` / `⇧⌘Z` 撤销重做。共用 ROI 使用相同的原图坐标，不执行图像配准。裁切和缩放只改变显示范围。定量卡片提供实时读数，可一键复制当前或勾选样本的 ROI 表格。
5. 在「裁切导出」中点「调整裁切」，拖动原图上的边或角调整大小，拖动框内移动选区。也可以直接输入四边各自裁掉的像素数。点「完成」后，各样本按相同比例裁切，原始 TIFF 和 ROI 读数不变。

**如何解释读数**　总计数与均值来自原始像素。超阈值和为 ROI 内各像素 `max(原始值 − 标尺下限, 0)` 之和，随下限变化。统一标尺不会校正曝光时间、增益或仪器响应。配色是近似显示方案。拼图预览缩小时保留局部峰值，请用单图和原始数据核对细节。

## Privacy

**隐私政策与技术支持**

OpenBLT2 在你的 Mac 上读取和处理你选择的图像与文件夹。图像、文件名和 ROI 测量结果不会上传给开发者。导出文件保存在你选择的位置，使用云盘时由相应的存储服务负责同步。OpenBLT2 不含广告或第三方分析工具，不跟踪用户。

Mac App Store 版使用 Apple 的 StoreKit 处理试用、购买和恢复购买。试用和解锁状态保存在本机，开发者不会通过应用收集你的付款信息或购买记录。Apple 处理交易的方式见 [Apple 隐私政策](https://www.apple.com/legal/privacy/)。

如需技术支持或有隐私问题，请联系 [support@lancet.studio](mailto:support@lancet.studio)。请只提供系统版本和复现步骤，避免发送敏感数据。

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

To check workspace refresh, ROI copying and export options on macOS, run

```sh
xcrun swiftc -swift-version 6 -O Sources/AppState.swift Sources/BLT2Parser.swift \
  Sources/Colormaps.swift Sources/ContentView.swift Sources/CropEditor.swift Sources/Exporter.swift \
  Sources/ImageRenderer.swift Sources/WorkspaceStyle.swift Tests/VerifyWorkspace.swift -o build/VerifyWorkspace
build/VerifyWorkspace
```

The default build uses the community channel. Store builds use the separate Xcode build setting `OPENBLT2_CHANNEL=store` and require the publisher’s signing configuration. The StoreKit test catalog is in `Tests/OpenBLT2.storekit`. To verify trial expiry, clock changes, refunds and purchase recovery locally, run

```sh
xcrun swiftc -swift-version 6 -O -D OPENBLT2_APPSTORE Sources/StoreAccess.swift \
  Tests/VerifyStore.swift -o build/VerifyStore
build/VerifyStore
```

## License

[MIT License](LICENSE)
