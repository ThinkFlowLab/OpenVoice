<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/openvoice-wordmark-dark.svg">
    <img alt="OpenVoice" src="docs/assets/openvoice-wordmark.svg" width="420">
  </picture>
</p>

<p align="center"><b>开源语音输入法与语音精灵，Powered by vLLM-Omni。</b></p>

<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

OpenVoice 从语音输入法做起：在任何应用里开口说话，光标处就得到干净、带标点或已翻译的文字。在此基础上，它逐步成长为能回答问题、跟上会议、读给你听的语音精灵，而语音偏好与知识库始终留在本地。

Local First：语音偏好与知识库存在本地，不上传云端；
云端大模型按阶段可选接入，由用户自行权衡隐私与效果。

## 架构

<p align="center">
  <a href="docs/architecture-overview.zh-CN.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/architecture-overview-dark.zh-CN.svg">
      <img alt="OpenVoice 架构：端侧经流式连接到本地 Personal Host，Host 内为语音处理、上下文与记忆、Agent 编排三层；默认在本地 vLLM-Omni 推理，云端推理需逐阶段授权" src="docs/architecture-overview.zh-CN.svg" width="720">
    </picture>
  </a>
</p>

- **端侧**：macOS 首发（v0.1.0），Windows 与 HarmonyOS 在 v0.2.0 跟进，iOS 与 Android 后续支持。端侧负责采集音频、显示浮窗、把文字写入应用。
- **Personal Host**：运行在本机的 Agent 运行时。语音依次经过三层：语音处理（VAD、流式 ASR、说话人标注，v0.3.0 起加入 TTS）、上下文与记忆（个人词库、会话记忆、本地知识库）、Agent 编排（技能、任务规划、模型路由，以及执行前先确认的 MCP 工具）。
- **推理**：默认在本地用 vLLM-Omni 推理。云端模型可选，每个阶段需单独授权。
- **设备边界**：个人数据留在本机。只有选中的音频或文字、且只在你授权的阶段才会出端。

## 文档

- `docs/product-definition.zh-CN.md` — 产品定义、目标人群、整体架构与开发路标（English: `docs/product-definition.md`）
- `docs/reference.md` — 配置 / CLI / API 参考
- `docs/integrating.md` — 作为输入法或 SDK 接入 OpenVoice
- `docs/code-standards.md` — 代码规范

## 状态

空骨架。文档目录结构参考 yetone/magpie。
