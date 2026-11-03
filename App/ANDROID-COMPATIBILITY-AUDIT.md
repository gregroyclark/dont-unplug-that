# Android compatibility audit — 2 November 2026

Status: all five findings below have been addressed in source. Container checks
passed, followed by a fresh native APK build and API 36 ARM64 emulator checks
under a one-time host-tooling exception. See the
[native verification report](ANDROID-NATIVE-VERIFICATION-2026-11-02.md).
Physical-device acceptance remains open; universal compatibility is not certified.

Reviewed `/Users/gregclark/Code/personal/dont-unplug-that`, branch `master`, HEAD
`579d51bf802820cc1f20eefdaee06a744a28b7ca`. Existing Cloudflare, Website, and
`.wrangler/` changes were preserved. The initial scan added only this report.
Greg subsequently authorized fixing all five findings and verification in
containers, while prohibiting pushes and deployments. The subsequent one-time
exception authorized the local native APK build and verification described in
the linked report. No workflow dispatch, deployment, commit, or push was performed.

## Remediation — November 2, 2026

1. `SelectedPhotoView` now selects `AsyncImage` with `os(Android)` and displays an
   actionable failure message instead of an indefinite loading indicator.
2. Gradle packages only `arm64-v8a`. Native export explicitly selects `aarch64`,
   and the Play build passes `SKIP_EXPORT_ARCHS=aarch64`. The new artifact checker
   validates the packaged ABI, ARM64 ELF machine types, app/runtime presence,
   transitive native dependencies, ELF LOAD alignment, and APK ZIP alignment.
   Both workflows invoke it before retaining/uploading artifacts.
3. Android derivatives use a bounded, software `ImageDecoder` allocation before
   decoding. The API applies orientation. Replaced and final bitmaps are released,
   including error paths, and JPEG encoder failure is checked. The obsolete
   below-API-28 fallback was removed; API 28 was already the app minimum.
4. `MainActivity` uses `singleTask` for the dependency's existing-activity listener.
   The intent filter accepts the dependency's pathless probe; `AuthClient` still
   rejects wrong scheme, host, path, state, and missing codes before exchange.
   New route-rejection tests cover the broader intent receiver.
5. `allowBackup` is false, and legacy backup, cloud-backup, and device-transfer
   rules exclude every app-storage domain, including original camera files on
   external app storage. App sync remains the explicit way to move guides.

Verification of the fixes:

- 17 Swift shared/analysis/auth contract tests passed in the pinned Swift 6.1.3
  container below, including five invalid-route cases. Callback tests use the
  production `AuthClient` with test doubles for PKCE/keychain dependencies;
  these are not cryptography, keystore, or live OAuth tests.
- 12 Python packaging/policy tests passed. Valid synthetic APK/AAB metadata is
  accepted; incomplete ABIs, missing runtime dependencies, wrong ELF machine,
  truncated ELF, 4 KB LOAD alignment, and bad APK ZIP alignment are rejected.
- The historical September APK was rejected for its dependency-only
  `armeabi-v7a` library. It was not modified, rebuilt, or redistributed.
- Skip 1.9.5 regenerated both Kotlin and Swift bridge sources in a Linux container
  using cached dependency symbol metadata. The Linux tool archive was checked
  against the checksum in the locked Skip package:
  `17acfff4459c48b8245a8b77ce96a784c2a27fe4ff2e7e988128ff147085ed99`.
  Existing actor-inference warnings for external ML Kit calls remain.
- The native Android branch of `SelectedPhotoView.swift` passed Swift syntax
  parsing with target `aarch64-unknown-linux-android28`. This is not SwiftUI
  type checking or a rendering test.
- Seven checks passed on the actual generated Kotlin derivative function with
  Android/Skip test doubles: large landscape and portrait inputs, repeated
  photos, resizing, encoder/decoder/scaling failures, and final size rejection.
  These verify bounded allocation requests and bitmap ownership, not codecs,
  actual native memory consumption, EXIF behavior, or JNI. Kotlin 2.2.0's compiler
  archive matched its published SHA-256
  `1adb6f1a5845ba0aa5a59e412e44c8e405236b957de1a9683619f1dca3b16932`.
  The non-root, network-disabled JDK 17 container used
  `eclipse-temurin@sha256:1a81c5a86757bc34a0caa6d9e2431da55a5130c25d1ec601b514a817fab7d490`.
- Both changed workflows passed YAML parsing and all 22 shell blocks passed
  `bash -n` in a non-root, network-disabled container pinned to
  `ruby@sha256:3e82fd89ddb7367531f78392eb8c9742474e791df2fc12a4ac640d01407c6ae0`.

Full app builds remain unavailable in the Linux-container workflow because
[Skip requires macOS/Xcode for complete apps](https://skip.dev/docs/faq/#can-skip-run-on-linux-or-windows).
The initial verification was limited to containers. The later one-time host
exception enabled the native build and runtime checks in the linked report;
physical-device inference, live browser OAuth, backup execution, and live sync
remain untested. See `ANDROID-TESTING.md` for test entry points.

## Original findings (before the fixes; line numbers refer to the reviewed baseline)

### 1. P1 — Android photo views render a placeholder

`Sources/DontUnplugThat/SelectedPhotoView.swift:14–40` puts `AsyncImage` behind
`#if SKIP`, followed by iOS/macOS cases and a placeholder fallback. This module
uses Skip Fuse native mode. Its view body executes as compiled Swift, where
`os(Android)` is true and `SKIP` is false. The generated Kotlin view delegates
its body back to Swift; it does not implement this image-loading branch.

Consequently, selected-photo thumbnails, the annotated canvas, and saved-guide
photos take the placeholder branch on Android. Pins cannot be meaningfully
inspected against their source image. This is a source-level finding; no device
reproduction was performed in this audit.

Use the native Android condition for the image view and verify both content URIs
from the picker/camera and local file URLs from saved guides. Preserve image
orientation and show a recoverable error for unreadable images. See
[Skip's conditional compilation rules](https://skip.dev/docs/platformcustomization/).

### 2. P1 — The available APK advertises incomplete CPU architectures

`Android/app/build.gradle.kts:25–41` does not restrict packaged ABIs. Inspection
of the September 7 local APK found:

| ABI | Packaged native libraries | App library present |
| --- | ---: | --- |
| arm64-v8a | 34 | Yes |
| armeabi-v7a | 1 | No |
| x86 | 1 | No |
| x86_64 | 1 | No |

The last three contain only `libandroidx.graphics.path.so`, with no
`libDontUnplugThat.so` or Swift runtime. A device selecting one of those ABIs
cannot load the app's native entry point. Either package the complete app and
runtime for each declared ABI or filter out the unsupported ABIs. Restricting
production to ARM64 is a reasonable initial scope for the supported AI devices.

The current Google Play workflow checks bundle existence and signature at
`../.github/workflows/google-play-internal.yml:180–193`, but not ABI completeness
or native alignment. The generated local Swift build task uses `--arch automatic`;
both native workflows select Intel runners. This is a reason to enforce artifact
checks, not evidence that an uninspected current release AAB is missing ARM64.

### 3. P2 — Saving a large photo can exhaust memory after analysis succeeds

`Sources/DontUnplugThat/GuidePhotoDerivative.swift:169–188` decodes the original
image at full resolution and only then resizes it. Intermediate bitmaps are not
explicitly released. The inference path bounds its decode to 1600 pixels, but
the saving path does not bound the initial allocation. A 200-megapixel image at
four bytes per pixel alone requires about 800 MB, before copies and other app
memory. Actual allocation depends on image format and decoder configuration.

This affects local use too: `ContentView.swift:334–343` awaits derivative creation
and saving before displaying the successful guide. A memory failure can therefore
lose the result even when sync is disabled. Decode directly to the required size,
release replaced/final bitmaps, and handle JPEG encoding failure. Verify with
large JPEG/HEIC inputs and repeated three-photo runs on a physical device. See
[Android's bitmap-memory guidance](https://developer.android.com/topic/performance/graphics/load-bitmap).

### 4. P2 — Sign-in fallback does not reliably return to the waiting activity

`Android/app/src/main/AndroidManifest.xml:38–55` leaves `MainActivity` in the
default `standard` launch mode. The pinned SkipAuthenticationServices 0.1.0
Custom Tabs fallback waits for `addOnNewIntentListener` on the existing activity.
A callback that creates another activity cannot complete that waiting session.
There is no app-level callback forwarding or cold-start recovery implementation.

There is a second mismatch: the dependency probes `dontunplugthat://auth`, while
the manifest requires a `/callback` path. Its callback-filter assertion therefore
fails when assertions are enabled. This path is used when the selected browser
does not support Auth Tab; success in an Auth Tab browser would not validate it.

Align callback delivery, lifecycle handling, and filter validation with the
dependency without weakening the state/PKCE checks in `AuthClient`. Test success,
cancellation, and returning to the app in both browser paths. Dependency source
was inspected at the exact locked revision
`6ebda51ac9c2d2160a33c2563666ef1044ca89f2`, with a clean dependency checkout.
See [Android activity launch behavior](https://developer.android.com/guide/topics/manifest/activity-element#lmode).

### 5. P2 — System backup can upload photos without enabling app sync

The manifest enables backup. Both `Android/app/src/main/res/xml/backup_rules.xml`
and `data_extraction_rules.xml` exclude only the keychain preferences. Saved
guide files and photos remain eligible for Android cloud backup, as do camera
temporary files in the app's external pictures directory. On devices with
system backup enabled, this conflicts with the unqualified “Photos stay on this
device” message and the expectation that uploading photos requires opting into
sync.

Exclude private guide/photo storage from cloud backup or explicitly reconcile the
product's privacy promise with system backup. Decide device-transfer behavior
separately, and verify the actual storage paths before changing exclusions. No
backup operation or photo upload was performed here. See
[Android Auto Backup defaults](https://developer.android.com/identity/data/autobackup).

## What “compatible” must mean

Installation support and inference support are separate. The September build's
companion merged manifest declares API 28 minimum and API 36 target. Its viable
app runtime is ARM64. These observations do not establish the configuration or
behavior of a newly built release.

Photo analysis additionally requires a device supported by ML Kit direct model
access (the Prompt API), functioning AICore, and an available/downloaded model.
Support for another Gemini Nano feature does not establish Prompt API support.
Google also excludes unlocked bootloaders and restricts inference to the top
foreground application. Consult the current
[device support list](https://developers.google.com/ml-kit/genai#device_support)
and [setup requirements](https://developers.google.com/ml-kit/genai/prompt/android/get-started).
The pinned `genai-prompt:1.0.0-beta4` matches Google's setup documentation checked
on this audit date.

Different supported devices run different Nano versions and may produce different
answers from the same prompt. Valid JSON and in-bounds pins do not establish that
the equipment identification, pin placement, or unplugging explanation is correct.

## Initial scan verification (before the fixes)

- Passed all 13 existing portable tests: eight shared-model tests and five
  analysis-response tests. Unmodified source/test files were copied into a
  dependency-free temporary Swift package. This follows the isolation approach
  of `scripts/test-analysis-contract.py`, using Linux `swift test` instead of its
  macOS-only `xcrun` invocation.
- Tests ran in Swift 6.1.3, pinned image
  `swift@sha256:b92f10f1dbea5e5dae5d4b05a5a70c477a69d00cce2a18611363b61adf01e172`,
  as UID/GID 65532 with networking disabled, all capabilities dropped, no-new-privileges,
  a read-only root filesystem, and dedicated temporary filesystems for outputs.
  Only the allowlisted source copy was mounted read-only. No home, credentials,
  Docker socket, or personal browser data was exposed. Initial container attempts
  failed on cache/temp execution permissions; the final isolated run passed.
- Inspected every `.so` in
  `.build/Android/app/outputs/apk/debug/app-debug.apk` in a separate non-root,
  network-disabled Python container with only that APK mounted read-only.
  All inspected ELF LOAD segment alignments were at least 16 KB, and all
  uncompressed native-library ZIP offsets were 16 KB aligned. These are static
  checks, not a 16 KB device launch test. See
  [Android's page-size requirements](https://developer.android.com/guide/practices/page-sizes).
- APK SHA-256:
  `c6fbe6c39307886232e5929a2f3d1e3f7cc25b4bfc42447738af7c97f4898db7`.
  It matches the hash recorded in `ANDROID-TESTING.md` for the hosted September
  build. The public download was not fetched or revalidated. The APK predates the
  September 13 analysis fixes and cannot validate the current source.

No Android runtime, JNI, ML Kit inference, camera, browser auth, keystore, native
photo processing, or live account sync was executed. The prior September emulator
smoke result in `../Design/native-qa.md` is historical, not a result of this audit.
No Playwright or browser automation was used.

## Remaining acceptance work

For release acceptance, use the exact candidate APK/AAB and record its
source revision, hash, signing/build mode, device model, Android version, page
size, model version, and result. The existing readiness document remains the
detailed inference acceptance plan.

| Coverage | Required checks |
| --- | --- |
| Artifact and release | Complete native dependencies for every advertised ABI; minimum/target SDK; ELF and ZIP alignment; release shrinking; install, cold launch, and upgrade from the previous signed build |
| Baseline Android shell | Minimum supported OS and current OS; unsupported/missing AICore; saved guides remain usable; no request for photos before model readiness |
| Eligible physical devices | Representative supported devices across Nano versions and manufacturers; fresh download, failed download/retry, offline inference, quota/busy errors, background/foreground transitions |
| Photo lifecycle | Camera permission allow/deny, picker/camera cancellation, one/two/three photos, large images, JPEG/HEIC, all EXIF orientations, expired/unreadable URIs, save/restart/reopen, low storage |
| UI and accessibility | Small phones, large text/display scaling, TalkBack, landscape, fold/unfold, tablets, multiwindow, system bars and Back navigation |
| Optional sync | Auth Tab and fallback browsers, cancellation, offline restart/retry, local-only use, upload/download integrity, conflicts and deletion using disposable test accounts |
| Analysis quality | Human-reviewed representative setups; correct visible evidence, pin placement, uncertainty, hidden destinations and safety escalation across model versions |

Authorization covered all five fixes, container verification, and the subsequent
one-time native host build/verification run. Future host-only native tooling
still needs an exception to container isolation. No workflow dispatch, store
upload, production mutation, or GitHub push is authorized by this report.
