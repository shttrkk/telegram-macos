import Foundation
import PlatformServices
import XCTest

final class DesktopNotificationRunTests: XCTestCase {
    private final class Removals {
        var log: [String] = []
    }

    private final class Center: DesktopNotifications {
        private let removals: Removals
        private let pause: TimeInterval

        init(_ removals: Removals, pause: TimeInterval = 0, isolate: ((@escaping () -> Void) -> Void)? = { $0() }) {
            (self.removals, self.pause) = (removals, pause)
            super.init(label: "run", isolate: isolate, deliver: { $0() })
        }

        override func removeEarlierRuns() { removals.log.append("earlier runs") }

        override func removeShown() {
            Thread.sleep(forTimeInterval: pause)
            removals.log.append("shown")
        }
    }

    private let removals = Removals()

    private func quit() { NotificationCenter.default.post(name: Platform.current.application.notification(.willTerminate), object: nil) }

    func testTheFirstUseRemovesEarlierRunsAndTheQuitWhatThisOneHasShown() {
        let center = Center(removals)
        XCTAssertEqual(removals.log, [])
        for _ in 0 ..< 3 { center.setCategories([]) }
        XCTAssertEqual(removals.log, ["earlier runs"])
        quit()
        XCTAssertEqual(removals.log, ["earlier runs", "shown"])
    }

    func testACenterThatWasNeverUsedRemovesNothingWhenTheAppQuits() {
        let center = Center(removals)
        quit()
        XCTAssertEqual(removals.log, [])
        withExtendedLifetime(center) {}
    }

    func testNothingRunsAfterTheQuit() {
        let center = Center(removals)
        var log: [String] = []
        let use = { center.run(ifReleased: { log.append("cancelled") }) { _ in log.append("done") } }
        center.setCategories([])
        use()
        quit()
        use()
        center.delivered { log.append("\($0.count) delivered") }
        XCTAssertEqual(log, ["done", "cancelled", "0 delivered"])
    }

    func testTheQuitWaitsForTheRemoval() {
        let center = Center(removals, pause: 0.05, isolate: nil), started = expectation(description: "started")
        center.setCategories([])
        center.delivered { _ in started.fulfill() }
        wait(for: [started], timeout: 10)
        quit()
        XCTAssertEqual(removals.log, ["earlier runs", "shown"])
    }

    func testAServiceThatHangsDoesNotHoldTheQuit() {
        var hangs = false
        let center = Center(removals, isolate: { if !hangs { $0() } })
        center.setCategories([])
        hangs = true
        let start = ProcessInfo.processInfo.systemUptime
        quit()
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 5)
        XCTAssertEqual(removals.log, ["earlier runs"])
    }

    func testAReleasedCenterIsNotAskedWhenTheAppQuits() {
        var center: Center? = Center(removals)
        weak var released = center
        center?.setCategories([])
        center = nil
        XCTAssertNil(released)
        quit()
        XCTAssertEqual(removals.log, ["earlier runs"])
    }
}
