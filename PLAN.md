# BodyDouble Implementation Plan

This file is the project ledger for coding-agent work. It tracks what is built, what is next, and what is deliberately deferred, so future sessions can resume without rediscovering the specification.

## Project Identity

- Product: BodyDouble, a virtual body double for one user with ADHD.
- Platform: macOS on Apple Silicon.
- Spec: `SPECIFICATION.md` (v2, rewritten 2026-12-16). v1 spec and code are in the baseline commit `df0ed3a`.
- Text AI: Claude API (`claude-opus-5-5` by default, configurable per feature). Vision AI: local model only.
- Browser: Vivaldi via extension; every other browser is enforced at the OS level.

## Status Summary

v1 (built by an earlier agent against the v1 spec) delivered a working foundation: rule engine, Vivaldi native-messaging bridge and extension scaffold, SQLite store with migrations, notification/overlay/modal surfaces, guarded app termination and exact-tab closure, return verification, Today/Week/Timeline/Goals/Chat windows, grounded chat, local VLM sidecar, and tests (63 Swift, extension, 19 Python, all passing at the baseline).

v2 re-aims the product at the user's actual derail pattern (hard moment → "short break" → reddit/HN/X cycling). See SPECIFICATION.md §1.

## Phase Tracker

### R0: Baseline

- [x] Commit the existing v1 code as a baseline.
- [x] Rewrite SPECIFICATION.md and PLAN.md for v2.
- [x] Build, tests and native host install verified (2026-12-16): 84 Swift, 10 extension, 19 Python tests pass; `scripts/install-native-host.sh` (no arguments) builds the host, copies it to `~/Library/Application Support/BodyDouble/bin/` and registers it for the fixed extension ID `hgfinjkihkbkeeajdnjcakhbmbcfcjme` (the manifest carries a `key`). A test drives the real host binary through a hello/enforcement_state/navigation_blocked round trip.
- [ ] User check: load `extension/` unpacked in Vivaldi (allow in Private), run `.build/dev-app/BodyDouble.app`, and confirm Settings → Blocking shows "Extension 0.2.0 connected".

### R1: Feed blocking and the reminder card (highest priority)

Usable on its own before planning exists: treat "monitoring on with a goal" as `unit` state until R2 lands.

- [x] `instant_block` rule flag, migration `002_feed_blocking`, default feed rules seeded once (reddit, HN, x.com, twitter.com), Settings → Blocking page (enable/disable, add, delete, attempts per rule over 7 days).
- [x] Extension: cache enforcement state in `chrome.storage.local`; close matching tabs on `webNavigation.onBeforeNavigate`, `tabs.onUpdated` URL changes and `onHistoryStateUpdated` (SPA); sweep open tabs when enforcement starts or rules change; `enforcement_until` expiry.
- [x] Extension: listing-vs-item URL classification and read-after saving (kept locally too, synced on reconnect with trigger `sync`); `navigation_blocked`, `hello`, `activate_tab` messages; `webNavigation` and `storage` permissions.
- [x] App: `enforcement_state` sent on `hello` and whenever it changes (pause, goal, rules, schedule, break).
- [x] App: event-driven app activation observer; off-limits browser policy (hide first, normal-terminate after; editable list). Per-unit `allowed_apps` is wired as a parameter but has no UI until R2 units exist.
- [x] App: track last on-task context (`WorkContextTracker`, persisted in settings).
- [x] Reminder card panel (non-activating floating panel, shown synchronously with template or pre-generated text) with "Back to it" (activate app, AX-raise window by title, Vivaldi `activate_tab`), Escape = dismissed.
- [x] Strikes table, per-unit strike counter, blocker card from strike 3 with chips and one-line input; goal rewrite only on "Use this goal"; "Tired" offers a 10-minute break.
- [x] Claude API client in Swift (URLSession, `output_config.format` JSON schema, effort per feature, `fallbacks: "default"` refusal fallback, stop_reason checks, Keychain/env API key) plus roasts: 3 pre-generated per unit, specific roast swapped in when a template was shown, 24-template fallback bank, last 20 lines avoided.
- [x] Time-to-return recording per strike.
- [x] Tests: extension rule matching, listing patterns, caching/expiry, sweep, read-after; Swift day state, enforcement state, browser policy, strikes, time to return, return detection, migration upgrade from v1, bridge, Claude client (mock transport), roasts and blocker fallbacks.
- [x] Suggest new feed domains seen during drift cycling (§7.1, last sentence).
- [ ] Manual end-to-end check of the R1 loop in Vivaldi and Safari on the user's machine.

R1 implementation notes (the pseudo-unit was replaced by real units in R2):

- **Pseudo-unit.** Until `work_units` exist, the unit id is today's goal id. Strikes reset when the goal changes, after a "Tired" break, or one hour after the pseudo-unit started (`StrikePolicy.pseudoUnitLength`). R2 replaces this with real unit start times.
- **Where you left off without on-task data.** `on_task` needs allowlist rules or the vision model. `WorkContextTracker` therefore also keeps the last neutral (`uncertain`/`productive_off_task`) context and uses it when there is no recent on-task one. A return is an `on_task` observation or a non-distracted observation back in that same context.
- **Card interventions.** `interventions` was rebuilt in migration 002 without the `distraction_episodes` foreign key, so card rows use the strike id as `episode_id` and also carry `unit_id` and `strike_id`.
- **Feed rules stay out of the v1 ladder.** `MonitoringEngine` records an instant-block match as a distracted event but opens no episode and takes no action. If the extension has not contacted the app for 30 s, the app closes a feed tab itself via `close_tab` as a backup.
- **"Tired" break.** Uses the `break` day state for 10 minutes (feeds and other browsers stay blocked, `messenger.com` allowed, no strikes). The full-screen break overlay is R2.

### R2: Planning, units, breaks, calendar

- [x] `daily_plans`, `work_units`, `breaks`, `pauses`, `day_state_log` migrations and models.
- [x] Day-state machine (`off`, `planning`, `unit`, `break`, `gap`, `paused`) driving all enforcement.
- [x] First-unlock-of-day trigger; planning window with 5-minute timer, brain dump, model proposal, editing, daily cap.
- [x] Plan packing around EventKit calendar events; write and update unit events to the selected (Google-synced) calendar.
- [x] Unit lifecycle: call, push, skip with reason, auto-start, end check-in, extend ×2, missed/skip re-flow.
- [x] Break overlay with countdown, DM exception (WeChat, Messenger), return call.
- [x] Pause (reason, max 30 min) and End day.
- [x] On-demand unit hotkey.
- [x] Estimate calibration (per-kind multiplier).
- [x] ~~Re-plan rest of day with confirmation.~~ Removed 2026-12-16 at the user's request: one plan per day; change single units instead.
- [x] Changed 2026-12-16 at the user's request: work units are called **sessions** in the UI. Sessions are open-ended: the planned length only triggers a one-time nudge, the session runs until ended (End Session… in the menu), and its calendar event follows the real start and end. No extend limit, no max-per-day setting.
- [x] Changed 2026-12-16: **Blocked sites** (was Feed sites) are enforced all the time: closed outright during a session; otherwise each site gets opens per hour (default 3) and minutes per day (default 20), tracked by the extension. Loosening the list needs the typed sentence "I am sure I want to modify those settings"; tightening does not.
- [x] Changed 2026-12-16: Pause is hidden (hold ⌥ in the menu) and needs a four-word reason and a 20 s wait. Away needs 10 min without input and nobody on camera (checked every 15 s after 1 min without input).
- [x] Classification and roasts use the active unit goal.
- [x] Shortened-duration developer mode for end-to-end testing.

### R3: 2D buddy and agent panel

- [x] Always-on-top 2D buddy window with states (working, watching, noticed, cheering, break, calling, sleeping) and speech bubble.
- [x] Route unit calls, nudges, and short roasts through the bubble; optional TTS for calls.
- [x] `scripts/claude-code-hook.sh` and setup docs for Claude Code hooks; socket message type for agent events; fallback `agents.jsonl`.
- [x] Agent session state tracking and panel; agent state available to roast context.
- [x] Remove SceneKit assistant viewer, Mixamo import, VRM probe and tests.

### R4: Timelapse

- [x] Per-unit recorder: ScreenCaptureKit main-display frames + optional camera PiP every 2 s, H.264 via AVAssetWriter.
- [x] Storage layout, retention cleanup (default 30 days).
- [x] Strike/return markers; player with marked scrubber; daily reel.

### R5: Dashboard and vision backstop

- [x] Today: units planned/done, median time to return with 7-day trend, strikes by site/hour, estimate accuracy, read-after list, reel, summary.
- [x] Week view updated to v2 metrics.
- [x] Chat moved to Claude API with new read tools and write proposals (spec §12.5).
- [x] Local vision backstop during units for uncovered apps/pages (spec §7.4) and title-keyword instant-block rules.
- [x] Remove the Transformers backend; keep MLX and local OpenAI-compatible server.


R2–R5 implementation notes (2026-12-16, uncommitted until the user asks):

- **Tests.** 128 Swift tests (planning, packing, lifecycle, calibration, agents incl. a real `--agent-event` socket round trip, timelapse incl. a real 15-frame H.264 encode, v2 metrics, title rules, vision backstop, feed suggestions, the Claude chat tool loop), 17 Python tests.
- **Not run on the machine yet.** Planning window, calendar sync, break overlay, buddy, timelapse capture and Claude chat have only been built and unit-tested; nobody has clicked through them. The dev app needs `scripts/build-dev-app.sh` and the native host `scripts/install-native-host.sh` again.
- **Xcode project out of sync.** `macos/BodyDouble.xcodeproj` lacks every R1+ source file. `scripts/build-dev-app.sh` is the working build path.
- **Pauses do not stop the unit clock.** A unit's due end is `actual_start + planned_minutes` in wall-clock time; a pause during a unit shortens it.
- **Chat.** With an API key, chat runs a manual tool loop on the Claude API (`ClaudeChat.swift`): read tools return local JSON; `propose_*` tools only set `pendingProposal`, which the user confirms in the Chat window. Without a key the v1 local grounded chat runs. Model setting key `model_chat`.
- **Vision backstop.** Acts on one local verdict ≥ 0.9 or two ≥ 0.8 within 90 s, for feed/entertainment categories during a unit, outside Vivaldi; it hides the app and shows the card, never quits.
- **Feed suggestions.** A non-feed Vivaldi domain visited as a separate run ≥ 3 times within 10 minutes of strikes (last 24 h) is suggested in Settings → Blocking and once through the buddy; "Not a feed" dismisses it permanently.

### R6: Later

- [ ] Gamification designed against novelty decay.
- [ ] Proactive stuck detection.
- [ ] Camera presence check during breaks.
- [ ] Hosts/PF-level feed blocking.
- [ ] Ambient mode outside a plan.

## Deferred (do not work on unless asked)

- Developer ID signing, notarization, stapling.
- GRDB integration (current SQLite store is fine).
- Transformers/PyTorch MPS benchmark.
- Direct VRM renderer and Mixamo retargeting.
- Games/porn escalation ladder improvements (code stays as is).

## Next Best Work

1. User runs the dev app for a real day: load the extension, plan, run a unit with developer mode on, take a break, check the buddy, agent panel and timelapse. Fix what that turns up.
2. Add the R1+ sources to `macos/BodyDouble.xcodeproj`.
3. Decide whether pauses should extend the active unit.

## Guardrails

- Model output never directly closes tabs, quits apps, changes settings, or writes to the database.
- Cards and calls never wait on the network; deterministic fallback text shows first.
- Screenshots for classification go only to the local vision model.
- Never force-terminate apps for feed or browser enforcement; normal termination only.
- Force Quit and system shortcuts always work; overlays never block them.
- Commit only when the user asks.
