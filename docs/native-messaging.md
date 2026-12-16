# Native Messaging

The Vivaldi extension uses Chromium Native Messaging:

```text
Vivaldi extension
    <-> Native Messaging over stdin/stdout
Native messaging relay executable
    <-> Unix domain socket
Swift application
```

The extension never opens a public localhost listener. The app-side Unix socket must live under the user's Application Support directory and use user-only permissions.

Messages use protocol version `1`. The schemas live in `shared/protocol/`.

Current development implementation:

- `bodydouble-menu-app` starts an app-side Unix socket at the default Application Support path.
- `bodydouble-native-host` reads Chromium native messages from stdin and forwards recognized extension payloads to that socket.
- If the app returns a valid extension-bound message, the native host writes it to stdout as a Chromium native-message frame.
- Extension active-tab messages update app-side tab state.
- The long-lived native host polls the local app socket four times per second, so queued close-tab commands reach the extension without waiting for a tab-change event.
- The extension re-reads the exact tab and verifies its current domain immediately before closing it.
- For development, set `BODYDOUBLE_BRIDGE_SOCKET` before launching `bodydouble-native-host` to use a non-default socket path.

The installer validates the extension ID, executable host path, generated JSON, and allowed origin before reporting success.
