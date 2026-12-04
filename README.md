# 净帧：iOS 离线视频去水印验证版

目标是先判断手机上真实视频的 AI 修复效果。采用内置 LaMa Core ML 模型，无账号、推理 API Key 或视频上传。不是模糊遮盖，也不以未修复视频冒充 AI 结果。

## 使用
1. 从系统相册或“文件”导入视频（iCloud 视频需要先下载，处理本身离线）。
2. 在编辑器画面上拖动选框或四角/四边手柄（支持双指放大与局部放大镜辅助），或切换“涂抹”用画笔标记异形水印；支持最多 5 个区域及分时段生效。
3. 通过胶片时间条预览位置，点击“单帧试修”可在 1 秒内直观对比当前帧修复效果，再点击“先修 3 秒”生成动态样片。
4. 在“对比”视图中支持按住瞬切对比、卷帘分屏、2.6× 局部放大及自动循环播放，观察水印区域的纹理、边缘接缝与闪烁。
5. 满意后点击“修复整段”或“修复区间”，可直接保存到系统相册或通过“导出”分享；在“历史与存储”中可管理与清理已生成的视频和日志。
6. 通过诊断日志按钮反馈性能和错误；也可在“文件 → 我的 iPhone → 净帧验证版”找到结果与日志。

建议首次使用 5–15 秒、720p 或 1080p、带固定角标的视频。判断三件事：修复是否自然、连续播放是否闪烁、3 秒视频的处理耗时是否能接受。日志记录模型加载、帧数、平均每帧耗时（包含图像渲染）、温度状态和输出信息，不记录视频图像。

## 当前限制
- 最低 iOS 17 / macOS 14；iPhone、iPad 与 Mac 原生界面。
- 逐帧 LaMa 是图像修复，不具有多帧视频模型的时序一致性保证；虽已加入静态/低运动背景的帧间平滑与静态补丁复用，复杂高速运动背景仍可能闪烁或变形。真机速度尚需实测。
- 支持多区域固定框选、自由画笔掩码及分时段生效，首版仍不自动识别或自动跟踪移动水印。
- 输出 SDR H.264 或 HEVC MP4；HDR 会转为 SDR，重新编码不是无损。画面保持显示方向与尺寸，奇数尺寸补到偶数。宽高最大 4096 像素。
- 单声道/立体声转 AAC，多声道（如 5.1）自动下混为立体声 AAC；无音轨视频可用。保留原视频时间戳，不强行固定帧率。
- iOS 短时切后台会申请系统后台保活缓冲，超时挂起时自动取消并清理未完成文件；处理结果可在 App 内“历史与存储”随时清理。
- App 内置模型约 217 MB（本项目实际固定文件之和，安装编译后大小不同）。仅在构建阶段下载，App 无需下载模型。

## iOS 编译与本机直传 TestFlight（面向 iPhone 真机）
用户已创建“净帧”App Store Connect 记录，App ID 为 `6832294428`，Bundle ID 为 `com.luolihao.watermarklab`。

- **GitHub 只负责编译、测试与签名**：工作流“编译并签名净帧 IPA”（`.github/workflows/ios-testflight.yml`）在云端校验模型、执行 iOS 模拟器回归测试、归档签名并导出 `WatermarkLab-signed-<run_number>` 产物，**不连接 App Store Connect、不上传 TestFlight**。签名材料通过 GitHub Secrets 提供，专用描述文件为 `WatermarkLab-AppStore-Verified`。
- **本机直传 iOS TestFlight**：下载签名 `.ipa` 后，在本机调用 iOS 专用脚本 `scripts/upload_ios_testflight.py`（仅校验 `.ipa` 与 `platform=IOS` 构建号，支持 `--check-only`）：

```sh
python scripts/upload_ios_testflight.py --ipa path/to/WatermarkLab.ipa --key-id <ASC_KEY_ID> --issuer-id <ASC_ISSUER_ID> --key-path path/to/AuthKey.p8
```

## macOS 测试与 GitHub TestFlight 上传（与 iOS 完全隔离）
macOS 版的测试与上传全部在 GitHub Actions 独立工作流“净帧 macOS 测试与上传”（`.github/workflows/macos-testflight.yml`）中完成：
- 默认（`upload_to_testflight=false`）：在云端执行 `WatermarkLabMacTests` 全套测试并产出未签名 macOS App 供验证。
- 开启上传（`upload_to_testflight=true`）：先运行 `scripts/upload_macos_testflight.py --check-only` 检查 `platform=MAC_OS` 构建号（与 iOS 构建号互不冲突），使用 `scripts/release_inputs.py --platform macos` 校验 macOS 描述文件与签名证书，归档导出 `.pkg` 后直接上传 macOS TestFlight。
- macOS TestFlight 上传需额外配置 GitHub Secrets：`MACOS_PROFILE_WATERMARKLAB_BASE64`、`MACOS_INSTALLER_CERTIFICATE_BASE64`、`MACOS_INSTALLER_CERTIFICATE_PASSWORD`（以及可选 `MACOS_APP_CERTIFICATE_BASE64`/`MACOS_APP_CERTIFICATE_PASSWORD`，未设置时复用 `Apple Distribution` 证书）。

两个平台均不自动提交 App Store 审核或发布；上传成功后可在 App Store Connect 的 TestFlight 页面按 iOS / macOS 分别确认处理状态。

## Mac 本地编译
需要 Xcode 16 或更新版本、Python 3.11+、XcodeGen：

```sh
python3 scripts/download_model.py
brew install xcodegen
xcodegen generate --spec ios/project.yml
open ios/WatermarkLab.xcodeproj
```

在 Xcode 中选择自己的 Team 与设备后运行。测试 Scheme 是 WatermarkLab。模型通过固定仓库提交与逐文件 SHA-256 校验，文件不完整时构建准备阶段报错。

## 本机可运行验证
```sh
python -m pip install -r requirements-release.txt
python -m unittest discover -s tests -v
python scripts/download_model.py --verify-only
python scripts/check_swift_syntax.py
```

最后一项需要 `pip install tree-sitter tree-sitter-swift`，只验证语法，不能代替 iOS SDK 编译。Windows 不具备 Xcode，实际 iOS 编译和运行证据以 GitHub Actions 及手机测试为准。

## 模型与许可证
模型：[LaMa Core ML](https://huggingface.co/mlboydaisuke/LaMa-CoreML)，原项目：[advimman/lama](https://github.com/advimman/lama)，转换作者：[john-rocky](https://github.com/john-rocky/CoreML-Models)。模型版本、下载大小和哈希见 `models/lama.json`；Apache-2.0 声明随 App 打包。
