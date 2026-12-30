# Agent guide

Shir is a Swift app for iPhone, Apple Watch and CarPlay, with a separate Android app. Read README.md for the layout.

- The shipped app is `swift/ShirLab`; the kosher filter is the `swift/ShirKosher` package. Keep the filter's behavior in step with its tests in `swift/ShirKosher/Tests`.
- Commits go to `main`, titled `Shir X.Y: <user-facing change>`. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `swift/ShirLab/Info.plist` with every app change.
- The app only builds on macOS. Use the "Build Shir Swift (iOS)" and "Shir tests (simulators)" workflows to build and check it.
- After changing `swift/ShirLab/js/entry.js`, rebuild `Sources/ShirLab/Resources/shir.js` with `npm run build` in `swift/ShirLab/js`.
- `android/` is a separate app for Android, not the old Kotlin code. It takes `shir.js`, `kosher_seed.json` and `kosher_ids.json` straight from `swift/`, so a change to the engine or the lists reaches both. A change to the filter's rules has to be made in `android/kosher` too, and one to the shape of the account's library in `android/app/.../Models.kt`.
- Android releases: raise `versionName` in `android/app/build.gradle.kts`, then run the "Build Shir Android" workflow. It tests, signs and publishes the APK, and the app offers the update by itself. Pushing to the `android-check` branch runs "Shir Android check", which uses the app on an emulator and keeps pictures. YouTube gives GitHub's servers no songs, so that check plays a sample.
- Never commit a real server address, project name or key. The code has stand-ins (`….shir.invalid`, `shir-project`, `shir-web-key`, `shir-team-id`); `scripts/private.py` puts the real ones into a copy just before it is built. A new server needs a new stand-in, in the secret `SHIR_PRIVATE` and in the private copy of it.
