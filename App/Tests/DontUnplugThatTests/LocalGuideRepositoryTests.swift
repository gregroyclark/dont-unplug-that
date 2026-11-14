import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

private func repositoryGuide(id: UUID = UUID(), title: String = "Studio rack") -> Guide {
    Guide(
        id: id,
        title: title,
        summary: "A small connected setup.",
        components: (1...5).map { number in
            GuideComponent(
                displayNumber: number,
                name: "Item \(number)",
                photoIndex: 0,
                location: NormalizedCoordinate(x: 0.5, y: 0.5),
                likelyPurpose: "Routes a signal.",
                unpluggingImpact: "The signal may stop.",
                evidenceLevel: .observed,
                uncertaintyNotes: "The destination is not visible."
            )
        }
    )
}

private func repositoryPhoto(index: Int = 0) -> ProcessedGuidePhoto {
    let data = Data([0xff, 0xd8, 0xff, 0xd9])
    return ProcessedGuidePhoto(
        data: data,
        descriptor: SyncPhotoDescriptor(
            index: index,
            byteCount: data.count,
            sha256: PortableDigest.sha256Base64(data),
            pixelWidth: 1,
            pixelHeight: 1
        )
    )
}

@Test("Local guide repository atomically round-trips guide and photo data")
func localRepositoryRoundTrip() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-repository-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()

    let saved = try repository.save(
        guide: guide,
        photos: [repositoryPhoto()],
        state: .localOnly
    )
    let maybeLoaded = try repository.record(id: guide.id)
    let loaded = try #require(maybeLoaded)

    #expect(loaded == saved)
    #expect(try Data(contentsOf: repository.photoURL(guideID: guide.id, index: 0)) == repositoryPhoto().data)
    #expect(try repository.all().map(\.id) == [guide.id])
}

@Test("A rejected replacement leaves the existing guide intact")
func rejectedReplacementPreservesGuide() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-repository-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    _ = try repository.save(guide: guide, photos: [repositoryPhoto()], state: .localOnly)

    #expect(throws: GuideSyncValidationError.invalidPhotoCount) {
        try repository.save(guide: guide, photos: [], state: .localOnly)
    }
    #expect(try repository.record(id: guide.id)?.guide == guide)
}

@Test("Account removal keeps local guides and clears their sync state")
func accountRemovalKeepsLocalGuides() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-repository-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    _ = try repository.save(guide: guide, photos: [repositoryPhoto()], state: .synced(4, ownerID: "owner"))

    try repository.makeAllLocalOnly()

    #expect(try repository.record(id: guide.id)?.syncState == .localOnly)
    #expect(FileManager.default.fileExists(atPath: repository.photoURL(guideID: guide.id, index: 0).path))
}

@Test("One corrupt guide does not hide healthy guides or erase the damaged file")
func libraryRecoversHealthyRecords() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-library-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let healthy = repositoryGuide(title: "Healthy guide")
    let damaged = repositoryGuide(title: "Damaged guide")
    try repository.save(guide: healthy, photos: [repositoryPhoto()], state: .localOnly)
    try repository.save(guide: damaged, photos: [repositoryPhoto()], state: .synced(2, ownerID: "owner"))
    let damagedURL = root.appendingPathComponent(damaged.id.uuidString.lowercased()).appendingPathComponent("guide.json")
    let bytes = Data("interrupted-json".utf8)
    try bytes.write(to: damagedURL)

    let snapshot = try repository.librarySnapshot()
    #expect(snapshot.records.map(\.id) == [healthy.id])
    #expect(snapshot.unreadableIDs == [damaged.id])
    #expect(try Data(contentsOf: damagedURL) == bytes)
    // Ownership checks must never quietly skip an unreadable cloud-owned record.
    #expect(throws: (any Error).self) { try repository.syncOwnerIDs() }
}

@Test("Offline deletion persists the original cloud owner and revision across a repository restart")
func offlineDeletionKeepsTombstone() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-delete-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    try repository.save(guide: guide, photos: [repositoryPhoto()], state: .synced(7, ownerID: "original-owner"))
    try repository.requestDelete(id: guide.id)

    let restarted = LocalGuideRepository(rootURL: root)
    let loaded = try restarted.record(id: guide.id)
    let record = try #require(loaded)
    #expect(record.syncState == .deletePending(7, ownerID: "original-owner"))
    #expect(record.deletionTitle == "Delete everywhere")
    #expect(try restarted.syncOwnerIDs() == ["original-owner"])
}

@Test("Removing a local-only guide does not enqueue a cloud deletion")
func localOnlyDeletionScope() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-local-delete-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    let record = try repository.save(guide: guide, photos: [repositoryPhoto()], state: .localOnly)
    #expect(record.deletionTitle == "Remove from this device")
    try repository.requestDelete(id: guide.id)
    #expect(try repository.all().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: repository.photoURL(guideID: guide.id, index: 0).path))
}

@Test("A stale local-removal confirmation cannot silently become a cloud deletion")
func changedDeletionScopeRequiresConfirmation() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-delete-scope-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    try repository.save(guide: guide, photos: [repositoryPhoto()], state: .synced(1, ownerID: "owner"))
    #expect(throws: LocalGuideRepositoryError.self) {
        try repository.requestDelete(id: guide.id, confirmedLocalOnly: true)
    }
    #expect(try repository.record(id: guide.id)?.syncState == .synced(1, ownerID: "owner"))
}

@Test("An interrupted replacement restores its backup and preserves the staged copy")
func interruptedReplacementRecovers() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    let original = try repository.save(guide: guide, photos: [repositoryPhoto()], state: .synced(2, ownerID: "owner"))
    let final = root.appendingPathComponent(guide.id.uuidString.lowercased())
    let staging = root.appendingPathComponent(".\(guide.id.uuidString).staging")
    let backup = root.appendingPathComponent(".\(guide.id.uuidString).backup")
    try FileManager.default.copyItem(at: final, to: staging)
    var replacement = original
    replacement.guide.title = "Replacement"
    try JSONEncoder().encode(replacement).write(to: staging.appendingPathComponent("guide.json"))
    try FileManager.default.moveItem(at: final, to: backup)

    let restarted = LocalGuideRepository(rootURL: root)
    #expect(try restarted.all() == [original])
    let preserved = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Recovery"), includingPropertiesForKeys: nil)
    #expect(preserved.count == 1)
    #expect(try JSONDecoder().decode(LocalGuideRecord.self, from: Data(contentsOf: preserved[0].appendingPathComponent("guide.json"))) == replacement)
    #expect(try restarted.all() == [original])
    try restarted.remove(id: guide.id)
    #expect(try restarted.all().isEmpty)
}

@Test("Recovery indexes an installed replacement without restoring its older backup")
func installedReplacementWins() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    var installed = try repository.save(guide: guide, photos: [repositoryPhoto()], state: .localOnly)
    let final = root.appendingPathComponent(guide.id.uuidString.lowercased())
    try FileManager.default.copyItem(at: final, to: root.appendingPathComponent(".\(guide.id.uuidString).backup"))
    installed.guide.title = "Installed replacement"
    try JSONEncoder().encode(installed).write(to: final.appendingPathComponent("guide.json"))
    try FileManager.default.removeItem(at: root.appendingPathComponent("index.json"))
    #expect(try LocalGuideRepository(rootURL: root).all() == [installed])
}

@Test("Missing and corrupt indexes recover healthy guides without hiding unreadable ownership", arguments: [false, true])
func rebuildLibraryIndex(corruptIndex: Bool) throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let healthy = repositoryGuide()
    let damaged = repositoryGuide()
    try repository.save(guide: healthy, photos: [repositoryPhoto()], state: .localOnly)
    try repository.save(guide: damaged, photos: [repositoryPhoto()], state: .synced(1, ownerID: "owner"))
    try Data("broken record".utf8).write(to: root.appendingPathComponent("\(damaged.id.uuidString.lowercased())/guide.json"))
    let index = root.appendingPathComponent("index.json")
    if corruptIndex {
        try Data("broken index".utf8).write(to: index)
    } else {
        try FileManager.default.removeItem(at: index)
    }
    let restarted = LocalGuideRepository(rootURL: root)
    let snapshot = try restarted.librarySnapshot()
    #expect(snapshot.records.map(\.id) == [healthy.id])
    #expect(snapshot.unreadableIDs == [damaged.id])
    #expect(throws: (any Error).self) { try restarted.syncOwnerIDs() }
    if corruptIndex {
        let copies = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Recovery"), includingPropertiesForKeys: nil)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == Data("broken index".utf8))
    }
}

@Test("A staged new save is recovered only when all photo bytes are intact", arguments: [false, true])
func stagedNewGuideRecovery(incomplete: Bool) throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    try repository.save(guide: guide, photos: [repositoryPhoto()], state: .localOnly)
    let staging = root.appendingPathComponent(".\(guide.id.uuidString).staging")
    try FileManager.default.moveItem(at: root.appendingPathComponent(guide.id.uuidString.lowercased()), to: staging)
    try FileManager.default.removeItem(at: root.appendingPathComponent("index.json"))
    if incomplete { try Data([0]).write(to: staging.appendingPathComponent("photos/0.jpg")) }
    let restarted = LocalGuideRepository(rootURL: root)
    let snapshot = try restarted.librarySnapshot()
    #expect(snapshot.records.map(\.id) == (incomplete ? [] : [guide.id]))
    #expect(snapshot.unreadableIDs == (incomplete ? [guide.id] : []))
    if incomplete {
        #expect(FileManager.default.fileExists(atPath: staging.path))
        #expect(throws: (any Error).self) { try restarted.syncOwnerIDs() }
    }
}

@Test("Interrupted local deletion finishes before ownership checks, even if its index is stale or corrupt", arguments: [0, 1, 2])
func interruptedRemovalRecovers(indexState: Int) throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-remove-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let removed = repositoryGuide(title: "Remove this guide")
    let retained = repositoryGuide(title: "Keep this guide")
    try repository.save(guide: removed, photos: [repositoryPhoto()], state: .synced(1, ownerID: "old-owner"))
    let original = try repository.save(guide: retained, photos: [repositoryPhoto()], state: .localOnly)
    let removal = root.appendingPathComponent(".\(removed.id.uuidString).removing")
    try FileManager.default.moveItem(at: root.appendingPathComponent(removed.id.uuidString.lowercased()), to: removal)
    let index = root.appendingPathComponent("index.json")
    if indexState == 1 {
        try JSONEncoder().encode(["ids": [retained.id]]).write(to: index)
    } else if indexState == 2 {
        try Data("interrupted index".utf8).write(to: index)
    }

    let restarted = LocalGuideRepository(rootURL: root)
    let snapshot = try restarted.librarySnapshot()
    #expect(snapshot.records == [original])
    #expect(snapshot.unreadableIDs.isEmpty)
    #expect(try restarted.syncOwnerIDs().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: removal.path))
    #expect(try restarted.all() == [original])
    #expect(try Data(contentsOf: restarted.photoURL(guideID: retained.id, index: 0)) == repositoryPhoto().data)
}

@Test("Deletion recovery preserves both copies if a guide was independently restored")
func ambiguousRemovalPreservesRestoredGuide() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-remove-ambiguous-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let guide = repositoryGuide()
    try repository.save(guide: guide, photos: [repositoryPhoto()], state: .localOnly)
    let final = root.appendingPathComponent(guide.id.uuidString.lowercased())
    let removal = root.appendingPathComponent(".\(guide.id.uuidString).removing")
    try FileManager.default.copyItem(at: final, to: removal)
    let index = try Data(contentsOf: root.appendingPathComponent("index.json"))

    #expect(throws: CocoaError.self) { try LocalGuideRepository(rootURL: root).all() }
    #expect(try Data(contentsOf: root.appendingPathComponent("index.json")) == index)
    #expect(try Data(contentsOf: final.appendingPathComponent("guide.json")) == Data(contentsOf: removal.appendingPathComponent("guide.json")))
}

@Test("Malformed and invalid cursors are preserved and reset without changing guide ownership", arguments: ["broken-json", "{\"owner\":-1}", "{\"owner\":9007199254740992}"])
func corruptCursorRecovery(contents: String) throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-cursor-recovery-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let original = try repository.save(guide: repositoryGuide(), photos: [repositoryPhoto()], state: .synced(2, ownerID: "owner"))
    let data = Data(contents.utf8)
    try data.write(to: root.appendingPathComponent("sync-cursors.json"))
    #expect(try repository.syncCursor(ownerID: "owner") == 0)
    #expect(try repository.syncOwnerIDs() == ["owner"])
    #expect(try repository.record(id: original.id) == original)
    let preserved = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Recovery"), includingPropertiesForKeys: nil)
    #expect(preserved.count == 1)
    #expect(try Data(contentsOf: preserved[0]) == data)
    try repository.saveSyncCursor(12, ownerID: "owner")
    #expect(try LocalGuideRepository(rootURL: root).syncCursor(ownerID: "owner") == 12)
}

@Test("Cursor recovery never masks a filesystem read failure")
func unreadableCursorIsNotReset() throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-cursor-io-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let cursor = root.appendingPathComponent("sync-cursors.json")
    try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)
    let repository = LocalGuideRepository(rootURL: root)
    #expect(throws: (any Error).self) { try repository.syncCursor(ownerID: "owner") }
    #expect(FileManager.default.fileExists(atPath: cursor.path))
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Recovery").path))
}
