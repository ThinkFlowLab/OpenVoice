# 子系统

[English](README.md) · **简体中文**

每个子系统一篇文档，按[架构总览](../architecture-overview.zh-CN.svg)的分层归类。“版本”是该子系统首次交付的版本。

## 端侧

| 文档 | 内容 | 版本 |
| --- | --- | --- |
| [Voice Sessions](voice-sessions.zh-CN.md) | 采集、打断、返回结果 | v0.1 |
| [Paired Executor](paired-executor.zh-CN.md) | 在配对设备上执行限定操作 | v1.0 |

## Personal Host · 语音处理

| 文档 | 内容 | 版本 |
| --- | --- | --- |
| [ASR Pipeline](asr-pipeline.zh-CN.md) | 识别、整理、上屏 | v0.1 |
| [Speaker Labels](speaker-labels.zh-CN.md) | 说话人区分与声纹注册 | v0.2 |
| [TTS Director](tts-director.zh-CN.md) | LLM 导演的情感化 TTS | v0.3 |
| [Full-Duplex](full-duplex.zh-CN.md) | 打断、回退、续播 | v1.0 |

## Personal Host · 上下文与记忆

| 文档 | 内容 | 版本 |
| --- | --- | --- |
| [Knowledge Base](knowledge-base.zh-CN.md) | 个人词库、本地索引与检索 | v0.1 |
| [Storage](storage.zh-CN.md) | SQLite 记忆、任务状态、音频文件 | v0.1 |

## Personal Host · Agent 编排

| 文档 | 内容 | 版本 |
| --- | --- | --- |
| [Translation](translation.zh-CN.md) | 实时翻译 | v0.1 |
| [MCP Tools](mcp-tools.zh-CN.md) | 执行前先确认的 MCP 工具 | v0.1 |
| [Durable Jobs](durable-jobs.zh-CN.md) | 排队、恢复、取消 | v0.1 |
| [Provider Router](provider-router.zh-CN.md) | 本地或云端，逐阶段授权 | v0.1 |
| [Device Registry](device-registry.zh-CN.md) | 配对、授权、吊销 | v1.0 |

## 推理

| 文档 | 内容 | 版本 |
| --- | --- | --- |
| [Model Workers](model-workers.zh-CN.md) | ASR、LLM、TTS 与视觉模型 worker | v0.1 |
| [Cloud Provider](cloud-provider.zh-CN.md) | 可选云端，只传所选内容 | v0.1 |

跨设备接力的整体设计见 [cross-device-handoff](../cross-device-handoff.zh-CN.md)（v1.0）。
