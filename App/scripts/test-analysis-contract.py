#!/usr/bin/env python3
"""Run shared, analysis, auth, session, persistence, and sync contracts in a Swift container.

Mobile runtime branches still need native QA. The auth tests inject an in-memory
session store and HTTP transport. Platform-only PKCE/keychain dependencies are
test doubles here; these checks do not validate cryptography or secure storage.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile

project = Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory(prefix="dut-analysis-tests-") as directory:
    root = Path(directory)
    (root / "Package.swift").write_text('''// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "AnalysisChecks", platforms: [.macOS(.v14)], targets: [
    .target(name: "DontUnplugThatShared"),
    .target(name: "DontUnplugThat", dependencies: ["DontUnplugThatShared"]),
    .testTarget(name: "SharedTests", dependencies: ["DontUnplugThatShared"]),
    .testTarget(name: "AnalysisTests", dependencies: ["DontUnplugThat"])
])
''')
    shutil.copytree(project / "Shared/Sources/DontUnplugThatShared",
                    root / "Sources/DontUnplugThatShared")
    (root / "Sources/DontUnplugThat").mkdir()
    for name in ["OnDeviceAnalyzer", "AuthClient", "HTTPTransport", "SyncConfiguration",
                 "GuideSession", "AccountSession", "LocalGuideRepository", "LocalGuideModels",
                 "SyncClient", "SyncCoordinator", "AccountDeletionCoordinator", "AppCoordinator"]:
        shutil.copy(project / f"App/Sources/DontUnplugThat/{name}.swift",
                    root / "Sources/DontUnplugThat")
    (root / "Sources/DontUnplugThat/PlatformTestDoubles.swift").write_text('''
import Foundation
#if os(Linux)
extension URL {
    static var applicationSupportDirectory: URL {
        fatalError("Repository tests must inject a temporary root")
    }
}
#endif
protocol SessionStoring: Sendable {
    func token() throws -> String?
    func save(token: String) throws
    func clear() throws
}
// Never used: every auth test must inject its MemorySessionStore.
struct SecureSessionStore: SessionStoring {
    func token() throws -> String? { fatalError("Inject the test session store") }
    func save(token: String) throws { fatalError("Inject the test session store") }
    func clear() throws { fatalError("Inject the test session store") }
}
// The tests exercise callback routing and state validation, not SHA-256.
struct PKCEPair {
    let verifier: String
    let challenge: String
    static func make() -> PKCEPair {
        PKCEPair(verifier: "test-verifier", challenge: String(repeating: "A", count: 43))
    }
    static func randomState() -> String { UUID().uuidString }
}
// Linux cannot run the Apple/Android photo codecs. Persistence tests supply JPEG
// fixtures directly; session tests inject success/failure without calling inference.
enum GuidePhotoDerivative {
    static func make(from urls: [URL]) async throws -> [ProcessedGuidePhoto] {
        fatalError("Photo codecs require native tests")
    }
}
// Use the container's SHA-256 utility for fixture digests. This does not exercise
// the app's CryptoKit/JNI bridge, which remains covered by native checks.
enum PortableDigest {
    static func sha256Base64(_ data: Data) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum")
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try! process.run()
        input.fileHandleForWriting.write(data)
        try! input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
        let hex = String(data: result, encoding: .utf8)!.prefix(64)
        let characters = Array(hex)
        let bytes = stride(from: 0, to: 64, by: 2).map {
            UInt8(String(characters[$0...($0 + 1)]), radix: 16)!
        }
        return Data(bytes).base64EncodedString()
    }
}
''')
    (root / "Tests/AnalysisTests").mkdir(parents=True)
    shutil.copy(project / "App/Tests/DontUnplugThatTests/OnDeviceAnalyzerTests.swift",
                root / "Tests/AnalysisTests")
    shutil.copy(project / "App/Tests/DontUnplugThatTests/AuthClientTests.swift",
                root / "Tests/AnalysisTests")
    for name in ["GuideSession", "AccountSession", "LocalGuideRepository", "SyncCoordinator", "AccountDeletionCoordinator", "AppCoordinator", "SyncClient"]:
        shutil.copy(project / f"App/Tests/DontUnplugThatTests/{name}Tests.swift",
                    root / "Tests/AnalysisTests")
    shutil.copytree(project / "Shared/Tests/DontUnplugThatSharedTests",
                    root / "Tests/SharedTests")
    swift = ["xcrun", "swift"] if shutil.which("xcrun") else ["swift"]
    subprocess.run(swift + ["test", "--package-path", str(root), "--jobs", "2",
                           "--cache-path", str(root / "cache"),
                           "--config-path", str(root / "config"),
                           "--security-path", str(root / "security")], check=True)
    # Syntax only: SwiftUI type checking and rendering still require a native build.
    ui_files = ["ContentView", "PhotoCaptureView", "ComponentChipView", "ComponentStripView",
                "GuideLibraryView", "GuideRecoveryView", "SyncSettingsView"]
    subprocess.run(["swiftc", "-frontend", "-parse"] + [
        str(project / f"App/Sources/DontUnplugThat/{name}.swift") for name in ui_files
    ], check=True)
