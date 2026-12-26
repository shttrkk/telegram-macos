import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct PlatformNetworkPath: Equatable {
    public let isConnected, isMetered: Bool
    public let address: Data?
    public var hasWayOut: Bool { isConnected || address != nil }

    public init(isConnected: Bool, isMetered: Bool, address: Data? = nil) {
        (self.isConnected, self.isMetered, self.address) = (isConnected, isMetered, address)
    }

    public static let unknown = PlatformNetworkPath(isConnected: true, isMetered: true)
}

public struct PlatformSessionHandlers {
    public var redirect: (URLRequest) -> URLRequest? = { _ in nil }
    public var respond: (URLResponse) -> Bool = { _ in false }
    public var receive: (Data) -> Bool = { _ in false }
    public var complete: (Error?) -> Void = { _ in }
    public var open: (URLRequest?) -> Void = { _ in }
    public var close: (Int) -> Void = { _ in }

    public init() {}

    public func session(_ configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration, delegate: SessionDelegate(self), delegateQueue: .main)
    }
}

public protocol PlatformNetwork: AnyObject {
    func observePath(on queue: DispatchQueue, _ handler: @escaping (PlatformNetworkPath) -> Void) -> PlatformObservation
    func session(_ configuration: URLSessionConfiguration, handlers: PlatformSessionHandlers) -> URLSession?
}

public extension PlatformNetwork {
    func session(_ configuration: URLSessionConfiguration, handlers: PlatformSessionHandlers) -> URLSession? { nil }
}

final class UnknownNetwork: PlatformNetwork {
    func observePath(on queue: DispatchQueue, _ handler: @escaping (PlatformNetworkPath) -> Void) -> PlatformObservation {
        let watch = PlatformWatch(queue: queue, handler: handler)
        watch.refresh { $0(.unknown) }
        return watch
    }
}

private final class SessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handlers: PlatformSessionHandlers

    init(_ handlers: PlatformSessionHandlers) { self.handlers = handlers }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(handlers.redirect(request))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(handlers.respond(response) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if !handlers.receive(data) { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { handlers.complete(error) }
}

@available(macOS 10.15, *)
extension SessionDelegate: URLSessionWebSocketDelegate {
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        if (webSocketTask.response as? HTTPURLResponse)?.statusCode ?? 101 == 101 { handlers.open(webSocketTask.currentRequest) }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        handlers.close(closeCode.rawValue)
    }
}
