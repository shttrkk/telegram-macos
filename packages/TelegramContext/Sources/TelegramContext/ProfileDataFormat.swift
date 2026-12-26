import Foundation
import PlatformServices

public enum ProfileDataFormat {
    public static let current = 1
    public static let markerName = ".data-format"
}

public enum ProfileDataAccess: Equatable {
    case allowed, unreadable
    case newerFormat(Int)
}

private func parseProfileDataFormat(_ value: String) -> Int? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 9, trimmed.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }), let format = Int(trimmed), format > 0 else {
        return nil
    }
    return format
}

private func profileDataFormatFile(_ rootPath: String) -> URL {
    return URL(fileURLWithPath: rootPath, isDirectory: true).appendingPathComponent(ProfileDataFormat.markerName, isDirectory: false)
}

public func readProfileDataFormat(rootPath: String) throws -> Int? {
    return try PlatformFiles.bytes(of: profileDataFormatFile(rootPath), maximumLength: 64).flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(parseProfileDataFormat)
}

public func profileDataAccess(rootPath: String, supported: Int = ProfileDataFormat.current) -> ProfileDataAccess {
    guard let recorded = try? readProfileDataFormat(rootPath: rootPath) ?? 0 else {
        return .unreadable
    }
    return recorded > supported ? .newerFormat(recorded) : .allowed
}

public func recordProfileDataFormat(rootPath: String, format: Int = ProfileDataFormat.current) -> Bool {
    guard format > 0, let recorded = try? readProfileDataFormat(rootPath: rootPath) ?? 0 else {
        return false
    }
    if recorded >= format {
        return true
    }
    let file = profileDataFormatFile(rootPath)
    let staging = URL(fileURLWithPath: file.path + ".staging-" + UUID().uuidString)
    guard PlatformFiles.create(staging, with: [UInt8]("\(format)\n".utf8)) else {
        return false
    }
    defer { PlatformFiles.remove(staging) }
    guard let latest = try? readProfileDataFormat(rootPath: rootPath) ?? 0, latest >= format || PlatformFiles.move(staging, over: file) else {
        return false
    }
    _ = PlatformFiles.synchronize(file.deletingLastPathComponent())
    return ((try? readProfileDataFormat(rootPath: rootPath)) ?? 0) >= format
}
