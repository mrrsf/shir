# Agent guide

Shir is a Swift iOS app (iPhone, Apple Watch, CarPlay). Read README.md for the layout.

- The shipped app is `swift/ShirLab`; the kosher filter is the `swift/ShirKosher` package. Keep the filter's behavior in step with its tests in `swift/ShirKosher/Tests`.
- Commits go to `main`, titled `Shir X.Y: <user-facing change>`. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `swift/ShirLab/Info.plist` with every app change.
- The app only builds on macOS. Use the "Build Shir Swift (iOS)" and "Shir tests (simulators)" workflows to build and check it.
- After changing `swift/ShirLab/js/entry.js`, rebuild `Sources/ShirLab/Resources/shir.js` with `npm run build` in `swift/ShirLab/js`.
- The old Kotlin/Metrolist code is on the `archive/kotlin-metrolist` branch. Do not bring it back to `main`.
