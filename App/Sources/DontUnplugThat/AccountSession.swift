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
        state = .restoring
        message = nil
        do {
            guard let token = try client.sessionStore.token(), !token.isEmpty else {
                clear()
                return
            }
            let restored = try await client.account()
            guard try ownerIDs().allSatisfy({ $0 == restored.id }) else {
                _ = try await client.signOut()
                clear()
                message = AuthClientError.accountMismatch.localizedDescription
                return
            }
            accept(restored)
        } catch let error as AuthClientError {
            if case .server(let status, _) = error, status == 401 {
                do {
                    try client.sessionStore.clear()
                    clear()
                    message = "Your session expired. Sign in again to resume sync."
                } catch {
                    state = .temporarilyUnavailable
                    message = "Your session could not be cleared. Try again."
                }
            } else {
                state = .temporarilyUnavailable
                message = error.localizedDescription
            }
        } catch {
            state = .temporarilyUnavailable
            message = "Sync is temporarily unavailable. Retry here, or reopen the app when connected."
        }
    }

    func signOut(using client: AuthClient) async throws {
        // Only a local credential-storage failure prevents local sign-out.
        let remotelyRevoked = try await client.signOut()
        clear()
        if !remotelyRevoked {
            message = "Signed out on this device. The remote session could not be ended."
        }
    }
}
