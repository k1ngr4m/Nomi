# Nomi — Agent Guidelines (`AGENTS.md`)

本文件用于规范 AI 编程助手在 `nomi` Monorepo 中的开发、测试、部署与提交行为。

## 仓库结构
- `VERSION` — Monorepo 统一版本号单一真相源（SemVer `MAJOR.MINOR.PATCH`）。
- `scripts/version.py` — 跨后端与 Apple 端同步及校验版本号的工具脚本。
- `server/` — Python 3.12 + FastAPI 自部署 24h Agent 后端（`uv` 管理本地开发环境，Docker 容器部署）。
- `apple/NomiCore/` — iOS 17+ / macOS 14+ 共享 Swift Package（Swift 6 严格并发模式，含数据模型、SSE 客户端、EventKit 与状态管理）。
- `apple/NomiApp/` — Multiplatform SwiftUI 应用工程（`Nomi.xcodeproj`）。
- `docker-compose.yml` — 单容器部署配置（通过 `NOMI_PORT` 指定宿主机映射端口）。

## 版本号管理规范（重要）
- **版本格式**：采用语义化版本（SemVer）`MAJOR.MINOR.PATCH`（如 `0.2.0`），Apple 端构建号（`CURRENT_PROJECT_VERSION`）使用单调递增正整数（如 `2`）。
  - `MAJOR`：不兼容的架构/协议/数据结构变更，或里程碑大版本发布。
  - `MINOR`：向后兼容的新功能或重要模块上线（如新集成、新核心页面）。
  - `PATCH`：向后兼容的缺陷修复、体验优化与小幅调整。
- **单一真相源与同步目标**：根目录 `VERSION` 为唯一版本号来源，禁止手动分散修改各处版本号，必须通过 `scripts/version.py` 统一同步以下位置：
  - `VERSION`（根目录）
  - `server/pyproject.toml`（`version`）
  - `server/app/version.py`（`__version__`，供 `FastAPI(version=...)` 与 `/api/health` 统一读取）
  - `apple/NomiApp/Nomi.xcodeproj/project.pbxproj`（`MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`）
- **常用命令**：
  ```bash
  # 查看当前各端版本号
  python3 scripts/version.py show

  # 校验所有目标版本号是否与 VERSION 一致
  python3 scripts/version.py check

  # 递增版本号（自动将 Xcode 构建号 +1）
  python3 scripts/version.py bump patch   # 0.2.0 -> 0.2.1
  python3 scripts/version.py bump minor   # 0.2.0 -> 0.3.0
  python3 scripts/version.py bump major   # 0.2.0 -> 1.0.0

  # 指定明确版本号（可选指定 --build）
  python3 scripts/version.py set 0.3.0 --build 5
  ```
- **发版与变更时机**：
  - 每次对外发版、合并重要功能（`feat:`）或正式部署里程碑变更时，使用 `python3 scripts/version.py bump <part>` 同步提升版本号，并执行 `python3 scripts/version.py check` 确认一致。
  - 若本次变更涉及 `server/app/version.py` 或 `server/pyproject.toml`，按下方「服务端部署规则」同步部署远端服务并验证 `/api/health` 返回的新版本号。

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
