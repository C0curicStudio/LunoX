# LunoX

一个 App 里装下：**AI 对话 + 内置浏览器（agent 实时操控网页）+ 本地模型 + 手机里的 Linux 沙盒**。SwiftUI 原生，黑白简约，iOS 26 液态玻璃（iOS 17+ 自动降级），只有简体中文。

## 功能
- **对话**：OpenAI 兼容 / Claude / Gemini 原生接口；流式、Markdown、思考过程、多版本、翻译、图片/文件附件、联网搜索、语音输入与朗读、图片生成；助手（提示词+参数）、记忆、技能、世界书、指令注入、正则替换、WebDAV/S3 备份。
- **本地模型**：llama.cpp（Metal），Hugging Face 搜索下载、导入 GGUF、每个模型单独参数/模板、跑分、OpenAI 兼容本地接口。
- **工具调用与 MCP**：时间、搜索、抓网页、手机能力（日历、提醒事项、定位、天气、通知、剪贴板、设备信息、OCR、健康、蓝牙、NFC、HomeKit）、定时任务、MCP（HTTP）。
- **内置浏览器**：直连网站，Safari 同款内核；标签页、无痕、书签、历史、下载、查找、阅读模式。AI 面板里 agent 可读取、点击、输入、滚动页面，页面上有操作光标和高亮。
- **实时语音通话**：边听边说，可打断；支持共享屏幕（ReplayKit）和画中画小窗。
- **Linux 沙盒（可选安装）**：iSH + Alpine，设置里选择安装后，模型可用 `run_shell` 执行命令。
- **Agent 中枢**（＋ 面板 / 侧栏进入）：遥控 agent-hub 上常驻的 Claude Code 与 Hermes，全程走后端 API，不用终端。状态页、订阅 / 备用 API / Hermes 一键切换（切换前检查 PROGRESS.md）、备用 API 管理（key 只存服务器、界面显示掩码、自动重建网关）、项目与会话（启动 / 续传 / 停止 / force）、进度、MCP、插件、Skill、记忆（agentmemory）、提示词缓存与会话保留设置、原始响应调试页；**手机浏览器桥**让服务器上的 agent 通过 WebSocket 操作内置浏览器，提交 / 购买 / 删除类点击先弹窗确认，密码验证码只能本人输入，带域名白名单、一键断开和审计日志。后端地址默认 `https://agent-hub.tail90768c.ts.net/`（需 Tailscale），访问令牌存钥匙串。
- **扩展**：AI 键盘、Safari 网页助手扩展（实时操控网页）、分享扩展、桌面小组件、控制中心按钮（iOS 18）、快捷指令。

## 构建
GitHub Actions（`LunoX IPA`）在 macOS 上构建，产出**一个未签名的 `LunoX.ipa`**（Actions → 运行记录 → Artifacts → `LunoX-ipa`）。用 AltStore / Sideloadly / 自己的证书签名安装。

工程由 XcodeGen 生成（`chat/project.yml`），本地构建需要先准备 `chat/Native/`（iSH 库与 rootfs，见工作流）和 `chat/Frameworks/llama.xcframework`。

## 授权
沙盒部分来自 [OpenMinis](https://github.com/OpenMinis/OpenMinis)（GPL-3.0），因此整个 App 按 GPL-3.0 分发，见 `chat/LICENSE-SANDBOX.md`。图标与思考动效来自 Max-agent。
