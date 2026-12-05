# 净帧：对话式 AI 视频消除（端云协同版）

采用**端云协同架构**：iOS / macOS 客户端负责自然语言对话交互、本地按需切片（剥离音轨节省流量）与无损音画拼接；FastAPI 业务后端负责 LLM 意图解析、调用云端 GPU API（Grounded-SAM 2 自动追踪 + ProPainter 时空无痕重绘）、R2 对象存储调度、点数风控账本与 Apple StoreKit 2 服务端校验。移除 217 MB 本地模型权重后，客户端体积轻量化，消除效果具备完整时空一致性。

## 核心架构
- **客户端（`ios/WatermarkLab`）**：SwiftUI + AVFoundation + StoreKit 2（支持 iOS 17+ / macOS 14+）。
  1. 导入视频后输入自然语言指令（如「把第 3 到 9 秒后面的路人去掉」），可选轻点画面辅助标记目标位置。
  2. 本地 `VideoClipService.sliceClip` 仅切出目标几秒片段并剥离音轨后直传云端，绝不上传整部大视频。
  3. 下载云端无痕片段后，本地 `VideoClipService.stitchClip` 无缝拼回原视频并完整保留原片音轨。
  4. 支持按住瞬切、卷帘分屏、2.6× 局部放大对比与一键存相册；内置“本地演示模式”可在未部署服务器时验证完整本地切片/拼接体验。
- **业务后端（`backend/`）**：Python FastAPI + SQLite 原子点数账本 + Cloudflare R2 + LLM Function Calling + fal.ai 队列调度。
  - **计费与风控**：新设备一次性体验赠送 10 点（非 Pro 试用导出带轻量角标）；基础计费 2 点/秒，1080p 1×，2K/4K 2×，超过 35fps 1.5×（默认抽帧 30fps 省算力），单次上限 15 秒；任务开始先冻结，成功结算，失败全额自动退还。
  - **IAP 商品体系**：Pro 包周（\$4.99 / 100 点）、Pro 包月（\$12.99 / 300 点）、Pro 包年（\$59.99 / 每月发 350 点）、永久加油包 100 点（\$3.99）与 500 点（\$14.99），对接 `/v1/iap/verify` 与 `/v1/webhooks/apple`。

## 本地启动后端（含零秘钥 Mock 模式）
```sh
python -m pip install -r backend/requirements.txt
cp backend/.env.example backend/.env
cd backend
uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```
默认 `MOCK_MODE=true` 且自动启用本地存储，无需配置 `FAL_KEY`、`OPENAI_API_KEY` 或 `R2_*` 即可让 iOS 端跑通完整端云链路；生产环境填入 `.env` 对应密钥即可切换真实 `Grounded-SAM 2` + `ProPainter` + Cloudflare R2。

## 本机可运行验证
```sh
python -m pip install -r requirements-release.txt -r backend/requirements.txt
python -m unittest discover -s tests -v
python -m unittest discover -s backend/tests -v
python scripts/check_swift_syntax.py
```

## iOS 编译与本机直传 TestFlight（面向 iPhone 真机）
- **GitHub 只负责编译、测试与签名**：工作流 `.github/workflows/ios-testflight.yml` 执行回归测试与签名导出 `WatermarkLab-signed-<run_number>`，**不连接 App Store Connect**。
- **本机直传 iOS TestFlight**：
```sh
python scripts/upload_ios_testflight.py --ipa path/to/WatermarkLab.ipa --key-id <ASC_KEY_ID> --issuer-id <ASC_ISSUER_ID> --key-path path/to/AuthKey.p8
```

## macOS 测试与 GitHub TestFlight 上传
- 独立工作流 `.github/workflows/macos-testflight.yml` 在云端执行 `WatermarkLabMacTests`（`upload_to_testflight=false`）或签名导出 `.pkg` 并直传 `platform=MAC_OS`（`upload_to_testflight=true`）。
