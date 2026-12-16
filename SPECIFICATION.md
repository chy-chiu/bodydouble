# BodyDouble: Coding-Agent Project Specification

**Working name:** BodyDouble  
**Alternative name:** Lifecoach  
**Platform:** macOS on Apple Silicon  
**Initial target:** Personal-use MVP  
**Primary machine:** M4 Max, 48 GB unified memory  
**Inference:** Entirely local  
**UI:** Native menu-bar utility with dashboard, chat, settings, and intervention overlays

---

# 1. Product objective

Build a local macOS application that monitors computer activity during configured work periods, determines whether the user is working toward declared daily goals, intervenes when sustained distraction is detected, and measures whether the intervention caused a return to focused work.

The primary end-to-end loop is:

1. The user enters one primary daily goal and optional secondary goals.
2. The application monitors foreground applications, browser activity, idle state, and periodic screenshots.
3. Deterministic rules and local visual/language models classify activity.
4. When distraction is detected, the application sends a firm personalized intervention.
5. If distraction continues, the application escalates through increasingly intrusive UI.
6. At the final escalation stage, it may terminate a known game or close the exact offending Vivaldi tab.
7. It determines whether the user returned to goal-related work for at least 15 minutes.
8. It stores structured activity and intervention history locally.
9. It presents daily and weekly summaries and supports grounded local chat over the history.

The application is intended to address avoidance behaviors such as video games, porn, manga, social media, and unrelated browsing during work periods.

---

# 2. MVP success criterion

The MVP is complete when this scenario works reliably:

> During an enabled work period, the user enters a concrete work goal, opens a known game or blacklisted website, receives an immediate personalized intervention, continues despite escalation, has the game terminated or browser tab closed, returns to goal-related work, and later sees the complete episode and outcome in the dashboard.

The MVP does not need to demonstrate clinical efficacy or long-term habit change.

---

# 3. Non-goals

Do not implement the following in v1:

- Reinforcement learning or contextual bandits.
- Model fine-tuning.
- Cloud inference.
- Cloud accounts or synchronization.
- Analytics or telemetry.
- Calendar, phone, wearable, microphone, or camera integration.
- Keystroke contents or clipboard capture.
- Network-level website blocking.
- Browsers other than Vivaldi.
- Screenshot retention.
- Anti-uninstall behavior.
- Respawning after Force Quit.
- Resistance to Activity Monitor or system termination.
- Sophisticated psychiatric diagnosis.
- Complex break planning.
- Commercial distribution, App Store packaging, or notarization.
- General-purpose autonomous agent behavior.
- Automatic persistent memory changes without user confirmation.
- Rapid flashing or strobing interventions.

Do not expand the scope unless necessary for the primary loop.

---

# 4. Core requirements

## 4.1 Privacy and locality

All runtime processing must occur locally.

The application must:

- make no telemetry calls;
- use no remote APIs;
- require no account;
- store all data locally;
- process screenshots only in memory;
- never write screenshots to disk, caches, logs, crash reports, or databases;
- avoid logging raw IPC payloads containing images;
- use the network only during an explicit model-download/setup workflow;
- run model inference in offline mode after setup.

Persisted data may include:

- timestamps;
- foreground application identifiers;
- window titles, unless protected;
- browser URLs/domains/titles, unless protected;
- classifications;
- confidence values;
- textual model rationales;
- goals;
- rules;
- intervention messages;
- chat logs;
- corrections;
- episode outcomes;
- summaries.

Use local files with user-only permissions. Database encryption is desirable but not required for the personal MVP.

## 4.2 Required macOS permissions

The onboarding flow must explain and request:

- Screen Recording;
- Accessibility;
- Notifications;
- Launch at Login, where applicable.

The application cannot bypass macOS permission prompts. If a permission is missing, show its status and provide a button that opens the relevant System Settings pane.

## 4.3 Monitoring schedule

Support multiple recurring work windows per weekday.

Example:

```text
Monday–Friday:
09:00–12:30
13:30–18:00
```

The user may also manually enable or pause monitoring.

Rules:

- At the beginning of a work period, prompt repeatedly until a primary goal is entered.
- Hard distractions such as known games and porn remain detectable while awaiting a goal.
- Goal relevance classification is limited until a goal is supplied.
- Pause and break are the same mechanism in v1.
- Paused time is recorded.
- Force Quit remains possible.
- On relaunch, infer and display monitoring gaps from heartbeat timestamps.
- When a scheduled period ends, stop interventions unless monitoring was manually extended.

---

# 5. Goals

Each local calendar day may have:

- exactly one primary goal;
- zero or more secondary goals;
- optional acceptable supporting activities;
- manual completion status.

Example:

```json
{
  "primary_goal": "Finish the first draft of the Methods section",
  "secondary_goals": [
    "Run the baseline experiment",
    "Reply to the collaborator"
  ],
  "acceptable_supporting_activities": [
    "Read relevant papers",
    "Edit figures",
    "Use the terminal to run experiments"
  ]
}
```

Goal requirements:

- The primary goal must be non-empty.
- The app may ask the local LLM to make a vague goal more concrete.
- The user may retain the vague goal if desired.
- Goal completion is manually confirmed.
- Chat may propose updating or completing a goal, but persistent changes require confirmation.
- Goals are editable during the day.
- Historical events preserve the goal context active when they occurred.

---

# 6. Activity taxonomy

Use two dimensions: state and category.

## 6.1 Activity state

```swift
enum ActivityState {
    case onTask
    case productiveOffTask
    case distracted
    case breakTime
    case idle
    case uncertain
    case protected
}
```

Definitions:

- `onTask`: directly relevant to the active daily goal.
- `productiveOffTask`: plausibly useful work but not relevant to the declared goals.
- `distracted`: entertainment, avoidance, or unrelated activity.
- `breakTime`: monitoring explicitly paused.
- `idle`: no meaningful input for the configured idle threshold.
- `uncertain`: insufficient evidence.
- `protected`: observation skipped because a protected app/domain was active.

## 6.2 Activity category

```swift
enum ActivityCategory {
    case work
    case administration
    case communication
    case game
    case porn
    case socialMedia
    case video
    case manga
    case generalBrowsing
    case system
    case other
}
```

Example result:

```json
{
  "state": "distracted",
  "category": "game",
  "confidence": 1.0,
  "goal_relevance": 0.0,
  "source": "application_rule",
  "reason": "A user-blacklisted game is foregrounded during monitoring."
}
```

---

# 7. Observation pipeline

Use a sensor cascade. Do not send every observation to the VLM.

## 7.1 Metadata sampling

Sample approximately every 10 seconds while monitoring is active:

- foreground application name;
- application bundle identifier;
- process identifier;
- foreground window title, if available;
- active Vivaldi tab URL, domain, title, and tab ID;
- keyboard/mouse idle duration;
- current monitoring and goal state;
- whether the app/tab changed since the previous sample.

Do not record:

- actual key values;
- click coordinates unless later needed;
- clipboard contents;
- audio;
- camera data.

Input activity is only used to determine idle state.

Default idle threshold:

```text
5 minutes
```

Make the threshold configurable.

## 7.2 Screenshot sampling

Capture all connected displays:

- approximately once every 60 seconds during active use;
- after an ambiguous app or tab transition;
- when checking whether distraction has ended;
- when metadata and the previous classification conflict.

Use ScreenCaptureKit.

Requirements:

- capture into memory only;
- downscale before inference;
- preserve enough resolution for page-content understanding;
- create an in-memory montage of all displays if supported by the VLM;
- never use temporary files;
- release image buffers after inference;
- do not include image bytes in logs;
- allow only one VLM job at a time;
- use a latest-observation-wins queue;
- attach observation IDs and timestamps;
- ignore a stale result if the active app/tab has materially changed.

Suggested maximum montage size:

```text
2048 pixels on the longest side
```

Make this configurable in developer settings.

## 7.3 Protected contexts

Provide configurable protected app and domain rules.

Initial protected application suggestions:

- password managers;
- Keychain Access;
- banking applications if explicitly added;
- other user-defined applications.

When a protected context is foregrounded:

- do not capture a screenshot;
- do not persist window title or URL;
- record only a `protected` interval and app bundle identifier if permitted;
- do not intervene based on page content.

Explicit blacklists override protection only if the user deliberately creates a conflicting rule and confirms it.

---

# 8. Rule engine

Deterministic rules take precedence over model judgment.

## 8.1 Rule types

Support:

```text
APPLICATION_BLACKLIST
DOMAIN_BLACKLIST
URL_KEYWORD_BLACKLIST
TITLE_KEYWORD_BLACKLIST
APPLICATION_ALLOWLIST
DOMAIN_ALLOWLIST
PROTECTED_APPLICATION
PROTECTED_DOMAIN
```

Each rule contains:

```json
{
  "id": "uuid",
  "type": "DOMAIN_BLACKLIST",
  "pattern": "example.com",
  "match_mode": "exact_or_subdomain",
  "category": "porn",
  "enabled": true,
  "auto_close": true,
  "created_at": "timestamp"
}
```

Keyword matching should be case-insensitive.

Support exact, substring, and regular-expression matching where relevant. Regular expressions must be validated before saving.

## 8.2 Precedence

Apply rules in this order:

1. Explicit protected rule.
2. Exact user allowlist rule.
3. Exact user blacklist rule.
4. Application blacklist.
5. Domain/subdomain blacklist.
6. URL/title keyword blacklist.
7. General metadata heuristic.
8. VLM/LLM classification.
9. `uncertain` fallback.

If a user creates contradictory rules, show the effective precedence in the rule editor.

## 8.3 Default rules

Do not hard-code an exhaustive pornography or entertainment database into source code.

Provide:

- a small editable starter list;
- onboarding support to add applications and domains;
- discovery UI for turning a recent activity into a rule.

Games should normally be identified by bundle ID/process rule, not visual inference.

---

# 9. Vivaldi extension

Implement a Chromium Manifest V3 extension compatible with Vivaldi.

## 9.1 Extension responsibilities

The extension must:

- observe active-tab changes;
- observe navigation and title changes;
- send active tab metadata to the native application;
- retain the exact Vivaldi tab ID associated with an observation;
- receive a close-tab command;
- close only the specified tab;
- report whether closure succeeded;
- reconnect after service-worker suspension or native-host restart;
- make no external network requests.

Metadata message:

```json
{
  "type": "active_tab_changed",
  "protocol_version": 1,
  "timestamp": "ISO-8601",
  "window_id": 42,
  "tab_id": 123,
  "url": "https://example.com/path",
  "domain": "example.com",
  "title": "Page title",
  "incognito": false
}
```

Close command:

```json
{
  "type": "close_tab",
  "protocol_version": 1,
  "command_id": "uuid",
  "tab_id": 123,
  "expected_domain": "example.com"
}
```

Response:

```json
{
  "type": "close_tab_result",
  "protocol_version": 1,
  "command_id": "uuid",
  "success": true,
  "error": null
}
```

Before closing, verify that the tab still exists. If its domain has changed, do not close it unless the new domain also matches the active distraction episode.

## 9.2 Native messaging

Use Chromium Native Messaging rather than a publicly listening localhost HTTP service.

Architecture:

```text
Vivaldi extension
    ↕ Native Messaging over stdin/stdout
Native messaging relay executable
    ↕ Unix domain socket
Swift application
```

Requirements:

- extension ID must be allowlisted in the native-host manifest;
- Unix socket must live under the user’s Application Support directory;
- socket permissions must be user-only;
- use framed messages;
- support app and extension reconnects;
- validate protocol version and message schema;
- do not log full sensitive URLs unless normal event persistence is enabled.

The setup script must install the native-host manifest in the location used by Vivaldi on macOS. Because Vivaldi installation paths may vary, detect and verify the expected path during setup.

---

# 10. Classification system

## 10.1 Decision order

For each observation:

1. Determine monitoring, pause, idle, and protected state.
2. Apply deterministic rules.
3. Reuse the previous classification if context is unchanged and still fresh.
4. Use metadata heuristics.
5. Invoke the VLM for visually ambiguous content.
6. Optionally invoke the text LLM to judge goal relevance using:
   - goal context;
   - app/domain/title;
   - VLM description;
   - recent activity context.
7. Validate structured output.
8. Aggregate classifications over time.
9. Pass the result to the policy engine.

The model must not directly decide whether to terminate an app or close a tab.

## 10.2 Classification output

Use a strict schema:

```json
{
  "state": "on_task",
  "category": "work",
  "confidence": 0.91,
  "goal_relevance": 0.88,
  "reason": "The visible document is a Methods section and the daily goal is to finish the Methods draft.",
  "visible_activity_summary": "Editing a scientific manuscript in a document editor.",
  "sensitive_content_detected": false
}
```

Constraints:

- `confidence`: float from 0 to 1.
- `goal_relevance`: float from 0 to 1.
- `reason`: at most 300 characters.
- No markdown.
- No commands.
- No intervention recommendations.

Validate output against a JSON schema. If invalid:

1. retry once with an error-correction prompt;
2. if still invalid, return `uncertain`;
3. never crash the monitoring loop.

## 10.3 Confidence policy

False positives are more costly than false negatives.

Default thresholds:

```text
Deterministic exact blacklist: 1.00
VLM high-confidence distraction: >= 0.90
General VLM distraction: >= 0.80 with repeated confirmation
On-task classification: >= 0.70
Below threshold: uncertain
```

For VLM-only porn/game detection, require either:

- one classification at confidence `>= 0.95`; or
- two positive observations within 45 seconds at confidence `>= 0.85`.

For general browsing distraction, require sustained evidence for at least 60 seconds.

---

# 11. Distraction episodes

Create an episode when distraction becomes confirmed.

Episode fields:

```json
{
  "id": "uuid",
  "started_at": "timestamp",
  "confirmed_at": "timestamp",
  "ended_at": null,
  "state": "active",
  "category": "game",
  "trigger_source": "application_rule",
  "app_bundle_id": "com.example.game",
  "browser_tab_id": null,
  "domain": null,
  "highest_intervention_stage": 0,
  "time_to_return_seconds": null,
  "subsequent_focus_duration_seconds": null,
  "outcome": null
}
```

Episode outcomes:

```text
returned_to_task
still_distracted
took_break
classification_corrected
app_or_tab_closed
monitoring_stopped
unknown
```

If a terminated game or closed domain is reopened during the same unresolved episode, immediately resume at the highest reached escalation stage.

An episode ends when:

- a successful 15-minute return is verified;
- the user marks the classification incorrect;
- monitoring is paused or stopped;
- the work period ends;
- the episode times out after a configurable long interval;
- the outcome becomes otherwise known.

---

# 12. Intervention policy

Policy logic must be deterministic application code. The LLM generates wording only.

## 12.1 Games and porn

For high-confidence game or porn activity:

| Time from confirmed distraction | Action |
|---:|---|
| 0 minutes | Firm notification |
| 1 minute | Stronger notification |
| 3 minutes | Persistent visual overlay |
| 5 minutes | Modal intervention with chat option |
| 7 minutes | Terminate game or close exact blacklisted Vivaldi tab |

## 12.2 General distraction

| Sustained duration | Action |
|---:|---|
| 60–90 seconds | Firm notification |
| 3 minutes | Stronger intervention |
| 5 minutes | Persistent overlay |
| 8 minutes | Modal/chat intervention |

General browsing must not be closed automatically unless an explicit blacklist rule matched.

## 12.3 Productive but off-task

After five sustained minutes, display a gentle notification:

> This looks productive, but it does not appear connected to today’s primary goal. Continue intentionally or return to the goal?

Never automatically close productive applications.

## 12.4 Modal choices

Provide:

```text
Return to goal
Take tracked break
This classification is wrong
Talk it through
```

Behavior:

- `Return to goal`: dismiss the modal and begin observing for actual return.
- `Take tracked break`: pause monitoring and record a break.
- `This classification is wrong`: open correction UI and end the episode as corrected.
- `Talk it through`: open the chat interface with the episode context.

A button click is not itself evidence of successful return.

## 12.5 Visual escalation

Allowed:

- standard macOS notification;
- persistent notification where feasible;
- Dock bounce;
- static red/orange border around each display;
- dimming overlay;
- slow non-flashing visual pulse;
- persistent modal.

Forbidden:

- rapid flashing;
- strobing;
- rapidly alternating luminance;
- seizure-risk visual patterns.

Overlays must not prevent Force Quit, system shortcuts, or access to Activity Monitor.

## 12.6 Automatic app termination

Only terminate applications covered by an explicit application blacklist rule with `auto_close = true`.

At the termination stage:

1. Verify the same bundle ID/process remains active.
2. Request normal termination.
3. Wait a short period, such as three seconds.
4. If still running and the rule permits forced termination, call forced termination.
5. Record the result.
6. Never terminate the BodyDouble app, Finder, System Settings, terminal applications, IDEs, document editors, or unspecified software.

The user accepts potential game-state loss, but automatic termination must remain explicitly rule-driven.

## 12.7 Automatic browser-tab closure

Only close a tab if:

- the active episode came from an explicit blacklist match;
- the stored tab ID still exists;
- the tab still matches the expected domain/rule;
- `auto_close = true`.

Never terminate the entire Vivaldi application in v1.

---

# 13. Intervention text generation

## 13.1 Personalization settings

Provide an editable coaching prompt:

```text
Be supportive but firm. Call out avoidance directly. Do not over-explain.
Prefer a concrete next action. You may explicitly mention porn, wanking,
games, anxiety, overwhelm, or cheap dopamine.
```

Also support editable example messages.

The user may customize this without a prohibited-topic list in v1.

## 13.2 Generation input

```json
{
  "primary_goal": "Finish the Methods draft",
  "secondary_goals": [],
  "detected_activity": "League of Legends",
  "category": "game",
  "episode_duration_seconds": 185,
  "intervention_stage": 3,
  "recent_activity": [
    "Edited manuscript for 12 minutes",
    "Opened League of Legends"
  ],
  "coaching_prompt": "...",
  "example_messages": [
    "This is avoidance. Close it before five minutes becomes two hours.",
    "You do not need to feel ready. Do the smallest next step."
  ],
  "recent_interventions_to_avoid_repeating": []
}
```

## 13.3 Output schema

```json
{
  "title": "Stop avoiding it",
  "message": "League is postponing the anxiety, not solving it. Close it and write one bad Methods paragraph.",
  "suggested_next_action": "Open the Methods document and write one paragraph."
}
```

Limits:

- title: at most 60 characters;
- message: at most 300 characters;
- next action: at most 160 characters;
- no markdown;
- no URLs;
- no fabricated facts;
- no operational commands.

If generation fails or exceeds the latency budget, use a deterministic fallback template.

The generated message must never control escalation or application termination.

---

# 14. Return-to-task verification

A return is successful when:

1. goal-relevant activity begins within five minutes of an intervention; and
2. at least 12 of the next 15 one-minute intervals are classified `onTask`; and
3. no game or porn activity occurs during that interval.

Rules:

- idle intervals do not count as on-task;
- brief system navigation does not reset progress;
- uncertain intervals count neither positively nor negatively unless they dominate;
- a renewed hard distraction returns the episode to escalation;
- store time to initial return;
- continue measuring the subsequent focus duration beyond 15 minutes.

Fields:

```text
time_to_return_seconds
verified_return_at
subsequent_focus_duration_seconds
return_confidence
```

---

# 15. Local chat

## 15.1 Supported capabilities

Chat may:

- discuss current goals;
- break overwhelming work into a smaller next action;
- explain why an intervention happened;
- inspect activity history;
- summarize distraction patterns;
- inspect intervention outcomes;
- propose goal changes;
- propose new rules;
- propose personalization changes;
- generate daily or weekly reflections.

Chat must request explicit confirmation before:

- changing persistent goals;
- marking a goal complete;
- adding or removing rules;
- changing schedules;
- changing coaching settings;
- deleting data.

## 15.2 Grounding tools

Do not place the entire database directly into the prompt. Implement structured local tools:

```text
get_current_goals()
get_today_summary()
get_activity_between(start, end)
get_recent_distraction_episodes(limit)
get_intervention_outcomes(range)
get_rules()
propose_goal_update(...)
propose_rule(...)
```

Read-only tools may execute automatically. Write tools return a proposal requiring UI confirmation.

## 15.3 Psychological language

The chat model may discuss behavioral patterns but must distinguish observations from hypotheses.

Good:

> You opened League three times shortly after switching to the Results document. That may indicate avoidance around that task.

Avoid presenting an unverifiable causal claim as fact.

## 15.4 Chat retention

Store chat sessions and messages indefinitely until manually deleted.

Each message stores:

- timestamp;
- role;
- text;
- related episode ID, if any;
- related goal ID, if any;
- tool calls and results;
- model identifier.

---

# 16. Dashboard and reporting

## 16.1 Daily dashboard

Show:

- primary and secondary goals;
- goal completion;
- on-task time;
- productive-off-task time;
- distracted time;
- idle time;
- paused time;
- unmonitored time during scheduled periods;
- distraction time by category;
- number of distraction episodes;
- median episode duration;
- number of interventions;
- successful returns;
- median time to return;
- focus duration following interventions;
- daily productivity score;
- generated daily summary.

Include a timeline that shows classified intervals without screenshot thumbnails.

## 16.2 Weekly dashboard

Show:

- daily scores;
- goal completion by day;
- focused time by day;
- distraction time by category;
- episode count and duration trends;
- intervention success rate;
- most common distracting applications/domains;
- weekly local-LLM summary.

Avoid claiming causal efficacy. Use language such as:

> “Firm notifications were followed by a return within five minutes in 4 of 7 episodes.”

Not:

> “Firm notifications caused four successful returns.”

## 16.3 Corrections

From the timeline or “Why was I interrupted?” view, allow:

- state correction;
- category correction;
- create an allowlist rule;
- create a blacklist rule;
- dismiss without creating a rule.

Preserve both original and corrected classifications.

Corrections may be used as future prompt examples but must not trigger model fine-tuning in v1.

---

# 17. Productivity score

Calculate an objective base score:

```text
activity_score =
    100 × (
        on_task_minutes
        + 0.4 × productive_off_task_minutes
    ) / (
        on_task_minutes
        + productive_off_task_minutes
        + distracted_minutes
    )
```

If the denominator is zero, display no score.

Calculate:

```text
base_score =
    0.70 × activity_score
    + 0.30 × goal_completion_percentage
```

Then permit an optional LLM adjustment:

```text
final_score = clamp(base_score + adjustment, 0, 100)
adjustment ∈ [-5, +5]
```

The adjustment must include a short reason.

Example:

```json
{
  "base_score": 74,
  "adjustment": -3,
  "final_score": 71,
  "reason": "Focused time was reasonable, but the primary goal remained incomplete and two distraction episodes lasted over 30 minutes."
}
```

The adjustment is not random noise. It is a bounded holistic judgment based on structured daily data.

Requirements:

- show base and adjustment separately;
- store the adjustment and model version;
- generate it at most once automatically per day;
- allow explicit regeneration;
- exclude idle, pause, break, and unmonitored time from the denominator;
- display those excluded times separately to prevent concealment.

---

# 18. UI specification

## 18.1 Menu-bar popover

Show:

- monitoring status;
- current work window;
- current primary goal;
- current activity classification;
- today’s focused and distracted time;
- current episode and escalation stage;
- buttons:
  - `Open dashboard`
  - `Open chat`
  - `Edit goals`
  - `Pause`
  - `Resume`
  - `Settings`
  - `Quit`

## 18.2 Goal prompt

At the start of a work period:

- focus the primary-goal text field;
- allow secondary goals;
- allow acceptable supporting activities;
- include `Start monitoring`;
- do not provide a permanent “skip” action;
- dismissal should cause another prompt after a configurable interval.

Hard blacklists continue operating while the prompt is outstanding.

## 18.3 Dashboard window

Tabs:

```text
Today
Week
Timeline
Goals
Chat
```

## 18.4 Settings window

Sections:

```text
Schedule
Monitoring
Distraction Rules
Protected Contexts
Interventions
Coaching Prompt
Models
Privacy and Data
Vivaldi Extension
Developer
```

## 18.5 “Why?” view

For each intervention, show:

```text
Detected activity
State and category
Rule or model source
Confidence
Goal active at the time
Evidence used
Escalation reason
Correction controls
```

Never show a screenshot because screenshots are not retained.

---

# 19. Data model

Use SQLite through GRDB.

Minimum tables:

```text
settings
schedules
goals
goal_supporting_activities
activity_events
activity_intervals
classification_corrections
rules
distraction_episodes
interventions
return_observations
chat_sessions
chat_messages
daily_summaries
weekly_summaries
heartbeats
model_registry
model_runs
```

## 19.1 Important columns

### `activity_events`

```text
id UUID PRIMARY KEY
observed_at TIMESTAMP
app_name TEXT
app_bundle_id TEXT
process_id INTEGER
window_title TEXT NULL
browser_tab_id INTEGER NULL
url TEXT NULL
domain TEXT NULL
page_title TEXT NULL
idle_seconds REAL
state TEXT
category TEXT
confidence REAL
goal_relevance REAL
classification_source TEXT
reason TEXT
goal_id UUID NULL
episode_id UUID NULL
was_corrected BOOLEAN
created_at TIMESTAMP
```

### `interventions`

```text
id UUID PRIMARY KEY
episode_id UUID
created_at TIMESTAMP
stage INTEGER
surface TEXT
title TEXT
message TEXT
suggested_next_action TEXT NULL
model_id TEXT NULL
delivery_success BOOLEAN
user_action TEXT NULL
```

### `heartbeats`

```text
id INTEGER PRIMARY KEY
timestamp TIMESTAMP
monitoring_state TEXT
schedule_active BOOLEAN
```

Write a heartbeat every 30 seconds while the app runs. On relaunch, infer gaps.

Database migrations must be versioned and tested.

---

# 20. Local inference architecture

## 20.1 Components

Use two replaceable model interfaces:

```python
class VisionClassifier:
    async def classify_screenshot(
        image_bytes: bytes,
        metadata: ObservationMetadata,
        goals: GoalContext,
    ) -> ClassificationResult: ...

class TextCoach:
    async def generate_intervention(
        context: InterventionContext,
    ) -> InterventionMessage: ...

    async def chat(
        messages: list[ChatMessage],
        tools: list[ToolDefinition],
    ) -> ChatResponse: ...
```

A single multimodal model may implement both interfaces, but the architecture must permit separate models.

## 20.2 Initial runtime

For the personal MVP:

- Python sidecar;
- MLX / MLX-LM / MLX-VLM;
- app-managed Python environment under Application Support or a documented development environment;
- Unix domain socket IPC;
- no TCP listener;
- one model operation at a time per model;
- cancellation or stale-result suppression.

The app should detect sidecar failure, restart it a limited number of times, and fall back to deterministic rules.

## 20.3 IPC framing

Use length-prefixed messages over a Unix domain socket.

Control messages use JSON. Image requests use:

```text
4-byte header length
JSON header
8-byte image length
raw image bytes
```

The response is length-prefixed JSON.

Include:

- protocol version;
- request ID;
- observation ID;
- operation;
- timeout;
- model identifier.

Never encode screenshots in JSON/base64 unless needed for initial debugging.

## 20.4 Model setup

Provide a setup workflow that:

1. lists configured candidate models;
2. explicitly asks the user to download;
3. displays disk and memory requirements;
4. downloads weights;
5. records local paths;
6. verifies model load;
7. runs a basic benchmark;
8. switches runtime into offline mode.

Candidate defaults may include an MLX-compatible approximately 7B vision-language instruct model and a 7B text instruct model. Model IDs must be configurable rather than deeply hard-coded.

A reasonable initial benchmark target is an MLX-converted Qwen2.5-VL 7B-class model for vision and a Qwen 7B-class instruct model for text, subject to current MLX compatibility.

## 20.5 Benchmark

Record:

- cold-load latency;
- warm screenshot latency;
- text generation latency;
- peak memory;
- output-schema validity;
- basic screenshot-reading quality.

The benchmark is diagnostic, not a research suite.

---

# 21. Prompt specifications

## 21.1 Screenshot-classification system prompt

```text
You classify computer activity for a local productivity application.

Use only the declared goals, metadata, and visible screenshot content.
Do not decide whether to notify, block, close, or terminate anything.
Distinguish goal-relevant work from productive but unrelated work.
Games, pornography, manga, entertainment video, social media, and unrelated
browsing are distractions during monitoring unless deterministic application
rules have already classified them otherwise.

Return only JSON matching the supplied schema.
If evidence is insufficient, return state "uncertain".
Do not infer hidden intentions with high confidence.
Keep the reason factual and under 300 characters.
```

## 21.2 Goal-relevance prompt

Include:

- primary goal;
- secondary goals;
- supporting activities;
- active app/domain/title;
- VLM summary;
- recent two to five classifications.

Require strict JSON.

## 21.3 Intervention prompt

```text
Generate a concise intervention for a user who is currently distracted during
a declared work period.

Follow the user's coaching prompt and examples. Be supportive but firm.
Call out avoidance directly when context supports it. Give one concrete,
small next action. Do not fabricate facts. Do not claim certainty about a
psychological cause. Do not produce URLs, markdown, policy instructions,
or commands to software.

Return only JSON matching the supplied schema.
```

## 21.4 Summary prompt

Use only precomputed structured aggregates and selected episode records. Require:

- observations;
- patterns;
- uncertainty-aware language;
- no diagnosis;
- no causal claims unsupported by data.

---

# 22. Reliability requirements

The monitoring loop must continue if:

- the Vivaldi extension disconnects;
- the model service crashes;
- a model response is invalid;
- screenshot capture fails;
- Accessibility permission is revoked;
- notifications are disabled;
- the database is temporarily busy.

Fallback behavior:

- deterministic rules remain active;
- metadata events continue where possible;
- model-dependent classifications become `uncertain`;
- user-visible diagnostics show degraded components;
- retry with bounded exponential backoff;
- never spin or repeatedly launch crashing services without a limit.

Suggested local service health states:

```text
healthy
starting
degraded
unavailable
model_missing
permission_missing
```

---

# 23. Repository structure

```text
bodydouble/
├── README.md
├── LICENSE
├── docs/
│   ├── architecture.md
│   ├── privacy.md
│   ├── setup.md
│   ├── native-messaging.md
│   └── model-benchmark.md
├── macos/
│   ├── BodyDouble.xcodeproj
│   ├── BodyDouble/
│   │   ├── App/
│   │   ├── Models/
│   │   ├── Monitoring/
│   │   ├── ScreenCapture/
│   │   ├── Accessibility/
│   │   ├── BrowserBridge/
│   │   ├── Classification/
│   │   ├── Policy/
│   │   ├── Interventions/
│   │   ├── Chat/
│   │   ├── Persistence/
│   │   ├── Dashboard/
│   │   ├── Settings/
│   │   ├── IPC/
│   │   └── Utilities/
│   └── BodyDoubleTests/
├── extension/
│   ├── manifest.json
│   ├── src/
│   ├── tests/
│   ├── package.json
│   └── build/
├── native-host/
│   ├── Sources/
│   ├── Tests/
│   └── host-manifest-template.json
├── inference/
│   ├── pyproject.toml
│   ├── uv.lock
│   ├── bodydouble_inference/
│   │   ├── server.py
│   │   ├── protocol.py
│   │   ├── vision.py
│   │   ├── text.py
│   │   ├── schemas.py
│   │   ├── prompts.py
│   │   └── benchmark.py
│   └── tests/
├── shared/
│   ├── protocol/
│   └── json-schemas/
├── scripts/
│   ├── bootstrap.sh
│   ├── install-native-host.sh
│   ├── setup-models.sh
│   └── run-tests.sh
└── fixtures/
    ├── synthetic-observations/
    └── expected-classifications/
```

Do not commit real user screenshots or browsing history.

---

# 24. Implementation phases

## Phase 1: Skeleton and persistence

Deliver:

- menu-bar application;
- settings and dashboard windows;
- GRDB database;
- migrations;
- schedule model;
- goals UI;
- heartbeat;
- launch-at-login support;
- basic permission status UI.

Acceptance:

- app launches;
- goal prompt appears during schedule;
- goals persist;
- heartbeat gaps are detected;
- pause time is tracked.

## Phase 2: Metadata monitoring and rules

Deliver:

- foreground app observer;
- window-title observer;
- idle detection;
- deterministic rule engine;
- application blacklisting;
- protected contexts;
- timeline persistence.

Acceptance:

- opening a blacklisted test app creates a distracted event;
- allowlist/protected precedence works;
- idle state is recorded;
- no model is needed.

## Phase 3: Vivaldi extension

Deliver:

- Manifest V3 extension;
- native messaging host;
- socket bridge;
- active-tab metadata;
- exact tab closure;
- reconnect behavior;
- setup diagnostics.

Acceptance:

- the app sees Vivaldi URL/domain/title/tab ID;
- a command closes the specified test tab;
- a changed-domain tab is not incorrectly closed;
- no external network endpoint is created.

## Phase 4: Intervention state machine

Deliver:

- distraction episodes;
- notifications;
- static overlays;
- modal intervention;
- escalation timers;
- app termination;
- tab closure;
- correction UI.

Acceptance:

- simulated episode progresses through all stages;
- only explicitly auto-close-enabled rules terminate/close;
- reopening resumes escalation;
- correction ends the episode;
- Force Quit remains possible.

## Phase 5: Screenshot capture and inference

Deliver:

- all-display capture;
- in-memory montage;
- local inference sidecar;
- structured classification;
- stale-result suppression;
- offline model operation;
- fallback behavior.

Acceptance:

- no screenshot file appears anywhere;
- synthetic work/game/browser images classify through the interface;
- invalid model JSON becomes `uncertain`;
- model failure does not stop deterministic monitoring.

## Phase 6: Personalized messaging and chat

Deliver:

- coaching prompt settings;
- example messages;
- local intervention generation;
- deterministic fallback templates;
- chat UI;
- grounded read tools;
- confirmation-gated write proposals;
- chat persistence.

Acceptance:

- generated messages follow schema and size limits;
- model cannot directly terminate software;
- chat answers questions using stored events;
- rule/goal changes require confirmation.

## Phase 7: Return verification and reporting

Deliver:

- 15-minute return verifier;
- daily dashboard;
- weekly dashboard;
- score calculation;
- bounded LLM adjustment;
- summaries;
- JSON/CSV export.

Acceptance:

- synthetic timelines produce expected outcomes and scores;
- pause/idle time is excluded correctly;
- original and corrected classifications remain available;
- exports contain no screenshots.

## Phase 8: Hardening

Deliver:

- permission-loss handling;
- sidecar restart limits;
- native-host reconnects;
- resource diagnostics;
- model benchmark;
- complete setup documentation;
- end-to-end test workflow.

---

# 25. Testing requirements

## 25.1 Unit tests

Test:

- schedule boundaries;
- goal requirement logic;
- rule precedence;
- keyword/domain matching;
- protected context behavior;
- episode creation and ending;
- escalation timing;
- reopening behavior;
- return-to-task calculation;
- score formula;
- LLM-adjustment bounds;
- JSON validation;
- stale inference suppression;
- database migrations.

## 25.2 Integration tests

Use fake clocks and mock model services.

Scenarios:

1. Known game opens and closes immediately.
2. Known game remains open for seven minutes.
3. Blacklisted Vivaldi tab reaches auto-close.
4. Tab navigates before auto-close.
5. General browsing receives intervention but is never closed.
6. Productive-off-task activity receives only a gentle prompt.
7. User marks a false positive.
8. User pauses during an episode.
9. User returns for 12 of 15 minutes.
10. User returns for fewer than 12 of 15 minutes.
11. Model sidecar crashes during classification.
12. Extension disconnects.
13. Screenshot permission is revoked.
14. App is terminated and relaunched after a monitoring gap.

## 25.3 Privacy tests

Verify:

- no screenshots are written to disk;
- image bytes are absent from logs;
- no runtime HTTP requests occur;
- native IPC socket has user-only permissions;
- protected contexts skip capture;
- exports contain structured text only.

## 25.4 Manual end-to-end test

Run with shortened escalation thresholds:

```text
0 seconds
10 seconds
20 seconds
30 seconds
40 seconds
```

Confirm the entire loop before testing real-time defaults.

---

# 26. Performance targets

These are soft MVP targets:

- metadata sampling average CPU usage: negligible;
- no continuous high-rate screen recording;
- screenshot inference does not block UI;
- menu-bar interactions remain responsive during inference;
- warm visual classification target: under 15 seconds;
- intervention text generation target: under 5 seconds;
- deterministic fallback appears immediately if generation is slow;
- memory remains compatible with a 48 GB machine;
- only load models when needed or according to a configurable keep-warm policy.

Use asynchronous actors/tasks and avoid conducting inference on the main thread.

---

# 27. Final acceptance checklist

The project is ready when all items below are true:

- [ ] Native menu-bar app runs on Apple Silicon.
- [ ] App launches at login.
- [ ] Work schedules are configurable.
- [ ] A primary daily goal is required.
- [ ] Multiple secondary goals are supported.
- [ ] Foreground application and idle state are monitored.
- [ ] Vivaldi URL/domain/title/tab ID are available.
- [ ] Deterministic blacklist and allowlist rules work.
- [ ] All-display screenshots are processed only in memory.
- [ ] Local VLM classifies ambiguous content.
- [ ] Local LLM generates personalized interventions.
- [ ] No cloud inference or telemetry exists.
- [ ] Games and porn trigger the hard-distraction policy.
- [ ] General distraction uses a more conservative policy.
- [ ] Notifications, overlays, modal, and chat escalation work.
- [ ] No strobing or rapid flashing is used.
- [ ] Explicitly configured games can be terminated.
- [ ] Exact blacklisted Vivaldi tabs can be closed.
- [ ] General browsing is not automatically closed.
- [ ] A 15-minute return to work is verified.
- [ ] Daily and weekly dashboards work.
- [ ] Productivity score is transparent.
- [ ] LLM score adjustment is bounded to ±5.
- [ ] Chat is grounded in local structured history.
- [ ] Persistent chat actions require confirmation.
- [ ] Classification corrections are supported.
- [ ] JSON and CSV export work.
- [ ] Force Quit remains possible.
- [ ] Monitoring gaps and paused time are visible.
- [ ] Model or extension failure does not crash monitoring.
- [ ] Setup and developer documentation are complete.

## Coding-agent directive

Implement this incrementally in the phases above. Prioritize a working deterministic end-to-end loop before adding model inference. Use mock clocks and mock inference from the start so escalation behavior can be tested in seconds rather than minutes. Do not add features outside this specification, and do not allow model-generated output to directly execute app termination, browser closure, settings changes, or database mutations.
