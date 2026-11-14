import DontUnplugThatShared
import Foundation

struct GuideLibrarySnapshot {
    var records: [LocalGuideRecord]
    var unreadableIDs: [UUID]
}

enum LocalGuideRepositoryError: LocalizedError {
    case deletionScopeChanged

    var errorDescription: String? {
        "This guide's sync status changed. Review its deletion options and try again."
    }
}

struct LocalGuideRepository: Sendable {
    // Repository values can share a directory. Recovery and a write must never
    // interleave, including when sync and local saving run on different executors.
    private static let accessLock = NSRecursiveLock()
    private struct Index: Codable {
        var ids: [UUID]
    }

    let rootURL: URL
    private var fileManager: FileManager { FileManager.default }

    static func live() -> LocalGuideRepository {
        LocalGuideRepository(rootURL: URL.applicationSupportDirectory.appendingPathComponent("Guides", isDirectory: true))
    }

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    func all() throws -> [LocalGuideRecord] {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try recoverStorage()
        let ids = try loadIndex().ids
        return try ids.map { id in
            let url = recordURL(id)
            return try JSONDecoder().decode(LocalGuideRecord.self, from: Data(contentsOf: url))
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Reading the library is resilient; sync/ownership checks still use strict `all()`.
    /// Keep unreadable records in place so a partial read never destroys user data.
    func librarySnapshot() throws -> GuideLibrarySnapshot {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try recoverStorage()
        var records: [LocalGuideRecord] = []
        var unreadableIDs: [UUID] = []
        for id in try loadIndex().ids {
            do {
                if let record = try readRecord(id: id) {
                    records.append(record)
                } else {
                    unreadableIDs.append(id)
                }
            } catch {
                unreadableIDs.append(id)
            }
        }
        return GuideLibrarySnapshot(
            records: records.sorted { $0.updatedAt > $1.updatedAt },
            unreadableIDs: unreadableIDs
        )
    }

    /// A cloud-owned guide always keeps its owner and revision until deletion is synced,
    /// including when no account can currently be restored on this device.
    func requestDelete(id: UUID, confirmedLocalOnly: Bool? = nil) throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        guard var record = try record(id: id) else { return }
        if let confirmedLocalOnly, confirmedLocalOnly != (record.syncState.status == .localOnly) {
            throw LocalGuideRepositoryError.deletionScopeChanged
        }
        switch record.syncState.status {
        case .localOnly:
            try remove(id: id)
        case .synced, .dirty, .pendingUpload:
            guard let ownerID = record.syncState.ownerID else {
                throw APIClientError.invalidResponse
            }
            let revision = record.syncState.status == .pendingUpload ? 0 : record.syncState.revision
            guard let revision else { throw APIClientError.invalidResponse }
            record.syncState = .deletePending(revision, ownerID: ownerID)
            try update(record)
        case .deletePending, .conflicted:
            return
        }
    }

    func record(id: UUID) throws -> LocalGuideRecord? {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try recoverStorage()
        return try readRecord(id: id)
    }

    private func readRecord(id: UUID) throws -> LocalGuideRecord? {
        let url = recordURL(id)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(LocalGuideRecord.self, from: Data(contentsOf: url))
    }

    func photoURL(guideID: UUID, index: Int) -> URL {
        guideDirectory(guideID)
            .appendingPathComponent("photos", isDirectory: true)
            .appendingPathComponent("\(index).jpg")
    }

    func photoURLs(for record: LocalGuideRecord) -> [URL] {
        record.photos.map { photoURL(guideID: record.id, index: $0.index) }
    }

    func saveAnalyzedGuide(_ guide: Guide, sourcePhotoURLs: [URL]) async throws -> LocalGuideRecord {
        let photos = try await GuidePhotoDerivative.make(from: sourcePhotoURLs)
        try Task.checkCancellation()
        return try save(guide: guide, photos: photos, state: .localOnly)
    }

    @discardableResult
    func save(
        guide: Guide,
        photos: [ProcessedGuidePhoto],
        state: LocalGuideSyncState,
        createdAt: Int64? = nil
    ) throws -> LocalGuideRecord {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        let descriptors = photos.map(\.descriptor)
        try PendingGuideUpload(guide: guide, photos: descriptors).validate()
        try ensureRoot()
        try recoverStorage()

        let now = millisecondsSince1970()
        let record = LocalGuideRecord(
            guide: guide,
            photos: descriptors,
            syncState: state,
            createdAt: createdAt ?? now,
            updatedAt: now
        )
        let finalDirectory = guideDirectory(guide.id)
        let stagingDirectory = rootURL.appendingPathComponent(".\(guide.id.uuidString).staging", isDirectory: true)
        if fileManager.fileExists(atPath: stagingDirectory.path) {
            try preserveRecoveryCopy(stagingDirectory)
        }
        let stagingPhotos = stagingDirectory.appendingPathComponent("photos", isDirectory: true)
        try fileManager.createDirectory(at: stagingPhotos, withIntermediateDirectories: true)
        for photo in photos {
            try photo.data.write(
                to: stagingPhotos.appendingPathComponent("\(photo.descriptor.index).jpg"),
                options: .atomic
            )
        }
        try JSONEncoder().encode(record).write(
            to: stagingDirectory.appendingPathComponent("guide.json"),
            options: .atomic
        )

        let backupDirectory = rootURL.appendingPathComponent(".\(guide.id.uuidString).backup", isDirectory: true)
        let hadExistingRecord = fileManager.fileExists(atPath: finalDirectory.path)
        if fileManager.fileExists(atPath: backupDirectory.path) {
            try preserveRecoveryCopy(backupDirectory)
        }
        if hadExistingRecord {
            try fileManager.moveItem(at: finalDirectory, to: backupDirectory)
        }
        do {
            try fileManager.moveItem(at: stagingDirectory, to: finalDirectory)
        } catch {
            if hadExistingRecord {
                try? fileManager.moveItem(at: backupDirectory, to: finalDirectory)
            }
            throw error
        }
        do {
            var index = try loadIndex()
            if !index.ids.contains(guide.id) {
                index.ids.append(guide.id)
            }
            try writeIndex(index)
        } catch {
            try? fileManager.removeItem(at: finalDirectory)
            if hadExistingRecord {
                try? fileManager.moveItem(at: backupDirectory, to: finalDirectory)
            }
            throw error
        }
        if hadExistingRecord {
            try? fileManager.removeItem(at: backupDirectory)
        }
        return record
    }

    func update(_ record: LocalGuideRecord) throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try recoverStorage()
        guard fileManager.fileExists(atPath: guideDirectory(record.id).path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var updated = record
        updated.updatedAt = millisecondsSince1970()
        try JSONEncoder().encode(updated).write(to: recordURL(record.id), options: .atomic)
    }

    func remove(id: UUID) throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try recoverStorage()
        let directory = guideDirectory(id)
        let removal = rootURL.appendingPathComponent(".\(id.uuidString).removing", isDirectory: true)
        if fileManager.fileExists(atPath: directory.path) {
            // The rename records deletion intent before changing either the
            // index or photo bytes. Recovery can finish either interrupted step.
            try fileManager.moveItem(at: directory, to: removal)
        }
        var index = try loadIndex()
        index.ids.removeAll { $0 == id }
        try writeIndex(index)
        if fileManager.fileExists(atPath: removal.path) {
            try fileManager.removeItem(at: removal)
        }
    }

    func makeAllLocalOnly() throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        for var record in try all() {
            record.syncState = .localOnly
            try update(record)
        }
    }

    func syncOwnerIDs() throws -> Set<String> {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        var owners = Set(try all().compactMap(\.syncState.ownerID))
        if let deletion = try pendingAccountDeletion() { owners.insert(deletion.ownerID) }
        return owners
    }

    func syncCursor(ownerID: String) throws -> Int64 {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        return try syncCursors()[ownerID] ?? 0
    }

    func saveSyncCursor(_ cursor: Int64, ownerID: String) throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try ensureRoot()
        var cursors = try syncCursors()
        cursors[ownerID] = cursor
        try JSONEncoder().encode(cursors).write(to: rootURL.appendingPathComponent("sync-cursors.json"), options: .atomic)
    }

    private func syncCursors() throws -> [String: Int64] {
        let url = rootURL.appendingPathComponent("sync-cursors.json")
        guard fileManager.fileExists(atPath: url.path) else { return [:] }
        // I/O failures are not corruption: preserve the error and the file.
        let data = try Data(contentsOf: url)
        let cursors: [String: Int64]
        do {
            cursors = try JSONDecoder().decode([String: Int64].self, from: data)
        } catch is DecodingError {
            try preserveRecoveryCopy(url)
            return [:]
        }
        guard cursors.values.allSatisfy({ (0...9_007_199_254_740_991).contains($0) }) else {
            try preserveRecoveryCopy(url)
            return [:]
        }
        return cursors
    }

    func pendingAccountDeletion() throws -> AccountDeletionProgress? {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        let url = rootURL.appendingPathComponent("account-deletion.json")
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(AccountDeletionProgress.self, from: Data(contentsOf: url))
    }

    func saveAccountDeletion(_ progress: AccountDeletionProgress?) throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        try ensureRoot()
        let url = rootURL.appendingPathComponent("account-deletion.json")
        if let progress {
            try JSONEncoder().encode(progress).write(to: url, options: .atomic)
        } else if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    func makeGuidesLocalOnly(ownerID: String) throws {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        for var record in try all() where record.syncState.ownerID == ownerID {
            record.syncState = .localOnly
            try update(record)
        }
    }

    func cloneAsLocalOnly(_ record: LocalGuideRecord) throws -> LocalGuideRecord {
        Self.accessLock.lock()
        defer { Self.accessLock.unlock() }
        var guide = record.guide
        guide.id = UUID()
        let photos = try record.photos.map { descriptor in
            let data = try Data(contentsOf: photoURL(guideID: record.id, index: descriptor.index))
            var localDescriptor = descriptor
            localDescriptor.downloadPath = nil
            return ProcessedGuidePhoto(data: data, descriptor: localDescriptor)
        }
        return try save(guide: guide, photos: photos, state: .localOnly)
    }

    private func ensureRoot() throws {
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        #if !SKIP && os(iOS)
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: rootURL.path
        )
        #endif
    }

    private func guideDirectory(_ id: UUID) -> URL {
        rootURL.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    private func recordURL(_ id: UUID) -> URL {
        guideDirectory(id).appendingPathComponent("guide.json")
    }

    private var indexURL: URL {
        rootURL.appendingPathComponent("index.json")
    }

    /// Restore the last installed copy, or finish a complete new save. Keep all
    /// ambiguous leftovers outside the transaction paths rather than deleting them.
    private func recoverStorage() throws {
        guard fileManager.fileExists(atPath: rootURL.path) else { return }
        let entries = try fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil)
        var discovered = Set<UUID>()
        var removals: [UUID: URL] = [:]
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".removing"),
               let id = UUID(uuidString: String(name.dropFirst().dropLast(".removing".count))) {
                removals[id] = entry
            }
            if let id = UUID(uuidString: name) { discovered.insert(id) }
            guard name.hasPrefix("."), name.hasSuffix(".backup") || name.hasSuffix(".staging") else { continue }
            let parts = name.split(separator: ".")
            if let first = parts.first, let id = UUID(uuidString: String(first)) { discovered.insert(id) }
        }
        for id in removals.keys where fileManager.fileExists(atPath: guideDirectory(id).path) {
            // An independently restored/recreated guide is ambiguous. Preserve
            // both copies instead of deleting an unexpected replacement.
            throw CocoaError(.fileWriteFileExists)
        }
        for id in discovered.subtracting(removals.keys) {
            let final = guideDirectory(id)
            let backup = rootURL.appendingPathComponent(".\(id.uuidString).backup")
            let staging = rootURL.appendingPathComponent(".\(id.uuidString).staging")
            if !fileManager.fileExists(atPath: final.path) {
                if fileManager.fileExists(atPath: backup.path) {
                    try fileManager.moveItem(at: backup, to: final)
                } else if completeStagedRecord(at: staging, id: id) {
                    try fileManager.moveItem(at: staging, to: final)
                }
            }
            if fileManager.fileExists(atPath: final.path) {
                for leftover in [backup, staging] where fileManager.fileExists(atPath: leftover.path) {
                    try preserveRecoveryCopy(leftover)
                }
            }
        }

        let previous: Index
        do {
            previous = try loadIndex()
        } catch is DecodingError {
            try preserveRecoveryCopy(indexURL)
            previous = Index(ids: [])
        }
        // Retain missing indexed IDs: ownership checks must fail closed if their
        // metadata is unavailable, while the library can show healthy records.
        let ids = Set(previous.ids).union(discovered).subtracting(removals.keys)
            .sorted { $0.uuidString < $1.uuidString }
        if ids != previous.ids || !fileManager.fileExists(atPath: indexURL.path) {
            try writeIndex(Index(ids: ids))
        }
        for removal in removals.values {
            try fileManager.removeItem(at: removal)
        }
    }

    private func completeStagedRecord(at directory: URL, id: UUID) -> Bool {
        do {
            let record = try JSONDecoder().decode(LocalGuideRecord.self,
                from: Data(contentsOf: directory.appendingPathComponent("guide.json")))
            guard record.id == id else { return false }
            try PendingGuideUpload(guide: record.guide, photos: record.photos).validate()
            for photo in record.photos {
                let data = try Data(contentsOf: directory.appendingPathComponent("photos/\(photo.index).jpg"))
                guard data.count == photo.byteCount, PortableDigest.sha256Base64(data) == photo.sha256 else { return false }
            }
            return true
        } catch {
            return false
        }
    }

    private func preserveRecoveryCopy(_ url: URL) throws {
        let recovery = rootURL.appendingPathComponent("Recovery", isDirectory: true)
        try fileManager.createDirectory(at: recovery, withIntermediateDirectories: true)
        try fileManager.moveItem(at: url, to: recovery.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)"))
    }

    private func loadIndex() throws -> Index {
        guard fileManager.fileExists(atPath: indexURL.path) else {
            return Index(ids: [])
        }
        return try JSONDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
    }

    private func writeIndex(_ index: Index) throws {
        try ensureRoot()
        try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
    }

    private func millisecondsSince1970() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}
