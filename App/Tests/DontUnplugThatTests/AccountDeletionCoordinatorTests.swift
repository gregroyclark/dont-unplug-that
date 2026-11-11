import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

private let deletionURL = URL(string: "https://api.example.com")!

private struct DeletionStoreThatCannotClear: SessionStoring {
    func token() throws -> String? { "token" }
    func save(token: String) throws {}
    func clear() throws { throw CocoaError(.fileWriteNoPermission) }
}

@Test("Confirmed deletion resumes local cleanup after a keychain failure without contacting the server")
func deletionResumesConfirmedCleanup() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-deletion-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let failing = AccountDeletionCoordinator(repository: repository, client: AuthClient(baseURL: deletionURL,
        transport: MockHTTPTransport { _ in HTTPResponse(data: Data(), statusCode: 204, headers: [:]) },
        sessionStore: DeletionStoreThatCannotClear()))
    try failing.begin(ownerID: "owner")
    await #expect(throws: (any Error).self) { try await failing.resume() }
    #expect(try repository.pendingAccountDeletion()?.remoteConfirmed == true)
    #expect(try repository.syncOwnerIDs() == ["owner"])

    let store = MemorySessionStore("token")
    let restarted = AccountDeletionCoordinator(repository: LocalGuideRepository(rootURL: root), client: AuthClient(baseURL: deletionURL,
        transport: MockHTTPTransport { _ in
            Issue.record("Confirmed deletion must not contact the server again")
            return HTTPResponse(data: Data(), statusCode: 500, headers: [:])
        }, sessionStore: store))
    #expect(try await restarted.resume())
    #expect(store.token() == nil)
    #expect(try repository.pendingAccountDeletion() == nil)
    #expect(try repository.syncOwnerIDs().isEmpty)
    #expect(try await restarted.resume() == false)
}

@Test("An interrupted deletion reuses its receipt and never treats an authorization failure as completion")
func deletionRetriesLostResponse() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-deletion-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let store = MemorySessionStore("token")
    let offline = AccountDeletionCoordinator(repository: repository, client: AuthClient(baseURL: deletionURL,
        transport: MockHTTPTransport { _ in throw URLError(.networkConnectionLost) }, sessionStore: store))
    try offline.begin(ownerID: "owner")
    let receipt = try #require(repository.pendingAccountDeletion()?.receipt)
    #expect(receipt.count == 64)
    await #expect(throws: (any Error).self) { try await offline.resume() }
    let rejected = AccountDeletionCoordinator(repository: repository, client: AuthClient(baseURL: deletionURL,
        transport: MockHTTPTransport { _ in HTTPResponse(data: Data(), statusCode: 401, headers: [:]) }, sessionStore: store))
    await #expect(throws: (any Error).self) { try await rejected.resume() }
    #expect(try repository.pendingAccountDeletion()?.remoteConfirmed == false)
    #expect(store.token() == "token")
    #expect(throws: AuthClientError.accountMismatch) { try rejected.begin(ownerID: "another-owner") }

    let resumed = AccountDeletionCoordinator(repository: LocalGuideRepository(rootURL: root), client: AuthClient(baseURL: deletionURL,
        transport: MockHTTPTransport { request in
            let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
            #expect(body["receipt"] == receipt)
            return HTTPResponse(data: Data(), statusCode: 204, headers: [:])
        }, sessionStore: store))
    #expect(try await resumed.resume())
    #expect(try repository.pendingAccountDeletion() == nil)
}

@Test("Local cleanup failures retain confirmed deletion progress for a later repair")
func deletionPreservesJournalOnLocalFailure() async throws {
    let root = URL.temporaryDirectory.appendingPathComponent("dut-deletion-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let repository = LocalGuideRepository(rootURL: root)
    let store = MemorySessionStore("token")
    let coordinator = AccountDeletionCoordinator(repository: repository, client: AuthClient(baseURL: deletionURL,
        transport: MockHTTPTransport { _ in HTTPResponse(data: Data(), statusCode: 204, headers: [:]) }, sessionStore: store))
    try coordinator.begin(ownerID: "owner")
    let damaged = root.appendingPathComponent(UUID().uuidString.lowercased())
    try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
    try Data("broken".utf8).write(to: damaged.appendingPathComponent("guide.json"))
    await #expect(throws: (any Error).self) { try await coordinator.resume() }
    #expect(try repository.pendingAccountDeletion()?.remoteConfirmed == true)
    #expect(store.token() == "token")
    #expect(try Data(contentsOf: damaged.appendingPathComponent("guide.json")) == Data("broken".utf8))
}
