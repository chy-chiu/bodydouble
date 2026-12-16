# Architecture

BodyDouble is split into replaceable components:

- **Native macOS app:** menu bar, day-state machine, planning window, unit lifecycle, reminder and blocker cards, break overlay, 2D buddy and agent panel, dashboard, settings, monitoring orchestration, timelapse recorder, persistence.
- **`BodyDoubleCore`:** deterministic domain logic shared by the app and tests: rules, day states, units, strikes, policies, return verification, metrics.
- **Vivaldi extension:** enforces feed rules locally (closes tabs on navigation, saves read-after links) from cached enforcement state, reports tab metadata, and activates tabs on request.
- **Native messaging host:** stdio bridge between Chromium Native Messaging and the app's Unix socket.
- **OS-level enforcement:** app-activation observer that hides or quits off-limits browsers and other matches during units and breaks.
- **Python inference sidecar / local OpenAI-compatible server:** local vision model for screen classification only.
- **Claude API client (Swift, URLSession):** planning, roasts, blocker responses, chat, summaries, with structured JSON output and deterministic fallbacks.
- **EventKit:** reads today's calendar and writes unit events to the user's Google-synced calendar.
- **Claude Code hooks:** `scripts/claude-code-hook.sh` reports agent session events to the app socket for the agent panel.

Policy is deterministic application code. Models classify activity or write words; they cannot close tabs, quit apps, change settings, or write to the database.

```text
Vivaldi extension ⇄ native host ⇄ Unix socket ⇄ BodyDouble.app ⇄ SQLite
                                                   ├─ NSWorkspace / Accessibility (OS enforcement, last on-task context)
                                                   ├─ ScreenCaptureKit + AVFoundation (timelapse, classification frames)
                                                   ├─ local vision model (sidecar / local server)
                                                   ├─ Claude API (text)
                                                   ├─ EventKit (calendar)
                                                   └─ Claude Code hooks (agent panel)
```
