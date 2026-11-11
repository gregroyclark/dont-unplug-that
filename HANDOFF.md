# Don't Unplug That — session handoff

Updated 10 November 2026. These notes preserve context, not permission to build,
push, deploy, upload, or access another account's conversations or credentials.

- Objective and completion condition: implement the ten reviewed improvements
  sequentially, committing each completed fix locally as Greg before starting the
  next. Items 1, 2, and 4–10 are implemented; item 3's real-device acceptance
  testing is explicitly deferred by Greg's answer, “Keep container-only; defer
  item 3’s device testing.”
- Project path and branch: `/Users/gregclark/Code/personal/dont-unplug-that`,
  `master`, tracking `origin/master`. Preserve the old
  `/Users/gregclark/Documents/ChatGPT/speedrun-vibes` compatibility symlink.
  Confirm the working tree and HEAD before editing. No branch was created or pushed.
- Completed fixes and commits: `44983b9` delayed uploads preserve active photos;
  `0558313` interrupted local saves/indexes recover; `19b3cd0` expired sessions
  recover during authenticated operations; `c9ca951` the open saved guide follows
  sync changes; `b79eab2` account deletion resumes from durable progress;
  `b3241e0` per-guide queue failures do not block independent uploads; `0090170`
  Android typed output uses capability checks and KSP schemas; `bba7c86` sync uses
  bounded change pages and durable account cursors. Item 10, `f6dab9b`,
  extracts `AppCoordinator`, injects services, serializes operations, retains
  cancellable tasks, and rejects stale results.
- Relevant files: `App/Sources/DontUnplugThat/AppCoordinator.swift` owns operations;
  `GuideSession.swift` and `AccountSession.swift` own their domain state;
  `LocalGuideRepository.swift` owns recoverable storage;
  `SyncCoordinator.swift` applies and persists incremental pages;
  `Skip/StructuredGuide.kt` owns the Android schema boundary.
  `README.md` records migration order; `App/ANALYSIS-READINESS.md` records the
  platform integration and remaining acceptance gates.
- Decisions and constraints: retain native Swift/Skip, local-first guide history,
  optional Better Auth/D1/private R2 sync, and the Vapor fixture API/Container.
  No cloud-AI fallback or public photo sharing. Use non-root project containers
  for dependencies, tests, and builds; no host native-tool exception was granted.
  Playwright remains suspended. No GitHub pushes, arbitrary branches, destructive
  database actions, generative imagery, native input control, or unapproved
  internet disclosure of personal information. Ligonier repositories remain
  completely excluded from this account.
- Follow-up regression review: `d643383` makes local guide deletions recoverable
  with a durable removal marker, including stale/corrupt indexes; ambiguous
  restored copies are preserved. `SyncCoordinator.swift` now refreshes unresolved
  conflicts from incoming cloud revisions and tombstones before advancing the
  incremental cursor. Local edits stay intact until the user chooses a resolution.
  Both regressions were reproduced in container tests before their fixes.
- Verification: 67 portable Swift tests passed, with syntax-only checks of selected
  UI files; 37 local D1/R2 Worker tests and TypeScript checking passed. Android
  helper API compilation, routing/JSON checks, and standalone KSP provider
  generation/compilation passed in an isolated JDK container. Container boundaries
  were inspected: non-root, read-only root, scoped copied source, no host home,
  credentials, Docker socket, or project bind mounts; test runs had no network.
  Platform-only services in portable Swift tests are doubles. These results do
  not establish native UI/Skip/JNI, keychain/codecs, or physical-device behavior.
- Release prerequisites: apply additive migration `0003_account_deletion_receipts.sql`
  before the deletion-recovery Worker, and `0004_sync_changes.sql` before the
  incremental-sync Worker. Deploy the Worker before distributing the corresponding
  app. No migration touched a real database and no deployment/upload occurred.
  Device testing, full native builds, Android ARM64 packaging, release shrinking,
  and store readiness remain unverified. The historical August APK lacked a full
  ARM64 runtime; that artifact does not establish the state of current source.
- Existing authorization: this chat authorized local implementation and separate
  local commits using the configured Greg identity, without attribution footers.
  It did not authorize pushes, deployments, store uploads, native builds, or
  host tooling. Earlier release permissions do not waive the current agreement.
- Next action: review these local commits. Resume item 3 only after Greg changes
  the container-only decision and identifies compatible test devices. Consult
  `.github/DEPLOYMENT.md` for any separately authorized delivery work.

The original continuity setup kept both Codex registrations on the same checkout.
Its registration backup remains at
`/Users/gregclark/.codex/project-handoffs/dont-unplug-that-20260913/project-before.json`.
No account-specific history or authentication was copied during this work.
