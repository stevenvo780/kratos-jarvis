# kratos-jarvis

> A self-hosted, voice-driven, **autonomous** AI assistant — "Jarvis" — running on a home tower called *kratos*. Local-first (speech-to-text and text-to-speech on local GPUs, **$0/conversation**), context-aware, and built to act *before* you ask.

This repo is a **showcase of the real system** (sanitized): the scripts, daemons, cron prompts and serverless endpoints that turn a generic LLM agent into a hands-free right hand that hears you, sees your screen on request, watches its own infrastructure, advises you with your own past decisions, and infers what you're doing from biometrics/location to get ahead of your tasks.

Built on top of [OpenClaw](https://openclaw.ai) (the agent gateway/runtime). The Agora integration lives in its own repo: **[agora-mcp](https://github.com/stevenvo780/agora-mcp)**.

---

## What it does

| Capability | What it means in practice |
|---|---|
| 🎙️ **Hands-free voice** | Talk naturally; it segments by pauses, transcribes locally, and answers out loud — no wake-word needed once you're in a conversation. |
| 🧏 **Context-aware listening** | A local LLM *relevance gate* decides if what you said is **for Jarvis** or just household chatter (talking to your partner, the dogs, the room) — so it doesn't butt in. |
| 👁️ **On-demand vision** | "Jarvis, look at my screen / what's on monitor 2?" → captures that display, reads it as an image, answers spoken. Never persistent. |
| 🧠 **Consigliere** | An advisor that cross-references a decision against your **own commitment graph** (harvested from your commits & docs) — CONNECTIONS / TENSIONS / STEELMAN, grounded with citations. It doesn't flatter. |
| 📍 **Activity awareness** | Ingests location (and, optionally, vitals), geofences it, and every 20 min **infers what you're doing** to either get ahead of a task, nudge you, or stay silent. |
| 🛡️ **Self-healing** | Watchdogs, a dead-man heartbeat to a NAS, a context-collapse guard for long agent sessions, and a resilience stress-test suite. |
| 🔌 **Tools via MCP** | Pluggable tool servers (e.g. [agora-mcp](https://github.com/stevenvo780/agora-mcp)) expose external systems to the agent. |

Everything that *can* run locally does — Whisper + Kokoro on the GPUs, a small local model for the cheap classification/triage gates — so day-to-day use costs nothing and your voice never leaves the machine.

## Architecture

```
        you speak ──► mic ──► VAD (energy + onset)
                               │  (mutes itself while Jarvis talks)
                               ▼
                       Whisper STT (local GPU)
                               │
                               ▼
                   ┌─── relevance gate (local LLM) ───┐
                   │  "for Jarvis" ?   for the dogs/  │
                   │   yes │ no        partner/room   │
                   ▼       └────────────► dropped     │
            OpenClaw agent (Jarvis) ◄── MCP tools ────┘
                   │            ▲
                   │            └── memory, crons, skills, channels
                   ▼
            Kokoro TTS (local GPU) ──► your speakers
                   │
            clawbar indicator (waybar):  🐾 idle · 🎙 listening · 📝 transcribing
                                          👁 looking · 🤔 thinking · 🗣 speaking

   autonomy loop (cron, every ~20m):
        location + vitals + machine activity + calendar
                 ▼
        infer "what is he doing?" ──► SILENCE | get-ahead | nudge
                 ▼
        activity log ──► memory ──► finer inference next time
```

## The subsystems

### 🎙️ `voice/` — the voice stack
- **`claw-listen-daemon.py`** — the continuous-listen engine: energy VAD with adaptive noise floor + onset debounce, software gain, threaded capture/worker queue, mutes during playback, TTS-cleaning (strips markdown/emojis/URLs so the synth doesn't read symbols aloud), and the **relevance gate** (`is_for_jarvis`) — a local LLM that distinguishes speech aimed at Jarvis from a conversation with your partner. See [`docs/voice.md`](docs/voice.md).
- **`claw-listen`** / **`claw-menu`** — control CLI + a wofi options panel.
- **`claw-ver`** — on-demand screen vision (capture a monitor → show it to the agent as an image → spoken answer).
- **`claw-talk`** / **`clawbar-vad.py`** — push-to-talk bridge + the VAD used by both modes.
- **`jarvis`** — a one-screen status dashboard (tower health + insight of the day + the one action for today).

### 🧠 `autonomy/` — the Consigliere
A multi-organ advisor that learns. It harvests your *ratified* decisions (commits, committed docs), embeds them, and cross-references new decisions against that graph using a cheap local prefilter before spending a frontier model only on the shortlist. A **focus-gate** makes notifications attention-aware (PASS / DEFER / GROUP), and a feedback loop calibrates which classes of advice actually move you. See [`docs/autonomy.md`](docs/autonomy.md).

### 📍 `telemetry/` — activity & biometric awareness
Serverless endpoints (Vercel-style) that ingest **location** (from a phone GPS logger) and **health** (heart rate, steps, sleep, SpO₂… via Health Connect), geofence it into named zones, and persist it. A cron then reads the current state and infers your activity to drive the autonomy loop. See [`docs/telemetry.md`](docs/telemetry.md). *(All coordinates/tokens here are placeholders — configure via env.)*

### 🛡️ `reliability/` — keeping it alive
Watchdogs (`claw-heal-watchdog`), a context-collapse guard that rotates agent sessions before they go mute, a dead-man **heartbeat to a NAS** (if the tower dies, an external watcher alerts), host vitals, a liveness monitor for the autonomous loop, and a safe **resilience stress-test** suite.

## Tech stack

- **Runtime:** [OpenClaw](https://openclaw.ai) agent gateway, in a Docker container.
- **Speech:** `faster-whisper-large-v3-turbo` (STT) + Kokoro-82M (TTS) via a local OpenAI-compatible audio server, on the GPUs.
- **Local LLM:** Ollama (small models for the relevance/triage gates + embeddings) — the cheap, private path.
- **Desktop:** Hyprland / Wayland (grim for capture), waybar (the clawbar indicator), wofi (panels).
- **Autonomy:** OpenClaw crons + skills; bash/python organs; Postgres for telemetry.
- **Tools:** MCP servers (see [agora-mcp](https://github.com/stevenvo780/agora-mcp)).

## Repo layout

```
voice/        the hands-free + push-to-talk voice stack, screen vision, dashboard
autonomy/     the Consigliere — advisor, executor hooks, learning loop, focus-gate
telemetry/    location + health ingestion endpoints (geofencing, persistence)
reliability/  watchdogs, heartbeats, stress tests, context-collapse guard
docs/         deeper writeups per subsystem
```

## A note on scope & privacy

This is the **real, working system** of one person's home setup, published as a reference — **not a turnkey installer**. It's wired to specific paths, container names and a particular machine. Everything sensitive has been removed: tokens, API keys, real coordinates, the SSH/NAS specifics, contact IDs and personal data are replaced with placeholders or env vars. Treat it as a blueprint and an idea bank, not a copy-paste deploy.

If you build on it: keep your secrets in env / a secrets manager, never in the code. The relevance-gate and activity-inference ideas are the genuinely reusable parts.

## License

[MIT](LICENSE) © 2026 Steven Vallejo ([stevenvo780](https://github.com/stevenvo780))

<sub>"Jarvis" is just the assistant's name here. Built on OpenClaw; not affiliated with it or with any trademark.</sub>
