# Activity & biometric awareness

The goal: let Jarvis infer **what you're doing** so it can get ahead of your tasks, give human nudges (stand up, move, you've been heads-down 90 min), and stay silent when you're in flow — instead of being a static box you have to poke.

> ⚠️ Everything here is sanitized: coordinates are `0.0000` placeholders, tokens come from env vars, zone names are generic. Configure for your own setup.

## Ingestion endpoints (`telemetry/`)

Serverless handlers (Vercel-style), token-protected:

- **`loc.js`** — receives **location** from a phone GPS logger (lat/lon/accuracy/battery/speed). It **geofences** the point into named zones (`distM` haversine vs a list of `[name, lat, lon, radius]`, plus a "home" zone from `CASA_LAT`/`CASA_LON` env), and inserts into a Postgres `ubicaciones` table with the detected zone. Configure your own zones; home stays in env so it's never in code.
- **`salud.js`** — receives **health/biometrics** (heart rate, HRV, steps, SpO₂, stress, sleep, blood pressure, exercise) — e.g. a smartwatch → Health Connect → a forwarder → this endpoint.
- **`estado.js`** — a read-only **state** endpoint: returns the latest location, detected zone, recent vitals and battery, behind a separate token, for the agent to poll.

Auth is a shared token checked against an env var; nothing secret lives in the code.

## The data path

```
phone GPS logger ─POST(token)─► loc.js ─► geofence ─► Postgres(ubicaciones)
smartwatch ─► Health Connect ─► forwarder ─POST(token)─► salud.js ─► Postgres(salud)
                                                                  │
agent cron (every 15m) ─GET(token)─► estado.js ◄──────────────────┘
        │
        ▼
   writes "current state" note (zone, vitals, battery, freshness) into memory
```

## Turning state into inference

A second cron — the **"what is he doing?"** organ — runs every ~20 min in waking hours. It reads the current-state note, the attention state, the calendar and the pending-tasks list, then writes an **activity log** line like:

```
zone=Home(stale-signal 115min, batt 14%) | machine=FLOW(18 churn + devserver, 14min)
| cal=- | INFER: actively coding at home, recent FLOW session (confidence: high)
| ACTION: SILENCE
```

The decision is one of: **SILENCE** (default — don't interrupt), **get-ahead** (draft a reply/task and leave it ready), or **contact** (a nudge or a question), gated by an anti-noise rule (don't break a short FLOW session; only contact within waking hours; don't repeat).

Over time the activity log itself becomes memory the assistant learns your routine from — finer inference next round. Health-derived nudges ("you've been still a while, stand up") make it a *human* assistant, not only a technical one.

## Why a read-only state endpoint?

The agent runs in a container and shouldn't hold DB credentials or hit the write path. A narrow, token-scoped `estado` endpoint gives it exactly what it needs (current state) and nothing it doesn't — least privilege between the agent and your data.
