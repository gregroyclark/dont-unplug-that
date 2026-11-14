# Photo analysis: platform requirements and acceptance plan

Updated November 14, 2026. Neither platform is certified end to end by this
review. An installable app is not evidence of working photo analysis.

## Current integration

| Surface | Implementation and native bridge | Remaining proof |
| --- | --- | --- |
| iPhone inference | Native Swift `FoundationModels`: `SystemLanguageModel`, image `Attachment`s, `LanguageModelSession`, and `@Generable` output. Requires the iOS 27 SDK/Swift 6.4 build branch, iOS 27+, eligible Apple Intelligence hardware, enabled intelligence, and available vision/guided-generation capabilities. No API key. | Compile with the required SDK, then test real photos on a compatible physical iPhone. The September review used Swift 6.3.3, which excludes this branch; the required native build remains unverified. |
| Android inference | Skip Fuse native Swift → generated JNI/Skip bridge → Kotlin ML Kit `Generation` → AICore/Gemini Nano. `genai-prompt:1.0.0-beta4` is already declared in `Skip/skip.yml`. The bridge exposes status, download, and inference; status errors now propagate to Swift. No cloud AI key. | Regenerate and compile the changed bridge; verify model status/download/inference on a supported physical phone. Android 9 installation support does not imply Prompt API eligibility. |
| Camera/library | SkipKit `withMediaPicker` returns native photo URLs; Android resolves URIs with `ContentResolver`. | Camera permissions, cancellation, one/two/three photos, and URI lifetime on both platforms. |
| Image geometry | Android inference uses `ImageDecoder` (API 28+) for orientation-aware, bounded software bitmaps. Canvas metadata uses bounds and EXIF rather than decoding a full camera image. Apple inference passes file URLs to Foundation Models, which handles image preprocessing. | Rotated/mirrored images, HEIC/JPEG, portrait/landscape, pin alignment before and after save. |
| Guide storage | Shared Swift guide model and existing local repository. Better Auth/D1/private R2 are optional sync integrations. | Save/reopen after process restart; separately test accounts and cross-device sync. |

The Vapor endpoint remains a deterministic development fixture. It is not a
production inference integration or fallback. The local/shared and Worker validators now accept 1–12 items consistently. The
Worker change must be deployed before releasing this app change for optional sync
of guides with fewer than five items. Older app clients may reject such guides;
coordinate client updates. That validation change requires no migration; the later sync/deletion improvements require migrations 0003 and 0004 as documented in README.md. No deployment was run.

No new server inference, API key,
model download service, or public photo upload was added.

## Changes in this patch

- Model readiness is visible before capture; capture requires an available model.
  Saved guides remain accessible even without model support.
- Retry and foreground refresh recover availability; downloads already in progress
  are rechecked every five seconds while the view is active.
- Android service-check exceptions retain diagnostic text rather than becoming a
  claim that the device is unsupported. `UNAVAILABLE` still cannot distinguish
  unsupported hardware from incomplete AICore configuration by itself.
- Old Apple OS versions, missing build integration, unavailable vision capabilities,
  and service-check failures have separate states.
- Inference rechecks readiness and uses a snapshot of its source photos.
- Model output accepts 1–12 grounded items, rejects an empty result, and no longer
  demands at least five items. Invalid coordinates and photo references are
  rejected instead of silently moving pins. Malformed JSON gets a retryable error.
- Android inference decodes at most 1600 pixels on the longest side, applies EXIF
  orientation, releases completed inference bitmaps, and checks for empty candidates.

Android uses `Skip/StructuredGuide.kt` for typed output when the pinned ML Kit
client reports that capability. The annotated payloads use KSP 2.3.6 and the
1.0.0-alpha1 schema compiler. Unsupported devices retain the validated JSON path;
failed or incomplete typed responses surface an error instead of silently running
a second inference. Both paths still pass through Swift's photo/index validation.
Neither structured output nor valid coordinates prove that an identification or
unplugging explanation is correct. Full Skip/native integration and physical-device
inference remain acceptance gates; container Kotlin checks do not establish either.

## Acceptance gates, in order

1. Record the actual phone model, OS, app version/build, model availability result,
   and service error (if any). Do not log photo bodies or inference transcripts.
2. Build Android and iOS with their supported toolchains after explicit native-build
   authorization. Check Android ARM64 library packaging and the generated throwing
   status bridge; ensure iOS compiles the real Foundation Models branch.
3. On supported physical devices, test fresh model setup, download completion,
   unavailable model, retry, leaving/returning to the app, and offline inference
   after model download. On unsupported devices, explain the limitation before
   asking for photos.
4. Complete capture → analyze → inspect pins → save → restart → reopen for one,
   two, and three photos. Include EXIF rotation/mirroring and unreadable images.
5. Evaluate representative setups against human-reviewed expected observations.
   Check identification, pin placement, uncertainty, hidden cable destinations,
   and dangerous or unsupported claims. Record model version and latency.
6. Verify optional auth/sync separately; do not make successful login a prerequisite
   for local photo analysis.

Broad Android/iPhone coverage is a separate architecture decision. The current
plan remains private on-device inference. Supporting phones excluded by these
system APIs requires evaluating another local vision runtime/model (including
size, licensing, performance, and device support), or an explicitly approved
change to the no-cloud-AI product constraint. Neither is a drop-in bridge fix.

## Current verification and deferred work

Greg explicitly chose container-only work and deferred item 3's physical-device
testing on November 10. Do not run host Xcode/Skip/Android tools, native builds,
or device inference without new authorization. Playwright remains suspended.

The portable checks run through the pinned non-root container harness:

```sh
docker compose --file verification/compose.yml up --build --abort-on-container-failure
docker compose --file verification/compose.yml down
```

All 79 shared, analysis, auth, persistence, sync, and coordinator tests passed,
and the selected SwiftUI files passed syntax parsing. Platform-only keychain,
photo codecs, and digest implementations are replaced for these tests. SwiftUI
was not type-checked or rendered and Foundation Models/ML Kit inference was not run.

Worker TypeScript checking and all 38 Worker tests passed against isolated local
D1/R2, including migrations, upload races, deletion recovery, and incremental sync.

The Android Kotlin helper compiled against the pinned Prompt beta4 API; its routing
and JSON round-trip checks passed in a non-root JDK container. The checked-in
`verification/` harness replaces manually prepared dependencies with an isolated
dependency image and offline Gradle/KSP checks of both schema providers and their
service registration. All 12 existing Android packaging policy tests passed.
This does not validate the full Skip build, JNI linkage, release shrinking, native
library packaging, or a phone's structured-output support.

Damaged-guide recovery now offers verified local copies and a lossless export of
the remaining metadata/photos. Portable tests cover byte preservation, account
ownership, photo hashes, and symlink rejection. The new recovery UI and native
file-sharing handoff still need platform type checking and device acceptance.

The September review generated the prior throwing status bridge with Skip 1.9.5.
That historical result is not a build of the current changes. Full native builds
and the physical-device acceptance gates above remain deferred.

## API references

- [Apple multimodal prompting](https://developer.apple.com/documentation/foundationmodels/analyzing-images-with-multimodal-prompting)
- [Apple iOS 27 capabilities](https://developer.apple.com/ios/whats-new/)
- [Google Prompt API setup and AICore troubleshooting](https://developers.google.com/ml-kit/genai/prompt/android/get-started)
- [Google Prompt API device support](https://developers.google.com/ml-kit/genai#device_support)
- [Android ImageDecoder](https://developer.android.com/reference/android/graphics/ImageDecoder)
