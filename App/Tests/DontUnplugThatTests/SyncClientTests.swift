import DontUnplugThatShared
import Foundation
import Testing
@testable import DontUnplugThat

private func responseRecord() -> LocalGuideRecord {
    let guide = Guide(title: "Rack", summary: "A visible cable.", components: [
        GuideComponent(displayNumber: 1, name: "Cable", photoIndex: 0, location: NormalizedCoordinate(x: 0.5, y: 0.5),
            likelyPurpose: "Signal", unpluggingImpact: "Signal stops", evidenceLevel: .inferred, uncertaintyNotes: "End hidden")
    ])
    let photo = SyncPhotoDescriptor(index: 0, byteCount: 5, sha256: Data(repeating: 1, count: 32).base64EncodedString(), pixelWidth: 2, pixelHeight: 2)
    return LocalGuideRecord(guide: guide, photos: [photo], syncState: .dirty(2, ownerID: "owner"), createdAt: 1, updatedAt: 1)
}

private func responseClient(_ data: Data, status: Int = 200) -> SyncClient {
    SyncClient(baseURL: URL(string: "https://api.example.com")!, transport: MockHTTPTransport { _ in
        HTTPResponse(data: data, statusCode: status, headers: [:])
    }, sessionStore: MemorySessionStore("token"))
}

@Test("Write responses reject wrong identities, revisions, manifests, states, and guide content", arguments: ["identity", "revision", "manifest", "state", "content"])
func validateWriteResponses(problem: String) async throws {
    let record = responseRecord()
    for activation in [true, false] {
        var response = SyncedGuide(guide: record.guide, revision: activation ? 1 : 3, serverModifiedAt: 1, photos: record.photos)
        switch problem {
        case "identity": response.guide.id = UUID()
        case "revision": response.revision += 1
        case "manifest": response.photos[0].sha256 = Data(repeating: 2, count: 32).base64EncodedString()
        case "state": response.state = .pending
        default: response.guide.components[0].photoIndex = 2
        }
        let client = responseClient(try JSONEncoder().encode(response))
        await #expect(throws: APIClientError.invalidResponse) {
            if activation { _ = try await client.activate(guideID: record.id, photos: record.photos) }
            else { _ = try await client.update(record, baseRevision: 2) }
        }
    }
}

@Test("Valid write responses accept added download paths while retaining the immutable manifest")
func validWriteResponse() async throws {
    let record = responseRecord()
    var response = SyncedGuide(guide: record.guide, revision: 1, serverModifiedAt: 1, photos: record.photos)
    response.photos[0].downloadPath = "/v1/sync/guides/\(record.id.uuidString)/photos/0"
    let client = responseClient(try JSONEncoder().encode(response))
    #expect(try await client.activate(guideID: record.id, photos: record.photos) == response)
}

@Test("Conflict responses must carry a valid current guide for the requested ID", arguments: ["missing", "identity", "manifest", "content", "valid"])
func validateConflictResponses(problem: String) async throws {
    let record = responseRecord()
    var current = SyncedGuide(guide: record.guide, revision: 4, serverModifiedAt: 1, photos: record.photos)
    if problem == "identity" { current.guide.id = UUID() }
    if problem == "manifest" { current.photos[0].pixelWidth += 1 }
    if problem == "content" { current.guide.title = "" }
    let envelope = GuideSyncErrorEnvelope(error: GuideSyncError(code: "revision_conflict", message: "Changed", current: problem == "missing" ? nil : current))
    let client = responseClient(try JSONEncoder().encode(envelope), status: 409)
    let expected = problem == "valid" ? APIClientError.conflict(current: current) : APIClientError.invalidResponse
    await #expect(throws: expected) { _ = try await client.update(record, baseRevision: 2) }
}
