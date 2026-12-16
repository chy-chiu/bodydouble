# BodyDouble

BodyDouble is a virtual body double for macOS: it plans the day into work units, instantly closes feed sites (reddit, Hacker News, x.com) during the working day in any browser, shows a one-click way back to the work, gives breaks an ending, and keeps a 2D buddy, a Claude Code agent panel, and a private timelapse alongside you.

See `SPECIFICATION.md` (v2) for the design and `PLAN.md` for phase status (R0–R5 are built; manual end-to-end checks on the user's machine are still open).

v2 adds, on top of the v1 foundation:

- Daily planning (brain dump → Claude-proposed units → edit → commit), packed around Google Calendar events via EventKit, with unit events written back.
- Day-state machine (`off`, `planning`, `unit`, `break`, `gap`, `paused`) driving all enforcement; unit calls, check-ins, extend/push/skip, full-screen break overlay with a WeChat/Messenger DM exception, pause with a reason, End day, and the ⌃⌥⌘B on-demand unit hotkey.
- Instant feed blocking in Vivaldi (extension) and at the OS level for other browsers, a reminder card with a one-click way back, strikes, roasts and the blocker card.
- A 2D buddy window with a speech bubble and a Claude Code agent panel fed by `scripts/claude-code-hook.sh`.
- Per-unit timelapse recordings (screen plus optional camera PiP) with strike/return markers and a daily reel.
- A v2 dashboard (units, time to return and its trend, strikes by site and hour, estimate accuracy), chat and summaries on the Claude API with confirm-gated proposals, title-keyword rules and a local-vision backstop.

The v1 foundation it builds on:

- Swift core logic for goals, schedules, rules, classification results, intervention policy, return verification, scoring, and migrations.
- Buildable SwiftPM development menu-bar app and native-host products.
- App-side Unix socket bridge plus native-host stdio relay for Vivaldi metadata.
- SQLite-backed persistence using the specified migration schema.
- ScreenCaptureKit in-memory screenshot montage capture.
- UserNotifications request/delivery service.
- Local inference runtime loader with OpenAI-compatible local VLM server support, MLX VLM detection, and mock fallback.
- Local JSON development persistence with user-only file permissions.
- Daily reporting aggregation, structured JSON/CSV export, and chat grounding tools.
- Native Today/Week/Timeline/Goals/Chat windows, settings, recurring schedules, rule editing, correction controls, and persistent summaries.
- Notification, non-blocking multi-display overlay, modal intervention, guarded app termination, and exact-tab closure surfaces.
- Persistent grounded chat with confirmation-gated goal/rule proposals.
- Launch-at-login controls for the signed development app bundle.
- Explicit safety policies for application termination and exact-tab closure.
- Unit tests for deterministic behavior.
- Vivaldi Manifest V3 extension scaffold using Chromium Native Messaging.
- Python local inference sidecar scaffold using Unix domain sockets and length-prefixed frames.
- Documentation and setup scripts.

The remaining credential/dependency/hardware work (Developer ID notarization, optional GRDB integration, and installed-model Metal validation) is tracked in `PLAN.md`.

## Commands

```sh
mkdir -p .build/cache .build/module-cache
SWIFTPM_CACHE_PATH="$PWD/.build/cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" swift test --disable-sandbox
swift run bodydouble-sim
SWIFTPM_CACHE_PATH="$PWD/.build/cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" swift build --disable-sandbox --product bodydouble-menu-app --product bodydouble-native-host
npm --prefix extension test
PYTHONPATH=inference python3 -m unittest discover -s inference/tests -p 'test_*.py'
```

Run the development app:

```sh
SWIFTPM_CACHE_PATH="$PWD/.build/cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" swift run --disable-sandbox bodydouble-menu-app
```

Build a minimal development `.app` wrapper for testing macOS bundle-only behavior such as notifications and privacy permissions:

```sh
scripts/build-dev-app.sh
open .build/dev-app/BodyDouble.app
```

For the maintained native project, open `macos/BodyDouble.xcodeproj` and use the shared `BodyDouble` scheme. See `macos/README.md` for the unsigned command-line build and credential-gated Developer ID/notarization script.

The development app debug console calls a local OpenAI-compatible VLM server directly. Defaults:

```sh
BODYDOUBLE_OPENAI_BASE_URL=http://127.0.0.1:8080/v1
BODYDOUBLE_OPENAI_MODEL=Qwen/Qwen3.5-4B
```

Start the local inference sidecar:

```sh
PYTHONPATH=inference python3 -m bodydouble_inference.server \
  --socket "$HOME/Library/Application Support/BodyDouble/inference.sock"
```

Local inference runtime environment variables:

```sh
export BODYDOUBLE_INFERENCE_BACKEND=auto
export BODYDOUBLE_VISION_MODEL=/path/to/local/vision-model
export BODYDOUBLE_TEXT_MODEL=/path/to/local/text-model
export BODYDOUBLE_ALLOW_MOCK_MODELS=1
```

Use a local OpenAI-compatible VLM server, such as an MLX server on port 8080:

```sh
export BODYDOUBLE_INFERENCE_BACKEND=openai-compatible
export BODYDOUBLE_OPENAI_BASE_URL=http://localhost:8080/v1
export BODYDOUBLE_OPENAI_MODEL=Qwen/Qwen3.5-4B
```

`BODYDOUBLE_OPENAI_MODEL` is used for both screenshot classification and text generation by default. Override `BODYDOUBLE_OPENAI_VISION_MODEL` or `BODYDOUBLE_OPENAI_TEXT_MODEL` only if the server exposes separate models.

Optional local backend dependencies:

```sh
pip install -e 'inference[mlx]'
```

Inspect or benchmark the configured local model runtime:

```sh
scripts/setup-models.sh candidates
scripts/setup-models.sh status
scripts/setup-models.sh record mlx /absolute/vision/model /absolute/text/model
scripts/setup-models.sh verify
scripts/setup-models.sh benchmark
scripts/setup-models.sh offline
```

## Privacy

See `docs/privacy.md`. In short: classification screenshots stay local; text features use the Claude API with text only; timelapse recordings are stored locally with retention.
