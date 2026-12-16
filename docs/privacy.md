# Privacy

BodyDouble is designed for local-only operation.

- Runtime processing occurs locally.
- Screenshots are processed in memory only.
- Browser metadata is persisted only according to the app's privacy settings and protected-context rules.
- Protected apps and domains skip screenshot capture and redact titles/URLs.
- Network access is limited to explicit model setup workflows.
- After setup, inference runs offline.

Privacy tests should verify that no screenshots are written, image bytes are absent from logs, runtime HTTP requests are absent, and exports contain structured text only.

