# BodyDouble Implementation Plan

This file is the project ledger for Codex work. It tracks what has been read, what has been built, and what remains, so future sessions can resume without rediscovering the whole specification.

## Project Identity

- Product name: BodyDouble.
- Former/alternative name in the specification: Lifecoach. Use BodyDouble in source, docs, UI text, bundle identifiers, and package names.
- Platform target: macOS on Apple Silicon.
- Runtime principle: local-only processing, no telemetry, no cloud inference.

## Specification Read Status

- [x] Read every line of `SPECIFICATION.md` lines 1-1716 on 2026-07-18.
- [x] Confirmed repository started as a greenfield project containing only `SPECIFICATION.md`.

## Current Implementation Slice

- [x] Repository skeleton matching the requested top-level structure.
- [x] Swift package for deterministic core logic.
- [x] Buildable SwiftPM development menu-bar app target.
- [x] Maintained Xcode app project referencing the authoritative SwiftPM source directories.
- [x] Committed production Info.plist, entitlement set, Hardened Runtime setting, and shared archive scheme.
- [x] Buildable SwiftPM native-host target.
- [x] Core domain models for goals, schedules, observations, rules, classifications, episodes, interventions, scoring, and return verification.
- [x] Deterministic rule engine with protected, allowlist, blacklist, keyword, regex, and heuristic precedence.
- [x] Intervention policy that prevents model output from controlling closure or termination.
- [x] Explicit app-termination and exact-tab-closure safety policies.
- [x] Return-to-task verifier for 12 of 15 one-minute intervals.
- [x] Productivity score calculator with bounded adjustment.
- [x] Versioned SQL migration definitions matching the minimum table list.
- [x] SQLite-backed development store using the specified schema and migrations.
- [x] Local JSON development store with user-only file permissions.
- [x] Daily dashboard metric aggregation and JSON/CSV structured export.
- [x] Native Today, Week, Timeline, Goals, and Chat product window.
- [x] Settings UI for monitoring, recurring schedules, rules, coaching, local model diagnostics, privacy, and launch at login.
- [x] Persistent chat sessions/messages with grounded local reads and confirmation-gated goal/rule proposals.
- [x] Classification correction persistence and UI preserving original values.
- [x] Multi-display non-blocking overlay, modal choices, guarded real app termination, and exact-tab closure wiring.
- [x] Daily/weekly summary persistence with local-model generation and deterministic offline fallback.
- [x] Experimental SceneKit virtual assistant with built-in animation and converted Mixamo model import.
- [x] Local VRM 0.x/1.0 GLB metadata preflight with humanoid, expression, and spring-bone capability reporting.
- [x] Ten-second metadata sampling and independent 30-second heartbeats.
- [x] Model-confidence confirmation policy, invalid-JSON correction retry, and recent-classification prompt context.
- [x] Personalized local intervention generation with immediate deterministic fallback and bounded latency.
- [x] Five-minute productive-off-task goal check and configurable long episode timeout.
- [x] Durable return observations, verified-return metadata, subsequent-focus tracking, and relaunch restoration.
- [x] Reopen-at-highest-stage behavior plus persisted app/tab closure delivery outcomes.
- [x] Grounded local-model chat responses with deterministic confirmation-gated writes.
- [x] Transactional, double-confirmed deletion of all local user data.
- [x] Explicit model candidate registry, record/verify/benchmark/offline setup lifecycle.
- [x] Local chat grounding tools and confirmation-required write proposals.
- [x] macOS permission, foreground app, and idle-state adapter interfaces.
- [x] Vivaldi Manifest V3 extension skeleton with native messaging and exact-tab close handling.
- [x] App-side Unix socket bridge service for Vivaldi metadata and queued close-tab commands.
- [x] Native-host relay from Chromium Native Messaging stdio to the app Unix socket.
- [x] Development menu app starts the bridge, samples foreground app metadata, writes heartbeats, and persists events.
- [x] ScreenCaptureKit in-memory all-display screenshot montage service.
- [x] UserNotifications authorization and intervention delivery service.
- [x] Development menu controls for screenshot capture and test notifications.
- [x] Development menu controls for Accessibility and Screen Recording permissions.
- [x] MLX-aware Python runtime loader with model-missing/degraded health and mock fallback.
- [x] Generic local inference runtime selection with optional Transformers VLM backend.
- [x] OpenAI-compatible local VLM server backend for MLX-style `/v1/chat/completions` servers.
- [x] Swift inference sidecar client for health, screenshot classification, and intervention generation.
- [x] Development menu controls for inference health and screen classification.
- [x] Python inference sidecar skeleton with Unix socket length-prefixed JSON protocol and deterministic fallback responses.
- [x] Setup and privacy documentation.
- [x] Unit tests for the deterministic core.

## Phase Tracker

### Phase 1: Skeleton and Persistence

- [x] Create repository structure.
- [x] Add Swift package.
- [x] Add database migration definitions.
- [x] Add SQLite-backed store using local SQLite.
- [x] Add local JSON development store.
- [x] Add schedule and goal models.
- [x] Add heartbeat gap inference.
- [x] Buildable native menu-bar development target.
- [x] Ad-hoc signed development `.app` bundle.
- [x] Maintained Xcode project and committed signing/entitlement configuration.
- [ ] Developer ID signing, notarization, and stapling with a real Apple developer team identity.
- [x] Native app development target writes to SQLite.
- [ ] GRDB integration in the native app target once dependency fetching is available.
- [x] Launch-at-login integration.
- [x] Permission status adapter.
- [x] Development permission status UI.

### Phase 2: Metadata Monitoring and Rules

- [x] Foreground observation data model.
- [x] Foreground app and idle adapter interfaces.
- [x] Deterministic rule engine.
- [x] Protected context behavior.
- [x] Idle classification path.
- [x] Tests for precedence and matching.
- [x] NSWorkspace foreground observer.
- [x] Accessibility-backed window-title observer.
- [x] Development persistent timeline writer using `LocalJSONStore`.
- [x] SQLite-backed persistent timeline writer.
- [ ] GRDB wrapper around SQLite store once dependency fetching is available.

### Phase 3: Vivaldi Extension

- [x] Manifest V3 extension scaffold.
- [x] Active tab metadata message shape.
- [x] Close-tab command handling with expected-domain validation.
- [x] Native messaging host manifest template.
- [x] Buildable native host executable skeleton.
- [x] Native host Unix-socket relay for extension-originated messages and queued app responses.
- [x] Long-lived native-host command polling for immediate app-initiated commands.
- [x] Installer validation for the local Vivaldi manifest, origin, and host executable.

### Phase 4: Intervention State Machine

- [x] Escalation schedule logic for hard and general distractions.
- [x] Auto-close/terminate eligibility checks require explicit rule matches.
- [x] System, terminal, IDE, document-editor, and self-termination guardrails.
- [x] Exact browser-tab closure guardrails.
- [x] Reopening/highest-stage data model support.
- [x] macOS notification delivery service.
- [x] Overlay window.
- [x] Modal intervention UI.
- [x] Real application termination adapter.
- [x] Real Vivaldi tab close adapter.
- [x] Successful closures remain unresolved for return verification; reopening resumes the highest reached safe stage.

### Phase 5: Screenshot Capture and Inference

- [x] Inference protocol skeleton.
- [x] Strict JSON schema files.
- [x] Mock local model interfaces.
- [x] ScreenCaptureKit all-display in-memory montage implementation.
- [x] MLX runtime detection and health integration.
- [x] Transformers VLM runtime detection and local model-path integration.
- [x] Local OpenAI-compatible VLM server integration for screenshot classification and intervention text.
- [x] Swift app-to-sidecar screenshot classification client.
- [x] Rate-limited automatic local VLM classification for ambiguous observations, with protected-context capture avoidance.
- [x] Stale screenshot-inference suppression when the app/tab changes or the result ages out.
- [x] Concrete MLX-VLM in-memory screenshot classification invocation (installed-model validation still required).
- [x] Validate concrete Transformers processor/model loading and generation entry point against cached local Qwen3.5-4B weights.
- [ ] Complete accelerated Transformers VLM generation/schema benchmark on a host where PyTorch MPS is available.
- [x] Concrete MLX text generation/chat invocation.
- [x] Explicit model setup workflow and runtime benchmark.

### Phase 6: Personalized Messaging and Chat

- [x] Intervention message schema and deterministic fallback.
- [x] Chat/tool data model placeholders.
- [x] Grounded read-tool core.
- [x] Confirmation-required write proposal core.
- [x] Native chat UI.
- [x] Grounded chat tool executor.
- [x] Confirmation-gated write proposal UI.
- [x] Local text-model phrasing over selected structured tool evidence, with deterministic offline fallback.

### Phase 7: Return Verification and Reporting

- [x] Return verifier.
- [x] Score calculator.
- [x] Daily metric aggregation core.
- [x] JSON/CSV structured export core.
- [x] Daily dashboard UI.
- [x] Weekly dashboard UI.
- [x] Local summary generation.
- [x] Return observations and verifier confidence/timestamps persisted across relaunches.

### Phase 8: Hardening

- [x] Failure states represented in models.
- [x] Permission-loss diagnostics refreshed during monitoring with metadata-only/model-failure fallback.
- [x] Opt-in native sidecar supervisor with bounded exponential backoff and restart limits.
- [x] Native-host reconnect integration tests.
- [x] End-to-end shortened-threshold workflow.
- [x] Invalid model JSON receives one correction retry before becoming uncertain.

## Non-Negotiable Guardrails

- Never write screenshots to disk.
- Never log raw image bytes or full native IPC payloads containing images.
- Never use cloud inference or telemetry.
- Never let model output directly close tabs, terminate apps, mutate settings, or mutate the database.
- Only terminate apps or close tabs from explicit user blacklist rules with `auto_close = true`.
- General browsing is never automatically closed in v1 unless an explicit blacklist rule matched.
- Force Quit and system controls must remain possible.

## Next Best Work

1. Select a Developer ID team, archive, notarize, and staple the maintained Xcode build on a signing-capable machine.
2. Add the optional GRDB wrapper once dependency fetching is available; the current SQLite store already applies the same migrations.
3. Install and verify the selected MLX models, then complete the Transformers schema benchmark on a Metal/MPS-capable interactive host.
4. Select and vendor a source-audited direct VRM renderer, then implement the humanoid retargeting seam described in `docs/virtual-assistant.md`; local VRM 0.x/1.0 preflight is already implemented.

## Environment-Gated Completion Notes

- No Developer ID code-signing identity is installed in this keychain, so notarization and stapling cannot be executed here.
- This checkout has no GRDB source cache and network dependency fetching is unavailable; the versioned SQLite implementation remains buildable and tested.
- The active Python environment has no Torch/MPS runtime or installed MLX model, so real-weight latency/schema acceptance remains a hardware/setup task. Mock and adapter paths are tested.
- `xcodebuild` cannot load this host's `IDESimulatorFoundation` because `CoreSimulator.framework` is missing. SwiftPM builds the same authoritative sources successfully; the Xcode source graph and plists are validated separately.
