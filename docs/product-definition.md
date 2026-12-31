# OpenVoice Product Definition & Architecture

**English** · [简体中文](product-definition.zh-CN.md)

| Item | Description |
| --- | --- |
| Product | OpenVoice |
| Positioning | Open-source voice input method and voice sprite: local-first, starting as a voice input method on macOS and growing milestone by milestone toward full-duplex conversation |
| Foundation | **Powered by vLLM/vLLM-Omni**: Listen runs on vLLM (vllm-metal on a Mac) today; vLLM-Omni is the planned runtime for a later Listen release and for Speak |
| First milestone: Listen | A voice input method, on macOS first: voice input, filler clean-up, real-time translation (multilingual; Chinese → English is the primary evaluated direction), summary and a local knowledge base |

---

## 1. Product Definition

### 1.1 Positioning

OpenVoice is an open-source, local-first voice input method that grows into a voice sprite. The first milestone, Listen, is a voice input method, shipped on macOS first. It covers voice input with filler clean-up, real-time translation (Chinese → English is the primary direction), summaries and a local knowledge base. Users hold a hotkey or talk hands-free, review the text in an overlay, and insert the original or translation into a supported app.

Listen also keeps up with meetings. Later milestones grow the input method into a voice sprite: Speak (talking with the agent aloud with barge-in, then expressive reading), See (computer use, then multimodal input), then Converse (cross-device handoff). With barge-in, the sprite keeps listening while it speaks, so users can rewind, ask a question and resume where they left off.

### 1.2 Vision

> A voice sprite that lives on your device: it knows your accent and your terminology, remembers your knowledge, and lets you decide whether a cloud service may receive your audio. Speak and it writes; ask and it answers; interrupt and it stops.

### 1.3 Capability Map

| Capability | User value | Main models | Milestone |
| --- | --- | --- | --- |
| Voice input | Dictate into supported text fields instead of typing | ASR (+ optional LLM clean-up) | **Listen** |
| Clean-up | Drop fillers (“uh”, “um”, “嗯”) and keep only the final version of a self-correction | LLM (+ rule pass for fillers) | **Listen** |
| Real-time translation | Speak Chinese, get English ready to send | ASR + LLM | **Listen** |
| Summary & local knowledge base | Condense a dictation; your lexicon and local notes improve every result | LLM + Embedding | **Listen** |
| Hands-free answers & tools | Ask by voice and follow up; MCP tools ask before acting | VAD + ASR + LLM | **Listen** |
| Meeting summaries | Live transcription with speaker labels, topics, decisions and action items | ASR + diarization + LLM (optional indexing after save) | Listen |
| Talk with the agent, barge-in | Agent answers aloud; say “stop”, “go back” or “what does that mean?” mid-answer | VAD/AEC + ASR + LLM + TTS | Speak |
| Expressive reading & scheduled briefings | News, papers, email and books read in a fitting tone | LLM + TTS | Speak |
| Computer use | Agent does tasks in the apps on the Mac, asking first | LLM (+ optional screenshots) + the computer-use engine | See |
| Multimodal understanding | Combine voice with the screen, images and video; smart completion and live intent | ASR + vision-language model + LLM | See |
| Cross-device handoff | Continue long content seamlessly from desktop to phone | — (protocol & clients) | Converse |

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
| Interaction | Turn-based; playback can't be interrupted | Speak: listens while speaking; interrupt, rewind, ask |
| Openness | Closed source, fixed models | Open source; models and deployment freely combined |
| Offline | Stops working without a network | Dictation and translation work offline once models are downloaded |

---

## 2. Target Users

| Group | Typical scenarios | Core pain point | What “good” looks like | First milestone |
| --- | --- | --- | --- | --- |
| **PC users who'd rather not type** | Dictating chats, email, notes and documents | Typing is slow; privacy concerns with cloud input methods | Accurate recognition and names, text lands at the cursor, easy to fix | Listen |
| **Cross-language professionals** | Multinational teams; sending English messages in cross-border meetings | Hard to turn speech into polished written English quickly | Numbers, dates, negations and names are right and can be checked against the source | Listen |
| **Meeting note-takers** | Recording and organizing internal and cross-border meetings | Can't keep up while listening; write-ups take too long | Keeps pace, every item traces back to what was said, no invented owners | Meetings |
| **Long-form listeners** | News, papers and books while commuting or doing chores | Little reading time; robotic narration that can't be interrupted | Natural tone, interruptible, replayable, progress never lost | Speak |

**Primary users for Listen**: the first two groups — knowledge workers who write a lot every day and often need Chinese-to-English translation.

---

## 3. Standard Usage Scenarios

### Scenario A · Dictate into a supported app (Listen)

1. Put the cursor in an agent chat box, email or document, **tap the hotkey** and speak;
2. An overlay shows the live text; each sentence is cleaned up and **pasted at the cursor when you pause**;
3. **Tap the hotkey again**, or press Esc, to stop.

> Planned, not built yet: hold the hotkey to talk, fix errors in the overlay, then **confirm to insert once**. The draft would then only update inside the overlay, so the target app never receives duplicate text, and if focus changes while recording, the result stays in the overlay with a copy button and is never typed into another window.

### Scenario B · Speak Chinese, send written English in a meeting (Listen)

1. Choose “Chinese → English” and say: “交付改到周五，预算仍然是十五万”;
2. The overlay shows the source on top and the translation below: *“Delivery is moved to Friday; the budget remains 150,000.”*;
3. The user corrects “十五万” (150,000) to “五十万” (500,000) in the source, and the translation is regenerated from the new version;
4. After checking, the user confirms and the English is inserted into the meeting chat. If translation fails, the source can still be copied.

### Scenario C · Turn a discussion into minutes (Meetings)

1. With participants' consent, the host starts meeting mode and picks the audio source and languages;
2. The system transcribes continuously with bilingual captions, and the topic list updates as the discussion moves on;
3. When the meeting ends it outputs **topics / decisions / action items / owners / due dates**, each linked to the original speech;
4. Example rules: “Let's revisit the budget on Friday” is recorded as an open item; only explicit agreement counts as a decision; owners are left blank unless clearly named;
5. After review, the minutes are saved to the local knowledge base.

### Scenario D · Scheduled briefings you can interrupt (Speak)

1. Schedule an 8:00 briefing from authorized news feeds, paper subscriptions or email digests;
2. The assistant adjusts pace, pauses and tone for headlines, body text and quotes;
3. Say “**go back**” and it stops immediately and rereads the previous paragraph from the start;
4. Ask “**what does that acronym mean?**” and it pauses, answers, then resumes from where it stopped.

### Scenario E · Hand off from desktop to phone (Converse)

1. Before heading out, click “**Continue on phone**”;
2. The desktop sends the content ID, version and paragraph position to a paired phone on the same LAN;
3. Once the phone is ready it takes over playback and the desktop stops; if the connection fails, the desktop keeps playing so listening is never interrupted.

---

## 4. Architecture

### 4.1 Layers and Ownership

![OpenVoice architecture: endpoints stream to an on-device Personal Host with voice processing, context and memory, and agent orchestration layers; inference runs locally on vLLM/vLLM-Omni by default, and cloud inference needs per-stage consent](architecture-overview.svg)

| Layer | Responsibilities and state |
| --- | --- |
| Endpoints | macOS first; Windows and HarmonyOS next, also starting with Listen; iOS and Android later. Own microphone access, hotkeys, the overlay, app insertion and screen context. The audio front-end runs here; with barge-in (Speak) it uses actual playback audio as the echo reference and pauses local playback on speech detection. |
| Personal Host · voice processing | VAD and segmentation, streaming ASR, opt-in speaker labels and voiceprints, and speech output with TTS from Speak. |
| Personal Host · context & memory | Personal lexicon, session memory, the local knowledge base, and cross-device context for handoff (Converse). Approved minutes are saved here. |
| Personal Host · agent orchestration | Clean-up, translation and summary skills; app-aware rules; MCP tools that ask before acting; task planning and durable jobs that recover after restart. The model router checks task data, stage consent and provider before assembling a request. The device registry checks pairing, permissions and revocation before handoff. Keys live in the OS credential store. |
| Inference | Local by default: model workers serve ASR and LLM, with TTS, embeddings and vision models in later milestones. Listen runs on vLLM (vllm-metal on a Mac) today; vLLM-Omni is the planned runtime for a later Listen release, and for speech output and barge-in (Speak). Any OpenAI-compatible local server can be plugged in. Device compatibility, streaming support and resource use need validation for each candidate. Cloud model APIs are optional and authorized per stage. |

See the [subsystem map](subsystems/README.md) for ownership.

### 4.2 Model Roles: Hear → Understand → See → Think → Speak → Remember

| Model | Role | Input → output | What it does in the product | Local candidates | Local execution location | Key metrics |
| --- | --- | --- | --- | --- | --- | --- |
| **Audio front-end** (AEC / denoise / VAD) | Hear | Raw audio → clean audio + speech-onset events | Removes the assistant's own playback echo and detects when the user starts talking; **the trigger for full duplex** | WebRTC AEC3, Silero VAD, FSMN-VAD | Client | Barge-in detection rate, echo false triggers, detection latency |
| **ASR** speech recognition | Understand | Audio stream → draft / final text | All of dictation; sets input quality for translation, meetings and Q&A | Listen uses Qwen3-ASR-1.7B and its 4-bit fast build | Local inference service | Character error rate, first-token latency, name recall |
| **VLM** vision-language model (See) | See | Screen, image or video + text → text | Understands what is on screen for multimodal requests and smart completion | Qwen-VL family, small quantized | Local inference service | Grounding accuracy, latency |
| **LLM** large language model | Think | Text + context → text | Translation, spoken-to-written, correction, meeting summaries, Q&A, briefing scripts | Qwen family 4B–8B quantized; cloud LLMs optional | Local inference service | Usable-translation rate, factual consistency, first-token latency |
| **TTS** speech synthesis | Speak | Text + tone → audio stream | Expressive reading and spoken answers, with a personal voice | CosyVoice, Kokoro, etc. | Local inference service | Naturalness, misreading rate, first-packet latency |
| **Embedding** | Remember | Text → vector | Indexes and retrieves the local knowledge base to give the LLM personal context | bge-m3, etc. | Local inference service | Retrieval recall |

> Candidates are evaluated in the milestone that first needs them, starting with ASR and translation; models already supported by vLLM or vLLM-Omni come first. Before locking in, check each model's license allows open-source distribution and commercial use.

**How personalization reaches the models**: the personal lexicon serves as both ASR hotwords and the LLM glossary; the voice profile drives ASR accent adaptation and the TTS voice; the knowledge base is retrieved through Embedding and passed to the LLM as context. All three stay on the device, and tasks that touch private knowledge are forced onto local inference.

### 4.3 Speech and Content Pipelines

![Speech tasks start with ASR. Scheduled reading starts with authorized text.](model-pipeline.svg)

| Task | Processing path |
| --- | --- |
| Dictation (Listen) | The hotkey starts capture. ASR updates the live draft. The user reviews the final text and confirms insertion. Light LLM editing is optional. |
| Translation (Listen) | The LLM translates stable ASR segments. Each translation carries its source revision. Editing the source triggers translation again and invalidates stale replies. |
| Meetings (Listen) | ASR retains timestamps. The LLM drafts minutes linked to the transcript. After review, the Host saves approved items and can index them locally with an embedding model. Discarded drafts stay out of the knowledge base. |
| Scheduled reading (Speak) | A Host job reads authorized content and optionally requests a summary. TTS renders the selected text by paragraph. The client plays it and tracks position. The microphone can remain off throughout. |
| Barge-in (Speak) | With barge-in enabled, capture and playback run together. Playback commands control the player directly. Spoken questions use ASR, the LLM and TTS to produce an answer. |

### 4.4 Full-Duplex Barge-in: Stop First, Understand Next, Then Respond

![Playback pauses on detected speech, with separate paths for commands, questions and false triggers](full-duplex-sequence.svg)

During playback, the client pauses on detected speech and records the paragraph and offset. Once ASR returns text, the Host resolves the turn:

- **Playback control.** “Previous paragraph” seeks directly to the saved paragraph boundary and replays it. A valid command invalidates the previous turn and clears stale queued audio.
- **Content question.** Cancel generation and synthesis for the previous turn. Send the question and permitted passage context to the LLM. TTS speaks the first stable sentence. Playback can resume at the saved position after the answer.
- **False trigger.** Keep the original turn and resume from the paused position.

Text and audio chunks carry session and turn IDs. The client discards late output from cancelled turns. The **barge-in candidate target is P95 ≤ 300 ms from actual user speech onset to audible playback stopping**. Measure onset-to-VAD-event latency separately, and measure false stops and misses on speakers and headphones.

### 4.5 Deployment Modes & Privacy Boundary

All inference runs locally by default. Before assembling an outbound request, the Host checks task dependencies. Processing that needs a private glossary, voice preferences or retrieved knowledge stays local. Other calls require consent for the specific stage and provider. The UI shows where processing takes place.

| Authorized stage | Data the provider may receive | On revocation or failure |
| --- | --- | --- |
| Cloud ASR | Only the selected audio for this task. Translation follows its own authorization. | Stop subsequent audio transfers on revocation. Local recognition remains an option. |
| Cloud translation | Only the selected source text and target language. The translation request excludes audio, private glossaries and retrieved passages. | Keep the editable source. Retry or switch to local translation. Stop subsequent text transfers on revocation. |

When both stages have consent, each sends only its listed payload. Either stage can use its local model independently. Offline use requires the corresponding models to be installed.

## 5. Roadmap

The release plan lives in the [README](../README.md). Green pushes to `main` build candidates numbered `0.1.N`, so version numbers say nothing about features. Features are planned as milestones: **Listen** (with meetings), **Speak** (talking with the agent with barge-in, and reading), **See** (computer use and multimodal input), then **Converse** (cross-device handoff). `1.0.0` marks a compatibility promise, not a feature. Milestones are features, not platforms: macOS comes first, Windows and HarmonyOS follow starting with Listen, and iOS and Android come later.

Earlier drafts used M1–M4, then versions v0.1.0–v1.0.0. M1 is Listen, M2 is Meetings and M3 is Speak; M4 became Converse. [D-013](decisions/D-013-roadmap-regrouped.md) folded Meetings into Listen and full-duplex barge-in into Speak.
