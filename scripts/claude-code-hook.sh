#!/usr/bin/env bash
# Claude Code hook for the BodyDouble agent panel (spec §9.2).
#
# Register it in ~/.claude/settings.json for SessionStart, UserPromptSubmit, Stop, Notification and
# SessionEnd (see docs/setup.md). Claude Code passes the event as JSON on stdin. This script hands it
# to the installed native host binary, which sends it to the BodyDouble app over its Unix socket, or
# appends it to ~/Library/Application Support/BodyDouble/agents.jsonl when the app is not running.
#
# It never fails the hook: Claude Code always continues.

BIN="${BODYDOUBLE_NATIVE_HOST:-$HOME/Library/Application Support/BodyDouble/bin/bodydouble-native-host}"
DIR="$HOME/Library/Application Support/BodyDouble"

input="$(cat)"

if [[ -x "$BIN" ]]; then
  printf '%s' "$input" | "$BIN" --agent-event >/dev/null 2>&1
  exit 0
fi

# No binary installed yet: keep the raw event so the app can read it later.
mkdir -p "$DIR"
printf '%s\n' "$(printf '%s' "$input" | tr -d '\n')" >> "$DIR/agents.jsonl"
exit 0
