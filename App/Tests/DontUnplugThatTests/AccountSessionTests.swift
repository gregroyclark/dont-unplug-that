import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

private let restoredAccount = Account(id: "owner", name: "Test", email: "test@example.com", provider: .google)
private let authURL = URL(string: "https://api.example.com")!

@MainActor @Test("Offline startup preserves credentials and a later retry restores the account")
func offlineAccountRestorationRetries() async throws {
    let store = MemorySessionStore("saved-token")
    let session = AccountSession()
    let offline = AuthClient(baseURL: authURL, transport: MockHTTPTransport { _ in
        throw URLError(.notConnectedToInternet)
    }, sessionStore: store)
    await session.restore(using: offline, ownerIDs: { ["owner"] })
    #expect(session.state == .temporarilyUnavailable)
    #expect(store.token() == "saved-token")
    let online = AuthClient(baseURL: authURL, transport: MockHTTPTransport { _ in
        HTTPResponse(data: try JSONEncoder().encode(restoredAccount), statusCode: 200, headers: [:])
    }, sessionStore: store)
    await session.restore(using: online, ownerIDs: { ["owner"] })
    #expect(session.account == restoredAccount)
    #expect(session.message == nil)
}

@MainActor @Test("Offline and server-error sign-out clear both the credential and UI account")
func localSignOutSurvivesRemoteFailure() async throws {
    for status in [0, 500] {
        let store = MemorySessionStore("saved-token")
        let session = AccountSession()
        session.accept(restoredAccount)
        let client = AuthClient(baseURL: authURL, transport: MockHTTPTransport { _ in
            #expect(store.token() == nil)
            if status == 0 { throw URLError(.notConnectedToInternet) }
            return HTTPResponse(data: Data(), statusCode: status, headers: [:])
        }, sessionStore: store)
        try await session.signOut(using: client)
        #expect(store.token() == nil)
        #expect(session.state == .signedOut)
        #expect(session.account == nil)
        #expect(session.message?.contains("Signed out on this device") == true)
    }
}

@MainActor @Test("An expired session becomes signed out and can authenticate again")
func expiredAccountSession() async {
    let store = MemorySessionStore("expired-token")
    let session = AccountSession()
    let client = AuthClient(baseURL: authURL, transport: MockHTTPTransport { _ in
        HTTPResponse(data: Data(), statusCode: 401, headers: [:])
    }, sessionStore: store)
    await session.restore(using: client, ownerIDs: { [] })
    #expect(session.state == .signedOut)
    #expect(store.token() == nil)
}

@MainActor @Test("An unreadable ownership record keeps sync paused instead of accepting an account")
func unreadableOwnershipBlocksRestoration() async {
    let store = MemorySessionStore("saved-token")
    let session = AccountSession()
    let client = AuthClient(baseURL: authURL, transport: MockHTTPTransport { _ in
        HTTPResponse(data: try JSONEncoder().encode(restoredAccount), statusCode: 200, headers: [:])
    }, sessionStore: store)
    await session.restore(using: client, ownerIDs: { throw CocoaError(.fileReadCorruptFile) })
    #expect(session.state == .temporarilyUnavailable)
    #expect(session.account == nil)
    #expect(store.token() == "saved-token")
}

@MainActor @Test("Sync rejection after sign-in clears expired credentials and permits restoration")
func signedInSessionExpiration() async throws {
    let store = MemorySessionStore("expired-token")
    let session = AccountSession()
    session.accept(restoredAccount)
    let sync = SyncClient(baseURL: authURL, transport: MockHTTPTransport { _ in
        HTTPResponse(data: Data(), statusCode: 401, headers: [:])
    }, sessionStore: store)
    do {
        _ = try await sync.snapshot()
        Issue.record("Expired credentials must be rejected")
    } catch {
        #expect(session.handleAuthenticationFailure(error, using: store))
    }
    #expect(session.state == .signedOut)
    #expect(store.token() == nil)
    #expect(session.message?.contains("Sign in again") == true)
    store.save(token: "fresh-token")
    await session.restore(using: AuthClient(baseURL: authURL, transport: MockHTTPTransport { _ in
        HTTPResponse(data: try JSONEncoder().encode(restoredAccount), statusCode: 200, headers: [:])
    }, sessionStore: store), ownerIDs: { [restoredAccount.id] })
    #expect(session.account == restoredAccount)
}

@MainActor @Test("Transient sync failures never discard an accepted account or credentials")
func transientSyncFailureKeepsSession() {
    let store = MemorySessionStore("valid-token")
    let session = AccountSession()
    session.accept(restoredAccount)
    #expect(!session.handleAuthenticationFailure(URLError(.notConnectedToInternet), using: store))
    #expect(!session.handleAuthenticationFailure(APIClientError.server(status: 503, code: "busy", message: "Retry"), using: store))
    #expect(session.account == restoredAccount)
    #expect(store.token() == "valid-token")
}

private struct FailingCredentialClear: SessionStoring {
    func token() throws -> String? { "expired-token" }
    func save(token: String) throws {}
    func clear() throws { throw CocoaError(.fileWriteNoPermission) }
}

@MainActor @Test("A credential-clear failure blocks sync and exposes retry instead of claiming sign-out")
func expirationWithCredentialFailure() {
    let session = AccountSession()
    session.accept(restoredAccount)
    #expect(session.handleAuthenticationFailure(AuthClientError.server(status: 401, message: "Expired"), using: FailingCredentialClear()))
    #expect(session.state == .temporarilyUnavailable)
    #expect(session.account == nil)
    #expect(session.message?.contains("could not be cleared") == true)
}
