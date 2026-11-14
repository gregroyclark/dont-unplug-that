import DontUnplugThatShared
import Foundation

struct GuideSyncFailure: Sendable {
    let id: UUID
    let message: String
}

struct SyncQueueError: LocalizedError, Sendable {
    let failures: [GuideSyncFailure]

    var errorDescription: String? {
        "\(failures.count) saved guide(s) could not sync. Open Saved guides for details, then retry sync."
    }
}

struct SyncCoordinator: Sendable {
    let repository: LocalGuideRepository
    let client: SyncClient
    let accountID: String

    func sync() async throws {
        guard try repository.syncOwnerIDs().allSatisfy({ $0 == accountID }) else {
            throw AuthClientError.accountMismatch
        }
        try enqueueLocalGuides()
        try await pullChanges()
        let failures = try await pushQueue()
        try await pullChanges()
        if !failures.isEmpty { throw SyncQueueError(failures: failures) }
    }

    func requestDelete(id: UUID) throws {
        if let ownerID = try repository.record(id: id)?.syncState.ownerID, ownerID != accountID {
            throw AuthClientError.accountMismatch
        }
        try repository.requestDelete(id: id)
    }

    func markDirty(id: UUID, guide: Guide) throws {
        guard var record = try repository.record(id: id),
              record.syncState.status == .synced,
              let revision = record.syncState.revision else { return }
        record.guide = guide
        record.syncState = .dirty(revision, ownerID: accountID)
        try repository.update(record)
    }

    func useCloud(id: UUID) async throws {
        guard let record = try repository.record(id: id),
              let conflict = record.syncState.conflict else { return }
        if let current = conflict.current {
            try await storeCloud(current, replacing: record)
        } else {
            try repository.remove(id: id)
        }
    }

    func overwriteCloud(id: UUID) async throws {
        guard var record = try repository.record(id: id),
              let current = record.syncState.conflict?.current else { return }
        record.syncState = .dirty(current.revision, ownerID: accountID)
        try repository.update(record)
        try await push(record)
    }

    @discardableResult
    func saveAsNew(id: UUID) throws -> LocalGuideRecord? {
        guard let record = try repository.record(id: id) else { return nil }
        let clone = try repository.cloneAsLocalOnly(record)
        // Re-fetch the original cloud guide after preserving this local copy.
        try repository.saveSyncCursor(0, ownerID: accountID)
        try repository.remove(id: id)
        return clone
    }

    private func enqueueLocalGuides() throws {
        for var record in try repository.all() where record.syncState.status == .localOnly {
            record.syncState = .pendingUpload(ownerID: accountID)
            try repository.update(record)
        }
    }

    private func pushQueue() async throws -> [GuideSyncFailure] {
        var failures: [GuideSyncFailure] = []
        for record in try repository.all() {
            try Task.checkCancellation()
            do {
                try await push(record)
            } catch APIClientError.conflict(let current) {
                var conflicted = record
                conflicted.syncError = nil
                conflicted.syncState = .conflicted(
                    LocalGuideConflict(kind: .revision, current: current),
                    ownerID: accountID
                )
                try repository.update(conflicted)
            } catch APIClientError.deleted {
                var conflicted = record
                conflicted.syncError = nil
                conflicted.syncState = .conflicted(
                    LocalGuideConflict(kind: .deleted, current: nil),
                    ownerID: accountID
                )
                try repository.update(conflicted)
            } catch {
                if isGlobalFailure(error) { throw error }
                var failed = record
                failed.syncError = error.localizedDescription
                try repository.update(failed)
                failures.append(GuideSyncFailure(id: record.id, message: error.localizedDescription))
            }
        }
        return failures
    }

    private func isGlobalFailure(_ error: Error) -> Bool {
        if error is CancellationError || error is URLError || error is AuthClientError { return true }
        if case APIClientError.server(let status, let code, _) = error {
            return status == 401 || status == 403 || status == 429 || status >= 500 || code == "account_deleting"
        }
        return false
    }

    private func push(_ record: LocalGuideRecord) async throws {
        switch record.syncState.status {
        case .pendingUpload:
            try await client.createPending(record)
            for photo in record.photos {
                let data = try Data(contentsOf: repository.photoURL(guideID: record.id, index: photo.index))
                try await client.uploadPhoto(guideID: record.id, photo: photo, data: data)
            }
            let active = try await client.activate(guideID: record.id, photos: record.photos)
            var updated = record
            updated.syncError = nil
            updated.guide = active.guide
            updated.photos = active.photos
            updated.syncState = .synced(active.revision, ownerID: accountID)
            try repository.update(updated)
        case .dirty:
            guard let revision = record.syncState.revision else {
                throw APIClientError.invalidResponse
            }
            let active = try await client.update(record, baseRevision: revision)
            var updated = record
            updated.syncError = nil
            updated.guide = active.guide
            updated.photos = active.photos
            updated.syncState = .synced(active.revision, ownerID: accountID)
            try repository.update(updated)
        case .deletePending:
            guard let revision = record.syncState.revision else {
                throw APIClientError.invalidResponse
            }
            if revision == 0 {
                try await client.cancelPending(guideID: record.id)
            } else {
                try await client.delete(guideID: record.id, baseRevision: revision)
            }
            try repository.remove(id: record.id)
        case .localOnly, .synced, .conflicted:
            return
        }
    }

    private func pullChanges() async throws {
        var cursor = try repository.syncCursor(ownerID: accountID)
        while true {
            try Task.checkCancellation()
            let page = try await client.snapshot(after: cursor)
            if let next = page.nextCursor {
                guard next >= cursor, page.hasMore != true || next > cursor else {
                    throw APIClientError.invalidResponse
                }
            }
            try await reconcile(page)
            try Task.checkCancellation()
            // A failed download or local write replays the page on the next sync.
            guard let next = page.nextCursor else { return } // Older Worker compatibility.
            try repository.saveSyncCursor(next, ownerID: accountID)
            cursor = next
            if page.hasMore != true { return }
        }
    }

    private func reconcile(_ snapshot: GuideSyncSnapshot) async throws {
        for tombstone in snapshot.tombstones {
            guard var local = try repository.record(id: tombstone.id) else { continue }
            switch local.syncState.status {
            case .synced, .deletePending:
                try repository.remove(id: local.id)
            case .localOnly, .pendingUpload, .dirty, .conflicted:
                local.syncError = nil
                local.syncState = .conflicted(
                    LocalGuideConflict(kind: .deleted, current: nil),
                    ownerID: accountID
                )
                try repository.update(local)
            }
        }

        for cloud in snapshot.guides {
            guard let local = try repository.record(id: cloud.guide.id) else {
                try await storeCloud(cloud, replacing: nil)
                continue
            }
            switch local.syncState.status {
            case .synced:
                guard let localRevision = local.syncState.revision else {
                    throw APIClientError.invalidResponse
                }
                if cloud.revision > localRevision {
                    try await storeCloud(cloud, replacing: local)
                } else if cloud.revision < localRevision {
                    var conflicted = local
                    conflicted.syncState = .conflicted(
                        LocalGuideConflict(kind: .revision, current: cloud),
                        ownerID: accountID
                    )
                    try repository.update(conflicted)
                }
            case .pendingUpload:
                if sameContent(local, cloud) {
                    var synced = local
                    synced.syncError = nil
                    synced.guide = cloud.guide
                    synced.photos = cloud.photos
                    synced.syncState = .synced(cloud.revision, ownerID: accountID)
                    try repository.update(synced)
                } else {
                    var conflicted = local
                    conflicted.syncState = .conflicted(
                        LocalGuideConflict(kind: .revision, current: cloud),
                        ownerID: accountID
                    )
                    try repository.update(conflicted)
                }
            case .dirty, .deletePending:
                if local.syncState.revision != cloud.revision {
                    var conflicted = local
                    conflicted.syncState = .conflicted(
                        LocalGuideConflict(kind: .revision, current: cloud),
                        ownerID: accountID
                    )
                    try repository.update(conflicted)
                }
            case .localOnly, .conflicted:
                var conflicted = local
                // The cursor advances after this page. Keep the newest cloud
                // alternative while preserving local edits until resolution.
                conflicted.syncError = nil
                conflicted.syncState = .conflicted(
                    LocalGuideConflict(kind: .revision, current: cloud),
                    ownerID: accountID
                )
                try repository.update(conflicted)
            }
        }
    }

    private func storeCloud(_ cloud: SyncedGuide, replacing local: LocalGuideRecord?) async throws {
        var photos: [ProcessedGuidePhoto] = []
        for descriptor in cloud.photos {
            let localURL = local.map { repository.photoURL(guideID: $0.id, index: descriptor.index) }
            var localData: Data?
            if let localURL {
                localData = try? Data(contentsOf: localURL)
            }
            let data: Data
            if let candidate = localData,
               candidate.count == descriptor.byteCount,
               PortableDigest.sha256Base64(candidate) == descriptor.sha256 {
                data = candidate
            } else if let path = descriptor.downloadPath {
                data = try await client.downloadPhoto(path: path, expected: descriptor)
            } else {
                throw APIClientError.invalidResponse
            }
            photos.append(ProcessedGuidePhoto(data: data, descriptor: descriptor))
        }
        _ = try repository.save(
            guide: cloud.guide,
            photos: photos,
            state: .synced(cloud.revision, ownerID: accountID),
            createdAt: local?.createdAt
        )
    }

    private func sameContent(_ local: LocalGuideRecord, _ cloud: SyncedGuide) -> Bool {
        guard local.guide == cloud.guide, local.photos.count == cloud.photos.count else {
            return false
        }
        return zip(local.photos, cloud.photos).allSatisfy { localPhoto, cloudPhoto in
            localPhoto.index == cloudPhoto.index &&
                localPhoto.sha256 == cloudPhoto.sha256 &&
                localPhoto.byteCount == cloudPhoto.byteCount
        }
    }
}
