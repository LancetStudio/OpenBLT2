# OpenBLT2

[English](README.md) | 简体中文

面向 macOS 的原生小动物活体成像查看与定量工具，支持 `.blt2` 原始文件与单通道无符号 16 位原始 TIFF。全部图像解析、ROI 定量与导出均在 Apple 芯片及 Intel Mac（macOS 14 及以上）本地离线完成，原生提供**简体中文与英文双语界面**（自动跟随系统语言，亦可在「显示 → 界面语言」实时切换）。

可在明场解剖图上叠加发光信号，自由切换线性或对数（Log₁₀）色标，在原始 16 位计数上绘制矩形/椭圆 ROI 并定量统计，批量导出 300 DPI PNG、无损 LZW 300 DPI TIFF、无损 16 位原始 TIFF 及兼容 Excel 的 UTF-8 CSV 元数据表。

## 下载与安装

[下载 OpenBLT2 1.0.6（通用 DMG）](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.6/OpenBLT2-1.0.6-macOS-universal-unsigned.dmg) · [SHA-256 校验值](https://github.com/LancetStudio/OpenBLT2/releases/download/v1.0.6/SHA256SUMS.txt)

- **GitHub 社区版**：免费开放全部功能，无试用期、无 StoreKit 依赖、无内购。打开 DMG 后将 OpenBLT2 拖到「应用程序」。此版本仅作本地签名，未使用 Apple 开发者证书，也未经公证，macOS 可能会阻止首次打开；请核对下载来源和 SHA-256 校验值，并参阅 [Apple 安全提示](https://support.apple.com/zh-cn/102445)。
- **Mac App Store 版**：通过 Apple StoreKit 验证购买（仅首次领取试用、购买或恢复购买时需要连接 Apple）。确认领取 3 天免费试用后，全部功能可用 72 小时，**到期不会自动扣费**。中国大陆永久解锁定价为一次性 ¥38（其他地区以当地商店显示为准），无订阅，支持随时恢复购买。

两种版本的图像读取、定量统计与文件导出均在本机离线完成。

## 使用说明

1. **导入样本**：打开或拖入 `.blt2` 文件、单通道无符号 16 位原始发光 TIFF 或实验文件夹（向下扫描两层；同一目录存在 `.blt2` 时优先读取，否则自动识别文件名含 `-raw` 或以 `_luminescence_raw16` 结尾的原始 TIFF；其他命名的单通道 16 位 TIFF 请直接选中文件打开）。左侧列表支持拖动、右键或 `⌥⌘↑` / `⌥⌘↓` 手动调整顺序，拼图与批量导出顺序同步更新。
2. **TIFF 配对与重载**：定量导入严格校验原始单通道无符号 16 位灰度（`BlackIsZero`）TIFF，自动拒绝截断文件、非 16 位缩放图、有符号或反相图像。如需叠加明场，请同时选中配对文件或打开所在文件夹。重新打开同一路径会刷新像素；若图像尺寸改变，将自动清除该样本失效的单图 ROI 及对应撤销记录。
3. **标尺配色与导出**：右侧可调线性/对数标尺与多种伪彩方案。拼图模式始终采用全组统一标尺且不覆盖单图偏好。单图与批量导出均支持 300 DPI PNG 与无损 LZW 300 DPI TIFF（组合图、叠图、发光图、透明层、明场图、独立标尺、多样本拼图），并支持无损 16 位原始 TIFF 与带 UTF-8 BOM 的 CSV 元数据表（Excel 直接打开中文不乱码）。
4. **ROI 定量测量**：切到右侧「定量」页签（`⇧⌘R`）选择椭圆或矩形后在单图上拖动框选，拖框内可按原图整像素平移；亦可使用数值输入框（X / Y / 宽 / 高）与方向微调按钮，满足键盘与旁白无障碍操作。共用 ROI 使用原图坐标，不执行图像配准。支持一键复制 TSV 表格到 Excel / GraphPad Prism（`⇧⌘C`）。裁切、排序与 ROI 调整支持 `⌘Z` / `⇧⌘Z` 撤销重做，且在编辑输入框时保留原生文本撤销。
5. **交互裁切**：在「裁切导出」中点击「调整裁切」（`⇧⌘K`），可在原图上拖动四边四角或框内平移，或直接输入四边裁掉像素数。所有样本按相同比例裁切，原始 16 位 TIFF 与 ROI 读数不受裁切影响。

### 如何解释读数

总计数、均值、峰值与总体标准差均基于原始 16 位发光像素按像素中心半开区间计算。**超阈值和**为 ROI 内各像素 `max(原始值 − 标尺下限, 0)` 之和，随标尺下限变化。统一标尺不会校正曝光时间、增益或仪器响应；伪彩仅为可视化近似方案。拼图**实时预览**缩小时按块保留局部峰值，而**导出拼图**采用高质量缩放（可能弱化单像素极小亮点，请始终结合单图与原始数据核对细节）。

## 隐私政策与技术支持

OpenBLT2 仅在你的 Mac 本地读取和处理你明确选择的文件与文件夹。图像、文件名和 ROI 定量结果不会上传给开发者；导出文件仅保存在你选择的位置。OpenBLT2 不含广告、第三方统计分析或用户跟踪。

Mac App Store 版使用 Apple 的 StoreKit 处理试用、购买与恢复购买。解锁与试用状态保存在本机，开发者不收集你的付款信息或购买记录。详见 [Apple 隐私政策](https://www.apple.com/legal/privacy/)。

如需技术支持或隐私咨询，请联系 [support@lancet.studio](mailto:support@lancet.studio)，请附上 macOS 版本与复现步骤，勿发送未发表或敏感实验数据。

## 格式与能力边界

BLT2 解析器面向实测 GV6000 Plus 格式（1,012 字节全局头、376 字节帧头、1 帧类型 12 发光图与可选 1 帧类型 1 明场图），拒绝未知/重复通道与截断文件；其他仪器或固件版本的兼容性尚未验证。

定量 TIFF 需为单页、正向（`Orientation = 1`）、单通道、原生 16 位（`BitsPerSample = 16`）、无符号整数（`SampleFormat = 1`）、`BlackIsZero`（`PhotometricInterpretation = 1`）、无压缩或无损压缩且像素分条/瓦片完整未截断。单帧上限 3,200 万像素，已解码图像共享缓存上限 1 GiB。

本软件为独立开源科研看图与原始像素测量工具，不执行辐射定标、自动病灶分割或临床诊断。

## 本地构建与测试

使用 Xcode 26 及以上版本（macOS 26 SDK，最低部署目标 macOS 14.0）打开 `OpenBLT2.xcodeproj` 并运行 `OpenBLT2` scheme。命令行构建本地 Release 应用：

```sh
xcodebuild -project OpenBLT2.xcodeproj -scheme OpenBLT2 -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath build/dd CODE_SIGN_IDENTITY=- build
```

产物位于 `build/dd/Build/Products/Release/OpenBLT2.app`。运行全部合成数据回归测试：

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

默认渠道为 `community`（社区版）；Mac App Store 版通过构建参数 `OPENBLT2_CHANNEL=store` 启用，StoreKit 本地测试目录位于 `Tests/OpenBLT2.storekit`。

## 许可证与商标声明

[Apache License 2.0（`Apache-2.0`）](LICENSE) · [NOTICE](NOTICE)

- **商标与品牌边界（Apache-2.0 第 6 条）**：`Apache-2.0` **仅开源源代码**，**不授予**使用 **Lancet Studio** 名称与 Logo、**OpenBLT2** 产品名、官方应用图标、商店截图及官方 Bundle ID 的许可。第三方编译、分叉或再分发须替换上述品牌标识并保留版权声明，详见 [TRADEMARKS.md](TRADEMARKS.md)。
- **参与贡献与商店发行**：Copyright © 2026–2027 Lancet Studio。非常欢迎直接提交 Pull Request 参与共建（依据 Apache-2.0 第 5 条自动授权，**无需签署书面 CLA**），合入的贡献可同时惠及 GitHub 免费开源版与官方 Mac App Store 版，详见 [CONTRIBUTING.md](CONTRIBUTING.md)。
