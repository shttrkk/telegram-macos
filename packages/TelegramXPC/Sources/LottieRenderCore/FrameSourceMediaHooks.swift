import Foundation
import PlatformServices

public struct FrameSourceVideoOpenInfo: Equatable, Sendable {
    public let width, height, rate: Int32
    public let frames: Int?
    public init(width: Int32, height: Int32, rate: Int32, frames: Int? = nil) {
        (self.width, self.height, self.rate, self.frames) = (width, height, rate, frames)
    }
}

public struct FrameSourceVideoBatch: Equatable, Sendable {
    public let rowBytes, count: Int
    public let bytes: Data
    public let isLast: Bool
    public let discoveredFrames: Int?
    public init(rowBytes: Int, bytes: Data, count: Int, isLast: Bool, discoveredFrames: Int? = nil) {
        (self.rowBytes, self.bytes, self.count, self.isLast, self.discoveredFrames) = (rowBytes, bytes, count, isLast, discoveredFrames)
    }
}

public struct FrameSourceBackendError: Error, Equatable, Sendable {
    public let reason: FrameSourceFailure
    public let retryable: Bool
    public init(_ reason: FrameSourceFailure, retryable: Bool) { (self.reason, self.retryable) = (reason, retryable) }
}

public protocol FrameSourceVideoSession: AnyObject {
    var info: FrameSourceVideoOpenInfo { get }
    func render(first: Int, count: Int, step: Int, width: Int32, height: Int32, bytesPerRow: Int32,
                completion: @escaping (Result<FrameSourceVideoBatch, FrameSourceBackendError>) -> Void) -> (() -> Void)?
    func close()
}

public protocol FrameSourceVideoBackend: AnyObject {
    func open(data: Data, path: String?,
              completion: @escaping (Result<FrameSourceVideoSession, FrameSourceBackendError>) -> Void) -> (() -> Void)?
}

public struct FrameSourceStillOpenInfo: Equatable, Sendable {
    public let width, height: Int32
    public init(width: Int32, height: Int32) { (self.width, self.height) = (width, height) }
}

public protocol FrameSourceStillSession: AnyObject {
    var info: FrameSourceStillOpenInfo { get }
    func render(width: Int32, height: Int32, bytesPerRow: Int32,
                completion: @escaping (Result<Data, FrameSourceBackendError>) -> Void) -> (() -> Void)?
    func close()
}

public protocol FrameSourceStillBackend: AnyObject {
    func open(data: Data,
              completion: @escaping (Result<FrameSourceStillSession, FrameSourceBackendError>) -> Void) -> (() -> Void)?
}

public enum FrameSourceMediaHooks {
    private static let lock = NSLock()
    private static var videoBackend: FrameSourceVideoBackend?
    private static var stillBackend: FrameSourceStillBackend?
    public static var video: FrameSourceVideoBackend? { lock.withLock { videoBackend } }
    public static var still: FrameSourceStillBackend? { lock.withLock { stillBackend } }
    public static func install(video: FrameSourceVideoBackend?, still: FrameSourceStillBackend?) {
        lock.withLock { (videoBackend, stillBackend) = (video, still) }
    }
}
