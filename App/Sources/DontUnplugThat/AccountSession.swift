import DontUnplugThatShared
import Foundation
import Observation

enum AccountSessionState: Equatable {
    case signedOut
    case restoring
    case signedIn(Account)
    case temporarilyUnavailable
}

@MainActor @Observable
final class AccountSession {
    private(set) var state = AccountSessionState.signedOut
    var message: String?

    var account: Account? {
        if case .signedIn(let account) = state { return account }
        return nil
    }

    func accept(_ account: Account) {
        state = .signedIn(account)
        message = nil
    }

    func clear() {
        state = .signedOut
        message = nil
    }

    func restore(using client: AuthClient, ownerIDs: () throws -> Set<String>) async {
        guard state != .restoring, account == nil else { return }
        let previousState = state
        let previousMessage = message
        state = .restoring
        message = nil
        do {
            guard let token = try client.sessionStore.token(), !token.isEmpty else {
                clear()
                return
            }
            let restored = try await client.account()
            try Task.checkCancellation()
            guard try ownerIDs().allSatisfy({ $0 == restored.id }) else {
                _ = try await client.signOut()
                clear()
                message = AuthClientError.accountMismatch.localizedDescription
                return
            }
            accept(restored)
        } catch {
            if Task.isCancelled || error is CancellationError {
                state = previousState
                message = previousMessage
            } else if !handleAuthenticationFailure(error, using: client.sessionStore) {
                state = .temporarilyUnavailable
                message = error is AuthClientError ? error.localizedDescription :
                    "Sync is temporarily unavailable. Retry here, or reopen the app when connected."
            }
        }
    }

    /// A session can expire after restoration. Apply the same recovery to every
    /// authenticated operation; transport and server failures retain credentials.
    @discardableResult
    func handleAuthenticationFailure(_ error: Error, using store: any SessionStoring) -> Bool {
        let expired: Bool
        switch error {
        case APIClientError.server(let status, _, _): expired = status == 401
        case AuthClientError.server(let status, _): expired = status == 401
        default: expired = false
        }
        guard expired else { return false }
        do {
            try store.clear()
            clear()
            message = "Your session expired. Sign in again to resume sync."
        } catch {
            state = .temporarilyUnavailable
            message = "Your session could not be cleared. Try again."
        }
        return true
    }

    func signOut(using client: AuthClient) async throws {
        // Only a local credential-storage failure prevents local sign-out.
        let remotelyRevoked = try await client.signOut()
        clear()
        if !remotelyRevoked {
            message = "Signed out on this device. The remote session could not be ended."
        }
    }

    @discardableResult
    func resumeDeletion(using client: AuthClient, repository: LocalGuideRepository) async throws -> Bool {
        guard try repository.pendingAccountDeletion() != nil else { return false }
        state = .temporarilyUnavailable
        do {
            try await AccountDeletionCoordinator(repository: repository, client: client).resume()
            clear()
            message = "Account deleted. Your saved guides remain on this device."
            return true
        } catch {
            if !handleAuthenticationFailure(error, using: client.sessionStore) {
                message = "Account deletion needs to finish. Retry the connection to continue. Your local guides are preserved."
            }
            throw error
        }
    }
}
