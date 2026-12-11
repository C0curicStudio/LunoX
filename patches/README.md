# agent-hub-desktop 补丁（给打包的 agent）

本分支基于 main（fd74d9f）。改动以 `git format-patch` 补丁形式放在 patches/ 里，因为原机器没有 GitHub 推送凭据：
- `patches/agent-hub-desktop.patch`：前 4 个提交
- `patches/0005-landscape-rail.patch`：第 5 个提交（在前 4 个之后应用）
- `patches/0006-claude-session-sync.patch`：第 6 个提交（在 0005 之后应用）

## 应用并打包

```bash
git fetch origin agent-hub-desktop && git checkout agent-hub-desktop
git am patches/agent-hub-desktop.patch patches/0005-landscape-rail.patch patches/0006-claude-session-sync.patch   # 失败可试 git am -3 或 git apply --reject
git rm -r patches && git commit -m "移除已应用的补丁"
git push origin agent-hub-desktop
```

然后在 Actions 里手动运行 `LunoX IPA`（workflow_dispatch，选 agent-hub-desktop 分支），产物就是 IPA。

## 包含的改动
1. 云端桌面走 agent-hub 接口自动连接，支持接管/归还；新增 AGENTS.md
2. cc_poll 长轮询（服务器端等新输出，延迟更低）
3. 云桌面：横屏、捏合放大、防误触、离开不断线自动重连
4. 云端同步：一次 PUT /api/sync 同步 API 和连接器（增删改）；局域网直连 agent-hub（不经 Tailscale）
5. 云桌面横屏：所有按钮移到右侧竖栏，不再遮挡桌面顶部；按钮适当放大（44pt）
6. Claude 会话同步：设置 → 开发服务器 → Claude Code 会话，点开即在 App 内显示历史并接着聊（含 Claude App 远程控制的会话）；--resume 自动进入会话原目录

这些 Swift 改动没有在 Xcode 里编译过，编译报错请按报错修正。
