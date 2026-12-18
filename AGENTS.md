# Nomi — Agent Guidelines (`AGENTS.md`)

本文件用于规范 AI 编程助手在 `nomi` Monorepo 中的开发、测试、部署与提交行为。

## 仓库结构
- `server/` — Python 3.12 + FastAPI 自部署 24h Agent 后端（`uv` 管理本地开发环境，Docker 容器部署）。
- `apple/NomiCore/` — iOS 17+ / macOS 14+ 共享 Swift Package（Swift 6 严格并发模式，含数据模型、SSE 客户端、EventKit 与状态管理）。
- `apple/NomiApp/` — Multiplatform SwiftUI 应用工程（`Nomi.xcodeproj`）。
- `docker-compose.yml` — 单容器部署配置（通过 `NOMI_PORT` 指定宿主机映射端口）。

## 服务端部署规则（重要）
> **每次修改 `server/` 目录下的任何代码、依赖或 `docker-compose.yml` 后，必须同步部署到远端服务器 `ubuntu@49.235.23.27` 并验证健康检查通过。**

- **远端主机**：`ubuntu@49.235.23.27`
- **远端部署目录**：`~/nomi`
- **服务端口**：`28471`（容器内 `8000`）
- **标准同步与部署命令**：
  ```bash
  rsync -az \
    --exclude '.venv' \
    --exclude '__pycache__' \
    --exclude '.pytest_cache' \
    --exclude 'data' \
    --exclude '*.db*' \
    server/ ubuntu@49.235.23.27:~/nomi/server/

  # 如修改了 docker-compose.yml，一并同步：
  rsync -az docker-compose.yml ubuntu@49.235.23.27:~/nomi/docker-compose.yml

  ssh ubuntu@49.235.23.27 'cd ~/nomi && sudo docker compose up -d --build && sleep 2 && curl -fsS http://127.0.0.1:28471/api/health'
  ```
- **注意**：远端服务器环境变量（含 `NOMI_ACCESS_TOKEN`）保存在 `ubuntu@49.235.23.27:~/nomi/.env`，同步时**切勿覆盖或删除远端 `.env`**，也**切勿将任何真实 Token 或 API Key 提交到 Git 仓库**。

## 本地验证命令
- **后端测试**：
  ```bash
  cd server && uv run pytest -v
  ```
- **Swift 核心库测试**：
  ```bash
  cd apple/NomiCore && swift test
  ```
- **iOS Simulator & macOS 双端编译验证**：
  ```bash
  cd apple/NomiApp
  xcodebuild -project Nomi.xcodeproj -scheme Nomi -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
  xcodebuild -project Nomi.xcodeproj -scheme Nomi -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
  ```

## 开发约束
- `apple/NomiApp/Nomi.xcodeproj/project.pbxproj` 中的 macOS 沙盒 entitlements 必须限定为 `[sdk=macosx*]`，`CODE_SIGN_IDENTITY` 保持 `"Apple Development"`，避免破坏 iOS 真机签名。
- `apple/NomiApp/Info.plist` 中保持仅使用 `NSAllowsArbitraryLoads = true`（不要同时添加 `NSAllowsLocalNetworking = true`，否则 iOS 会忽略 `NSAllowsArbitraryLoads` 并拦截公网自部署 HTTP 请求）。
- 后端 `server/Dockerfile` 保持直接基于 `python:3.12-slim` + 清华源 `pip` 安装，不依赖 `ghcr.io` 镜像源以确保国内服务器稳定快速构建。
