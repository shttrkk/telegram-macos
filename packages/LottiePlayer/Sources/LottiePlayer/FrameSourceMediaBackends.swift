import ContentDigest
import Foundation
import ImageDecodeXPC
import LottieRenderCore
import MediaDecodeXPC
import PlatformServices

final class IsolatedMediaDataInput: MediaDecodeInputSource {
    private static let maximumRead = 512 * 1024
    private let data: Data
    let size: Int64
    let identity: String

    init?(data: Data) {
        guard !data.isEmpty else { return nil }
        (self.data, self.size, self.identity) = (data, Int64(data.count), "content:" + SHA256Digest.hexadecimal(SHA256Digest.hash(data)))
    }

    func read(_ offset: Int64, count: Int32, reply: @escaping (Data?) -> Void) {
        guard offset >= 0, offset <= size, count > 0, count <= Self.maximumRead else { return reply(nil) }
        let start = Int(offset), length = min(Int(count), data.count - start)
        reply(length == 0 ? Data() : data.subdata(in: start ..< start + length))
    }
}

private func openIsolatedVideo(data: Data, path: String?, cancellation: MediaDecodeOpenCancellation,
                               isCancelled: @escaping () -> Bool, completion: @escaping (IsolatedVideoSource?) -> Void) {
    if let path, !path.isEmpty {
        IsolatedVideoSource.open(path: path, cancellation: cancellation, isCancelled: isCancelled, completion: completion)
    } else {
        IsolatedVideoSource.open(data: data, cancellation: cancellation, isCancelled: isCancelled, completion: completion)
    }
}

final class IsolatedWebmFrameBackend: FrameSourceVideoBackend {
    func open(data: Data, path: String?,
              completion: @escaping (Result<FrameSourceVideoSession, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
        let cancellation = MediaDecodeOpenCancellation(), finishLock = NSLock()
        var finished = false
        func deliver(_ result: Result<FrameSourceVideoSession, FrameSourceBackendError>) {
            let first = finishLock.withLock { () -> Bool in
                guard !finished else { return false }
                finished = true
                return true
            }
            if first { completion(result) }
        }
        openIsolatedVideo(data: data, path: path, cancellation: cancellation, isCancelled: { cancellation.isCancelled }) { source in
            guard !cancellation.isCancelled else { return }
            guard let source else { return deliver(.failure(FrameSourceBackendError(.loadFailed, retryable: false))) }
            let width = Int32(source.info.width), height = Int32(source.info.height)
            let rate = Int32(max(1, min(60, source.framerate > 0 ? source.framerate : 30)))
            guard width > 0, height > 0 else { return deliver(.failure(FrameSourceBackendError(.invalidReply, retryable: false))) }
            let estimatedFrames: Int?
            if source.info.durationValue > 0, source.info.durationTimescale > 0 {
                let count = Int((Double(source.info.durationValue) / Double(source.info.durationTimescale) * Double(rate)).rounded())
                estimatedFrames = count > 0 ? min(count, 100_000) : nil
            } else {
                estimatedFrames = nil
            }
            let info = FrameSourceVideoOpenInfo(width: width, height: height, rate: rate, frames: estimatedFrames)
            deliver(.success(IsolatedWebmFrameSession(source: source, info: info, data: data, path: path)))
        }
        return { cancellation.cancel() }
    }
}

private final class IsolatedWebmFrameSession: FrameSourceVideoSession {
    let info: FrameSourceVideoOpenInfo
    private let queue = DispatchQueue(label: "org.telegram.FrameSource.webm", qos: .userInitiated), lock = NSLock()
    private let data: Data, path: String?
    private var source: IsolatedVideoSource?, cursor = 0, knownFrames: Int?, closed = false

    init(source: IsolatedVideoSource, info: FrameSourceVideoOpenInfo, data: Data, path: String?) {
        (self.source, self.info, self.data, self.path) = (source, info, data, path)
    }

    func close() {
        let existing = lock.withLock { () -> IsolatedVideoSource? in
            closed = true
            defer { source = nil }
            return source
        }
        existing?.setOnAvailable(nil)
    }

    func render(first: Int, count: Int, step: Int, width: Int32, height: Int32, bytesPerRow: Int32,
                completion: @escaping (Result<FrameSourceVideoBatch, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
        let cancelFlag = NSLock()
        var cancelled = false
        let isCancelled = { cancelFlag.withLock { cancelled } || self.lock.withLock { self.closed } }
        queue.async { [weak self] in
            guard let self, !isCancelled() else { return }
            self.decodeBatch(first: first, count: count, step: step, width: Int(width), height: Int(height),
                             bytesPerRow: Int(bytesPerRow), isCancelled: isCancelled, completion: completion)
        }
        return { cancelFlag.withLock { cancelled = true } }
    }

    private func decodeBatch(first: Int, count: Int, step: Int, width: Int, height: Int, bytesPerRow: Int,
                             isCancelled: @escaping () -> Bool,
                             completion: @escaping (Result<FrameSourceVideoBatch, FrameSourceBackendError>) -> Void) {
        guard count > 0, step > 0, width > 0, height > 0, bytesPerRow >= width * 4 else {
            return completion(.failure(FrameSourceBackendError(.invalidRequest, retryable: false)))
        }
        var activeSource = lock.withLock { source }
        guard activeSource != nil else { return completion(.failure(FrameSourceBackendError(.helperLost, retryable: true))) }
        var targetFirst = knownFrames.flatMap { $0 > 0 && first >= $0 ? first % $0 : nil } ?? first
        var didSeek = false, reopened = false
        func rewindSource(forceReopen: Bool) -> IsolatedVideoSource? {
            if !forceReopen, !didSeek, !reopened, let current = activeSource {
                didSeek = true
                current.seek(toTimestamp: MediaDecodeTimestamp.zero)
                cursor = 0
                return current
            }
            guard !reopened else { return nil }
            reopened = true
            let ready = DispatchSemaphore(value: 0), cancel = MediaDecodeOpenCancellation()
            var replacement: IsolatedVideoSource?
            openIsolatedVideo(data: data, path: path, cancellation: cancel, isCancelled: isCancelled) { opened in
                replacement = opened
                ready.signal()
            }
            if ready.wait(timeout: .now() + 5.0) == .timedOut {
                cancel.cancel()
                return nil
            }
            let kept = lock.withLock { () -> Bool in
                guard !closed else { return false }
                source = replacement
                return true
            }
            guard kept else { return nil }
            (activeSource, cursor) = (replacement, 0)
            return replacement
        }
        if targetFirst < cursor, rewindSource(forceReopen: false) == nil {
            return completion(.failure(FrameSourceBackendError(.helperLost, retryable: true)))
        }
        let frameByteCount = height * bytesPerRow
        var output = Data(capacity: frameByteCount * count), collected = 0, nextWanted = targetFirst, eofReached = false
        func takeNextBlocking() -> MediaDecodePrefetched<MediaDecodeVideoFrame> {
            guard let current = activeSource else { return .failed(.closed) }
            let deadline = DispatchTime.now() + 5.0
            while !isCancelled() {
                let sample = current.takeFrame(loop: false)
                guard case .waiting = sample else { return sample }
                let ready = DispatchSemaphore(value: 0)
                current.setOnAvailable { ready.signal() }
                let retry = current.takeFrame(loop: false)
                if case .waiting = retry {
                    let waited = ready.wait(timeout: min(deadline, .now() + 0.05))
                    current.setOnAvailable(nil)
                    if waited == .timedOut, DispatchTime.now() >= deadline { return .failed(.closed) }
                    continue
                }
                current.setOnAvailable(nil)
                return retry
            }
            return .failed(.closed)
        }
        while collected < count && !isCancelled() {
            switch takeNextBlocking() {
            case let .value(frame):
                let index = cursor
                cursor += 1
                if index < nextWanted { continue }
                guard let bgra = frame.pixels.bgra(width: width, height: height, bytesPerRow: bytesPerRow, unpremultiply: false),
                      bgra.count == frameByteCount else {
                    return completion(.failure(FrameSourceBackendError(.invalidReply, retryable: false)))
                }
                output.append(bgra)
                collected += 1
                nextWanted += step
            case .end:
                if cursor > 0 && knownFrames == nil { knownFrames = cursor }
                if collected > 0 {
                    eofReached = true
                    break
                }
                if let total = knownFrames, total > 0 {
                    targetFirst = first % total
                    nextWanted = targetFirst
                    if rewindSource(forceReopen: didSeek) != nil { continue }
                }
                return completion(.failure(FrameSourceBackendError(.loadFailed, retryable: false)))
            case .waiting: continue
            case .failed:
                guard !isCancelled() else { return }
                if collected == 0, rewindSource(forceReopen: true) != nil { continue }
                return completion(.failure(FrameSourceBackendError(.helperLost, retryable: true)))
            }
            if eofReached { break }
        }
        guard !isCancelled() else { return }
        guard collected > 0 else { return completion(.failure(FrameSourceBackendError(.loadFailed, retryable: false))) }
        let isLast = eofReached || (knownFrames.map { targetFirst + (collected - 1) * step + 1 >= $0 } ?? false)
        completion(.success(FrameSourceVideoBatch(rowBytes: bytesPerRow, bytes: output, count: collected, isLast: isLast, discoveredFrames: knownFrames)))
    }
}

final class RemoteStillFrameBackend: FrameSourceStillBackend {
    private let queue = DispatchQueue(label: "org.telegram.FrameSource.still", qos: .userInitiated, attributes: .concurrent)

    func open(data: Data, completion: @escaping (Result<FrameSourceStillSession, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
        guard !data.isEmpty else {
            completion(.failure(FrameSourceBackendError(.invalidRequest, retryable: false)))
            return nil
        }
        let lock = NSLock()
        var cancelled = false, finished = false
        func finish(_ result: Result<FrameSourceStillSession, FrameSourceBackendError>) {
            let first = lock.withLock { () -> Bool in
                guard !cancelled, !finished else { return false }
                finished = true
                return true
            }
            if first { completion(result) }
        }
        if data.count >= 12, data.prefix(4).elementsEqual([0x52, 0x49, 0x46, 0x46]), data[data.startIndex + 8 ..< data.startIndex + 12].elementsEqual([0x57, 0x45, 0x42, 0x50]) {
            let task = RemoteWebPImageDecoder.prepare(data: data) { [queue] initResult in
                switch initResult {
                case let .ready(decoder):
                    queue.async {
                        guard !lock.withLock({ cancelled }) else { return }
                        guard let frame = decoder.frame(at: 0, decodeForDisplay: false, isCancelled: { lock.withLock { cancelled } }) else {
                            return finish(.failure(FrameSourceBackendError(decoder.hasTerminalFailure ? .loadFailed : .helperLost, retryable: !decoder.hasTerminalFailure)))
                        }
                        finish(Self.makeSession(raster: frame.raster))
                    }
                case .busy, .unavailable: finish(.failure(FrameSourceBackendError(.helperLost, retryable: true)))
                case .terminalFailure: finish(.failure(FrameSourceBackendError(.loadFailed, retryable: false)))
                }
            }
            return {
                lock.withLock { cancelled = true }
                task.cancel()
            }
        }
        queue.async {
            guard !lock.withLock({ cancelled }) else { return }
            guard let source = remoteImageSourceCreateWithData(data) else {
                return finish(.failure(FrameSourceBackendError(.invalidRequest, retryable: false)))
            }
            guard let raster = source.image(at: 0) else {
                return finish(.failure(FrameSourceBackendError(source.hasTerminalFailure ? .loadFailed : .helperLost, retryable: !source.hasTerminalFailure)))
            }
            finish(Self.makeSession(raster: raster))
        }
        return { lock.withLock { cancelled = true } }
    }

    private static func makeSession(raster: PlatformImage) -> Result<FrameSourceStillSession, FrameSourceBackendError> {
        let width = Int32(raster.width), height = Int32(raster.height)
        guard width > 0, height > 0 else { return .failure(FrameSourceBackendError(.invalidReply, retryable: false)) }
        return .success(RemoteStillFrameSession(raster: raster, info: FrameSourceStillOpenInfo(width: width, height: height)))
    }

    static func rgbaToBgra(_ rgba: Data, width: Int, height: Int, bytesPerRow: Int) -> Data? {
        let srcRow = width.multipliedReportingOverflow(by: 4)
        guard width > 0, height > 0, !srcRow.overflow, bytesPerRow >= srcRow.partialValue, bytesPerRow % 4 == 0 else { return nil }
        let srcTotal = srcRow.partialValue.multipliedReportingOverflow(by: height), dstTotal = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !srcTotal.overflow, !dstTotal.overflow, rgba.count == srcTotal.partialValue else { return nil }
        let source = [UInt8](rgba)
        var out = [UInt8](repeating: 0, count: dstTotal.partialValue)
        for y in 0 ..< height {
            let sBase = y * srcRow.partialValue, dBase = y * bytesPerRow
            for x in stride(from: 0, to: srcRow.partialValue, by: 4) {
                (out[dBase + x], out[dBase + x + 1], out[dBase + x + 2], out[dBase + x + 3]) = (source[sBase + x + 2], source[sBase + x + 1], source[sBase + x], source[sBase + x + 3])
            }
        }
        return Data(out)
    }
}

private final class RemoteStillFrameSession: FrameSourceStillSession {
    let info: FrameSourceStillOpenInfo
    private let lock = NSLock()
    private var raster: PlatformImage?
    init(raster: PlatformImage, info: FrameSourceStillOpenInfo) { (self.raster, self.info) = (raster, info) }
    func close() { lock.withLock { raster = nil } }

    func render(width: Int32, height: Int32, bytesPerRow: Int32,
                completion: @escaping (Result<Data, FrameSourceBackendError>) -> Void) -> (() -> Void)? {
        guard let image = lock.withLock({ raster }) else {
            completion(.failure(FrameSourceBackendError(.helperLost, retryable: true)))
            return nil
        }
        let w = Int(width), h = Int(height), row = Int(bytesPerRow)
        guard w > 0, h > 0, row >= w * 4,
              let pixels = image.pixels(width: w, height: h, colorSpace: .sRGB),
              let bgra = RemoteStillFrameBackend.rgbaToBgra(pixels.premultipliedRGBA, width: w, height: h, bytesPerRow: row) else {
            completion(.failure(FrameSourceBackendError(.invalidReply, retryable: false)))
            return nil
        }
        completion(.success(bgra))
        return nil
    }
}
