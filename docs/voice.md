# Voice stack

Hands-free, local, $0. Two modes share one backend (local Whisper + Kokoro on the GPU) and one status indicator.

## Modes

- **Continuous listen** (`claw-listen-daemon.py`) — always-on, segments speech by pauses. Start/stop/pause via `claw-listen`.
- **Push-to-talk** (`claw-talk`) — one phrase at a time.
- **Panel** (`claw-menu`, wofi) — activate/pause continuous, push-to-talk, screen vision, chat, status.

## The status indicator (clawbar)

A single waybar module reflects state from a file the daemon writes:

```
🐾 idle · 🎙 listening · 📝 transcribing · 👁 looking · 🤔 thinking · 🗣 speaking
```

So you always know whether it's actually hearing you — no guessing.

## The pipeline (`claw-listen-daemon.py`)

1. **Capture** with an energy VAD: adaptive noise floor, an onset debounce (N sustained voiced frames to *start*, so a cough or a bark doesn't trigger it), a silence-hang to *end* an utterance, software gain (cheap mics are quiet), and a minimum-utterance length.
2. **Mute while speaking** — the capture loop ignores input while Jarvis is talking, so it doesn't transcribe its own TTS.
3. **Transcribe** locally (Whisper).
4. **Relevance gate** (below) — decide if this was actually for Jarvis.
5. **Look-intent** — if the text matches vision cues ("look / what do you see / monitor 2"), route to `claw-ver` instead.
6. **Think** (the agent) → **speak** (Kokoro), after cleaning the text for the ear.

A capture thread + a worker thread + a bounded queue keep it non-blocking: you can keep talking while it works (messages queue).

## TTS that doesn't read symbols aloud

The synth is bad at symbols, so before speaking, the text is cleaned: markdown stripped, emojis/URLs removed, code/symbols described rather than dictated. The agent is also primed (in its identity) to *write for the ear* when answering by voice — short, natural sentences, no markdown, no dictated links.

## The relevance gate — the clever part

The mic hears everything in the house. Most of it is **not** for Jarvis — it's talk with your partner, commands to the dogs, comments to the room. Forwarding all of that would make the assistant interrupt constantly and feel creepy.

`is_for_jarvis(text)` decides per utterance:

- If you **name it** ("Jarvis", "Claw") → pass.
- A fast regex catches clearly **interpersonal** speech (terms of endearment, "how was your day", "sit down and tell me…") → dropped instantly, even mid-conversation.
- Otherwise a **local LLM** classifies `DIRIGIDO` (for the assistant) vs `SUELTO` (side-talk), with **conversational context**:
  - In an **active conversation** (it replied recently), it leans toward *passing* — so it never cuts off your real follow-ups — but still drops clear partner-talk.
  - When **cold** (you haven't addressed it in a while), it leans toward *silence* — only a clear request/question/operational topic gets through.
- If the gate errors, it **fails open** (forwards) — better to occasionally over-answer than to ignore you.

This was tuned against real transcripts: the failure modes are (a) cutting you off mid-task — fixed by the active-conversation bias and a generous window, and (b) intruding when you turn to talk to someone else — fixed by always evaluating (never blind-passing) plus the interpersonal fast-drop. The genuinely ambiguous case (a question that sounds the same whether asked to the assistant or to a person) is resolved in favor of answering.

## On-demand vision (`claw-ver`)

Not persistent — only when you ask. It captures a monitor (focused / by number / by name / all), downscales to the vision sweet-spot, hands the image to the agent to read, and speaks the answer. Triggered by voice ("look at my screen"), the panel, or the CLI.
