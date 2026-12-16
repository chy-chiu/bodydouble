# Privacy

BodyDouble runs on the user's own Mac for personal use. v2 relaxes some v1 rules (see `SPECIFICATION.md` §3 and §12).

- Screenshots used for classification are processed in memory and go only to the local vision model. They never leave the machine.
- Timelapse recordings (screen, plus optional camera) are written to `~/Library/Application Support/BodyDouble/timelapse/` and deleted after the retention period (default 30 days).
- Text features (planning, roasts, blocker responses, chat, summaries) call the Claude API. They send text only: unit goals, brain-dump text, app names, window titles, domains, and aggregates. Never images.
- Calendar access goes through macOS EventKit. BodyDouble makes no Google API calls.
- Claude Code agent status comes from local hooks over a Unix socket.
- Protected apps and domains (v1 feature) still skip screenshot capture and redact titles/URLs.
- No telemetry or analytics.
