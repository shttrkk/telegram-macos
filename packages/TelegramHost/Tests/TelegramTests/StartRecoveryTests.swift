import BuildConfig
import FeatureScreensUI
import Foundation
import InputDataUI
import LoomCore
import LoomSignalBridge
import LoomUI
import PlatformServices
import TelegramCore
@testable import TelegramStart
import XCTest

final class StartRecoveryTests: FolderTestCase {
    private static var started: [(TelegramStart, Logger)] = []
    private var warnings: [String] = []
    private var marker: URL { root.appendingPathComponent("crashhandler-signal") }

    override func tearDownWithError() throws { try? super.tearDownWithError() }

    private func start(own: Bool = true, seconds: Int = 3) throws -> TelegramStart {
        let signal = own ? marker : root.appendingPathComponent("temp/app/crashhandler-signal")
        try FileManager.default.createDirectory(at: signal.deletingLastPathComponent(), withIntermediateDirectories: true)
        if own { try Data().write(to: root.appendingPathComponent("telegram.folder")) }
        try Data("11 \(seconds)\nbundle 7\n".utf8).write(to: signal)
        let start = try TelegramStart(folder: root, size: TelegramStart.size, isDark: true) { [weak self] in self?.warnings.append($0) }
        Self.started.append((start, .shared))
        XCTAssertFalse(FileManager.default.fileExists(atPath: signal.path))
        return start
    }

    private func recovery(_ start: TelegramStart) throws -> (String) -> Void {
        XCTAssertNil(start.app)
        let recovery = try XCTUnwrap(start.recovery), emit = try XCTUnwrap(recovery.content.onEmit)
        XCTAssertTrue(recovery.content.window === start.window)
        XCTAssertEqual(recovery.content.frame, CGRect(x: (TelegramStart.size.width - 420) / 2, y: 0, width: 420, height: TelegramStart.size.height))
        return { emit($0, []) }
    }

    func testAResetNeedsTheSecondAnswerAndMarksOnlyTheLockedFolder() throws {
        let start = try start(), answer = try recovery(start)
        for event in ["confirmReset", "reset", "confirmCancel", "confirmReset"] { answer(event) }
        XCTAssertFalse(isLocalWipePending(rootPath: root.path))
        XCTAssertNil(start.app)
        XCTAssertNotNil(start.recovery)
        answer("reset")
        XCTAssertFalse(isLocalWipePending(rootPath: root.path))
        answer("confirmReset")
        XCTAssertTrue(isLocalWipePending(rootPath: root.path))
        XCTAssertNil(start.app)
        XCTAssertNil(start.window.closeInterceptor)
    }

    func testContinueOpensTheAppAndKeepsTheFolder() throws {
        let start = try start(), answer = try recovery(start), content = start.recovery?.content
        answer("secondary")
        XCTAssertNotNil(start.app)
        XCTAssertNil(start.recovery)
        XCTAssertNil(content?.superview)
        XCTAssertNil(start.window.closeInterceptor)
        XCTAssertFalse(isLocalWipePending(rootPath: root.path))
        try Data("11 3\n".utf8).write(to: marker)
        start.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testAFolderOfSomebodyElseIsNeverReset() throws {
        let note = root.appendingPathComponent("crashhandler/note")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        for file in [note, marker] { try Data("keep".utf8).write(to: file) }
        let start = try start(own: false), answer = try recovery(start)
        answer("reset")
        answer("confirmReset")
        XCTAssertFalse(isLocalWipePending(rootPath: root.path))
        XCTAssertNotNil(start.app)
        XCTAssertTrue(warnings.contains { $0.contains("can't be reset") }, "\(warnings)")
        start.finish()
        for file in [note, marker] { XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8)) }
    }

    func testALateCrashOpensTheAppAtOnce() throws {
        let start = try start(seconds: 15)
        XCTAssertNil(start.recovery)
        XCTAssertNotNil(start.app)
        XCTAssertTrue(warnings.contains { $0.contains("signal 11 after 15.0 s") }, "\(warnings)")
    }

    func testAFullDiskIsSaidAndTheAccountsOpenOnceThereIsRoom() throws {
        let window = PortableWindow(size: TelegramStart.size), folder = try StartFolder(root, warn: { _ in })
        defer { LoomModals.closeAll(in: window) }
        var opened = 0
        let lock = StartLock(folder, window: window, isDark: false, warn: { XCTFail($0) }, opened: { _ in opened += 1 })
        lock.hasRoom = { _ in false }
        lock.start()
        let page = try XCTUnwrap(LoomModals.controllers(in: window).compactMap { ($0 as? LoomScreenModal)?.screen }.first)
        XCTAssertEqual(page.screenId, "passcode.coldstart")
        XCTAssertTrue(wait { if case let .record(lock)? = page.loomView?.runtime.value(of: "lock") { lock["recovery"] == "databaseUnavailable" } else { false } })
        XCTAssertEqual(opened, 0)
        lock.hasRoom = { _ in true }
        page.onEvent?("command", ["retry"])
        XCTAssertTrue(wait { opened == 1 })
    }

    func testABlockedWebsiteIsExplainedBeforeAnAccountIsOpen() throws {
        let settings = UserDefaults.settings, keys = ["lockdown_mode_enabled", "lockdown_mode_rule_links"]
        settings.set(true, forKey: keys[0])
        settings.set("never", forKey: keys[1])
        defer { keys.forEach(settings.removeObject) }
        let start = try start(), answer = try recovery(start)
        answer("external")
        XCTAssertEqual(LoomModals.controllers(in: start.window).count, 1)
    }
}
