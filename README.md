# Nomi

> 懂你所想，为你先行 — 面向个人自部署的 Apple 全生态（iOS + macOS）主动式个人 AI 助理。

## 核心特性（Phase 1）
- **持续长对话流**：单一永不中断的时间轴对话流，按自然日分组，支持 SSE 流式回复与结构化日程操作卡。
- **三层个人记忆引擎**：后台自动从对话中抽取偏好、事实、人物关系与项目进展，结合 SQLite FTS5 + 向量相似度混合检索，支持随时查看、编辑与删除。
- **主动晨间简报**：后端 APScheduler 定时结合当日日程、待办与长期记忆生成结构化晨间简报，支持可选 Bark / ntfy Webhook 推送。
- **多模型可配置**：兼容 OpenAI / DeepSeek / Claude / Gemini 及任意 OpenAI-Compatible 接口，支持在 App 内动态配置。
- **Apple 原生深度集成**：iOS + macOS 共享 SwiftUI 温暖极简纸感界面，支持 EventKit 日历与提醒事项双向同步及本地定时提醒。

## 快速启动（后端）

### 方式一：本地开发（`uv`）
```bash
cd server
cp ../.env.example .env
uv sync
uv run uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

### 方式二：Docker Compose 单容器部署
```bash
cp .env.example .env
docker compose up -d --build
```

## 快速启动（iOS / macOS 客户端）
1. 打开 `apple/NomiApp/Nomi.xcodeproj`
2. 选择 `macOS` 或任意 `iOS Simulator` 运行
3. 在右上角/底部设置中填写后端地址（如 `http://127.0.0.1:8000`）、Access Token（默认 `nomi-dev-token`）及你的大模型 API Key。
