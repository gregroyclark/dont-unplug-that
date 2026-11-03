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
