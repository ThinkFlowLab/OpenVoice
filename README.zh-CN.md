# Open Voice

开源全双工原生语音小精灵。

Local First：语音偏好与知识库存在本地，不上传云端；
云端大模型按阶段可选接入，由用户自行权衡隐私与效果。

## 首期

ASR + 实时翻译。情感化 TTS 与全双工打断插话在后续阶段加入。

## 架构

本地 Personal Host 统一管理语音会话、持久任务、模型路由、
设备注册、本地模型 workers 与存储（SQLite）。
各子系统见 `docs/subsystems/`，每个子系统一篇文档。

## 文档

- `docs/reference.md` — 配置 / CLI / API 参考
- `docs/integrating.md` — 作为输入法或 SDK 接入 Open Voice
- `docs/subsystems/` — 每个子系统一篇文档
- `docs/code-standards.md` — 代码规范

## 状态

空骨架。文档目录结构参考 yetone/magpie。
