# Nomi iCost 只读同步器（macOS）

以**严格只读**模式读取 macOS 本地 iCost 的 `default.realm` 数据库，将全量账单与统计元数据同步至你的 Nomi 服务端，并支持：
- **手动命令随时同步**：`npm run sync`
- **后台 LaunchAgent 自动同步**：开机自启 + 定时检测变更
- **对话按需实时触发**：当你在 iPhone 或 Mac 上与 Nomi 聊到账单/花销时，若本机 Mac 在线，Nomi 服务端会自动唤醒同步器检查 `default.realm` 是否有更新并拉取最新数据；若 Mac 离线，自动降级使用云端缓存快照。

## 快速开始

1. 在 Nomi App（iOS 或 macOS）中打开「应用与集成中心 → iCost 记账」，复制你的同步配置命令（包含服务器地址与个人同步 Token）。
2. 在本目录执行一键安装并启动后台服务：

```bash
cd tools/icost-sync
./install-launchagent.sh <NOMI_SERVER_URL> <NOMI_SYNC_TOKEN>
```

### 手动命令

```bash
# 仅本地只读校验（不上传）
npm run check

# 手动立即同步一次（已配置 ~/.config/nomi/icost-sync.json 后可直接运行）
npm run sync

# 前台常驻运行（带按需唤醒）
npm run watch

# 卸载后台服务
./uninstall-launchagent.sh
```
