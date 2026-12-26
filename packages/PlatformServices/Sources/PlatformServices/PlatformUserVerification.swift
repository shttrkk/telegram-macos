import Foundation

public enum PlatformBiometryKind: Hashable {
    case fingerprint, face
}

public struct PlatformBiometry: Equatable {
    public let kind: PlatformBiometryKind?
    public let isAvailable: Bool

    public init(kind: PlatformBiometryKind?, isAvailable: Bool) {
        self.kind = kind
        self.isAvailable = isAvailable
    }

    public static let none = PlatformBiometry(kind: nil, isAvailable: false)
}

public enum PlatformUserVerificationMethod: Hashable {
    case biometrics, deviceOwner
}

public enum PlatformUserVerificationError: Error, Hashable {
    case unavailable, cancelled, failed
}

public protocol PlatformUserVerification: AnyObject {
    var biometry: PlatformBiometry { get }
    var isAvailable: Bool { get }
    func verify(_ method: PlatformUserVerificationMethod, reason: String, completion: @escaping (Result<Void, PlatformUserVerificationError>) -> Void) -> PlatformObservation
    func checkAvailability(_ completion: @escaping (Bool) -> Void)
}

public extension PlatformUserVerification {
    var isAvailable: Bool { biometry.isAvailable }
    func checkAvailability(_ completion: @escaping (Bool) -> Void) { completion(isAvailable) }
}

package final class PlatformVerificationState<State> {
    private let read: (@escaping (State) -> Void) -> Void
    private let lock = NSLock()
    private var known: State
    private var waiting: [(State) -> Void] = []

    package init(_ initial: State, read: @escaping (@escaping (State) -> Void) -> Void) {
        known = initial
        self.read = read
        refresh()
    }

    package var current: State {
        refresh()
        return lock.withLock { known }
    }

    package func refresh(_ reply: @escaping (State) -> Void = { _ in }) {
        let starts: Bool = lock.withLock {
            waiting.append(reply)
            return waiting.count == 1
        }
        guard starts else { return }
        read { [weak self] state in
            guard let self else { return }
            var replies: [(State) -> Void] = []
            self.lock.withLock { (self.known, replies, self.waiting) = (state, self.waiting, []) }
            replies.forEach { $0(state) }
        }
    }
}

public final class HeadlessUserVerification: PlatformUserVerification {
    public var biometry: PlatformBiometry
    public var results: [PlatformUserVerificationMethod: Result<Void, PlatformUserVerificationError>] = [:]

    public init(biometry: PlatformBiometry = .none) {
        self.biometry = biometry
    }

    public func verify(_ method: PlatformUserVerificationMethod, reason: String, completion: @escaping (Result<Void, PlatformUserVerificationError>) -> Void) -> PlatformObservation {
        let result = results[method] ?? .failure(.unavailable)
        let work = DispatchWorkItem { completion(result) }
        DispatchQueue.main.async(execute: work)
        return PlatformBlockObservation { work.cancel() }
    }

    public func checkAvailability(_ completion: @escaping (Bool) -> Void) { DispatchQueue.main.async { completion(self.isAvailable) } }
}
