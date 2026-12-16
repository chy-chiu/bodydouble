# Setup

Current development setup:

```sh
swift test
npm --prefix extension test
PYTHONPATH=inference python3 -m unittest discover -s inference/tests -p 'test_*.py'
```

Native setup:

1. Build and run the macOS app.
2. Grant Screen Recording, Accessibility, and Notifications.
3. Enable Launch at Login if desired.
4. Install the Vivaldi native-host manifest using `scripts/install-native-host.sh`.
5. Load the unpacked extension from `extension/`.
6. Run model setup only after explicitly approving model downloads.

Build the ad-hoc signed development app:

```sh
scripts/build-dev-app.sh
open .build/dev-app/BodyDouble.app
```

`scripts/build-dev-app.sh` is the working build path. `macos/BodyDouble.xcodeproj` predates v2 and does not list the R1+ source files yet; add them before using the shared `BodyDouble` scheme. The Developer ID archive/notarization flow is documented in `macos/README.md` and requires an Apple developer team plus a notary keychain profile.

Install the native host and load the extension (spec §7.2):

```sh
scripts/install-native-host.sh
```

With no arguments the script builds the host in release mode, copies it to `~/Library/Application Support/BodyDouble/bin/`, and registers it for the extension ID `hgfinjkihkbkeeajdnjcakhbmbcfcjme`. The ID is fixed by the `key` in `extension/manifest.json`, so it is the same on every unpacked load. Then in Vivaldi:

1. Open `vivaldi://extensions`, enable Developer mode, choose Load unpacked and select `extension/`.
2. Open the extension's details and turn on **Allow in Private**. Without it, private windows are only covered by the app's backup checks.
3. Start the app. Settings → Blocking should show "Extension 0.2.1 connected". After pulling extension changes, press the reload button on the extension in `vivaldi://extensions`.

To register another ID or host binary: `scripts/install-native-host.sh EXTENSION_ID /absolute/path/to/bodydouble-native-host`.

Claude API key (roasts and blocker help; spec §12.1): set `ANTHROPIC_API_KEY` in the app's environment, or paste a key in Settings → AI to store it in the Keychain. Without a key, cards use the built-in templates.

Model setup is local and explicit:

```sh
pip install -e 'inference[mlx]'
scripts/setup-models.sh candidates
scripts/setup-models.sh status
scripts/setup-models.sh download MODEL_ID /absolute/local/model/path
scripts/setup-models.sh record mlx /absolute/vision/model /absolute/text/model
scripts/setup-models.sh verify
scripts/setup-models.sh benchmark --synthetic-image
scripts/setup-models.sh benchmark --image /path/to/synthetic-test-image.png
scripts/setup-models.sh offline
```

The candidate registry is editable at `inference/model-candidates.json` and displays estimated disk and memory requirements. Downloads require interactive confirmation. `record` stores absolute paths in `~/Library/Application Support/BodyDouble/models.json` with mode `0600`; `verify` performs real component loads; `offline` is refused until verification succeeds and makes subsequent Hugging Face/Transformers loads offline-only. The supported local backends are MLX (`inference[mlx]`) and a local OpenAI-compatible server; the Transformers/PyTorch backend was removed in R5.

To let the native app supervise the Unix-socket sidecar with bounded restarts, launch it with explicit local paths:

```sh
export BODYDOUBLE_SIDECAR_PYTHON="$PWD/.venv/bin/python"
export BODYDOUBLE_SIDECAR_MODULE_ROOT="$PWD/inference"
export BODYDOUBLE_SIDECAR_RESTART_LIMIT=3
open .build/dev-app/BodyDouble.app
```

When those variables are absent, BodyDouble never spawns a sidecar process. It can still use an independently managed sidecar or the configured localhost OpenAI-compatible VLM.

## v2 setup (R2–R5)

**Planning and calendar.** The first unlock of the day (06:00–22:00 by default) opens the planning window. The first plan asks for calendar access (full access to events, via EventKit). Pick the Google-synced calendar for unit events in Settings → Day. Busy events in other calendars are packed around; BodyDouble only edits events whose URL is `bodydouble://unit/<id>`.

**Hotkey.** ⌃⌥⌘B starts an on-demand unit from anywhere. Settings → Day shows whether it registered.

**Developer mode.** Settings → Day → "Shortened durations" makes deep units 2 minutes, breaks 1 minute, and calls 20 s/40 s, for testing the whole day loop quickly.

**Timelapse.** Settings → Timelapse. Recording runs only during units and uses the Screen Recording permission the app already has. The camera picture-in-picture is off by default and asks for camera access when turned on. Files are under `~/Library/Application Support/BodyDouble/Timelapse/<date>/`, deleted after the retention period (30 days by default).

**Text AI.** Settings → AI picks the provider: Anthropic (Claude) or any OpenAI Responses API endpoint (base URL, model, key). Planning, roasts, the blocker card, chat and summaries use it. Without a key, each feature uses its local fallback. Screenshots never go to the API.

**Claude Code agent panel.** Re-run `scripts/install-native-host.sh` after updating, so the installed host has `--agent-event`. Then add the hook to `~/.claude/settings.json` (use the absolute path of your checkout):

```json
{
  "hooks": {
    "SessionStart":     [{ "hooks": [{ "type": "command", "command": "/Users/you/bodydouble/scripts/claude-code-hook.sh" }] }],
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/Users/you/bodydouble/scripts/claude-code-hook.sh" }] }],
    "Stop":             [{ "hooks": [{ "type": "command", "command": "/Users/you/bodydouble/scripts/claude-code-hook.sh" }] }],
    "Notification":     [{ "hooks": [{ "type": "command", "command": "/Users/you/bodydouble/scripts/claude-code-hook.sh" }] }],
    "SessionEnd":       [{ "hooks": [{ "type": "command", "command": "/Users/you/bodydouble/scripts/claude-code-hook.sh" }] }]
  }
}
```

The hook always exits 0 and never blocks Claude Code. When the app is not running, events go to `~/Library/Application Support/BodyDouble/agents.jsonl` and are read on the next start.

**Title-keyword rules.** Settings → Blocking → "Window-title keywords" hides any non-Vivaldi app whose window title contains the keyword during units.

**Stable signing (keeps permissions across rebuilds).** Run `scripts/create-dev-signing-identity.sh` once. It creates a self-signed "BodyDouble Dev" code-signing certificate in the login keychain; `scripts/build-dev-app.sh` uses it when present. Ad-hoc signed builds lose their Screen Recording and Accessibility grants on every rebuild.

## MCP server (read-only, for other agents)

`bodydouble-mcp` lets an agent such as Claude Code read BodyDouble's data: today's plan and units,
where your time went (per site/app, per unit), daily screen time, strikes, timelapse files and raw
activity samples. It opens the database read-only and has no tools that change anything.

`./scripts/build-dev-app.sh` puts it at
`.build/dev-app/BodyDouble.app/Contents/MacOS/bodydouble-mcp`. To add it to Claude Code for all
your projects:

```bash
claude mcp add --scope user bodydouble -- "$PWD/.build/dev-app/BodyDouble.app/Contents/MacOS/bodydouble-mcp"
```

Tools: `get_today`, `get_time_breakdown`, `get_screen_time`, `get_strikes`, `list_timelapses`,
`get_activity_samples`. Pass `--db PATH` to read another database file.
