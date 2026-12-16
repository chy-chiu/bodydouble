# Architecture

BodyDouble is split into replaceable local components:

- Native macOS app: menu-bar UI, dashboard, settings, monitoring orchestration, notifications, overlays, and persistence.
- `BodyDoubleCore`: deterministic domain logic shared by the app and tests.
- Vivaldi extension: active tab metadata and exact-tab close command handling.
- Native messaging host: stdio bridge between Chromium Native Messaging and the app Unix socket.
- Python inference sidecar: local MLX/MLX-VLM runtime behind a Unix domain socket.

The policy engine is deterministic application code. Models may classify activity or generate wording, but they cannot directly mutate settings, close tabs, terminate apps, or write database changes.

The optional assistant viewer is also local-only. SceneKit loads converted Mixamo assets directly; the core VRM probe validates bounded glTF metadata without rendering or conversion. A future direct VRM runtime must remain a replaceable, bundled adapter rather than adding remote asset processing.
