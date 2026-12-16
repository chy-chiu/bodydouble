# macOS Packaging

`BodyDouble.xcodeproj` is the maintained native project. It references the authoritative sources in `Sources/BodyDoubleCore` and `Sources/BodyDoubleMenuApp` directly, so the Xcode and SwiftPM builds cannot drift into separate implementations.

Open the shared `BodyDouble` scheme to run the app. A signing-free command-line build is also available:

```sh
xcodebuild \
  -project macos/BodyDouble.xcodeproj \
  -scheme BodyDouble \
  -configuration Debug \
  -derivedDataPath .build/xcode-derived \
  CODE_SIGNING_ALLOWED=NO \
  build
```

The committed Info.plist contains the local-only networking and screen-capture usage declarations. The entitlement set deliberately does not enable App Sandbox: Accessibility observation, ScreenCaptureKit, app termination, native browser messaging, and an optional local model sidecar all require capabilities that are unsuitable for a sandboxed build.

For distribution, first store App Store Connect credentials in the keychain with `xcrun notarytool store-credentials`. Then set `BODYDOUBLE_DEVELOPMENT_TEAM` and `BODYDOUBLE_NOTARY_PROFILE` and run `scripts/archive-release.sh`. The script archives with a Developer ID Application identity, exports, verifies, submits a zip for notarization, staples the app, and runs Gatekeeper assessment. It refuses to overwrite `.build/release`.

A release cannot be signed in a checkout that has no Developer ID identity or Apple developer team. `scripts/build-dev-app.sh` remains the quick ad-hoc SwiftPM development path.
