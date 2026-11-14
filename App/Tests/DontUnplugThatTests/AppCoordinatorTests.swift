import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

// Deliberately ignores cancellation, like a platform inference callback may.
private actor OperationGate {
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var startContinuation: CheckedContinuation<Void, Never>?
    private var started = false

    func suspend() async {
        started = true
        startContinuation?.resume()
        startContinuation = nil
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func waitUntilStarted() async {
        if !started { await withCheckedContinuation { startContinuation = $0 } }
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

private func appGuide() -> Guide {
    Guide(title: "Visible setup", summary: "A visible cable.", components: [
        GuideComponent(displayNumber: 1, name: "Cable", photoIndex: 0,
                       location: NormalizedCoordinate(x: 0.5, y: 0.5), likelyPurpose: "Signal",
                       unpluggingImpact: "Signal stops", evidenceLevel: .inferred, uncertaintyNotes: "End hidden")
    ])
}

private func appRepository() -> LocalGuideRepository {
    LocalGuideRepository(rootURL: URL.temporaryDirectory.appendingPathComponent("dut-app-\(UUID().uuidString)"))
}

private let inputPhoto = URL(fileURLWithPath: "/test/photo.jpg")
private let testAccount = Account(id: "owner", name: "Test", email: "test@example.com", provider: .google)

@MainActor @Test("Guide recovery refreshes the visible library and retains the saved reader")
func appRecoveryRefreshesLibrary() async throws {
    let repository = appRepository()
    defer { try? FileManager.default.removeItem(at: repository.rootURL) }
    let guide = appGuide()
    let data = Data([0xff, 0xd8, 0xff, 0xd9])
    let photo = ProcessedGuidePhoto(data: data, descriptor: SyncPhotoDescriptor(index: 0, byteCount: data.count,
        sha256: PortableDigest.sha256Base64(data), pixelWidth: 1, pixelHeight: 1))
    try repository.save(guide: guide, photos: [photo], state: .localOnly)
    let directory = repository.rootURL.appendingPathComponent(guide.id.uuidString.lowercased())
    let recovery = repository.rootURL.appendingPathComponent("Recovery")
    try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: directory, to: recovery.appendingPathComponent("saved-copy"))
    try Data("bad-json".utf8).write(to: directory.appendingPathComponent("guide.json"))
    let model = AppCoordinator(repository: repository, baseURL: nil, sessionStore: MemorySessionStore(nil))
    model.session.show(guide, photoURLs: [inputPhoto], saved: true)
    model.reloadLibrary()
    #expect(model.unreadableGuideIDs == [guide.id])
    await model.loadRecovery(id: guide.id)
    #expect(model.recoveryCopies.count == 1)
    await model.restoreGuide(id: guide.id, copyID: "saved-copy")
    #expect(model.operation == .idle)
    #expect(model.unreadableGuideIDs.isEmpty)
    #expect(model.savedGuides.map(\.id) == [guide.id])
    #expect(model.session.guide == guide)
    #expect(model.recoveryMessage?.contains("Guide restored") == true)
}

@MainActor @Test("Cancelling noncooperative inference retains the lock and discards its eventual result")
func cancelledInferenceCannotSaveOrOverlap() async {
    let gate = OperationGate()
    let model = AppCoordinator(repository: appRepository(), baseURL: nil,
        analysis: AnalysisService(availability: { .available }, prepare: {}, analyze: { _ in
            await gate.suspend()
            return appGuide()
        }), sessionStore: MemorySessionStore(nil), persist: { _, _ in Issue.record("Cancelled analysis must not save") })
    await model.refreshAvailability()
    model.session.replacePhotos([inputPhoto])
    let first = Task { await model.performPrimaryAction() }
    await gate.waitUntilStarted()
    #expect(model.operation == .analyzing)
    model.cancelOperation()
    #expect(model.operation == .cancelling)
    await model.performPrimaryAction()
    await model.refreshAvailability()
    #expect(model.operation == .cancelling)
    await gate.release()
    await first.value
    #expect(model.operation == .idle)
    #expect(model.session.guide == nil)
    #expect(model.errorMessage == nil)
}

@MainActor @Test("A new session with the same photo URL rejects an older inference result")
func inferenceUsesSessionVersion() async {
    let gate = OperationGate()
    let model = AppCoordinator(repository: appRepository(), baseURL: nil,
        analysis: AnalysisService(availability: { .available }, prepare: {}, analyze: { _ in
            await gate.suspend()
            return appGuide()
        }), sessionStore: MemorySessionStore(nil), persist: { _, _ in Issue.record("Stale analysis must not save") })
    await model.refreshAvailability()
    model.session.replacePhotos([inputPhoto])
    let first = Task { await model.performPrimaryAction() }
    await gate.waitUntilStarted()
    model.session.reset()
    model.session.replacePhotos([inputPhoto])
    await gate.release()
    await first.value
    #expect(model.session.guide == nil)
    #expect(model.operation == .idle)
}

private actor SaveAttempts {
    var count = 0
    func attempt() throws {
        count += 1
        if count == 1 { throw CocoaError(.fileWriteOutOfSpace) }
    }
}

@MainActor @Test("Analysis survives a failed save and retry refreshes the library through injected persistence")
func appSaveFailureRetriesWithoutInference() async throws {
    let repository = appRepository()
    defer { try? FileManager.default.removeItem(at: repository.rootURL) }
    let attempts = SaveAttempts()
    let model = AppCoordinator(repository: repository, baseURL: nil,
        analysis: AnalysisService(availability: { .available }, prepare: {}, analyze: { _ in appGuide() }),
        sessionStore: MemorySessionStore(nil), persist: { guide, _ in
            try await attempts.attempt()
            let data = Data([0xff, 0xd8, 1, 0xff, 0xd9])
            let photo = ProcessedGuidePhoto(data: data, descriptor: SyncPhotoDescriptor(index: 0, byteCount: data.count,
                sha256: PortableDigest.sha256Base64(data), pixelWidth: 2, pixelHeight: 2))
            try repository.save(guide: guide, photos: [photo], state: .localOnly)
        })
    await model.refreshAvailability()
    model.session.replacePhotos([inputPhoto])
    await model.performPrimaryAction()
    #expect(model.session.hasUnsavedGuide)
    #expect(model.savedGuides.isEmpty)
    #expect(model.operation == .idle)
    await model.saveCurrentGuide()
    #expect(model.session.saveState == .saved)
    #expect(model.savedGuides.map(\.id) == [model.session.guide?.id].compactMap { $0 })
    #expect(await attempts.count == 2)
}

@MainActor @Test("Sync and account operations share the lock and expired credentials recover in the coordinator")
func appSyncSerializesAccountChanges() async {
    let gate = OperationGate()
    let store = MemorySessionStore("expired")
    let model = AppCoordinator(repository: appRepository(), baseURL: URL(string: "https://api.example.com")!,
        transport: MockHTTPTransport { request in
            #expect(request.url?.path == "/v1/sync/snapshot")
            await gate.suspend()
            return HTTPResponse(data: Data(), statusCode: 401, headers: [:])
        }, sessionStore: store)
    model.authentication.accept(testAccount)
    let sync = Task { await model.runSync() }
    await gate.waitUntilStarted()
    #expect(model.operation == .syncing)
    await model.signOut()
    #expect(store.token() == "expired")
    await gate.release()
    await sync.value
    #expect(model.operation == .idle)
    #expect(model.authentication.state == .signedOut)
    #expect(store.token() == nil)
    #expect(model.syncMessage != nil)
}

@MainActor @Test("Cancelling the caller cancels restoration without accepting its late response")
func appRestorationFollowsCallerCancellation() async {
    let gate = OperationGate()
    let store = MemorySessionStore("saved")
    let model = AppCoordinator(repository: appRepository(), baseURL: URL(string: "https://api.example.com")!,
        transport: MockHTTPTransport { _ in
            await gate.suspend()
            return HTTPResponse(data: try JSONEncoder().encode(testAccount), statusCode: 200, headers: [:])
        }, sessionStore: store)
    let restore = Task { await model.restoreAccount() }
    await gate.waitUntilStarted()
    restore.cancel()
    await gate.release()
    await restore.value
    #expect(model.operation == .idle)
    #expect(model.authentication.state == .signedOut)
    #expect(store.token() == "saved")
    #expect(model.syncMessage == nil)
}

@MainActor @Test("Model preparation refreshes availability without analyzing or saving")
func appPreparesBeforeAnalyzing() async {
    let gate = OperationGate()
    let model = AppCoordinator(repository: appRepository(), baseURL: nil,
        analysis: AnalysisService(availability: { .downloadable }, prepare: { await gate.suspend() },
            analyze: { _ in Issue.record("Preparation must not analyze"); return appGuide() }),
        sessionStore: MemorySessionStore(nil))
    await model.refreshAvailability()
    let prepare = Task { await model.performPrimaryAction() }
    await gate.waitUntilStarted()
    #expect(model.operation == .preparingModel)
    await gate.release()
    await prepare.value
    #expect(model.analysisAvailability == .downloadable)
    #expect(model.operation == .idle)
    #expect(model.session.guide == nil)
}

@MainActor @Test("Cancellation during saving retains the analysis and does not claim it was saved")
func appCancelledSaveRemainsRetryable() async {
    let gate = OperationGate()
    let model = AppCoordinator(repository: appRepository(), baseURL: nil, sessionStore: MemorySessionStore(nil),
        persist: { _, _ in
            await gate.suspend()
            try Task.checkCancellation()
        })
    model.session.show(appGuide(), photoURLs: [inputPhoto], saved: false)
    let save = Task { await model.saveCurrentGuide() }
    await gate.waitUntilStarted()
    model.cancelTransientWork() // Hiding the reader must not interrupt persistence.
    #expect(model.operation == .saving)
    model.cancelOperation()
    await gate.release()
    await save.value
    #expect(model.session.hasUnsavedGuide)
    if case .failed(let message) = model.session.saveState {
        #expect(message.contains("cancelled"))
    } else { Issue.record("Cancelled save must remain retryable") }
    #expect(model.operation == .idle)
}

@MainActor @Test("Guide opening rejects busy requests, preserves unsaved work, and rechecks deleted records")
func guideOpeningReportsItsOutcome() async throws {
    let repository = appRepository()
    defer { try? FileManager.default.removeItem(at: repository.rootURL) }
    let data = Data([0xff, 0xd8, 1, 0xff, 0xd9])
    let photo = ProcessedGuidePhoto(data: data, descriptor: SyncPhotoDescriptor(index: 0, byteCount: data.count,
        sha256: PortableDigest.sha256Base64(data), pixelWidth: 2, pixelHeight: 2))
    let record = try repository.save(guide: appGuide(), photos: [photo], state: .localOnly)
    let gate = OperationGate()
    let model = AppCoordinator(repository: repository, baseURL: nil,
        analysis: AnalysisService(availability: { await gate.suspend(); return .available }, prepare: {}, analyze: { _ in appGuide() }),
        sessionStore: MemorySessionStore(nil))
    let check = Task { await model.refreshAvailability() }
    await gate.waitUntilStarted()
    #expect(model.openSavedGuide(record) == .busy)
    #expect(model.session.guide == nil)
    await gate.release()
    await check.value
    let unsaved = appGuide()
    model.session.show(unsaved, photoURLs: [inputPhoto], saved: false)
    #expect(model.openSavedGuide(record) == .needsDiscardConfirmation)
    #expect(model.session.guide == unsaved)
    #expect(model.openSavedGuide(record, discardUnsaved: true) == .opened)
    #expect(model.session.guide == record.guide)
    try repository.remove(id: record.id)
    #expect(model.openSavedGuide(record) == .unavailable)
    #expect(model.libraryMessage != nil)
}
