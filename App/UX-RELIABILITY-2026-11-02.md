# Guide experience and reliability fixes

Implemented locally on `master`, November 2, 2026. No commit, push, deployment,
native build, emulator launch, or live account operation was performed for this batch.
The earlier native-build exception and APK verification predate these changes.

## Changes

- `GuideSession` owns the active photo, selected item, analysis result, and save
  state. Opening a guide selects the first item's actual photo. Switching photos
  selects an item in that photo or clears the explanation; selecting an item
  selects its photo too.
- Completed analysis is displayed before persistence. A storage failure keeps
  the result and source photos in memory, exposes **Retry saving**, and requires
  confirmation before discarding the unsaved result. Retry saves the existing
  result without rerunning inference. Saving and optional sync have separate UI
  state; an old save completion cannot change a newer session.
- `AccountSession` distinguishes signed out, restoring, signed in, and temporarily
  unavailable. Foreground entry and explicit retry restore a saved session after
  an offline launch. Expired sessions return to sign-in. Local sign-out clears
  both credentials and account state even if remote revocation fails; a remote
  failure is reported separately. A local credential-storage failure still throws.
- Guide deletion requires confirmation with its scope: **Remove from this
  device** for local-only guides, **Delete everywhere** for cloud-owned guides.
  Cloud deletion retains the original owner and revision while offline or signed
  out, and shows its pending status until sync finishes. A stale confirmation
  cannot turn local removal into cloud deletion if the guide syncs in between.
  This does not add a separate local-cache eviction feature for synced guides.
- Library display loads healthy records independently and lists unreadable
  records with a retry action, leaving their files untouched. Sync and ownership
  checks remain strict so corrupt records cannot bypass account separation.
- Saved/result guides lead with their title and annotated photo. Capture controls
  live behind **Edit photos**, **New setup** resets the current setup, and tapping
  a pin or item opens its explanation in a detail sheet. Opening a result or
  changing modes returns the reader to the top. Existing colors, typography,
  evidence levels, safety wording, and on-device inference remain in use.

## Verification

- **39 Swift tests passed**, including 14 added regression cases for selection,
  result retention and retry, stale save completion, reset/edit behavior, offline
  and expired authentication, partial library recovery, deletion persistence,
  stale confirmation, and reconciliation after sign-in. Existing shared-model,
  analysis-response, auth-callback, repository, and sync tests also passed.
- The actual app session, repository, auth, and sync sources were compiled in a
  temporary dependency-free Swift package using the reviewed
  `scripts/test-analysis-contract.py` runner. HTTP and credential storage are
  injected test doubles. Photo-codec calls deliberately fail if used; fixture
  digests use the container's SHA-256 utility. These tests do not validate native
  codecs, CryptoKit/JNI, keychain storage, or model inference.
- Swift syntax parsing passed for all six changed UI files. This is not native
  SwiftUI type checking or a rendered interaction test. The new UI APIs were also
  checked against the locally installed Skip Fuse sources.
- The pinned Swift 6.1.3 image was
  `swift@sha256:b92f10f1dbea5e5dae5d4b05a5a70c477a69d00cce2a18611363b61adf01e172`.
  Docker inspection verified UID/GID 65532, no network, all capabilities dropped,
  no-new-privileges, read-only root and allowlisted source mount, and temporary
  writable build/cache storage. No home directory, credentials, browser profile,
  or Docker socket was mounted. No dependency installation was needed.
- The tested source copy exactly matched the working files. `git diff --check`
  passed. Existing dirty files were hash-checked: only the existing test runner
  was extended; the earlier Android fixes and unrelated Cloudflare/Website work
  were unchanged before the testing-document update.

Evidence is retained under `.build/ux-verification-20261102/`, including
`container-tests-final.log`, `container-boundaries.txt`, and the pre-change
hash inventory. The task-owned container was removed after verification.

## Native checks still pending

The November 2 APK linked in the earlier native verification report does **not**
contain this batch. A newly authorized native build is required to type-check and
visually verify the changed SwiftUI/Skip screens, detail sheets, alerts, dynamic
type, and scroll behavior. Live OAuth/sync and physical-device AI inference were
not exercised. In that build, check a three-photo guide with no items on one photo,
an offline restart/sign-out, a forced save failure and retry, a queued deletion
followed by sign-in, and a library containing one damaged record.
