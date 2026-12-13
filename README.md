# Don't Unplug That

Understand an unfamiliar physical setup before disconnecting anything.

The first product slice analyzes one to three photos, places numbered pins over
the equipment and connections it can identify, and explains:

- what each item likely is and does
- whether that conclusion is observed, inferred, or unclear
- what may stop or change if it is unplugged
- when the user should stop and ask a qualified technician

It is designed for unfamiliar networking, IT, AV, appliances, plumbing, and
electrical environments. It never declares that something is safe to unplug.
Guide history is local-first. An optional account syncs guides and private,
metadata-stripped photo derivatives across the user's devices; cloud AI and
public sharing remain out of scope.

The [Operations Handbook](Docs/Handbook/systems-data.pdf) covers the system
architecture, photo analysis and guide synchronization in three printable A4
sheets. [Individual sheets, previews and source references](Docs/Handbook/README.md)
are available alongside the handbook.

## Native app, small services

- `App/` is a Skip Fuse app. Its SwiftUI code runs on iOS and is compiled for Android by Skip.
- `Shared/` contains the `Codable` guide contract shared by the app and server.
- `Server/` is a Vapor API with a deterministic development fixture; production
  photo inference does not pass through it.
- `Cloudflare/` is a TypeScript Worker. Better Auth handles Apple and Google
  sign-in, D1 stores account and guide metadata, and private R2 objects hold
  sync-only photo derivatives.

The analysis experience remains native Swift/Skip on both platforms. Vapor is
kept as the fixture API behind a Cloudflare Container; it is not an auth or
photo-storage service.

`AppCoordinator` owns analysis, saves, account operations, and sync with injected
services and one explicit operation state. Views retain presentation/navigation
state. Cancellation holds the operation lock until the provider returns; late
analysis results are checked against the current guide session before saving.
Portable coordinator and persistence checks run with
`docker compose --file verification/compose.yml run --rm swift`.
They do not validate SwiftUI, keychain/photo codecs, JNI, or device inference.

Mobile builds use the canonical Worker host
`https://dont-unplug-that-api.gregroyclark.workers.dev` from shared Swift code,
so the same endpoint ships on iOS and Android. Local development can override
it with `DUT_API_BASE_URL`.

## Website and visual direction

`Website/` is the Daylight website, built with Astro. It includes an
interactive, clearly labeled sample guide; photo analysis remains in the native
app. Start it with `cd Website && npm install && npm run dev`. Build with
`npm run build`; the static site is emitted at `dist/client/`. Its bundled Sites
adapter is retained. Production hosting uses Cloudflare Workers Static Assets at
`https://dontunplugthat.com/`; deployment configuration lives in
`Website/wrangler.jsonc`.

The selected website and app design is preserved at `Design/daylight-selected.png`.
See `Design/README.md` for palette and product constraints. Design 1 (Field Guide)
was saved separately for a future project in Greg’s reusable design library.

## Repository map

```text
Website/   Daylight marketing website with an interactive example
Design/    Selected visual direction and QA evidence
App/       Skip Fuse mobile app for iOS and Android
Server/    Swift/Vapor API
Shared/    Shared Swift models and validation
Cloudflare/ Worker glue, generated bindings, and pinned deployment tooling
.github/   Pull-request validation and store/Cloudflare delivery workflows
```

## MVP flow

1. Pick or take a photo of the setup.
2. Analyze the photos on device: Apple Foundation Models on iOS and ML Kit GenAI
   backed by AICore and Gemini Nano on Android.
3. Receive 1–12 components or connections with normalized `x` and `y`
   coordinates tied to the source photo.
4. Tap a numbered pin to understand the item, the visual evidence, and the
   likely downstream impact of unplugging it.
5. Add a close-up or stop and ask a qualified technician when the evidence or
   physical risk is unclear.
6. Save the guide locally and, when signed in, sync it privately across devices.

The server fixture keeps the contract testable without becoming a cloud fallback
for private photos.

## Analysis readiness

Photo analysis depends on device-specific system models; installing the app does
not establish compatibility. See [platform integrations and acceptance gates](App/ANALYSIS-READINESS.md)
for the iOS 27/Apple Intelligence and Android Prompt API requirements, implemented
bridges, current limitations, and the physical-device verification plan.

## Local development

Requirements:

- macOS with Xcode 27 or newer for multimodal Apple Foundation Models
- Swift 6.4 or newer for the iOS 27 model integration
- Skip 1.9 or newer with its native Android toolchain
- Android Studio or the Android SDK for Android builds

Each package includes its own build instructions. No store credentials or AI keys belong in the repository.

### Cloudflare sync and Vapor fixture API

The Worker owns optional account and sync routes. Better Auth uses direct D1,
and guide photos are private R2 objects reachable only through authenticated
Worker routes. Sync uses explicit revisions and tombstones so concurrent edits
surface as conflicts instead of silently overwriting a guide. The existing
Vapor executable is deployed unchanged in one Cloudflare Container and receives
only exact `/health` and `/v1/guides/analyze` fixture requests with credentials
stripped. Cloudflare Containers require the Workers Paid plan.

Account deletion keeps a local progress journal until server deletion, local
ownership cleanup, and credential removal all finish. The Worker stores only a
hash of an opaque completion receipt so an interrupted device can confirm a lost
response after its account is gone. Apply `0003_account_deletion_receipts.sql`
and deploy the updated Worker before releasing the app's deletion-recovery flow.

Incremental sync requires `0004_sync_changes.sql` before the updated Worker.
The migration backfills existing guides and tombstones and tracks one monotonic
change marker per guide. New clients pull at most 50 changes per page and persist
an account-scoped cursor only after applying the complete page, including photos.
The Worker still serves full snapshots to older clients without cursor parameters.
Both paths fetch photo manifests in batches instead of issuing a query per guide.

Portable verification requires Docker with its daemon running and Docker Compose.
From the repository root, run all four isolated suites:

```sh
docker compose --file verification/compose.yml up --build --abort-on-container-failure
docker compose --file verification/compose.yml down
```

The [verification harness](verification/README.md) pins dependency images, installs
without host credentials, and runs Swift, Worker, Kotlin/KSP, and Android policy
checks offline as non-root users. No host language toolchains or manually prepared
JAR directory are needed. It does not run native builds, deploy, or contact a real
database. The new `container-verification.yml` workflow runs the same services.

For an independently authorized local Vapor fixture server listening on localhost,
the direct HTTP contract can be checked with:

```sh
curl --fail-with-body http://127.0.0.1:8080/health
curl --fail-with-body -H 'content-type: application/json' \
  --data '{"photos":[{"base64EncodedImage":"ZmFrZQ==","mediaType":"image/jpeg"}]}' \
  http://127.0.0.1:8080/v1/guides/analyze
```

Deployment dry runs and binding generation remain separate from these portable
tests. Run those tools in an appropriately isolated environment when changing
`wrangler.jsonc`; the generated `worker-configuration.d.ts` is committed and
checked in the existing API workflow.

## Delivery

Pull requests validate the shared models, server, and mobile app. Manual GitHub
Actions workflows package and submit builds to TestFlight and the Google Play
internal track after the corresponding store apps and repository secrets are
configured.

Store submission, processing, tester-group assignment, and successful installation on physical devices are separate acceptance gates. A green workflow alone does not prove on-device delivery.

Cloudflare API release runs through **Deploy API to Cloudflare** when API,
server, shared-model, or container changes reach `main` or `master`. The same workflow can be run manually with
an immutable, full 40-character commit SHA. Configure the
`cloudflare-production` protected environment before enabling the first
release. Provision the D1 database and private R2 bucket, apply the committed
migrations, and configure the Better Auth and OAuth secrets described in
`.github/DEPLOYMENT.md`. The job applies pending D1 migrations, uses an immediate
single-instance Container rollout, waits for
Cloudflare to report the named image and version ready, records the source SHA
and Wrangler deployment data, takes the URL reported by Wrangler rather than
assuming a workers.dev subdomain, and runs public `/health`, fixture analyze,
and blank-image `400` smoke tests. First-time provisioning can take several
minutes. View Worker logs and traces in Cloudflare Observability; do not add
image bodies or sensitive headers to logs.

For a full release rollback, manually redeploy a known-good commit SHA; that
rebuilds the matching Worker and Container image together. D1 migrations are
forward-only, so a rollback must remain compatible with already-applied schema.
`cd Cloudflare && npx wrangler rollback <version-id> --name dont-unplug-that-api`
rolls back only the Worker deployment and is appropriate only when the active
Container image and D1 schema remain compatible.

## Independent build and release pipelines

| Surface | Validation | Production delivery |
| --- | --- | --- |
| Website | `.github/workflows/website.yml` — Website changes only | Same workflow, after its build succeeds; `website-production` environment |
| Native app | `.github/workflows/native-validation.yml` — App and Shared changes | Manual `ios-testflight.yml` / `google-play-internal.yml` |
| API / fixture server | `.github/workflows/api-validation.yml` — Cloudflare, Server, Shared and container changes | `cloudflare-deploy.yml`; existing `cloudflare-production` environment |

A website-only push does not build the native app or deploy the API. Shared Swift
changes validate both native and API code. Debug APKs are retained for matching
native pushes, rather than every website or documentation push.

Configuration remains local to each surface: `Website/package.json` and
`Website/wrangler.jsonc`; `App/Package.swift`, `App/Darwin/` and `App/Android/`;
`Cloudflare/package.json`, `Cloudflare/wrangler.jsonc` and the server Dockerfile.
See `.github/DEPLOYMENT.md` for CI credential setup.
