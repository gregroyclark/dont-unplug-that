# Android test APK

The fresh November 2 build, exact local APK, native runtime checks, and current
Mac toolchain workaround are recorded in the
[native verification report](ANDROID-NATIVE-VERIFICATION-2026-11-02.md).

The subsequent [guide experience and reliability fixes](UX-RELIABILITY-2026-11-02.md)
passed 39 portable container tests but are not included in that APK. They still
need a newly authorized native build and UI verification.

From `App/`, with Skip, its Swift Android SDK, Gradle, Java and the Android SDK installed:

```sh
SKIP_EXPORT_ARCHS=aarch64 \
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
ANDROID_HOME="$HOME/Library/Android/sdk" \
gradle -p Android :app:assembleDebug --no-daemon --console=plain --max-workers=2
python3 scripts/verify-android-artifact.py .build/Android/app/outputs/apk/debug/app-debug.apk
```

Run native builds only in an authorized environment. Skip's full app pipeline
requires macOS/Xcode; the Linux container checks below do not produce a new APK.
Host execution still requires an exception to the container working agreement.
`SKIP_EXPORT_ARCHS=aarch64` is required for Intel build hosts as well as ARM hosts;
the app deliberately packages only `arm64-v8a`. Both native CI export and Play
bundle configuration select ARM64 and reject incomplete or misaligned libraries.

The APK is written to `.build/Android/app/outputs/apk/debug/app-debug.apk`. This
builds locally and signs with the local debug key; it does not upload to Google
Play or GitHub. Android 9 or newer and ARM64 are required. On-device AI additionally
requires supported hardware/model availability.

Copy the verified APK to your Android device, open it, and allow installation from
that source when Android prompts. Keep using the same debug key for test upgrades.
A store-signed installation cannot be replaced by this debug-signed APK.

See `../Design/native-qa.md` for historical device checks and limitations. Android
icons are bundled from Phosphor under the license in
`Sources/DontUnplugThat/Resources/Phosphor-LICENSE.txt`.

## Container checks — November 2, 2026

The fixes and exact verification limits are recorded in
[the compatibility audit](ANDROID-COMPATIBILITY-AUDIT.md). In a non-root container
with an allowlisted source copy and temporary writable build directories, run:

```sh
python3 App/scripts/test-analysis-contract.py
python3 -B -m unittest discover -s App/Tests/AndroidCompatibility -v
```

The first command requires Swift 6.1+ and checks shared models, analysis response
validation, auth callbacks, guide/account sessions, persistence, and sync. Its
platform-only PKCE, keychain, digest, and photo-codec dependencies are test doubles;
the ordinary app test target still uses the real implementations. It also parses
the changed UI source for syntax, without native type checking or rendering. The second uses
Python's standard library to check APK/AAB validation and manifest/backup policies.

For image ownership checks, generate the current Kotlin using the locked Skip
1.9.5 tool, then run the following inside a JDK container with Kotlin 2.2.0:

```sh
bash App/scripts/test-android-derivative.sh /path/to/kotlinc/bin/kotlinc /path/to/generated/GuidePhotoDerivative.kt
```

This compiles and executes the exact generated processing function with Android
and Skip test doubles. It verifies allocation bounds and bitmap release paths;
it does not run Android codecs, JNI, or a device UI. Keep the physical-device
acceptance checks in `ANALYSIS-READINESS.md` open.

Android system cloud backup and device transfer are disabled for app data. To
carry guides to another device, explicitly enable private app sync first.

## Hosted Daylight test build — September 7, 2026

This historical build does not contain the November compatibility fixes. Its
extra dependency-only ABIs fail the new artifact validator; use a newly built and
verified ARM64 APK for acceptance testing.

[Download the signed test APK](https://pub-3c0f7758d6b34898bdde0c139916434e.r2.dev/Dont-Unplug-That-Daylight-2026-09-07.apk).

The file is hosted in the dedicated `dont-unplug-that-downloads` R2 bucket. Its public test URL serves the APK as an attachment. Do not place user photos, credentials, or private data in this bucket. The separate `dont-unplug-that-guide-photos` bucket remains private.

SHA-256: `c6fbe6c39307886232e5929a2f3d1e3f7cc25b4bfc42447738af7c97f4898db7`.

If the phone browser stalls while finalizing the APK download, use the [ZIP download](https://pub-3c0f7758d6b34898bdde0c139916434e.r2.dev/Dont-Unplug-That-Daylight-2026-09-07.zip) (75.14 MB). Extract it and open `Dont-Unplug-That-Daylight.apk`. The archive contains the identical signed APK; no app changes or rebuild are involved.

ZIP SHA-256: `bc7a4ee13f16f2c37d19387eab07b6b5e4dd4782cb24e8dda9aafa4130b0e8e8`.
