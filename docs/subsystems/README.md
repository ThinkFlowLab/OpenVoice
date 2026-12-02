# Subsystems

One doc per subsystem. Map of the Personal Host architecture:

- `voice-sessions.md` — 语音会话：采集 / 打断 / 返回结果
- `durable-jobs.md` — 持久任务：排队 / 恢复 / 取消
- `provider-router.md` — 模型路由：按语言 / 能力 / 隐私策略选模型
- `device-registry.md` — 设备注册：配对 / 授权 / 吊销
- `model-workers.md` — 本地模型 workers：识别 / 文本模型 / 合成
- `storage.md` — Host 侧存储：SQLite 记忆 / 任务状态 / 音频文件
- `cloud-provider.md` — 可选云端：按阶段 opt-in，只传所选内容
- `paired-executor.md` — 配对执行器：在目标设备上执行限定范围的操作
- `asr-pipeline.md` — 首期：ASR 链路
- `translation.md` — 首期：实时翻译
- `tts-director.md` — 后期：情感化 TTS（LLM 导演 + Reward 闭环）
- `full-duplex.md` — 后期：全双工打断插话
