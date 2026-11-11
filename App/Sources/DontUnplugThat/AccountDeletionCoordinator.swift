import Foundation

struct AccountDeletionProgress: Codable, Equatable, Sendable {
    var ownerID: String
    var receipt: String
    var remoteConfirmed: Bool
}

struct AccountDeletionCoordinator: Sendable {
    let repository: LocalGuideRepository
    let client: AuthClient

    func begin(ownerID: String) throws {
        if let progress = try repository.pendingAccountDeletion() {
            guard progress.ownerID == ownerID else { throw AuthClientError.accountMismatch }
            return
        }
        let receipt = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
        try repository.saveAccountDeletion(AccountDeletionProgress(ownerID: ownerID, receipt: receipt, remoteConfirmed: false))
    }

    @discardableResult
    func resume() async throws -> Bool {
        guard var progress = try repository.pendingAccountDeletion() else { return false }
        if !progress.remoteConfirmed {
            try await client.deleteAccount(receipt: progress.receipt)
            progress.remoteConfirmed = true
            try repository.saveAccountDeletion(progress)
        }
        // Keep the journal until every local step succeeds. Each step is safe to
        // repeat after a crash, a disk error, or a keychain failure.
        try repository.makeGuidesLocalOnly(ownerID: progress.ownerID)
        try client.sessionStore.clear()
        try repository.saveAccountDeletion(nil)
        return true
    }
}
