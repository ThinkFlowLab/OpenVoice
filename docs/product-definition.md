# OpenVoice Product Definition & Architecture

**English** · [简体中文](product-definition.zh-CN.md)

| Item | Description |
| --- | --- |
| Product | OpenVoice |
| Positioning | Agent-native voice personal agent: an open-source, local-first, full-duplex “voice sprite” |
| Foundation | **Powered by vLLM-Omni** |
| Phase 1 scope (M1) | Desktop dictation + real-time translation (multilingual; Chinese → English is the primary evaluated direction) |

---

## 1. Product Definition

### 1.1 Positioning

OpenVoice aims to be an agent-native voice personal agent: open-source, local-first and full-duplex. The first release (M1, i.e. Phase 1) focuses on desktop dictation and real-time translation, with Chinese → English as the primary direction. Users hold a hotkey, speak, review the text in an overlay, and insert the original or translation into a supported app.

Later releases will add meeting minutes, long-form reading and full-duplex interaction. In full duplex, the assistant keeps listening during playback so users can rewind, ask a question and resume where they left off.

### 1.2 Vision

> A voice sprite that lives on your device: it knows your accent and your terminology, remembers your knowledge, and lets you decide whether a cloud service may receive your audio. Speak and it writes; ask and it answers; interrupt and it stops.

### 1.3 Capability Map

| Capability | User value | Main models | Phase |
| --- | --- | --- | --- |
| Voice input | Dictate into supported text fields instead of typing | ASR (+ optional LLM clean-up) | **M1** |
| Real-time translation | Speak Chinese, get English ready to send | ASR + LLM | **M1** |
| Meeting summaries | Live transcription with topics, decisions and action items | ASR + LLM (optional indexing after save) | M2 |
| Expressive reading & scheduled briefings | News, papers, email and books read in a fitting tone | LLM + TTS | M3 |
| Full-duplex barge-in | Say “stop”, “go back” or “what does that mean?” mid-playback | VAD/AEC + ASR + LLM + TTS | M4 |
| Cross-device handoff | Continue long content seamlessly from desktop to phone | — (protocol & clients) | M4 |

### 1.4 Product Principles

1. **Local first**: everything runs on the device by default. Personal lexicon, voice profile and knowledge base never leave it.
2. **Cloud is optional, the user decides**: when local models hit their limits, users can authorize cloud models one stage at a time, and the UI always shows where processing happens.
3. **Swappable models**: ASR, LLM, TTS and other models plug in through one interface — open-source models, cloud APIs and closed-source models alike.
4. **Stop first, understand later**: on barge-in the assistant goes silent immediately, without waiting for any model to understand what was said.
5. **Verifiable results**: translations sit next to the source, meeting items link back to the original speech, and nothing is inserted or saved until the user confirms.

### 1.5 What Sets OpenVoice Apart

| Dimension | Typical cloud voice input / assistants | OpenVoice |
| --- | --- | --- |
| Where data goes | Audio uploaded to the cloud by default | Stays on device; cloud use needs per-stage consent |
| Personalization | Generic, account-level models | Local lexicon, accent profile and knowledge base that grow over time |
| Interaction | Turn-based; playback can't be interrupted | Planned for M4: listens while speaking; interrupt, rewind, ask |
| Openness | Closed source, fixed models | Open source; models and deployment freely combined |
| Offline | Stops working without a network | Dictation and translation work offline once models are downloaded |

---

## 2. Target Users

| Group | Typical scenarios | Core pain point | What “good” looks like | First covered |
| --- | --- | --- | --- | --- |
| **PC users who'd rather not type** | Dictating chats, email, notes and documents | Typing is slow; privacy concerns with cloud input methods | Accurate recognition and names, text lands at the cursor, easy to fix | M1 |
| **Cross-language professionals** | Multinational teams; sending English messages in cross-border meetings | Hard to turn speech into polished written English quickly | Numbers, dates, negations and names are right and can be checked against the source | M1 |
| **Meeting note-takers** | Recording and organizing internal and cross-border meetings | Can't keep up while listening; write-ups take too long | Keeps pace, every item traces back to what was said, no invented owners | M2 |
| **Long-form listeners** | News, papers and books while commuting or doing chores | Little reading time; robotic narration that can't be interrupted | Natural tone, interruptible, replayable, progress never lost | M3–M4 |

**Primary Phase 1 users**: the first two groups — knowledge workers who write a lot every day and often need Chinese-to-English translation.

---

## 3. Standard Usage Scenarios

### Scenario A · Dictate into a supported app (M1)

1. Put the cursor in an agent chat box, email or document, **hold the hotkey** and speak;
2. An overlay shows the live draft; **release the hotkey** and it is segmented and punctuated automatically;
3. Fix any errors in the overlay, then **confirm to insert it once** at the cursor; press Esc to discard.

> Design note: the draft only updates inside the overlay, so the target app never receives duplicate text. If focus changes while recording, the result stays in the overlay with a copy button and is never typed into another window.

### Scenario B · Speak Chinese, send written English in a meeting (M1)

1. Choose “Chinese → English” and say: “交付改到周五，预算仍然是十五万”;
2. The overlay shows the source on top and the translation below: *“Delivery is moved to Friday; the budget remains 150,000.”*;
3. The user corrects “十五万” (150,000) to “五十万” (500,000) in the source, and the translation is regenerated from the new version;
4. After checking, the user confirms and the English is inserted into the meeting chat. If translation fails, the source can still be copied.

### Scenario C · Turn a discussion into minutes (M2)

1. With participants' consent, the host starts meeting mode and picks the audio source and languages;
2. The system transcribes continuously with bilingual captions, and the topic list updates as the discussion moves on;
3. When the meeting ends it outputs **topics / decisions / action items / owners / due dates**, each linked to the original speech;
4. Example rules: “Let's revisit the budget on Friday” is recorded as an open item; only explicit agreement counts as a decision; owners are left blank unless clearly named;
5. After review, the minutes are saved to the local knowledge base.

### Scenario D · Scheduled briefings you can interrupt (M3–M4)

1. Schedule an 8:00 briefing from authorized news feeds, paper subscriptions or email digests;
2. The assistant adjusts pace, pauses and tone for headlines, body text and quotes;
3. Say “**go back**” and it stops immediately and rereads the previous paragraph from the start;
4. Ask “**what does that acronym mean?**” and it pauses, answers, then resumes from where it stopped.

### Scenario E · Hand off from desktop to phone (M4)

1. Before heading out, click “**Continue on phone**”;
2. The desktop sends the content ID, version and paragraph position to a paired phone on the same LAN;
3. Once the phone is ready it takes over playback and the desktop stops; if the connection fails, the desktop keeps playing so listening is never interrupted.

---

## 4. Architecture

### 4.1 Layers and Ownership

![OpenVoice architecture: endpoints stream to an on-device Personal Host with voice processing, context and memory, and agent orchestration layers; inference runs locally on vLLM-Omni by default, and cloud inference needs per-stage consent](architecture-overview.svg)

| Layer | Responsibilities and state |
| --- | --- |
| Endpoints | macOS first (v0.1), Windows and HarmonyOS (v0.2), iOS and Android later. Own microphone access, hotkeys, the overlay, app insertion and screen context. The audio front-end runs here; from v1.0 it uses actual playback audio as the echo reference and pauses local playback on speech detection. |
| Personal Host · voice processing | VAD and segmentation, streaming ASR, opt-in speaker labels and voiceprints, and speech output with TTS from v0.3. |
| Personal Host · context & memory | Personal lexicon, session memory, the local knowledge base, and cross-device context for handoff (v1.0). Approved minutes are saved here. |
| Personal Host · agent orchestration | Clean-up, translation and summary skills; app-aware rules; MCP tools that ask before acting; task planning and durable jobs that recover after restart. The model router checks task data, stage consent and provider before assembling a request. The device registry checks pairing, permissions and revocation before handoff. Keys live in the OS credential store. |
| Inference | Local by default: model workers serve ASR and LLM, with TTS, embeddings and vision models in later releases. vLLM-Omni is the default runtime, and any OpenAI-compatible local server can be plugged in. Device compatibility, streaming support and resource use need validation for each candidate. Cloud model APIs are optional and authorized per stage. |

See the [subsystem map](subsystems/README.md) for ownership.

### 4.2 Model Roles: Hear → Understand → See → Think → Speak → Remember

| Model | Role | Input → output | What it does in the product | Local candidates | Local execution location | Key metrics |
| --- | --- | --- | --- | --- | --- | --- |
| **Audio front-end** (AEC / denoise / VAD) | Hear | Raw audio → clean audio + speech-onset events | Removes the assistant's own playback echo and detects when the user starts talking; **the trigger for full duplex** | WebRTC AEC3, Silero VAD, FSMN-VAD | Client | Barge-in detection rate, echo false triggers, detection latency |
| **ASR** speech recognition | Understand | Audio stream → draft / final text | All of dictation; sets input quality for translation, meetings and Q&A | SenseVoice, streaming Paraformer, Whisper turbo | Local inference service | Character error rate, first-token latency, name recall |
| **VLM** vision-language model (v0.4) | See | Screen, image or video + text → text | Understands what is on screen for multimodal requests and smart completion | Qwen-VL family, small quantized | Local inference service | Grounding accuracy, latency |
| **LLM** large language model | Think | Text + context → text | Translation, spoken-to-written, correction, meeting summaries, Q&A, briefing scripts | Qwen family 4B–8B quantized; cloud LLMs optional | Local inference service | Usable-translation rate, factual consistency, first-token latency |
| **TTS** speech synthesis | Speak | Text + tone → audio stream | Expressive reading and spoken answers, with a personal voice | CosyVoice, Kokoro, etc. | Local inference service | Naturalness, misreading rate, first-packet latency |
| **Embedding** | Remember | Text → vector | Indexes and retrieves the local knowledge base to give the LLM personal context | bge-m3, etc. | Local inference service | Retrieval recall |

> Candidates are evaluated in their delivery phase, starting with ASR and translation; models already supported by vLLM-Omni come first. Before locking in, check each model's license allows open-source distribution and commercial use.

**How personalization reaches the models**: the personal lexicon serves as both ASR hotwords and the LLM glossary; the voice profile drives ASR accent adaptation and the TTS voice; the knowledge base is retrieved through Embedding and passed to the LLM as context. All three stay on the device, and tasks that touch private knowledge are forced onto local inference.

### 4.3 Speech and Content Pipelines

![Speech tasks start with ASR. Scheduled reading starts with authorized text.](model-pipeline.svg)

| Task | Processing path |
| --- | --- |
| Dictation (M1) | The hotkey starts capture. ASR updates the live draft. The user reviews the final text and confirms insertion. Light LLM editing is optional. |
| Translation (M1) | The LLM translates stable ASR segments. Each translation carries its source revision. Editing the source triggers translation again and invalidates stale replies. |
| Meetings (M2) | ASR retains timestamps. The LLM drafts minutes linked to the transcript. After review, the Host saves approved items and can index them locally with an embedding model. Discarded drafts stay out of the knowledge base. |
| Scheduled reading (M3) | A Host job reads authorized content and optionally requests a summary. TTS renders the selected text by paragraph. The client plays it and tracks position. The microphone can remain off throughout. |
| Barge-in (M4) | With barge-in enabled, capture and playback run together. Playback commands control the player directly. Spoken questions use ASR, the LLM and TTS to produce an answer. |

### 4.4 Full-Duplex Barge-in: Stop First, Understand Next, Then Respond

![Playback pauses on detected speech, with separate paths for commands, questions and false triggers](full-duplex-sequence.svg)

During playback, the client pauses on detected speech and records the paragraph and offset. Once ASR returns text, the Host resolves the turn:

- **Playback control.** “Previous paragraph” seeks directly to the saved paragraph boundary and replays it. A valid command invalidates the previous turn and clears stale queued audio.
- **Content question.** Cancel generation and synthesis for the previous turn. Send the question and permitted passage context to the LLM. TTS speaks the first stable sentence. Playback can resume at the saved position after the answer.
- **False trigger.** Keep the original turn and resume from the paused position.

Text and audio chunks carry session and turn IDs. The client discards late output from cancelled turns. The **M4 candidate target is P95 ≤ 300 ms from actual user speech onset to audible playback stopping**. Measure onset-to-VAD-event latency separately, and measure false stops and misses on speakers and headphones.

### 4.5 Deployment Modes & Privacy Boundary

All inference runs locally by default. Before assembling an outbound request, the Host checks task dependencies. Processing that needs a private glossary, voice preferences or retrieved knowledge stays local. Other calls require consent for the specific stage and provider. The UI shows where processing takes place.

| Authorized stage | Data the provider may receive | On revocation or failure |
| --- | --- | --- |
| Cloud ASR | Only the selected audio for this task. Translation follows its own authorization. | Stop subsequent audio transfers on revocation. Local recognition remains an option. |
| Cloud translation | Only the selected source text and target language. The translation request excludes audio, private glossaries and retrieved passages. | Keep the editable source. Retry or switch to local translation. Stop subsequent text transfers on revocation. |

When both stages have consent, each sends only its listed payload. Either stage can use its local model independently. Offline use requires the corresponding models to be installed.

## 5. Roadmap

**M1 ships first**, with desktop dictation and Chinese-to-English translation. Later releases will add meeting transcription and structured minutes (M2), expressive reading and scheduled briefings (M3), then full-duplex barge-in and cross-device handoff (M4).

Milestones map to the phase names used elsewhere in the repo: **M1 = Phase 1 (首期)**; M2–M4 are the later phases (后期).
