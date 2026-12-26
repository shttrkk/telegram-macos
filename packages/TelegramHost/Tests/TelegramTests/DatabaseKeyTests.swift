import BuildConfig
import FeatureScreensUI
import Foundation
import LoomUI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramContext
import TelegramCore
@testable import TelegramStart
import XCTest
#if os(Windows)
import WinSDK
#endif

final class DatabaseKeyTests: FolderTestCase {
    final class Keyring: PlatformSecrets {
        var kept: [String: Data] = [:], failure: PlatformSecretsError?

        func services(prefix: String) throws -> [String] { try check(kept.isEmpty || !DatabaseKey.service.hasPrefix(prefix) ? [] : [DatabaseKey.service]) }
        func accounts(service: String) throws -> [String] { try check(kept.keys.sorted()) }
        func read(service: String, account: String) throws -> Data? { try check(kept[account]) }
        func add(_ secret: Data, service: String, account: String) throws { kept[account] = try check(secret) }
        func replace(_ secret: Data, service: String, account: String) throws -> Bool { try check(kept.updateValue(secret, forKey: account) != nil) }
        func remove(service: String, account: String) throws { kept[account] = try check(nil) }

        private func check<Result>(_ result: Result) throws -> Result {
            if let failure { throw failure }
            return result
        }
    }

    private let keyring = Keyring()
    private var nameFile: URL { folder.appendingPathComponent("device-key.id") }

    override func tearDownWithError() throws {
        AppEncryptionParameters.setDeviceKeyProvider(nil, owner: false)
        try? super.tearDownWithError()
    }

    private func key(_ warn: (String) -> Void = { XCTFail($0) }) throws -> Data { try DatabaseKey.open(in: folder, secrets: keyring, warn: warn).key.decrypt()?.key ?? Data() }

    private func assertFails<Failure: Error & Equatable>(_ expected: Failure, line: UInt = #line) {
        XCTAssertThrowsError(try key { _ in }, line: line) { XCTAssertEqual($0 as? Failure, expected, line: line) }
    }

    private func assertStaysClosed(_ expected: AppEncryptionStatus, line: UInt = #line) throws {
        let opened = try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0, line: line) }
        XCTAssertNil(opened.encryption, line: line)
        XCTAssertEqual(opened.key.status(), expected, line: line)
    }

    func testTheKeyOpensOnlyWithTheKeyring() throws {
        let made = try key()
        XCTAssertEqual(made.count, 32)
        XCTAssertEqual(try key(), made)
        XCTAssertEqual(keyring.kept.count, 1)
        let kept = keyring.kept
        keyring.kept = [:]
        try assertStaysClosed(.deviceKeyMissing)
        XCTAssertTrue(keyring.kept.isEmpty)
        for (secret, status) in [(Data(count: 32), AppEncryptionStatus.deviceKeyMismatch), (Data(count: 1), .deviceKeyDamaged)] {
            keyring.kept = kept.mapValues { _ in secret }
            try assertStaysClosed(status)
        }
        keyring.failure = .failed
        try assertStaysClosed(.deviceKeyUnavailable)
        keyring.failure = .cancelled
        assertFails(DatabaseKey.Failure.locked)
        (keyring.kept, keyring.failure) = (kept, nil)
        XCTAssertEqual(try key(), made)
    }

    func testWithoutAKeyringTheFolderHoldsTheKeyAndThatIsSaid() throws {
        keyring.failure = .unavailable
        var warnings = 0
        let made = try key { _ in warnings += 1 }
        XCTAssertEqual(warnings, 1)
        try FileManager.default.removeItem(at: nameFile)
        keyring.failure = nil
        XCTAssertEqual(try key(), made)
        XCTAssertEqual(keyring.kept.count, 1)
    }

    func testCompiledScreensOfTheLastStartAreKnownInTheSameFolderOnly() throws {
        func signer() throws -> LoomOverrideSigner { DatabaseKey.screenSigner(try XCTUnwrap(DatabaseKey.open(in: folder, secrets: keyring, warn: { _ in }).encryption)) }
        let screen = Data("screen".utf8), sidecar = LoomOverrideSigner.encode(try XCTUnwrap(try signer().signature(fileName: "a.loomc", data: screen)))
        XCTAssertEqual(try signer().verify(fileName: "a.loomc", data: screen, sidecar: sidecar), .signed)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(try signer().verify(fileName: "a.loomc", data: screen, sidecar: sidecar), .mismatch)
    }

    func testAFolderOfTheEarlierClientIsLeftAlone() throws {
        try Data("{}".utf8).write(to: folder.appendingPathComponent("storage.key"))
        assertFails(DatabaseKey.Failure.older)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["storage.key"])
        XCTAssertTrue(keyring.kept.isEmpty)
    }

    func testALockedKeyringMakesNoKey() throws {
        keyring.failure = .cancelled
        assertFails(DatabaseKey.Failure.locked)
        keyring.failure = nil
        XCTAssertEqual(try key().count, 32)
    }

    func testTheAppKnowsWhenThePasscodeIsTurnedOnAndOff() throws {
        initializeAccountManagement()
        let (key, encryption) = try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0) }
        func challenges(_ changes: [(current: String?, code: String, challenge: PostboxAccessChallengeData)]) throws -> [PostboxAccessChallengeData] {
            let accounts = AccountManager<TelegramAccountManagerTypes>(basePath: folder.path + "/accounts-metadata", isTemporary: false, isReadOnly: false, useCaches: true, removeDatabaseOnError: true,
                                                                       accessChallenge: StartAccounts.accessChallenge(key), encryptionParameters: try XCTUnwrap(encryption))
            func current() -> PostboxAccessChallengeData? {
                let read = expectation(description: "The state is read")
                var value: PostboxAccessChallengeData?
                _ = (accounts.accessChallengeData() |> take(1)).start(next: { value = $0.data }, completed: { read.fulfill() })
                wait(for: [read], timeout: 10)
                return value
            }
            var seen = [try XCTUnwrap(current())]
            for change in changes {
                try updateDatabasePasscode(rootPath: folder.path, current: change.current, code: change.code)
                key.applyPasscode(change.code)
                let stored = expectation(description: "The change is stored")
                _ = accounts.transaction { $0.setAccessChallengeData(change.challenge) }.start(completed: { stored.fulfill() })
                wait(for: [stored], timeout: 10)
                seen.append(try XCTUnwrap(current()))
            }
            return seen
        }
        let on = PostboxAccessChallengeData.plaintextPassword(value: ""), off = PostboxAccessChallengeData.none
        XCTAssertEqual(try challenges([(nil, "1234", on), ("1234", AppEncryptionParameters.defaultKey(), off)]), [off, on, off])
        XCTAssertEqual(try challenges([(nil, "5678", on)]), [off, on])
    }

    func testAPasscodeKeepsTheDatabasesClosedUntilItIsEntered() throws {
        let made = try key()
        try updateDatabasePasscode(rootPath: folder.path, current: nil, code: "1234")
        let (locked, encryption) = try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0) }
        XCTAssertNil(encryption)
        var opened: [Data] = []
        let flow = ColdStartLaunchFlow(encryption: locked, openAccountsMetadata: { .ok }, launch: { opened.append($0.key); return .ok }, passcodeAccepted: { _ in })
        XCTAssertNotEqual(flow.check("4321"), .ok)
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(flow.check("1234"), .ok)
        XCTAssertEqual(opened, [made])
        XCTAssertThrowsError(try updateDatabasePasscode(rootPath: folder.path, current: "4321", code: "5"))
        try updateDatabasePasscode(rootPath: folder.path, current: "1234", code: AppEncryptionParameters.defaultKey())
        XCTAssertNotNil(try DatabaseKey.open(in: folder, secrets: keyring) { XCTFail($0) }.encryption)
    }

    func testAnErasedKeyIsGoneFromTheKeyring() throws {
        let made = try key()
        XCTAssertTrue(writeLocalWipeMarker(rootPath: folder.path))
        XCTAssertTrue(shredLocalDatabaseKey(rootPath: folder.path) { _ in DatabaseKey.forget(in: folder, secrets: keyring) })
        XCTAssertTrue(keyring.kept.isEmpty)
        XCTAssertEqual(performPendingLocalWipe(rootPath: folder.path) { _ in DatabaseKey.forget(in: folder, secrets: keyring) }, .wiped(deviceKeyDeleted: true))
        XCTAssertNotEqual(try key(), made)
    }

    func testANameThatTheKeyringKeepsAKeyForIsNotReplaced() throws {
        let made = try key(), kept = try Data(contentsOf: nameFile)
        for damaged in [nil, Data("{".utf8)] {
            try FileManager.default.removeItem(at: nameFile)
            try damaged?.write(to: nameFile)
            try assertStaysClosed(.deviceKeyMissing)
            XCTAssertEqual(try? Data(contentsOf: nameFile), damaged)
            try kept.write(to: nameFile)
        }
        XCTAssertEqual(keyring.kept.count, 1)
        XCTAssertEqual(try key(), made)
    }

    func testADamagedNameIsReplacedWhenNoKeyNeedsIt() throws {
        try Data("{".utf8).write(to: nameFile)
        let made = try key()
        XCTAssertEqual(made.count, 32)
        XCTAssertEqual(try key(), made)
        XCTAssertEqual(keyring.kept.keys.first, try String(contentsOf: nameFile, encoding: .utf8))
    }

    func testADamagedKeyFileIsKeptAndSaid() throws {
        let file = folder.appendingPathComponent(".tempkeyEncrypted.v2")
        XCTAssertEqual(try key().count, 32)
        for hasName in [true, false] {
            try Data("{".utf8).write(to: file)
            if !hasName { try FileManager.default.removeItem(at: nameFile) }
            try assertStaysClosed(.damaged)
            XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
            XCTAssertEqual(FileManager.default.fileExists(atPath: nameFile.path), hasName)
        }
    }

    func testAResetAfterALostKeyIsFinishedByTheNextStartWhereverItStopped() throws {
        let account = folder.appendingPathComponent("account-1")
        for stopped in 0 ... 3 {
            let made = try key()
            try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
            keyring.kept = [:]
            try assertStaysClosed(.deviceKeyMissing)
            XCTAssertTrue(writeLocalWipeMarker(rootPath: folder.path))
            if stopped > 0 { XCTAssertTrue(shredLocalDatabaseKey(rootPath: folder.path) { _ in DatabaseKey.forget(in: folder, secrets: keyring) }) }
            if stopped > 1 { try FileManager.default.removeItem(at: nameFile) }
            if stopped > 2 { try FileManager.default.moveItem(at: account, to: folder.appendingPathComponent(localWipeLeftoverPrefix + "1")) }
            XCTAssertTrue(StartFolder.finishErasing(folder, secrets: keyring, hasRoom: false))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
            let new = try key()
            XCTAssertEqual(new.count, 32)
            XCTAssertNotEqual(new, made)
            XCTAssertEqual(try key(), new)
        }
    }

    #if os(Windows)
    private func hold(_ url: URL, sharing: Int32 = 0) throws -> HANDLE {
        let handle = CreateFileW(Array(url.path.utf16) + [0], GENERIC_READ, DWORD(sharing), nil, DWORD(OPEN_EXISTING), 0, nil)
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileReadNoPermission) }
        return handle
    }

    func testAHeldNameIsWaitedForAndNeverReplaced() throws {
        let made = try key(), kept = try Data(contentsOf: nameFile)
        for sharing in [0, FILE_SHARE_WRITE | FILE_SHARE_DELETE] {
            let held = try hold(nameFile, sharing: sharing)
            assertFails(PlatformFiles.Unreadable("device-key.id"))
            CloseHandle(held)
            XCTAssertEqual(try Data(contentsOf: nameFile), kept)
            let address = try UInt(bitPattern: hold(nameFile, sharing: sharing))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { CloseHandle(HANDLE(bitPattern: address)) }
            XCTAssertEqual(try key(), made)
        }
        XCTAssertEqual(keyring.kept.count, 1)
    }

    func testTheStartNamesAHeldFileAndLeavesItAsItWas() throws {
        XCTAssertTrue(PlatformFiles.save([], to: folder.appendingPathComponent("telegram.folder")))
        for name in [".data-format", "crashhandler-signal"] {
            let file = folder.appendingPathComponent(name), kept = Data("1\n".utf8)
            try kept.write(to: file)
            let held = try hold(file)
            XCTAssertThrowsError(try StartFolder(folder, warn: { _ in })) { XCTAssertEqual($0 as? PlatformFiles.Unreadable, PlatformFiles.Unreadable(name)) }
            CloseHandle(held)
            XCTAssertEqual(try Data(contentsOf: file), kept)
        }
    }

    func testAHeldFileOfTheEarlierClientIsRecognised() throws {
        try Data("{}".utf8).write(to: folder.appendingPathComponent("storage.key"))
        let held = try hold(folder.appendingPathComponent("storage.key"))
        defer { CloseHandle(held) }
        assertFails(DatabaseKey.Failure.older)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["storage.key"])
    }
    #else
    func testANameThatCannotBeReadIsNotReplaced() throws {
        try XCTSkipIf(geteuid() == 0, "root reads every file")
        let made = try key()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: nameFile.path)
        assertFails(PlatformFiles.Unreadable("device-key.id"))
        XCTAssertFalse(DatabaseKey.forget(in: folder, secrets: keyring))
        XCTAssertEqual(keyring.kept.count, 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nameFile.path)
        XCTAssertEqual(try key(), made)
    }
    #endif
}
