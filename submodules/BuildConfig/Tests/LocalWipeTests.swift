import BuildConfig
import PlatformServices
import XCTest

final class LocalWipeTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("wipe-\(UUID().uuidString)", isDirectory: true)

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: root.appendingPathComponent("account-1/db"), withIntermediateDirectories: true) }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func entries() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() }

    func testAWipeKeepsTheLockThatTheAppHolds() throws {
        for name in ["lock", ".tempkeyEncrypted.v2", "account-1/db/db_sqlite"] { try Data([1]).write(to: root.appendingPathComponent(name)) }
        XCTAssertEqual(performPendingLocalWipe(rootPath: root.path, keeping: ["lock"], deleteDeviceKey: { _ in XCTFail("Nothing is erased without a request"); return false }), .notPending)
        XCTAssertTrue(writeLocalWipeMarker(rootPath: root.path))
        XCTAssertTrue(shredLocalDatabaseKey(rootPath: root.path, deleteDeviceKey: { _ in true }))
        XCTAssertEqual(try entries(), [localWipeMarkerName, "account-1", "lock"])
        XCTAssertEqual(performPendingLocalWipe(rootPath: root.path, keeping: ["lock"], deleteDeviceKey: { _ in false }), .wiped(deviceKeyDeleted: false))
        XCTAssertEqual(removeLocalWipeLeftovers(rootPath: root.path), 0)
        XCTAssertEqual(try entries(), ["lock"])
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("lock")), Data([1]))
    }

    func testAMarkerThatCannotBeReadKeepsTheWipePending() throws {
        let marker = root.appendingPathComponent(localWipeMarkerName)
        func wipe() -> LocalWipeResult { performPendingLocalWipe(rootPath: root.path, deleteDeviceKey: { _ in true }) }
        XCTAssertTrue(writeLocalWipeMarker(rootPath: root.path))
        #if os(Windows)
        XCTAssertEqual(try PlatformFiles.withExclusiveLock(at: marker, wipe), .failed)
        #else
        try XCTSkipIf(geteuid() == 0, "root reads every file")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: marker.path)
        XCTAssertEqual(wipe(), .failed)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
        #endif
        XCTAssertEqual(try entries(), [localWipeMarkerName, "account-1"])
        XCTAssertEqual(wipe(), .wiped(deviceKeyDeleted: true))
    }
}
