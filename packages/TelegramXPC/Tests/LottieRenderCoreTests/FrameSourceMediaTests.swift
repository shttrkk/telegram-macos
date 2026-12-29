import Foundation
import LottieRenderCore
import PlatformServices
import XCTest

final class FrameSourceMediaTests: XCTestCase {
    private final class MockVideoSession: FrameSourceVideoSession {
        let info: FrameSourceVideoOpenInfo, totalFrames: Int, lock = NSLock()
        var renderCalls = 0, closed = false
        init(totalFrames: Int = 6) {
            (self.info, self.totalFrames) = (FrameSourceVideoOpenInfo(width: 512, height: 512, rate: 30, frames: nil), totalFrames)
        }
        func render(first: Int, count: Int, step: Int, width: Int32, height: Int32, bytesPerRow: Int32,
                    completion: @escaping (Result<FrameSourceVideoBatch, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
            lock.withLock { renderCalls += 1 }
            let row = Int(bytesPerRow), frameBytes = Int(height) * row
            var out = Data(), delivered = 0, index = first
            while delivered < count && index < totalFrames {
                out.append(Data(repeating: UInt8((index + 1) & 0xFF), count: frameBytes))
                delivered += 1
                index += step
            }
            let eof = delivered == 0 || (first + (delivered - 1) * step + 1 >= totalFrames)
            let discovered: Int? = (first + count * step >= totalFrames) ? totalFrames : nil
            completion(.success(FrameSourceVideoBatch(rowBytes: row, bytes: out, count: delivered, isLast: eof, discoveredFrames: discovered)))
            return nil
        }
        func close() { lock.withLock { closed = true } }
    }

    private final class MockVideoBackend: FrameSourceVideoBackend {
        let lock = NSLock()
        var openCalls = 0, failAttempts = 0, sessions: [MockVideoSession] = [], totalFrames = 6
        func open(data: Data, path: String?,
                  completion: @escaping (Result<FrameSourceVideoSession, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
            let attempt = lock.withLock { () -> Int in
                openCalls += 1
                return openCalls
            }
            if attempt <= failAttempts {
                completion(.failure(FrameSourceBackendError(.helperLost, retryable: true)))
                return nil
            }
            let session = MockVideoSession(totalFrames: totalFrames)
            lock.withLock { sessions.append(session) }
            completion(.success(session))
            return nil
        }
    }

    private final class MockStillSession: FrameSourceStillSession {
        let info = FrameSourceStillOpenInfo(width: 512, height: 512), fill: UInt8, lock = NSLock()
        var renderCalls = 0, closed = false
        init(fill: UInt8) { self.fill = fill }
        func render(width: Int32, height: Int32, bytesPerRow: Int32,
                    completion: @escaping (Result<Data, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
            lock.withLock { renderCalls += 1 }
            completion(.success(Data(repeating: fill, count: Int(height) * Int(bytesPerRow))))
            return nil
        }
        func close() { lock.withLock { closed = true } }
    }

    private final class MockStillBackend: FrameSourceStillBackend {
        let lock = NSLock()
        var openCalls = 0, failAttempts = 0, sessions: [MockStillSession] = []
        func open(data: Data,
                  completion: @escaping (Result<FrameSourceStillSession, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
            let attempt = lock.withLock { () -> Int in
                openCalls += 1
                return openCalls
            }
            if attempt <= failAttempts {
                completion(.failure(FrameSourceBackendError(.helperLost, retryable: true)))
                return nil
            }
            let session = MockStillSession(fill: data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? 0x77 : 0x5A)
            lock.withLock { sessions.append(session) }
            completion(.success(session))
            return nil
        }
    }

    private final class Sink: FrameSourceSink {
        let lock = NSLock()
        var opened: [(String, FrameSourceInfo)] = [], openFailed: [(String, FrameSourceFailure)] = []
        var frames: [(UInt64, FrameSourcePixels)] = [], framesFailed: [(UInt64, FrameSourceFailure)] = []
        func opened(_ key: String, info: FrameSourceInfo) { lock.withLock { opened.append((key, info)) } }
        func openFailed(_ key: String, reason: FrameSourceFailure) { lock.withLock { openFailed.append((key, reason)) } }
        func frames(_ request: UInt64, pixels: FrameSourcePixels) { lock.withLock { frames.append((request, pixels)) } }
        func framesFailed(_ request: UInt64, reason: FrameSourceFailure) { lock.withLock { framesFailed.append((request, reason)) } }
    }

    private func waitUntil(timeout: TimeInterval = 3.0, _ predicate: @escaping () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return predicate()
    }

    override func tearDown() {
        FrameSourceMediaHooks.install(video: nil, still: nil)
        super.tearDown()
    }

    func testVideoWebmDeduplicates100OpensDiscoversFramesAndServesCache() throws {
        let video = MockVideoBackend(), source = LottieFrameSource(client: LottieIsolatedClient(), maxInFlight: 8), sink = Sink()
        FrameSourceMediaHooks.install(video: video, still: MockStillBackend())
        source.attach(sink)
        let webm = Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x02, 0x03, 0x04]), gate = DispatchSemaphore(value: 0)
        let reg = try XCTUnwrap(source.register(FrameSourceDescriptor(kind: .videoWebm, contentId: "webm/test-100")) { deliver in
            gate.wait()
            deliver(FrameSourceLoaded(data: webm, tintable: false, kind: .videoWebm))
            return nil
        })
        for _ in 0 ..< 100 { source.open(reg.key) }
        gate.signal()
        XCTAssertTrue(waitUntil { sink.lock.withLock { sink.opened.count == 1 } })
        XCTAssertEqual(video.lock.withLock { video.openCalls }, 1)
        XCTAssertEqual(sink.lock.withLock { sink.opened.first?.1 }, FrameSourceInfo(width: 512, height: 512, frames: nil, rate: 30, tintable: false))
        source.frames(1, key: reg.key, first: 0, count: 4, step: 1, width: 16, height: 16, cache: true)
        XCTAssertTrue(waitUntil { sink.lock.withLock { sink.frames.contains(where: { $0.0 == 1 }) } })
        let b1 = try XCTUnwrap(sink.lock.withLock { sink.frames.first(where: { $0.0 == 1 })?.1 })
        XCTAssertTrue(!b1.isLast && b1.bytes.count == 4 * 16 * 16 * 4)
        source.frames(2, key: reg.key, first: 4, count: 4, step: 1, width: 16, height: 16, cache: true)
        XCTAssertTrue(waitUntil { sink.lock.withLock { sink.frames.contains(where: { $0.0 == 2 }) } })
        let b2 = try XCTUnwrap(sink.lock.withLock { sink.frames.first(where: { $0.0 == 2 })?.1 })
        XCTAssertTrue(b2.isLast && b2.bytes.count == 2 * 16 * 16 * 4)
        let session = try XCTUnwrap(video.lock.withLock { video.sessions.first })
        let rendersBefore = session.lock.withLock { session.renderCalls }
        source.frames(3, key: reg.key, first: 0, count: 4, step: 1, width: 16, height: 16, cache: true)
        XCTAssertTrue(waitUntil { sink.lock.withLock { sink.frames.contains(where: { $0.0 == 3 }) } })
        XCTAssertEqual(session.lock.withLock { session.renderCalls }, rendersBefore)
        for _ in 0 ..< 99 { source.close(reg.key) }
        XCTAssertFalse(session.lock.withLock { session.closed })
        source.close(reg.key)
        XCTAssertTrue(waitUntil { session.lock.withLock { session.closed } })
        reg.cancel()
    }

    func testStillImageWebpAndPngReturnSingleFrameAndRejectOutOfRange() throws {
        let source = LottieFrameSource(client: LottieIsolatedClient(), maxInFlight: 8), sink = Sink()
        FrameSourceMediaHooks.install(video: MockVideoBackend(), still: MockStillBackend())
        source.attach(sink)
        let webp = Data([0x52, 0x49, 0x46, 0x46, 0x20, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        let wReg = try XCTUnwrap(source.register(FrameSourceDescriptor(kind: .stillImage, contentId: "still/webp")) {
            $0(FrameSourceLoaded(data: webp, tintable: false, kind: .stillImage))
            return nil
        })
        let pReg = try XCTUnwrap(source.register(FrameSourceDescriptor(kind: .stillImage, contentId: "still/png")) {
            $0(FrameSourceLoaded(data: png, tintable: true, kind: .stillImage))
            return nil
        })
        source.open(wReg.key)
        source.open(pReg.key)
        XCTAssertTrue(waitUntil { sink.lock.withLock { sink.opened.count == 2 } })
        XCTAssertEqual(sink.lock.withLock { sink.opened.first(where: { $0.0 == wReg.key })?.1 }, FrameSourceInfo(width: 512, height: 512, frames: 1, rate: 1, tintable: false))
        XCTAssertEqual(sink.lock.withLock { sink.opened.first(where: { $0.0 == pReg.key })?.1 }, FrameSourceInfo(width: 512, height: 512, frames: 1, rate: 1, tintable: true))
        source.frames(10, key: wReg.key, first: 0, count: 1, step: 1, width: 12, height: 12, cache: true)
        source.frames(11, key: pReg.key, first: 0, count: 1, step: 1, width: 12, height: 12, cache: true)
        source.frames(12, key: wReg.key, first: 1, count: 1, step: 1, width: 12, height: 12, cache: true)
        XCTAssertTrue(waitUntil { sink.lock.withLock { sink.frames.count == 2 && sink.framesFailed.count == 1 } })
        let wPx = try XCTUnwrap(sink.lock.withLock { sink.frames.first(where: { $0.0 == 10 })?.1 })
        let pPx = try XCTUnwrap(sink.lock.withLock { sink.frames.first(where: { $0.0 == 11 })?.1 })
        XCTAssertTrue(wPx.isLast && wPx.bytes.first == 0x5A && pPx.isLast && pPx.bytes.first == 0x77)
        XCTAssertEqual(sink.lock.withLock { sink.framesFailed.first?.1 }, .invalidRequest)
        source.close(wReg.key)
        source.close(pReg.key)
        wReg.cancel()
        pReg.cancel()
    }

    func testUnknownKindResolvesFromLoadedAndRetriesTransientFailure() throws {
        let video = MockVideoBackend(), still = MockStillBackend(), source = LottieFrameSource(client: LottieIsolatedClient(), maxInFlight: 8), sink = Sink()
        still.failAttempts = 1
        FrameSourceMediaHooks.install(video: video, still: still)
        source.attach(sink)
        let webm = Data([0x1A, 0x45, 0xDF, 0xA3, 0x99])
        let webp = Data([0x52, 0x49, 0x46, 0x46, 0x20, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
        let autoWebm = try XCTUnwrap(source.register(FrameSourceDescriptor(kind: .auto, contentId: "auto/webm")) {
            $0(FrameSourceLoaded(data: webm, tintable: false))
            return nil
        })
        let loadLock = NSLock()
        var loadAttempts = 0
        let autoStill = try XCTUnwrap(source.register(FrameSourceDescriptor(kind: .auto, contentId: "auto/still-retry")) { deliver in
            let n = loadLock.withLock { () -> Int in
                loadAttempts += 1
                return loadAttempts
            }
            deliver(n == 1 ? nil : FrameSourceLoaded(data: webp, tintable: true, kind: .stillImage))
            return nil
        })
        source.open(autoWebm.key)
        source.open(autoStill.key)
        XCTAssertTrue(waitUntil(timeout: 5.0) { sink.lock.withLock { sink.opened.contains(where: { $0.0 == autoWebm.key }) && sink.opened.contains(where: { $0.0 == autoStill.key }) } })
        XCTAssertEqual(video.lock.withLock { video.openCalls }, 1)
        XCTAssertTrue(loadLock.withLock { loadAttempts } >= 2 && still.lock.withLock { still.openCalls } >= 2 && sink.lock.withLock { sink.openFailed.isEmpty })
        source.close(autoWebm.key)
        source.close(autoStill.key)
        autoWebm.cancel()
        autoStill.cancel()
    }
}
