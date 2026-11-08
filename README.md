# 净帧：iOS 离线视频去水印验证版

目标是先判断手机上真实视频的 AI 修复效果。采用内置 LaMa Core ML 模型，无账号、推理 API Key 或视频上传。不是模糊遮盖，也不以未修复视频冒充 AI 结果。

## 使用
1. 从系统相册或“文件”导入视频（iCloud 视频需要先下载，处理本身离线）。
2. 在画面上重新拖出矩形，框住一处固定位置水印，框选稍留边缘。
3. 拖动预览位置，点击“先修复 3 秒”。保持 App 在前台。
4. 点击“播放前后对比”，切换原视频和结果，看水印区域的纹理、变形、闪烁。
5. 满意后点“修复整段”。通过“导出”分享至文件或支持的视频应用。
6. 通过“分享本次诊断日志”反馈性能和错误；也可在“文件 → 我的 iPhone → 净帧验证版”找到结果与日志。

建议首次使用 5–15 秒、720p 或 1080p、带固定角标的视频。判断三件事：修复是否自然、连续播放是否闪烁、3 秒视频的处理耗时是否能接受。日志记录模型加载、帧数、平均每帧耗时（包含图像渲染）、温度状态和输出信息，不记录视频图像。

## 当前限制
- 最低 iOS 17；iPhone/iPad 原生界面。
- 逐帧 LaMa 是图像修复，不具有多帧视频模型的时序一致性保证；静态简单背景通常更适合，移动背景和复杂图案可能闪烁或变形。真机速度尚需实测。
- 手动选择一处固定矩形；首版不自动识别、跟踪移动水印或处理多个区域。
- 输出 SDR H.264 MP4；HDR 会转为 SDR，重新编码不是无损。画面保持显示方向与尺寸，奇数尺寸补到偶数。宽高最大 4096 像素。
- 单声道/立体声转 AAC；无音轨视频可用；多声道暂明确拒绝。保留原视频时间戳，不强行固定帧率。
- 进入后台将取消当前任务；当前推理帧结束后完成清理。处理结果保留在“文件”，请自行清理不需要的结果。
- App 内置模型约 217 MB（本项目实际固定文件之和，安装编译后大小不同）。仅在构建阶段下载，App 无需下载模型。

## GitHub Actions 安装包
运行工作流“iOS 离线视频验证版”。工作流先校验模型、执行模拟器 XCTest（包含真实单帧推理），再编译真机版本，成功后产物为 `WatermarkLab-unsigned-ipa`。

这是未签名 IPA，需要用已有的 Apple 签名方式重新签名后安装。默认 Bundle ID：`com.luolihao.watermarklab`。其他 App 的专用描述文件不能直接用于此 ID；重新签名工具需要生成匹配描述文件。此流程不创建 App Store 记录，不上传 TestFlight、不提交审核。

## TestFlight 上传
用户已创建“净帧”App Store Connect 记录，App ID 为 `6832294428`，Bundle ID 为 `com.luolihao.watermarklab`。

手动运行工作流“上传净帧到 TestFlight”，会使用已验证可用的 Xcode 27.1 环境，检查 App 记录和构建号、校验模型、执行 iOS 回归、归档签名、验证并上传。版本为 `0.1.0`，构建号采用该工作流运行序号。签名材料通过 GitHub Secrets 提供，不进入源代码；当前专用 App Store 描述文件为 `WatermarkLab-AppStore-Verified`。

此上传流程不提交 App Store 审核、不发布 App。GitHub 上传成功后 Apple 还需要处理构建；可安装状态应在 App Store Connect 的 TestFlight 页面确认。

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
