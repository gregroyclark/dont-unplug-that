import DontUnplugThatShared
import Foundation
import Observation

enum AppOperation: Equatable {
    case idle, checkingModel, preparingModel, analyzing, saving
    case restoringAccount, signingIn, signingOut, deletingAccount, syncing
    case deletingGuide, resolvingConflict, recoveringGuide, cancelling
}

enum GuideOpenResult {
    case opened, needsDiscardConfirmation, busy, unavailable
}

enum ConflictResolution {
    case useCloud, overwriteCloud, saveAsNew
}

struct AnalysisService: Sendable {
    var availability: @Sendable () async throws -> AnalysisAvailability
    var prepare: @Sendable () async throws -> Void
    var analyze: @Sendable ([URL]) async throws -> Guide

    static let live = AnalysisService(
        availability: { try await OnDeviceAnalyzer.availability() },
        prepare: { try await OnDeviceAnalyzer.prepareModel() },
        analyze: { try await OnDeviceAnalyzer.analyze(photoURLs: $0) }
    )
}

/// Owns asynchronous work independently of SwiftUI view lifetimes. Operations
/// share one lock, which remains held until even a cancelled provider returns.
@MainActor @Observable
final class AppCoordinator {
    let session = GuideSession()
    let authentication = AccountSession()
    let repository: LocalGuideRepository
    let baseURL: URL?
    private let analysis: AnalysisService
    private let transport: any HTTPTransport
    private let sessionStore: any SessionStoring
    private let persist: @Sendable (Guide, [URL]) async throws -> Void
    private var operationTask: Task<Void, Never>?

    private(set) var operation = AppOperation.idle
    private(set) var analysisAvailability = AnalysisAvailability.checking
    private(set) var modelCheckError: String?
    private(set) var errorMessage: String?
    private(set) var savedGuides: [LocalGuideRecord] = []
    private(set) var unreadableGuideIDs: [UUID] = []
    private(set) var libraryMessage: String?
    private(set) var syncMessage: String?
    private(set) var recoveryCopies: [GuideRecoveryCopy] = []
    private(set) var recoveryExportURL: URL?
    private(set) var recoveryMessage: String?
    private(set) var recoveryGuideID: UUID?

    init(repository: LocalGuideRepository, baseURL: URL? = SyncConfiguration.apiBaseURL,
         analysis: AnalysisService = .live, transport: any HTTPTransport = URLSessionTransport(),
         sessionStore: any SessionStoring = SecureSessionStore(),
         persist: (@Sendable (Guide, [URL]) async throws -> Void)? = nil) {
        self.repository = repository
        self.baseURL = baseURL
        self.analysis = analysis
        self.transport = transport
        self.sessionStore = sessionStore
        self.persist = persist ?? { guide, urls in
            _ = try await repository.saveAnalyzedGuide(guide, sourcePhotoURLs: urls)
        }
    }

    var account: Account? { authentication.account }
    var isBusy: Bool { operation != .idle }
    var isSyncing: Bool {
        switch operation {
        case .restoringAccount, .signingIn, .signingOut, .deletingAccount, .syncing, .deletingGuide, .resolvingConflict: true
        default: false
        }
    }
    var canPerformPrimaryAction: Bool {
        !isBusy && (analysisAvailability == .downloadable ||
                    (analysisAvailability == .available && !session.photoURLs.isEmpty))
    }

    func clearAnalysisError() { errorMessage = nil }

    func openSavedGuide(_ record: LocalGuideRecord, discardUnsaved: Bool = false) -> GuideOpenResult {
        guard !isBusy else { return .busy }
        guard discardUnsaved || !session.hasUnsavedGuide else { return .needsDiscardConfirmation }
        do {
            guard let current = try repository.record(id: record.id), current.syncState.status != .deletePending else {
                libraryMessage = "This guide is no longer available. Refresh the saved guides list."
                return .unavailable
            }
            session.show(current.guide, photoURLs: repository.photoURLs(for: current), saved: true)
            errorMessage = nil
            return .opened
        } catch {
            libraryMessage = "This guide could not be opened. Your files have been kept."
            return .unavailable
        }
    }

    func cancelOperation() {
        guard let operationTask else { return }
        operation = .cancelling
        operationTask.cancel()
    }

    func cancelTransientWork() {
        // A sheet or external sign-in browser may hide the reader. Let durable
        // saves and account operations finish; only inference/checks belong to it.
        if operation == .checkingModel || operation == .preparingModel || operation == .analyzing {
            cancelOperation()
        }
    }

    func start() async {
        reloadLibrary()
        await refreshAvailability()
        guard !Task.isCancelled else { return }
        await restoreAccount()
    }

    func refreshAvailability() async {
        await perform(.checkingModel) {
            let availability = try await self.analysis.availability()
            try Task.checkCancellation()
            self.analysisAvailability = availability
            self.modelCheckError = nil
        }
    }

    func performPrimaryAction() async {
        guard canPerformPrimaryAction else { return }
        let preparing = analysisAvailability == .downloadable
        let version = session.contentVersion
        let urls = session.photoURLs
        await perform(preparing ? .preparingModel : .analyzing) {
            if preparing {
                try await self.analysis.prepare()
                try Task.checkCancellation()
                let availability = try await self.analysis.availability()
                try Task.checkCancellation()
                self.analysisAvailability = availability
                self.modelCheckError = nil
            } else {
                let guide = try await self.analysis.analyze(urls)
                try Task.checkCancellation()
                guard self.session.contentVersion == version else { return }
                self.session.show(guide, photoURLs: urls, saved: false)
                try await self.saveWhileLocked()
            }
        }
    }

    func saveCurrentGuide() async {
        await perform(.saving) { try await self.saveWhileLocked() }
    }

    private func saveWhileLocked() async throws {
        try Task.checkCancellation()
        operation = .saving
        defer { reloadLibrary() }
        await session.save(using: persist)
        try Task.checkCancellation()
        if session.saveState == .saved, account != nil { try await syncWhileLocked() }
    }

    func reloadLibrary() {
        do {
            let snapshot = try repository.librarySnapshot()
            savedGuides = snapshot.records
            unreadableGuideIDs = snapshot.unreadableIDs
            libraryMessage = nil
            if let id = session.guide?.id, !snapshot.unreadableIDs.contains(id) {
                let record = snapshot.records.first { $0.id == id }
                session.refreshSavedGuide(record, photoURLs: record.map { repository.photoURLs(for: $0) } ?? [])
            }
        } catch {
            libraryMessage = "Saved guides could not be loaded. Your files have been kept. Try again."
        }
    }

    func restoreAccount() async {
        guard baseURL != nil else { return }
        await perform(.restoringAccount) {
            let client = try self.authClient()
            if try await self.authentication.resumeDeletion(using: client, repository: self.repository) {
                self.reloadLibrary()
            } else {
                await self.authentication.restore(using: client, ownerIDs: self.repository.syncOwnerIDs)
                try Task.checkCancellation()
                if self.account != nil { try await self.syncWhileLocked() }
            }
        }
    }

    func runSync() async {
        guard account != nil, baseURL != nil else { return }
        await perform(.syncing) { try await self.syncWhileLocked() }
    }

    private func syncWhileLocked() async throws {
        try Task.checkCancellation()
        operation = .syncing
        defer { reloadLibrary() }
        let client = try authClient()
        if try await authentication.resumeDeletion(using: client, repository: repository) { return }
        try await syncCoordinator().sync()
    }

    func signIn(_ provider: AuthProvider, authenticate: @escaping @MainActor (URL) async throws -> URL) async {
        await perform(.signingIn) {
            let client = try self.authClient()
            let signedIn = try await client.signIn(provider: provider, authenticate: authenticate)
            do {
                try Task.checkCancellation()
                guard try self.repository.syncOwnerIDs().allSatisfy({ $0 == signedIn.id }) else {
                    throw AuthClientError.accountMismatch
                }
            } catch {
                _ = try? await client.signOut()
                self.authentication.clear()
                throw error
            }
            self.authentication.accept(signedIn)
            try await self.syncWhileLocked()
        }
    }

    func signOut() async {
        await perform(.signingOut) { try await self.authentication.signOut(using: self.authClient()) }
    }

    func deleteAccount() async {
        guard let account else { return }
        await perform(.deletingAccount) {
            let client = try self.authClient()
            try AccountDeletionCoordinator(repository: self.repository, client: client).begin(ownerID: account.id)
            defer { self.reloadLibrary() }
            try await self.authentication.resumeDeletion(using: client, repository: self.repository)
        }
    }

    func deleteGuide(_ record: LocalGuideRecord) async {
        await perform(.deletingGuide) {
            defer { self.reloadLibrary() }
            try self.repository.requestDelete(id: record.id, confirmedLocalOnly: record.syncState.status == .localOnly)
            self.reloadLibrary()
            if self.account != nil, self.baseURL != nil { try await self.syncWhileLocked() }
        }
    }

    func loadRecovery(id: UUID) async {
        await perform(.recoveringGuide) {
            self.recoveryGuideID = id
            self.recoveryCopies = []
            self.recoveryExportURL = nil
            self.recoveryMessage = nil
            self.recoveryCopies = try self.repository.recoveryCopies(id: id)
        }
    }

    func restoreGuide(id: UUID, copyID: String) async {
        await perform(.recoveringGuide) {
            defer { self.reloadLibrary() }
            try self.repository.restoreRecoveryCopy(id: id, copyID: copyID, accountID: self.account?.id)
            self.recoveryCopies = []
            self.recoveryMessage = "Guide restored. The damaged files and recovery copy have both been kept."
        }
    }

    func exportRecovery(id: UUID) async {
        await perform(.recoveringGuide) {
            self.recoveryExportURL = nil
            self.recoveryMessage = nil
            self.recoveryExportURL = try self.repository.exportRecoveryFiles(id: id,
                destinationDirectory: URL.temporaryDirectory.appendingPathComponent("GuideRecoveryExports", isDirectory: true))
        }
    }

    func resolveConflict(_ record: LocalGuideRecord, choice: ConflictResolution) async {
        await perform(.resolvingConflict) {
            defer { self.reloadLibrary() }
            let coordinator = try self.syncCoordinator()
            switch choice {
            case .useCloud: try await coordinator.useCloud(id: record.id)
            case .overwriteCloud: try await coordinator.overwriteCloud(id: record.id)
            case .saveAsNew: _ = try coordinator.saveAsNew(id: record.id)
            }
            try await self.syncWhileLocked()
        }
    }

    private func authClient() throws -> AuthClient {
        guard let baseURL else { throw AuthClientError.syncUnavailable }
        return AuthClient(baseURL: baseURL, transport: transport, sessionStore: sessionStore)
    }

    private func syncCoordinator() throws -> SyncCoordinator {
        guard let baseURL, let account else { throw AuthClientError.syncUnavailable }
        return SyncCoordinator(repository: repository,
            client: SyncClient(baseURL: baseURL, transport: transport, sessionStore: sessionStore), accountID: account.id)
    }

    private func perform(_ next: AppOperation, action: @escaping @MainActor () async throws -> Void) async {
        guard !isBusy, !Task.isCancelled else { return }
        operation = next
        if next == .analyzing || next == .preparingModel || next == .saving { errorMessage = nil }
        else if next != .checkingModel { syncMessage = nil }
        let task = Task {
            defer {
                operationTask = nil
                operation = .idle
            }
            do {
                try Task.checkCancellation()
                try await action()
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if next == .recoveringGuide {
                    recoveryMessage = error.localizedDescription
                } else if next == .checkingModel {
                    analysisAvailability = .checkFailed
                    modelCheckError = error.localizedDescription
                } else if operation == .analyzing || operation == .preparingModel || operation == .saving {
                    errorMessage = error.localizedDescription
                } else {
                    authentication.handleAuthenticationFailure(error, using: sessionStore)
                    syncMessage = error.localizedDescription
                }
            }
        }
        operationTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
