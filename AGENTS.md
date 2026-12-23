# Nomi — Agent Guidelines (`AGENTS.md`)

本文件用于规范 AI 编程助手在 `nomi` Monorepo 中的需求澄清、分支管理、版本号管理、测试、部署与提交行为。Avoid unnecessary secondary labels and descriptions. Let the layout do the explaining.

**UI-规定：布局表达关系，文案只留必要信息。** 所有新增或修改界面必须执行，设计时确定、交付前复核。优先通过分组、位置、对齐和视觉层级表达内容关系与操作顺序；布局、标题或控件已清楚表达的信息，不再添加重复的次级标签、副标题或说明。UI 只保留帮助用户理解、判断或完成操作的必要文案，删除重复说明、装饰性文字和无实际帮助的提示。不为填满留白而添加文字，也不以说明文字弥补含混的布局。精简不得损失必要的字段标签、业务口径、数量与单位、操作条件、状态与错误反馈、不可逆后果提示及无障碍名称。仅清理本次改动涉及的界面，不据此扩大为全站整改。

## 需求澄清规范（重要）

- **遇不明确需求必须先问清楚**：当用户的需求存在歧义、边界不清、交互/技术方案有多种合理选择，或任何尚未完全理解的细节时，**必须使用** `AskUserQuestion`**（**`ask_question`**）工具向用户提问以澄清需求**。
- **持续追问直到完全清晰**：不要猜测或擅自做主，可以连续追问直到对目标、范围、验收标准与约束完全清楚后再动手实现。

## 仓库结构

- `VERSION` — Monorepo 统一版本号单一真相源（记录基础版本 `base` 以及 `server` / `ios` / `macos` 三端各自版本号）。
- `scripts/version.py` — 跨后端与 Apple 端同步及校验版本号的工具脚本。
- `server/` — Python 3.12 + FastAPI 自部署 24h Agent 后端（`uv` 管理本地开发环境，Docker 容器部署）。
- `apple/NomiCore/` — iOS 17+ / macOS 14+ 共享 Swift Package（Swift 6 严格并发模式，含数据模型、SSE 客户端、EventKit 与状态管理）。
- `apple/NomiApp/` — Multiplatform SwiftUI 应用工程（`Nomi.xcodeproj`）。
- `docker-compose.yml` — 单容器部署配置（通过 `NOMI_PORT` 指定宿主机映射端口）。

## 分支与发版流程（重要）

- **版本开发分支命名**：统一采用 `release/vx.y.z`（例如 `release/v0.3.1`、`release/v0.4.0`），由用户评估下阶段需求后从 `main` 拉取。
- **禁止私自提升主/次/修订版本号**：日常修复 bug 或新增小功能时，**不要**主动升级 `MAJOR.MINOR.PATCH`（如 `0.3.1` -> `0.3.2` 或 `0.4.0`），只按改动端递增 4 位开发后缀（`0.3.1.0001` -> `0.3.1.0002`）。
- **正式发版与合并时机**：
  - 仅当用户**明确指令「发布 x.y.z 版本」**（如「发布 0.3.1 版本」）时：
    1. 执行 `python3 scripts/version.py release` 将 `server` / `ios` / `macos` 三端版本号统一收敛为正式版本 `x.y.z`（去掉 4 位开发后缀），并执行 `python3 scripts/version.py check` 确认一致。
    2. 如后端有变更或版本号变化，同步部署远端服务器并验证 `/api/health` 返回 `x.y.z`。
    3. 将当前 `release/vx.y.z` 分支合并到 `main` 并推送。
  - 发版完成后，由用户评估后续需求定位（如 `0.3.2` 还是 `0.4.0`）再拉取新的 `release/vx.y.z` 分支。

## 版本号管理规范（重要）

- **三端独立 4 段开发版本号**：
  - 基础版本采用语义化版本（SemVer）`MAJOR.MINOR.PATCH`（如 `0.3.1`）。
  - 在 `release/vx.y.z` 分支开发期间，每次修复 bug、新增功能或重新编译/部署时，**按实际改动的端独立递增 4 位开发构建号**：
    - 仅改动 `server/`：仅递增 `server`（如 `0.3.1` -> `0.3.1.0001` -> `0.3.1.0002`），不动 `ios` 和 `macos`。
    - 仅改动 macOS 专属代码：仅递增 `macos`，不动 `server` 和 `ios`。
    - 仅改动 iOS 专属代码：仅递增 `ios`，不动 `server` 和 `macos`。
    - 改动 `apple/NomiCore/` 或双端共享 SwiftUI 视图：同时递增 `ios` 和 `macos`（`--target apple`）。
- **各端同步与展示映射**（禁止手动分散修改，必须通过 `scripts/version.py` 统一写入）：
  - `VERSION`（根目录单一真相源：`base`、`server`、`ios`、`macos`）
  - `server/app/version.py`（`__version__`，写入完整服务端版本如 `0.3.1.0001`，供 `FastAPI` 与 `/api/health` 返回展示）
  - `server/pyproject.toml`（`version`，自动映射为 PEP 440 兼容格式，如 `0.3.1.1`，发版时为 `0.3.1`）
  - `apple/NomiCore/Sources/NomiCore/Services/GeneratedAppVersion.swift`（三端展示常量，iOS 与 macOS App 内各自展示对应端的 4 段开发版本号，如 `v0.3.1.0001`）
  - `apple/NomiApp/Nomi.xcodeproj/project.pbxproj`（`MARKETING_VERSION` 保持 3 段 `base` 如 `0.3.1` 以兼容 Xcode / App Store，`CURRENT_PROJECT_VERSION` 随 Apple 端构建单调递增）
- **常用命令**：
  ```bash
  # 查看当前三端版本号与构建号
  python3 scripts/version.py show

  # 校验所有目标文件是否与 VERSION 一致
  python3 scripts/version.py check

  # 按改动端递增 4 位开发后缀（日常开发/修 Bug/小功能使用）
  python3 scripts/version.py bump dev --target server   # 仅改服务端
  python3 scripts/version.py bump dev --target macos    # 仅改 macOS
  python3 scripts/version.py bump dev --target ios      # 仅改 iOS
  python3 scripts/version.py bump dev --target apple    # 改了 iOS + macOS 共享代码
  python3 scripts/version.py bump dev --target all      # 三端均有改动

  # 用户明确指令「发布 x.y.z 版本」时，去掉 4 位后缀正式发版
  python3 scripts/version.py release

  # 开启新版本分支（如 release/v0.3.1）时设定新基础版本
  python3 scripts/version.py set 0.3.1
  ```

## 服务端部署规则（重要）

> **每次修改** `server/` **目录下的任何代码、依赖或** `docker-compose.yml` **后，必须同步部署到远端服务器** `ubuntu@49.235.23.27` **并验证健康检查通过。**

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
- **注意**：远端服务器环境变量（含 `NOMI_ACCESS_TOKEN`）保存在 `ubuntu@49.235.23.27:~/nomi/.env`，同步时**切勿覆盖或删除远端** `.env`，也**切勿将任何真实 Token 或 API Key 提交到 Git 仓库**。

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
- 集成中心（`apple/NomiApp/Sources/Views/IntegrationsHubView.swift`）连接器规范：
  - 连接器在列表中的**副标题必须使用固定简洁的能力描述文案，连接前后不得变化**（已连接状态仅通过右侧对勾/加号按钮及详情页状态区体现）。
  - 连接器详情页统一采用 `.integrationDetailHeader(title:)` 自定义返回栏、居中 Hero 卡片与「为你推荐」卡片结构；底部操作按钮放在 `.safeAreaInset(edge: .bottom)`，避免在半屏弹窗中被底部安全区裁切。
  - 凡具备官方 App 图标的连接器，统一使用官方高清 Logo（通过 `Assets.xcassets` + `officialLogoBadge` 渲染），避免使用通用 SF Symbol 或手绘近似图形替代。
