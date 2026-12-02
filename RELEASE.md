## LunoX 1.0.0

AI 对话 + 内置浏览器（agent 实时操控网页）+ 本地模型 + 手机里的 Linux 沙盒，一个 App。

**下载 `LunoX.ipa`**（未签名，用 AltStore / Sideloadly / 自己的证书签名安装）。

### 主要功能
- 对话：OpenAI 兼容 / Claude / Gemini；ChatGPT、Grok、Kimi 账号登录；思考过程、多版本、翻译、图片与文件附件、联网搜索、语音输入与朗读、图片生成、助手、记忆、技能、世界书、WebDAV/S3 备份
- 本地模型：llama.cpp（Metal），Hugging Face 下载 / 导入 GGUF，每个模型单独参数，OpenAI 兼容本地接口
- 内置浏览器：直连网站，AI 面板里 agent 可读取、点击、输入、滚动页面
- 实时语音通话，支持共享屏幕和画中画小窗
- 设置里可选安装的 Linux 沙盒（模型可用 `run_shell`）
- AI 键盘、Safari 网页助手扩展（与 App 绑定，无需单独设置）、分享扩展、桌面小组件、控制中心按钮

### 注意
- 未在真机上完整测试；键盘、屏幕共享、控制中心依赖 App Group，侧载工具若去掉该权限，这几项会不可用
- 账号登录属于非官方客户端用法，可能不符合服务条款，风险自担
- 沙盒部分来自 OpenMinis（GPL-3.0），整个 App 按 GPL-3.0 分发
