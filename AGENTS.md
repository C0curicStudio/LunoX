# LunoX 给 agent 的说明

SwiftUI 原生 iOS App（XcodeGen，工程在 `chat/project.yml`）。Linux 上没有 Xcode，**无法本地编译**，改完只能静态检查，编译由 GitHub Actions（`LunoX IPA`，macOS）完成。

## 目录
- `chat/Sources/`  主 App（Store*.swift 状态；Hub*.swift 对接云端 agent-hub；Desktop/ 云端桌面查看器；Browser/ 内置浏览器；Dev/ SSH 管理）
- `chat/Shared`、`Widget`、`KeyboardExtension`、`SafariExtension`、`ShareExtension`  各扩展
- 其余见 README.md

## 云端 agent-hub 接口（`HubClient`，Hub.swift）
管理接口 `/api/*` 在 tailnet 内无需密钥；`/v1` 对话需要 Bearer。云端桌面：
- `GET /api/hermes/desktop` 状态（running、lease）；`POST …/start`、`…/stop`
- `POST …/observe` → `{viewerId, wsPath}`，WebSocket（RFB）看画面，令牌 30 秒内有效
- `POST …/takeover {viewerId,reason}` / `…/handback {viewerId}` 接管与归还（接管时 agent 的 desk.sh 会拒绝操作）

## 改动约定
1. 小步改，先读相关文件；不要改 `chat/Native`、`Frameworks`。
2. 改完用 `git diff` 自查括号、类型、`@MainActor` 隔离；不要引入新依赖。
3. 密钥、令牌不写进代码或提交。
4. 推送前由用户确认；工作流只在 `claude/focused-thompson-xklcuw` 分支推送或手动触发时构建。
