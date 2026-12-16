# BodyDouble: Coding-Agent Project Specification (v2)

**Platform:** macOS on Apple Silicon (primary machine: M4 Max, 48 GB)
**Target:** Personal-use tool for one user with ADHD
**Browser:** Vivaldi (primary, extension-enforced); all other browsers are enforced at the OS level
**Text AI:** Claude API (planning, roasts, chat, summaries)
**Vision AI:** Local model only (screen classification)
**UI:** Menu-bar app, floating 2D buddy, planning window, intervention cards, dashboard

v1 of this spec (games/porn escalation ladder, local-only text models, no calendar or camera) is preserved in git history at the baseline commit. Code built for v1 stays unless this document says to change or remove it.

---

# 1. Product objective

BodyDouble is a virtual body double. It replaces the person sitting next to you: it knows what you said you'd work on, it notices the moment you drift, it gets you back fast, and it makes being watched feel real.

The user's derail pattern, which the whole design targets:

> The work gets hard → "I'll take a short break" → open reddit / Hacker News / x.com → cycle between the three → the break never ends.

The problem is not breaks. It is breaks with no ending, taken on infinite feeds. So BodyDouble:

1. Plans the day as concrete, time-boxed **work units** every morning.
2. **Closes feed sites the instant they are opened** during the working day, in any browser, and immediately shows what you were supposed to be doing and one click back to it.
3. Turns repeated drift into a **"what's blocking you?"** moment instead of more scolding.
4. Gives breaks **an ending**: breaks are away from the screen, with a countdown and a call back.
5. Provides **presence**: a 2D buddy that sees you, an agent panel showing Claude Code sessions working alongside you, and a private **timelapse** of each unit.
6. Measures what matters: **time to return**, units done vs planned, and how long tasks really take vs estimates.

## 1.1 Design principles

- **Speed beats sophistication.** Deterministic rules that act in under a second are the core. Models are for wording and ambiguous cases only.
- **Make returning the easiest path.** Every intervention carries a one-click way back to the exact work context.
- **Pre-commitment, not surprise.** Enforcement follows the plan the user made that morning.
- **Build on things that don't need novelty.** Friction, structure, and check-ins carry the product. Buddy personality, roasts, and gamification are seasoning and must be refreshable.
- **Reward recovery.** Metrics and copy celebrate coming back quickly, not only unbroken focus.
- **Models never act.** Model output never directly closes tabs, quits apps, changes settings, or writes to the database. Deterministic policy code does.

---

# 2. MVP success criterion

The MVP is complete when this day works end to end:

1. The user unlocks the Mac in the morning. BodyDouble opens the planning window. In under 5 minutes the user brain-dumps tasks, accepts 4–6 proposed units, and the units appear in their Google Calendar.
2. At the first unit's start time, the buddy calls it. The user starts. The timelapse begins.
3. The user opens reddit.com in Vivaldi. The tab closes within 1 second. A reminder card shows the unit goal, where they left off, and a roast. "Back to it" returns them to their editor.
4. The user opens Safari to get around the block. Safari is hidden immediately, and the same card appears. A second attempt quits Safari.
5. On the third attempt in the unit, the card asks "What's blocking you?" The user types one line and gets a smaller next step.
6. The unit ends. The user checks in (done / partly / not). A break starts with a full-screen countdown. Only WeChat and Messenger are usable. At the end, the buddy calls the next unit.
7. At the end of the day, the dashboard shows units done vs planned, time to return, feed attempts, and a timelapse reel with drift moments marked.

---

# 3. Non-goals (v2)

- Gamification, streaks, rewards (deferred; see §17).
- Social features, sharing, accounts, sync.
- Phone monitoring.
- 3D avatars, VRM, Mixamo, SceneKit (the buddy is 2D).
- Task-manager integrations (tasks are freeform text).
- Google Calendar API / OAuth (calendar goes through macOS EventKit; see §6.6).
- DNS, hosts-file, or network-level blocking (possible later hardening; see §17).
- Distribution, notarization, App Store packaging.
- Anti-uninstall, respawn after Force Quit, resistance to Activity Monitor.
- Clinical claims, diagnosis.
- Model fine-tuning, RL, bandits.
- Privacy hardening beyond what already exists. Everything runs on the user's own machine; existing protected-context support stays but is not extended.

---

# 4. Day model

## 4.1 States

At any moment BodyDouble is in exactly one day state:

| State | Meaning | Feed blocking | Other-browser blocking | Off-goal nudges |
|---|---|---|---|---|
| `off` | No plan for today, or after the working day ends | No | No | No |
| `planning` | Planning window open | Yes | No | No |
| `unit` | A work unit is running | Yes | Yes | Yes |
| `break` | A break between units is running | Yes | Yes | Break rules (§8) |
| `gap` | Inside the working day, between scheduled items (meetings, lunch, unscheduled time) | Yes | No | No |
| `paused` | Manual escape hatch (§4.4) | No | No | No |

The **working day** runs from the start of the first planned unit (or the moment planning finishes, if earlier) to the end of the last planned unit, unless the user ends the day early.

## 4.2 Work units

```json
{
  "id": "uuid",
  "plan_id": "uuid",
  "position": 2,
  "title": "Related work section",
  "goal": "Write the related-work paragraphs for the first 3 papers",
  "first_step": "Open paper.tex at \\section{Related Work} and write one sentence on Smith 2024",
  "kind": "deep",
  "planned_start": "2026-12-16T10:00:00-08:00",
  "planned_minutes": 50,
  "break_minutes": 10,
  "estimated_units": 1,
  "allowed_apps": [],
  "status": "planned",
  "actual_start": null,
  "actual_end": null,
  "checkin": null,
  "checkin_note": null,
  "calendar_event_id": null
}
```

- `kind`: `deep` (default 50 min work / 10 min break) or `shallow` (default 25 / 5). Both configurable.
- `status`: `planned`, `active`, `done`, `partial`, `not_done`, `skipped`, `missed`.
- `checkin`: `done`, `partly`, `not` (set at unit end).
- `allowed_apps`: per-unit exceptions declared at planning time, such as "this unit needs Chrome" (§7.3).
- The active unit's `goal` and `first_step` are the goal context for classification, cards, and roasts. They replace v1's single daily primary goal.

## 4.3 Unit lifecycle

1. **Call.** At `planned_start`, the buddy speaks ("Unit 3: related work. Starting now.") and a notification fires. The call shows `Start`, `Push 15 min`, `Skip` (skip requires a one-line reason).
2. **Escalation if ignored.** No response after 2 minutes: persistent card. After 5 minutes: the unit auto-starts (the user can still skip).
3. **Running.** Timer visible in the buddy window. Enforcement as §4.1. Timelapse records (§11).
4. **End.** At `planned_minutes`, the check-in card asks "Did you do it?" with `Done` / `Partly` / `Not really` and an optional one-line note. The user may also extend by 10 minutes, at most twice, if they are mid-flow.
5. **Break.** After check-in, the break starts (§8).
6. **Missed / overrun units** are rescheduled into the remaining day without judgement. The planner (§6.5) re-flows the rest of the plan when asked, or automatically when a unit is skipped.

On-demand units: a global hotkey starts an ad-hoc unit with a one-line goal and default length, even with no plan.

## 4.4 Escape hatches

- **Pause:** requires a typed reason, lasts at most 30 minutes, and appears prominently in the timeline and dashboard. Everything stops during pause.
- **End day:** ends the working day early after a check-in for the active unit.
- Force Quit always works. Overlays never block system shortcuts or Activity Monitor.

---

# 5. Monitoring signals

Carried over from v1, with these changes:

- **Metadata sampling** (every ~10 s, plus on every app activation and Vivaldi tab change): foreground app, bundle ID, PID, window title (Accessibility), Vivaldi tab URL/domain/title/tab ID, input idle seconds. App activation must be event-driven via `NSWorkspace.didActivateApplicationNotification`, not only sampled, so OS-level blocking reacts in under a second.
- **Last on-task context.** Whenever an observation during a unit classifies as `on_task`, store it as the unit's `last_on_task_context`: app bundle ID, window title, Vivaldi tab ID and URL if relevant, timestamp. This powers "where you left off" and "Back to it" (§7.5).
- **Screenshots for classification** stay in memory and go only to the local vision model (§10).
- **Timelapse frames** are a separate pipeline (§11) and are written to disk.
- Heartbeats every 30 s and gap inference on relaunch stay as in v1.

---

# 6. Morning planning

## 6.1 Trigger

- The first unlock or wake of the day after a configurable `day_start` (default 06:00) opens the planning window.
- If dismissed, the buddy asks again every 20 minutes until a plan exists or the user picks "No work today".
- Planning can be reopened at any time to re-plan the rest of the day.

## 6.2 Flow (capped at 5 minutes, with a visible timer)

1. **Calendar context.** Read today's events from macOS Calendar (EventKit). Events not created by BodyDouble become `gap` blocks.
2. **Brain dump.** One free-text box. "What needs to happen today?"
3. **Proposal.** The planning model (§12) returns units: concrete goal, first step, kind, estimated units, and suggested order. It must push back on vague items by rewriting them concretely ("work on paper" → "Draft Methods §2.1: data collection, 3 paragraphs").
4. **Edit.** The user reorders, edits text, changes kind or length, deletes, or adds units. Max units per day: configurable, default 8.
5. **Schedule.** Units are packed into free time from now (or `day_start`) around calendar events, each followed by its break.
6. **Commit.** Units are written to the chosen calendar (§6.6). The day state becomes `gap` until the first unit is called.

## 6.3 Estimate calibration

Record `estimated_units` vs actual (units consumed, check-in result) per unit `kind`. After 10 or more completed units, compute a per-kind multiplier and show it during planning: "You usually need 1.4× what you plan for deep work." Offer to pad automatically.

## 6.4 Planning-as-procrastination guard

- The 5-minute timer is visible. At 5 minutes, the buddy says "good enough, start unit 1".
- Planning is blocked from adding units beyond the daily cap.

## 6.5 Re-planning

"Re-plan the rest of today" sends the remaining units, completed check-ins, and current time to the planning model, which returns a new schedule for the rest of the day. The user confirms before anything changes.

## 6.6 Calendar

- Use **EventKit**, not the Google Calendar API. The user adds their Google account in macOS System Settings → Internet Accounts. BodyDouble writes to whichever calendar the user selects in Settings, and macOS syncs it to Google. No OAuth and no network code in BodyDouble.
- Unit events: title `🎯 <unit title>`, notes containing the goal and first step, and a `bodydouble://unit/<id>` URL.
- Re-planning updates or deletes BodyDouble-created events only. It never touches other events.
- Requires the Calendars permission (full access).

---

# 7. Feed blocking and the reminder card

This is the core of the product.

## 7.1 Feed rules

New rule flag: `instant_block = true`. A rule with this flag is a **feed rule**. Default feed rules (editable in Settings → Blocklist):

```text
reddit.com          (exact_or_subdomain)
news.ycombinator.com (exact_or_subdomain)
x.com               (exact_or_subdomain)
twitter.com         (exact_or_subdomain)
```

The Blocklist settings page lets the user add, remove, and disable feed rules, and shows recent attempts per rule. When the app sees a new domain repeatedly visited during drift (cycling between it and existing feed sites), it suggests adding it.

## 7.2 Layer 1: Vivaldi extension (fastest)

The extension holds the current feed rules and enforcement state locally (`chrome.storage.local`), so it keeps enforcing if the app or native host restarts.

- On `chrome.webNavigation.onBeforeNavigate` (main frame) and on `chrome.tabs.onUpdated` with a URL change (single-page-app navigation), if enforcement is active and the URL matches a feed rule: close the tab immediately with `chrome.tabs.remove`.
- When enforcement turns on, sweep all open tabs and close any that match.
- **Read-after list.** If the closed URL is a specific item rather than a feed listing, save it to the read-after list before closing. Feed listings are: the site root, and paths matching configurable listing patterns (defaults: `/`, `/r/<name>/?`, `/news`, `/newest`, `/front`, `/home`, `/explore`, `/notifications`). Everything else (for example `/r/x/comments/...`, `/item?id=...`, `/<user>/status/...`) is an item and gets saved.
- After closing, send `navigation_blocked` to the app, which shows the reminder card (§7.5).
- Private windows: the setup docs must tell the user to enable the extension in private windows. Detection still falls back to Layer 3 if they don't.
- If the app has not sent a state update for longer than the `enforcement_until` time, the extension stops enforcing (fail-open after the working day, fail-closed during it).

## 7.3 Layer 2: other browsers (OS level)

Every browser except Vivaldi is **off-limits** in day states `unit` and `break`.

Default off-limits bundle IDs (editable):

```text
com.apple.Safari, com.apple.SafariTechnologyPreview,
com.google.Chrome, com.google.Chrome.canary, com.google.Chrome.beta,
company.thebrowser.Browser (Arc), company.thebrowser.dia,
com.brave.Browser, com.microsoft.edgemac, org.mozilla.firefox,
org.mozilla.firefoxdeveloperedition, com.operasoftware.Opera,
app.zen-browser.zen, org.chromium.Chromium
```

Behavior on activation (event-driven, target under 1 second):

1. First activation in a unit: hide the app (`NSRunningApplication.hide()`) and show the reminder card with "Vivaldi only during units".
2. Second and later activations in the same unit: request normal termination of the app, then show the card. No force termination.
3. A unit's `allowed_apps` overrides this for that unit only.

## 7.4 Layer 3: titles and local vision (backstop)

- **Title rules.** `TITLE_KEYWORD_BLACKLIST` rules with `instant_block` match window titles of any non-Vivaldi app (catches desktop wrappers and other browsers with a per-unit exception). On match: hide the app and show the card.
- **Local vision classifier.** Runs on the existing sidecar/local OpenAI-compatible server (§10). Used during units for apps and pages not covered by rules. If it classifies the screen as a feed or entertainment with confidence ≥ 0.9, or two consecutive results ≥ 0.8, hide the foreground app (or close the Vivaldi tab if it is the active tab) and show the card.

## 7.5 Reminder card

A floating, non-modal panel centered on the active display. It must appear within 300 ms of the trigger with fallback text, then swap in the generated roast when it arrives.

Contents:

- **Unit goal** (large) and first step.
- **Where you left off:** from `last_on_task_context`, for example "VS Code — paper.tex (2 min ago)" or "Vivaldi — Overleaf: Related Work".
- **Roast line** (§12.2).
- **`Back to it`** (primary, default button, Return key): activates the last on-task app, raises the matching window by title via Accessibility, and for a Vivaldi tab sends `activate_tab` to the extension.
- **`Something's blocking me`**: opens the blocker flow (§7.6) immediately.
- Strike count for this unit, in small text.

The card closes on `Back to it`, on Escape (which counts as dismissed, not returned), or when an on-task observation arrives.

## 7.6 Strikes and the blocker flow

- A **strike** is any feed block or off-limits browser event during a unit. Strikes reset at each unit start.
- Strikes 1–2: roast card.
- Strike 3 and later: the card changes to the blocker card: "This bit is hard, isn't it? What's blocking you?"
  - Quick chips: `Unclear what to do`, `Too big`, `Boring`, `Anxious about it`, `Tired`, plus a one-line text field.
  - The chat model (§12) returns one smaller concrete next step, and optionally a proposed rewrite of the unit goal. The rewrite requires the user's confirmation.
  - `Tired` offers to end the unit early and start the break.
- Each strike is stored as an intervention with surface `block_card` or `blocker_card`.

## 7.7 Off-goal, non-feed drift

Activities that are not feeds but don't serve the unit goal (YouTube, unrelated docs, shopping) keep the v1 general-distraction path, retimed: buddy nudge at 60 s, reminder card at 3 min, then card repeats every 3 min. Never closed automatically. Productive-but-off-task keeps v1's gentle 5-minute nudge.

## 7.8 v1 hard-distraction ladder

The v1 game/porn escalation ladder (notification → overlay → modal → terminate/close after 7 minutes) stays in code and is still used for game rules. It is not the focus of v2 work. Feed rules never use it.

---

# 8. Breaks

Breaks are restful and **away from the screen**. Breaks with no ending are the failure mode this product exists to prevent.

- **Break overlay.** When a break starts, a full-screen, calm, dimmed overlay covers every display with a large countdown and a short suggestion (stand up, water, window, stretch). No feed access.
- **DM exception.** The overlay has one button: `Reply to a message`. It lowers the overlay for 2 minutes and allows only messaging apps and domains (defaults: WeChat `com.tencent.xinWeChat`, Messenger desktop app, `messenger.com`, `facebook.com/messages` in Vivaldi; editable). Anything else foregrounded during the exception brings the overlay back.
- **Feed rules and other-browser rules stay active during breaks.**
- **Return call.** At break end, the overlay changes to "Unit N: <title>. Ready?" with the buddy calling it, then the unit lifecycle (§4.3) starts.
- Break length comes from the unit (`break_minutes`). The user may end a break early (counts as normal) but may not extend it without a typed reason.
- Lunch and long breaks are planned as `gap` blocks, not breaks.

---

# 9. Presence: buddy and agent panel

## 9.1 2D buddy

- A small, always-on-top, draggable, borderless window (default bottom-right). 2D only: SwiftUI shapes, sprite sheets, or Lottie-style vector animation. No SceneKit.
- States, each with its own idle animation:

```text
working      (unit active, user on task: buddy "types" alongside)
watching     (unit active, user idle or ambiguous)
noticed      (drift detected: buddy looks at the user)
cheering     (user came back after a card; quick celebration)
break        (buddy also on break: stretching, drinking water)
calling      (unit start / break end call)
sleeping     (day state off)
```

- **Speech bubble:** all unit calls, nudges, and short roasts can be delivered through the bubble in addition to cards. Optional text-to-speech for calls (macOS `AVSpeechSynthesizer`), off by default.
- Shows the current unit title and remaining time under the character.
- Novelty: the buddy's lines come from the roast/text model with context, never a fixed small set. The character may have simple unlockable variations later (§17).
- The existing SceneKit assistant viewer, Mixamo import, and VRM probe are removed or left unused (§16).

## 9.2 Agent panel

Shows Claude Code sessions working alongside the user. Seeing work happen is part of the body-double effect, and an agent waiting on review is real accountability.

- **Source:** Claude Code hooks. A small script `scripts/claude-code-hook.sh` is registered for the hook events `SessionStart`, `UserPromptSubmit`, `Stop`, `Notification`, and `SessionEnd`. It writes one JSON line per event to the app over the existing Unix socket (or appends to `~/Library/Application Support/BodyDouble/agents.jsonl` if the app is down).
- **Session state** derived from events: `working` (after `UserPromptSubmit` until `Stop`), `waiting_for_you` (after `Stop` or `Notification`), `idle` (no event for 30 min), `ended`.
- **Display:** a collapsible panel attached to the buddy window. One row per session: project folder name, state dot, time in state.
- **Use in copy:** roasts and calls may reference agent state ("2 agents are waiting on you, and you're on Hacker News").
- `docs/setup.md` documents the hook configuration in `~/.claude/settings.json`.

---

# 10. Classification

v1's decision order, rule engine, precedence, and confidence policy stay, with these changes:

1. Determine day state (§4.1). If `off` or `paused`, record metadata only.
2. Feed rules (§7.1) and off-limits browsers (§7.3) are checked first and act immediately, before any other classification.
3. Then v1 rules (protected → allowlist → blacklist → keywords → heuristics).
4. Ambiguous observations during a unit go to the **local** vision model. Its prompt gets the active unit's `goal` and `first_step` instead of the daily goal.
5. Goal relevance is judged against the active unit, not a daily goal.
6. Text-only goal-relevance judgement may use the local model or the Claude API with text metadata only (app, title, domain, unit goal). Screenshots never leave the machine.

Classification output schema, validation, retry-once-then-uncertain, and stale-result suppression stay as in v1.

---

# 11. Timelapse

- **Per unit.** Recording starts at unit start and stops at unit end. Recording pauses during breaks, pauses, and gaps.
- **Capture.** Every 2 s (configurable): one frame of the main display (ScreenCaptureKit, downscaled to 1280 px wide) and, if the camera is enabled, one camera frame (AVFoundation) composited as a circular picture-in-picture in a corner.
- **Encoding.** H.264 via `AVAssetWriter` at 30 fps playback, so a 50-minute unit becomes roughly 50 seconds. Files go to `~/Library/Application Support/BodyDouble/timelapse/YYYY-MM-DD/<unit-id>.mp4`.
- **Drift markers.** Every card, strike, and return is stored with its timestamp. The player draws red ticks on the scrubber at strikes and green ticks at returns.
- **Retention.** Delete recordings older than N days (default 30).
- **Daily reel.** The dashboard can play all of today's units back to back.
- **Camera presence (later).** The camera feed can later answer "is the user at the desk?" for break enforcement. Not in the MVP.
- Camera is optional and toggleable. Requires the Camera permission.

---

# 12. Text AI (Claude API)

## 12.1 Provider

- Text features call the **Claude Messages API** over HTTPS from Swift. There is no official Swift SDK, so use `URLSession` against `POST https://api.anthropic.com/v1/messages` with a thin typed client.
- **Credentials:** `ANTHROPIC_API_KEY` from the environment or the macOS Keychain (Settings → Models → API key).
- **Model:** default `claude-opus-5-5` for every feature, configurable per feature in Settings.
  - Opus 5.5 cannot disable thinking. Control latency with `output_config.effort`: `low` for roasts and buddy lines, `medium` for blocker responses and chat, `high` for planning and re-planning.
  - Enable the server-side refusal fallback (`anthropic-beta: server-side-fallback-2026-07-01` with `"fallbacks": "default"`). Check `stop_reason` before reading content.
- **Structured output:** use `output_config.format` with a JSON schema for every feature that returns structured data (planning, roasts, blocker responses, summaries). No assistant prefill (rejected by current models).
- **Fallbacks:** every feature has a deterministic fallback (templates, or "planning unavailable, enter units manually"). The card never waits for the network.
- The existing local text-model path (`openai-compatible` sidecar) remains a selectable provider for offline use.

## 12.2 Roasts

Input:

```json
{
  "unit_goal": "Write the related-work paragraphs for the first 3 papers",
  "first_step": "Open paper.tex ...",
  "minutes_into_unit": 22,
  "minutes_left": 28,
  "strike_number": 2,
  "attempted": "news.ycombinator.com",
  "time_of_day": "16:12",
  "units_done_today": 2,
  "units_planned_today": 6,
  "agents_waiting": 2,
  "roast_intensity": 2,
  "coaching_prompt": "...",
  "recent_lines_to_avoid": ["..."]
}
```

Output (same schema as v1 `InterventionMessage`): `title` ≤ 60 chars, `message` ≤ 200 chars, `suggested_next_action` ≤ 160 chars. No URLs, no markdown.

- `roast_intensity` 1–3 (Settings). The user likes being roasted. Level 3 allows founder-ego jabs ("this is why you're not a billionaire founder yet").
- Must reference specifics (unit goal, time, strike number, agents) so lines never repeat. Keep the last 20 lines in `recent_lines_to_avoid`.
- Pre-generate: when a unit starts, request 3 roasts for that unit in the background, so a strike shows a model-written line instantly. Regenerate as they are used.
- Fallback template bank: at least 20 templates with slots for goal, site, minutes, strike number.

## 12.3 Blocker responses

Input: unit goal, first step, chip and/or text, minutes into unit, strikes, last on-task context. Output: `next_step` (≤ 160 chars), `encouragement` (≤ 160 chars), optional `proposed_goal_rewrite`. Tone: warm and practical, no roasting.

## 12.4 Planning

Input: brain dump, today's calendar events, current time, `day_start`/end preferences, estimate multipliers, unit defaults. Output: ordered list of units (`title`, `goal`, `first_step`, `kind`, `estimated_units`) plus `questions` (at most 2) when something is too vague to make concrete.

## 12.5 Chat and summaries

v1 chat (grounded read tools, confirmation-gated write proposals) and daily/weekly summaries stay, moved to the Claude API provider. New read tools: `get_today_plan()`, `get_unit(id)`, `get_strikes(range)`, `get_estimate_accuracy(range)`. New write proposals: `propose_unit_change(...)`, `propose_replan(...)`, `propose_blocklist_rule(...)`.

---

# 13. Return-to-task and metrics

- **Time to return** (headline metric): seconds from a reminder card appearing to the first `on_task` observation in the unit context. Stored per strike.
- The v1 15-minute return verification stays as "subsequent focus" for the dashboard.

## 13.1 Dashboard (Today)

- Units: planned, done, partly, not done, skipped (with titles and check-in notes).
- Focused minutes inside units.
- **Median time to return**, with a trend vs the last 7 days.
- Strikes: count, by site or app, by hour.
- Estimate accuracy by unit kind.
- Read-after list (safe to open once the day is over).
- Timelapse reel with drift markers.
- Generated daily summary.

## 13.2 Week

Units done/planned per day, median time to return per day, strikes per day, top attempted sites, estimate multiplier trend, weekly summary.

The v1 productivity score stays available but is no longer the headline. Language stays non-causal ("cards were followed by a return within 60 s in 9 of 12 strikes").

---

# 14. Native messaging protocol changes

Existing messages (`active_tab_changed`, `close_tab`, `close_tab_result`) stay. New messages, protocol version stays 1 with additive types:

App → extension:

```json
{
  "type": "enforcement_state",
  "protocol_version": 1,
  "active": true,
  "day_state": "unit",
  "enforcement_until": "2026-12-16T18:30:00-08:00",
  "feed_rules": [{ "id": "uuid", "pattern": "reddit.com", "match_mode": "exact_or_subdomain" }],
  "listing_patterns": ["/", "/r/[^/]+/?", "/news", "/newest", "/home", "/explore"],
  "allowed_domains": ["messenger.com"]
}
```

```json
{ "type": "activate_tab", "protocol_version": 1, "command_id": "uuid", "tab_id": 123, "window_id": 42 }
```

Extension → app:

```json
{
  "type": "navigation_blocked",
  "protocol_version": 1,
  "timestamp": "ISO-8601",
  "tab_id": 123,
  "window_id": 42,
  "url": "https://news.ycombinator.com/item?id=1",
  "domain": "news.ycombinator.com",
  "rule_id": "uuid",
  "saved_to_read_after": true,
  "incognito": false
}
```

```json
{ "type": "activate_tab_result", "protocol_version": 1, "command_id": "uuid", "success": true, "error": null }
```

The extension sends `hello` with its version on connect. The app replies with `enforcement_state`. The app re-sends `enforcement_state` on every day-state change and rule change.

Manifest permission additions: `webNavigation`, `storage`.

---

# 15. Data model changes

New tables (SQLite, versioned migrations, as v1):

```text
daily_plans          id, date, brain_dump, created_at, committed_at, ended_at, end_reason
work_units           (fields in §4.2) + last_on_task_context JSON, strikes INTEGER
breaks               id, unit_id, started_at, planned_end, ended_at, ended_early, dm_exceptions INTEGER
strikes              id, unit_id, at, source (extension|browser_app|title|vision), target (domain or bundle id),
                     rule_id, card_shown_at, returned_at, time_to_return_seconds, outcome (returned|dismissed|blocker)
blocker_responses    id, strike_id, chip, text, next_step, encouragement, proposed_goal_rewrite, accepted
read_after           id, url, title, domain, saved_at, opened_at
timelapse_recordings id, unit_id, path, started_at, ended_at, frame_interval_s, has_camera, deleted_at
agent_sessions       id, session_id, project_path, state, state_since, last_event_at
day_state_log        id, at, state, reason
pauses               id, started_at, ended_at, reason
```

Changes:

- `rules`: add `instant_block BOOLEAN DEFAULT 0`.
- `activity_events`: add `unit_id`, `day_state`.
- `interventions`: add `unit_id`, `strike_id`; new surfaces `block_card`, `blocker_card`, `unit_call`, `checkin`, `break_overlay`, `buddy_bubble`.
- `goals`: keep for v1 compatibility. New code reads unit goals.

---

# 16. Removals and deferrals from v1

Remove from the build (keep in git history):

- SceneKit assistant viewer, Mixamo import, and the VRM asset probe (`AssistantViewer.swift`, `VRMAssetProbe.swift` and its tests).
- Transformers (PyTorch) inference backend and its benchmark work. Keep MLX and the local OpenAI-compatible server path.

Defer indefinitely:

- Developer ID signing, notarization, stapling.
- GRDB migration (the hand-written SQLite store is fine).

Keep but deprioritize:

- Games/porn escalation ladder and app termination policy (reused by §7.3 for browsers, with normal termination only).
- v1 productivity score with LLM adjustment.

---

# 17. Later (post-MVP)

- **Gamification** designed against novelty decay: rewards for fast returns rather than unbroken streaks, buddy variations that unlock with focused time, "seasons" that change mechanics every few weeks.
- **Stuck detection:** in a unit, if input stalls for N minutes on a work document (not reading), or the user oscillates between windows without producing input, the buddy asks the blocker question proactively.
- **Camera presence** for break enforcement ("you're still at the desk").
- **Hosts-file or PF-based blocking** of feed domains during the working day as a last layer against unknown browsers.
- **Ambient mode:** outside a plan, detect feed cycling and offer to start a 15-minute unit.

---

# 18. Reliability

v1 requirements stay: monitoring continues if the extension disconnects, the vision model crashes, a model response is invalid, capture fails, a permission is revoked, notifications are off, or the database is busy. Additional:

- Claude API failure or timeout never delays a card or call. Fallback text is shown first.
- The extension enforces from cached state while the app is unreachable (§7.2).
- Timelapse failure never affects enforcement.
- EventKit failure leaves the plan intact locally and shows a warning.

Required permissions: Accessibility, Screen Recording, Notifications, Calendars, Camera (optional). The Automation (Apple Events) permission is not required.

---

# 19. Testing

- **Unit tests** (deterministic, with mock clocks):
  - day-state transitions
  - unit lifecycle (call, push, skip, auto-start, end, extend)
  - strike counting and reset
  - blocker threshold
  - listing-vs-item URL classification
  - off-limits browser policy (hide, then terminate, per-unit exceptions)
  - break DM exception
  - time-to-return calculation
  - estimate multiplier
  - plan packing around calendar events
- **Extension tests** (`node --test`):
  - rule matching
  - listing patterns
  - enforcement-state caching and `enforcement_until` expiry
  - read-after saving
  - sweep on activation
- **Integration:** native-host round trip for `enforcement_state`, `navigation_blocked`, `activate_tab`.
- **Manual end-to-end:** the §2 scenario with shortened durations (2-minute units, 1-minute breaks) via a developer setting.

---

# 20. Coding-agent directive

Build in the phase order in `PLAN.md`. Ship the feed-blocking loop (§7) first, because it is useful on its own before planning exists: until units exist, treat "monitoring on with a goal set" as `unit` state. Keep all policy deterministic and test it with mock clocks. Do not let model output close tabs, quit apps, change settings, or write to the database. Do not add features outside this document without asking.
