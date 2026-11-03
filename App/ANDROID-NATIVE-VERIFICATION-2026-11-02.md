# Fresh Android APK verification — November 2, 2026

Built and verified locally under Greg's one-time exception to container isolation.
No app source changes were needed during this verification. The existing working
tree changes were preserved. Nothing was committed, pushed, deployed, or uploaded.
This exception does not authorize future native host builds.

## Artifact

- Source: `master`, HEAD `579d51bf802820cc1f20eefdaee06a744a28b7ca`, with the five
  uncommitted Android compatibility fixes recorded in `ANDROID-COMPATIBILITY-AUDIT.md`.
- APK: [Dont-Unplug-That-Android-2026-11-02.apk](.build/native-verification-20261102.wzhdt_kh/Dont-Unplug-That-Android-2026-11-02.apk).
- Package: `com.dontunplugthat.app`; version `0.0.1` (1); debug signed.
- Minimum Android API: 28 (Android 9); target/compile API: 36 (Android 16).
- ABI: `arm64-v8a` only; 34 native libraries; size: 249,583,011 bytes.
- SHA-256: `8cf9054d11db9d648a3da20083e2df7e08e898a7a0c88ddd09746d1b01ede5fc`.
- Signing certificate SHA-256: `94e80b3480de24c36d4fdff16e3dc4660ac585c25f9f3a3d944ffc516786d57b`.

The previous September APK was preserved separately in the same build-record
directory as `previous-app-debug.apk`. The hosted September downloads were not
changed. This local APK is a test build, not a store release.

## Passed checks

- Gradle `:app:assembleDebug` compiled the current Kotlin and native Swift code
  and packaged a fresh APK. The APK's `libDontUnplugThat.so` exactly matches the
  newly compiled library, SHA-256
  `4f2adb8dd8d0df023c3ba3bfa3882aa379f72c0aa2984dab614684442024d5d0`.
- APK Signature Scheme v2 verification passed. `zipalign -c -P 16 4` passed.
- `scripts/verify-android-artifact.py` confirmed ARM64-only packaging, required
  app/runtime libraries, complete native dependencies, and 16 KB ELF/ZIP alignment.
- The packaged manifest contains `allowBackup=false`, `singleTask`, and the
  pathless `dontunplugthat://auth` receiver. Compiled backup rules exclude all
  nine storage domains from legacy backup, cloud backup, and device transfer.
- Installation and ordinary cold launch passed on a separate, headless Android
  16/API 36 ARM64 emulator with 4 KB pages. The application loaded its Swift
  library and initialized the native bridge successfully.
- Eleven instrumentation assertions passed against this APK: the installed
  backup flag; the pathless callback probe and launch mode; three real photo
  derivatives from file URIs; three from FileProvider content URIs; unreadable
  photo rejection; impossible byte-budget rejection; and delivery of a callback
  to the existing activity's `onNewIntent` listener. These exercised Android's
  actual decoder and the Swift JNI result constructor, without platform doubles.
- A local-only saved-guide fixture reopened after a cold launch. The photo
  rendered in the thumbnail and annotated canvas, and its numbered pin remained
  visible. The fixture uses the existing bundled sample photo and contains no
  inference result. Evidence: [saved photo and pin](.build/native-verification-20261102.wzhdt_kh/saved-photo-guide.png).
- After temporarily moving the test photo aside and restarting the app, the
  library and guide UI displayed the unreadable-photo recovery message. The
  fixture photo was subsequently restored. Evidence:
  [unreadable photo](.build/native-verification-20261102.wzhdt_kh/unreadable-photo-final.png).
- With no eligible on-device model, the app displayed the model-unavailable state
  and disabled adding photos while still allowing a saved guide to open.
- No crash entries were recorded during the final UI checks. The agent-owned
  emulator was stopped after verification; pre-existing emulators were not used.

## Toolchain and reproduction

The successful build used Skip 1.9.5, Gradle 9.7.0, JDK 17.0.20, Xcode 27.2 for
Skip's prebuild, and the installed Swift 6.3.2 Android SDK/toolchain. The native
Swift build required the matching macOS 26.5 SDK for host plugin compilation.
Gradle 9.3.1 failed the Android plugin's minimum-version check.

The generated Gradle task clears `DEVELOPER_DIR`, and Skip 1.9.5 also clears
`SDKROOT` before invoking Swift. The ordinary build therefore failed during
native build-tool plugin planning on this Mac. Direct Swift compilation with
the matching SDK succeeded. A temporary toolchain adapter then restored
`SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk` and
`DEVELOPER_DIR=/Library/Developer/CommandLineTools` immediately before invoking
the installed Swift 6.3.2 executable. All other toolchain files are symlinks to
that installed toolchain. No installed tooling, system selection, source file,
or dependency pin was changed; no Gradle native-build task was skipped.

The adapter is in `.build/native-verification-20261102.wzhdt_kh/toolchains`.
For this retained local setup, the successful command from the repository root
was equivalent to:

```sh
JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
ANDROID_HOME=/Users/gregclark/Library/Android/sdk \
SKIP_EXPORT_ARCHS=aarch64 \
SWIFT_TOOLCHAIN_DIR="$PWD/App/.build/native-verification-20261102.wzhdt_kh/toolchains" \
/opt/homebrew/bin/gradle -p App/Android :app:assembleDebug \
  --no-daemon --console=plain --max-workers=2
```

Re-running host builds still requires authorization. The build-record directory
contains `native-build-final.log`, `verification.json`, the APK checksum,
compiled manifest/rule dumps, the temporary instrumentation source/APK and its
passing `instrumentation-result2.txt`, screenshots, and pre-build file hashes.
The first instrumentation attempt ran before application initialization; waiting
for the main thread to finish initialization resolved that test-harness race.

## Remaining acceptance limits

This validates one fresh debug APK on one emulator, not every compatible device.
The 16 KB checks are static; this emulator used 4 KB pages. Physical-device
inference, large JPEG/HEIC and EXIF coverage, low-memory behavior, minimum-OS
runtime coverage, live browser OAuth, account sync, actual backup/transfer
execution, and signed release/AAB shrinking remain open. See
`ANALYSIS-READINESS.md` and the compatibility audit's acceptance matrix.
