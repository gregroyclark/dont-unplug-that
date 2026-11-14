import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

private func coordinatorPhoto() -> ProcessedGuidePhoto {
    let data = Data([0xff, 0xd8, 1, 2, 3, 0xff, 0xd9])
    return ProcessedGuidePhoto(
        data: data,
        descriptor: SyncPhotoDescriptor(
            index: 0,
            byteCount: data.count,
            sha256: PortableDigest.sha256Base64(data),
            pixelWidth: 2,
            pixelHeight: 2
        )
    )
}

private func coordinatorGuide(id: UUID = UUID(), title: String = "Rack") -> Guide {
    Guide(
        id: id,
        title: title,
        summary: "Five visible items.",
        components: (1...5).map { number in
            GuideComponent(
                displayNumber: number,
                name: "Item \(number)",
                photoIndex: 0,
                location: NormalizedCoordinate(x: 0.5, y: 0.5),
                likelyPurpose: "Routes something.",
                unpluggingImpact: "Something may stop.",
                evidenceLevel: .inferred,
                uncertaintyNotes: "The cable destination is hidden."
            )
        }
    )
}

private func coordinatorRepository() throws -> (LocalGuideRepository, URL) {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-sync-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (LocalGuideRepository(rootURL: root), root)
}

@Test("A deletion queued while signed out deletes the existing cloud guide after sign-in")
func signedOutDeletionDoesNotResurrect() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    let photo = coordinatorPhoto()
    try repository.save(guide: guide, photos: [photo], state: .synced(3, ownerID: "owner"))
    // No AuthClient or account is needed to persist this intent.
    try repository.requestDelete(id: guide.id)
    let server = DeletionServer(guide: SyncedGuide(guide: guide, revision: 3, serverModifiedAt: 3, photos: [photo.descriptor]))
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!,
                           transport: MockHTTPTransport { request in
                               try await server.respond(method: request.httpMethod ?? "GET", path: request.url?.path ?? "",
                                                        revision: request.value(forHTTPHeaderField: "If-Match"))
                           }, sessionStore: MemorySessionStore("token")), accountID: "owner")
    try await coordinator.sync()
    #expect(try repository.record(id: guide.id) == nil)
    #expect(await server.deleted)
}

private actor DeletionServer {
    let guide: SyncedGuide
    var deleted = false
    init(guide: SyncedGuide) { self.guide = guide }

    func respond(method: String, path: String, revision: String?) throws -> HTTPResponse {
        if method == "GET" && path == "/v1/sync/snapshot" {
            let snapshot = GuideSyncSnapshot(guides: deleted ? [] : [guide], tombstones: deleted ? [
                GuideTombstone(id: guide.guide.id, revision: 4, deletedAt: 5)
            ] : [])
            return HTTPResponse(data: try JSONEncoder().encode(snapshot), statusCode: 200, headers: [:])
        }
        #expect(method == "DELETE")
        #expect(path.hasSuffix(guide.guide.id.uuidString))
        #expect(revision == "\"3\"")
        deleted = true
        return HTTPResponse(data: Data(), statusCode: 204, headers: [:])
    }
}

@Test("Coordinator persists the create-photo-activate revision sequence")
func coordinatorCreatesAndActivates() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    let photo = coordinatorPhoto()
    _ = try repository.save(guide: guide, photos: [photo], state: .localOnly)
    let active = SyncedGuide(
        guide: guide,
        revision: 1,
        serverModifiedAt: 2,
        photos: [photo.descriptor]
    )
    let transport = MockHTTPTransport { request in
        switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
        case ("GET", "/v1/sync/snapshot"):
            return HTTPResponse(
                data: try JSONEncoder().encode(GuideSyncSnapshot(guides: [], tombstones: [])),
                statusCode: 200,
                headers: [:]
            )
        case ("PUT", let path) where path.hasSuffix("/pending"):
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
            let pending = try JSONDecoder().decode(PendingGuideUpload.self, from: try #require(request.httpBody))
            #expect(path.contains(pending.guide.id.uuidString))
            return HTTPResponse(data: Data("{\"revision\":0}".utf8), statusCode: 201, headers: [:])
        case ("PUT", let path) where path.hasSuffix("/photos/0"):
            #expect(request.value(forHTTPHeaderField: "Content-Digest") == "sha-256=:\(photo.descriptor.sha256):")
            return HTTPResponse(data: Data(), statusCode: 204, headers: [:])
        case ("POST", let path) where path.hasSuffix("/activate"):
            #expect(request.value(forHTTPHeaderField: "If-Match") == "\"0\"")
            return HTTPResponse(data: try JSONEncoder().encode(active), statusCode: 200, headers: [:])
        default:
            Issue.record("Unexpected sync request: \(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return HTTPResponse(data: Data(), statusCode: 500, headers: [:])
        }
    }
    let coordinator = SyncCoordinator(
        repository: repository,
        client: SyncClient(
            baseURL: URL(string: "https://api.example.com")!,
            transport: transport,
            sessionStore: MemorySessionStore("token")
        ),
        accountID: "owner"
    )

    try await coordinator.sync()

    #expect(try repository.record(id: guide.id)?.syncState == .synced(1, ownerID: "owner"))
}

@Test("Coordinator stops stale local writes at a revision conflict")
func coordinatorCreatesConflict() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    let photo = coordinatorPhoto()
    _ = try repository.save(guide: guide, photos: [photo], state: .dirty(1, ownerID: "owner"))
    let cloud = SyncedGuide(
        guide: coordinatorGuide(id: guide.id, title: "Changed elsewhere"),
        revision: 2,
        serverModifiedAt: 3,
        photos: [photo.descriptor]
    )
    let snapshot = GuideSyncSnapshot(guides: [cloud], tombstones: [])
    let transport = MockHTTPTransport { request in
        #expect(request.url?.path == "/v1/sync/snapshot")
        return HTTPResponse(data: try JSONEncoder().encode(snapshot), statusCode: 200, headers: [:])
    }
    let coordinator = SyncCoordinator(
        repository: repository,
        client: SyncClient(
            baseURL: URL(string: "https://api.example.com")!,
            transport: transport,
            sessionStore: MemorySessionStore("token")
        ),
        accountID: "owner"
    )

    try await coordinator.sync()

    let maybeConflicted = try repository.record(id: guide.id)
    let conflicted = try #require(maybeConflicted)
    #expect(conflicted.syncState.status == .conflicted)
    #expect(conflicted.syncState.conflict?.current?.revision == 2)
}

@Test("Coordinator never resurrects a tombstoned guide ID")
func coordinatorHonorsTombstone() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    _ = try repository.save(guide: guide, photos: [coordinatorPhoto()], state: .localOnly)
    let snapshot = GuideSyncSnapshot(
        guides: [],
        tombstones: [GuideTombstone(id: guide.id, revision: 2, deletedAt: 4)]
    )
    let transport = MockHTTPTransport { request in
        #expect(request.url?.path == "/v1/sync/snapshot")
        return HTTPResponse(data: try JSONEncoder().encode(snapshot), statusCode: 200, headers: [:])
    }
    let coordinator = SyncCoordinator(
        repository: repository,
        client: SyncClient(
            baseURL: URL(string: "https://api.example.com")!,
            transport: transport,
            sessionStore: MemorySessionStore("token")
        ),
        accountID: "owner"
    )

    try await coordinator.sync()

    let maybeConflicted = try repository.record(id: guide.id)
    let conflicted = try #require(maybeConflicted)
    #expect(conflicted.syncState.status == .conflicted)
    #expect(conflicted.syncState.conflict?.kind == .deleted)
}

@Test("Coordinator cancels a queued pending upload")
func coordinatorCancelsPendingUpload() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    _ = try repository.save(
        guide: guide,
        photos: [coordinatorPhoto()],
        state: .pendingUpload(ownerID: "owner")
    )
    let transport = MockHTTPTransport { request in
        switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
        case ("GET", "/v1/sync/snapshot"):
            return HTTPResponse(
                data: try JSONEncoder().encode(GuideSyncSnapshot(guides: [], tombstones: [])),
                statusCode: 200,
                headers: [:]
            )
        case ("DELETE", let path) where path.hasSuffix("/pending"):
            #expect(request.value(forHTTPHeaderField: "If-Match") == "\"0\"")
            return HTTPResponse(data: Data(), statusCode: 204, headers: [:])
        default:
            Issue.record("Unexpected sync request: \(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return HTTPResponse(data: Data(), statusCode: 500, headers: [:])
        }
    }
    let coordinator = SyncCoordinator(
        repository: repository,
        client: SyncClient(
            baseURL: URL(string: "https://api.example.com")!,
            transport: transport,
            sessionStore: MemorySessionStore("token")
        ),
        accountID: "owner"
    )

    try coordinator.requestDelete(id: guide.id)
    try await coordinator.sync()

    #expect(try repository.record(id: guide.id) == nil)
}

@Test("Coordinator refuses to sync another account's local records")
func coordinatorRejectsAccountMismatch() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    _ = try repository.save(
        guide: coordinatorGuide(),
        photos: [coordinatorPhoto()],
        state: .synced(1, ownerID: "owner-a")
    )
    let transport = MockHTTPTransport { _ in
        Issue.record("Account mismatch must be rejected before network access")
        return HTTPResponse(data: Data(), statusCode: 500, headers: [:])
    }
    let coordinator = SyncCoordinator(
        repository: repository,
        client: SyncClient(
            baseURL: URL(string: "https://api.example.com")!,
            transport: transport,
            sessionStore: MemorySessionStore("token")
        ),
        accountID: "owner-b"
    )

    await #expect(throws: AuthClientError.accountMismatch) {
        try await coordinator.sync()
    }
}

@Test("A missing photo fails only its guide, persists a useful error, and clears it after repair")
func queueContinuesAfterMissingPhoto() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let broken = coordinatorGuide(title: "Missing photo")
    let healthy = coordinatorGuide(title: "Healthy")
    let photo = coordinatorPhoto()
    try repository.save(guide: healthy, photos: [photo], state: .pendingUpload(ownerID: "owner"))
    var first = try repository.save(guide: broken, photos: [photo], state: .pendingUpload(ownerID: "owner"))
    first.updatedAt = Int64.max
    try JSONEncoder().encode(first).write(to: root.appendingPathComponent("\(broken.id.uuidString.lowercased())/guide.json"))
    try FileManager.default.removeItem(at: repository.photoURL(guideID: broken.id, index: 0))
    let transport = MockHTTPTransport { request in
        let path = request.url?.path ?? ""
        if path.hasSuffix("/snapshot") {
            return HTTPResponse(data: try JSONEncoder().encode(GuideSyncSnapshot(guides: [], tombstones: [])), statusCode: 200, headers: [:])
        }
        if path.hasSuffix("/pending") { return HTTPResponse(data: Data(), statusCode: 201, headers: [:]) }
        if path.contains("/photos/") { return HTTPResponse(data: Data(), statusCode: 204, headers: [:]) }
        let guide = path.contains(broken.id.uuidString) ? broken : healthy
        return HTTPResponse(data: try JSONEncoder().encode(SyncedGuide(guide: guide, revision: 1, serverModifiedAt: 1, photos: [photo.descriptor])), statusCode: 200, headers: [:])
    }
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: transport, sessionStore: MemorySessionStore("token")), accountID: "owner")
    do {
        try await coordinator.sync()
        Issue.record("The damaged guide must be reported")
    } catch let error as SyncQueueError {
        #expect(error.failures.map(\.id) == [broken.id])
    }
    #expect(try repository.record(id: healthy.id)?.syncState.status == .synced)
    #expect(try LocalGuideRepository(rootURL: root).record(id: broken.id)?.syncError != nil)
    try photo.data.write(to: repository.photoURL(guideID: broken.id, index: 0))
    try await coordinator.sync()
    #expect(try repository.record(id: broken.id)?.syncError == nil)
    #expect(try repository.record(id: broken.id)?.syncState.status == .synced)
}

private actor QueueAttempts {
    var count = 0
    func record() { count += 1 }
}

@Test("Authentication and service-wide failures stop the queue", arguments: [401, 429, 503])
func queueStopsForGlobalFailure(status: Int) async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    for _ in 0..<2 {
        try repository.save(guide: coordinatorGuide(), photos: [coordinatorPhoto()], state: .pendingUpload(ownerID: "owner"))
    }
    let attempts = QueueAttempts()
    let transport = MockHTTPTransport { request in
        if request.url?.path.hasSuffix("/snapshot") == true {
            return HTTPResponse(data: try JSONEncoder().encode(GuideSyncSnapshot(guides: [], tombstones: [])), statusCode: 200, headers: [:])
        }
        await attempts.record()
        return HTTPResponse(data: Data(), statusCode: status, headers: [:])
    }
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: transport, sessionStore: MemorySessionStore("token")), accountID: "owner")
    await #expect(throws: APIClientError.self) { try await coordinator.sync() }
    #expect(await attempts.count == 1)
    #expect(try repository.all().allSatisfy { $0.syncError == nil })
}

private actor PageRequests {
    var cursors: [Int64] = []
    var failDownload = true
    func record(_ cursor: Int64) { cursors.append(cursor) }
    func repair() { failDownload = false }
}

@Test("Incremental sync commits each page only after its photos are safely stored")
func incrementalSyncReplaysFailedPage() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = coordinatorGuide(title: "First")
    let second = coordinatorGuide(title: "Second")
    let photo = coordinatorPhoto()
    var manifest = photo.descriptor
    manifest.downloadPath = "/v1/sync/guides/photo/photos/0"
    let descriptor = manifest
    let requests = PageRequests()
    try repository.save(guide: first, photos: [photo], state: .synced(1, ownerID: "owner"))
    try repository.saveSyncCursor(99, ownerID: "other-owner")
    let transport = MockHTTPTransport { request in
        if request.url?.path.contains("/photos/") == true {
            if await requests.failDownload { throw URLError(.notConnectedToInternet) }
            return HTTPResponse(data: photo.data, statusCode: 200, headers: [:])
        }
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        let cursor = Int64(components?.queryItems?.first(where: { $0.name == "after" })?.value ?? "") ?? -1
        await requests.record(cursor)
        let page: GuideSyncSnapshot
        switch cursor {
        case 0:
            page = GuideSyncSnapshot(guides: [], tombstones: [GuideTombstone(id: first.id, revision: 2, deletedAt: 1)], nextCursor: 10, hasMore: true)
        case 10:
            page = GuideSyncSnapshot(guides: [SyncedGuide(guide: second, revision: 1, serverModifiedAt: 1, photos: [descriptor])], tombstones: [], nextCursor: 20, hasMore: false)
        default:
            #expect(cursor == 20)
            page = GuideSyncSnapshot(guides: [], tombstones: [], nextCursor: 20, hasMore: false)
        }
        return HTTPResponse(data: try JSONEncoder().encode(page), statusCode: 200, headers: [:])
    }
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: transport, sessionStore: MemorySessionStore("token")), accountID: "owner")
    await #expect(throws: URLError.self) { try await coordinator.sync() }
    #expect(try repository.record(id: first.id) == nil)
    #expect(try LocalGuideRepository(rootURL: root).syncCursor(ownerID: "owner") == 10)
    #expect(try repository.syncCursor(ownerID: "other-owner") == 99)
    await requests.repair()
    try await coordinator.sync()
    #expect(try repository.record(id: second.id)?.syncState == .synced(1, ownerID: "owner"))
    #expect(try repository.syncCursor(ownerID: "owner") == 20)
    #expect(await requests.cursors == [0, 10, 10, 20])
}

@Test("Invalid pagination cannot regress a cursor or cause an endless pull", arguments: [4, 5])
func incrementalSyncRejectsInvalidProgress(next: Int64) async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    try repository.saveSyncCursor(5, ownerID: "owner")
    let transport = MockHTTPTransport { _ in
        HTTPResponse(data: try JSONEncoder().encode(GuideSyncSnapshot(guides: [], tombstones: [], nextCursor: next, hasMore: true)), statusCode: 200, headers: [:])
    }
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: transport, sessionStore: MemorySessionStore("token")), accountID: "owner")
    await #expect(throws: APIClientError.self) { try await coordinator.sync() }
    #expect(try repository.syncCursor(ownerID: "owner") == 5)
}

@Test("Keeping a conflicted guide as a new copy schedules the original cloud guide for re-fetch")
func incrementalSyncRefetchesOriginalAfterClone() throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    let photo = coordinatorPhoto()
    let cloud = SyncedGuide(guide: guide, revision: 2, serverModifiedAt: 1, photos: [photo.descriptor])
    try repository.save(guide: guide, photos: [photo], state: .conflicted(LocalGuideConflict(kind: .revision, current: cloud), ownerID: "owner"))
    try repository.saveSyncCursor(50, ownerID: "owner")
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, sessionStore: MemorySessionStore("token")), accountID: "owner")
    let cloned = try coordinator.saveAsNew(id: guide.id)
    #expect(cloned?.id != guide.id)
    #expect(cloned?.syncState == .localOnly)
    #expect(try repository.syncCursor(ownerID: "owner") == 0)
    #expect(try repository.record(id: guide.id) == nil)
}

@Test("Incremental changes refresh unresolved conflicts before Use cloud, including remote deletion", arguments: [false, true])
func incrementalSyncRefreshesConflicts(deleted: Bool) async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let local = coordinatorGuide(title: "Keep my unsynced edits")
    let photo = coordinatorPhoto()
    let previous = SyncedGuide(guide: coordinatorGuide(id: local.id, title: "Previous cloud version"),
        revision: 2, serverModifiedAt: 2, photos: [photo.descriptor])
    let latest = SyncedGuide(guide: coordinatorGuide(id: local.id, title: "Latest cloud version"),
        revision: 3, serverModifiedAt: 3, photos: [photo.descriptor])
    try repository.save(guide: local, photos: [photo],
        state: .conflicted(LocalGuideConflict(kind: .revision, current: previous), ownerID: "owner"))
    try repository.saveSyncCursor(2, ownerID: "owner")
    let transport = MockHTTPTransport { request in
        #expect(request.url?.path == "/v1/sync/snapshot")
        let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "after" })?.value
        let page: GuideSyncSnapshot
        if cursor == "2" {
            page = GuideSyncSnapshot(guides: deleted ? [] : [latest],
                tombstones: deleted ? [GuideTombstone(id: local.id, revision: 3, deletedAt: 3)] : [],
                nextCursor: 3, hasMore: false)
        } else {
            #expect(cursor == "3")
            page = GuideSyncSnapshot(guides: [], tombstones: [], nextCursor: 3, hasMore: false)
        }
        return HTTPResponse(data: try JSONEncoder().encode(page), statusCode: 200, headers: [:])
    }
    let coordinator = SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: transport,
                           sessionStore: MemorySessionStore("token")), accountID: "owner")
    try await coordinator.sync()
    let loaded = try repository.record(id: local.id)
    let updated = try #require(loaded)
    #expect(updated.guide == local)
    #expect(updated.syncState.conflict?.kind == (deleted ? .deleted : .revision))
    #expect(updated.syncState.conflict?.current == (deleted ? nil : latest))
    #expect(try repository.syncCursor(ownerID: "owner") == 3)

    // The page has been consumed; subsequent syncs return no changes. Resolution
    // must use its updated conflict payload rather than hoping for a full snapshot.
    try await coordinator.useCloud(id: local.id)
    try await coordinator.sync()
    if deleted {
        #expect(try repository.record(id: local.id) == nil)
    } else {
        #expect(try repository.record(id: local.id)?.guide == latest.guide)
        #expect(try repository.record(id: local.id)?.syncState == .synced(3, ownerID: "owner"))
    }
}

@Test("A damaged cursor triggers a complete pull and stores the replacement cursor after reconciliation")
func syncRestartsAfterCursorCorruption() async throws {
    let (repository, root) = try coordinatorRepository()
    defer { try? FileManager.default.removeItem(at: root) }
    let guide = coordinatorGuide()
    let photo = coordinatorPhoto()
    try repository.save(guide: guide, photos: [photo], state: .synced(1, ownerID: "owner"))
    try Data("broken cursor".utf8).write(to: root.appendingPathComponent("sync-cursors.json"))
    let cloud = SyncedGuide(guide: coordinatorGuide(id: guide.id, title: "Recovered cloud changes"), revision: 2, serverModifiedAt: 2, photos: [photo.descriptor])
    let transport = MockHTTPTransport { request in
        let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "after" })?.value
        #expect(cursor == "0" || cursor == "12")
        let page = GuideSyncSnapshot(guides: cursor == "0" ? [cloud] : [], tombstones: [], nextCursor: 12, hasMore: false)
        return HTTPResponse(data: try JSONEncoder().encode(page), statusCode: 200, headers: [:])
    }
    try await SyncCoordinator(repository: repository,
        client: SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: transport, sessionStore: MemorySessionStore("token")), accountID: "owner").sync()
    #expect(try repository.record(id: guide.id)?.guide == cloud.guide)
    #expect(try repository.syncCursor(ownerID: "owner") == 12)
}
