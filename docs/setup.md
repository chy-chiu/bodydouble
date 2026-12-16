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

For normal native development, open `macos/BodyDouble.xcodeproj` and use the shared `BodyDouble` scheme. The Developer ID archive/notarization flow is documented in `macos/README.md` and requires an Apple developer team plus a notary keychain profile.

Install the native host and load the extension (spec §7.2):

```sh
scripts/install-native-host.sh
```

With no arguments the script builds the host in release mode, copies it to `~/Library/Application Support/BodyDouble/bin/`, and registers it for the extension ID `hgfinjkihkbkeeajdnjcakhbmbcfcjme`. The ID is fixed by the `key` in `extension/manifest.json`, so it is the same on every unpacked load. Then in Vivaldi:

1. Open `vivaldi://extensions`, enable Developer mode, choose Load unpacked and select `extension/`.
2. Open the extension's details and turn on **Allow in Private**. Without it, private windows are only covered by the app's backup checks.
3. Start the app. Settings → Blocklist should show "Extension 0.2.0 connected".

To register another ID or host binary: `scripts/install-native-host.sh EXTENSION_ID /absolute/path/to/bodydouble-native-host`.

Claude API key (roasts and blocker help; spec §12.1): set `ANTHROPIC_API_KEY` in the app's environment, or paste a key in Settings → Blocklist → Save key to store it in the Keychain. Without a key, cards use the built-in templates. Each rebuild of the ad-hoc signed dev app may make macOS ask again for Keychain access.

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

The candidate registry is editable at `inference/model-candidates.json` and displays estimated disk and memory requirements. Downloads require interactive confirmation. `record` stores absolute paths in `~/Library/Application Support/BodyDouble/models.json` with mode `0600`; `verify` performs real component loads; `offline` is refused until verification succeeds and makes subsequent Hugging Face/Transformers loads offline-only. Install `inference[transformers-vlm]` for the Torch/Torchvision path; CPU execution is disabled unless explicitly opted in because it is too slow for monitoring.

To let the native app supervise the Unix-socket sidecar with bounded restarts, launch it with explicit local paths:

```sh
export BODYDOUBLE_SIDECAR_PYTHON="$PWD/.venv/bin/python"
export BODYDOUBLE_SIDECAR_MODULE_ROOT="$PWD/inference"
export BODYDOUBLE_SIDECAR_RESTART_LIMIT=3
open .build/dev-app/BodyDouble.app
```

When those variables are absent, BodyDouble never spawns a sidecar process. It can still use an independently managed sidecar or the configured localhost OpenAI-compatible VLM.
