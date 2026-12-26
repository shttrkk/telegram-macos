import BuildConfig
import ContentDigest
import Foundation
import LoomUI
import PlatformServices
import Postbox
import TelegramContext

enum DatabaseKey {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case locked, older, unerased

        var description: String {
            switch self {
            case .locked: "The system keyring is locked, unlock it and start again"
            case .older: "This folder belongs to the earlier Telegram client for Linux and Windows, choose another one"
            case .unerased: "Telegram couldn't erase everything in this folder, close the programs that use it and start again"
            }
        }
    }

    static let service = "org.telegram.database.device-key.v1"

    static func open(in folder: URL, secrets: PlatformSecrets, warn: (String) -> Void) throws -> (key: AppEncryptionParameters, encryption: ValueBoxEncryptionParameters?) {
        let account = try account(in: folder)
        do { _ = try secrets.read(service: service, account: account) } catch PlatformSecretsError.cancelled { throw Failure.locked } catch {}
        AppEncryptionParameters.setDeviceKeyProvider({ _, create in deviceKey(account, secrets: secrets, create: create) }, owner: true)
        let key = AppEncryptionParameters(path: folder.path), encryption = key.decrypt().flatMap { databaseEncryptionParameters($0) }
        if encryption != nil, deviceKey(account, secrets: secrets, create: false).status != .available { warn("The system keyring can't keep the key of the databases, so \(folder.path) holds it unprotected") }
        return (key, encryption)
    }

    static func screenSigner(_ encryption: ValueBoxEncryptionParameters) -> LoomOverrideSigner {
        LoomOverrideSigner { Data(SHA256MAC(key: Array(encryption.key.data)).authenticate(Array("org.telegram.loom.override-key.v1".utf8))) }
    }

    static func forget(in folder: URL, secrets: PlatformSecrets) -> Bool {
        do {
            guard let name = try name(in: folder) else { return true }
            try secrets.remove(service: service, account: name)
            return try secrets.read(service: service, account: name) == nil
        } catch {
            return false
        }
    }

    private static func nameFile(in folder: URL) -> URL { folder.appendingPathComponent("device-key.id") }

    private static func name(in folder: URL) throws -> String? {
        let file = nameFile(in: folder), stored: Data?
        do { stored = try Platform.current.regularFiles.withContents(of: file) { $0 } } catch { throw PlatformFiles.Unreadable(file.lastPathComponent) }
        return stored.flatMap { String(data: $0, encoding: .utf8) }.flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
    }

    private static func account(in folder: URL) throws -> String {
        if let name = try name(in: folder) { return name }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path), name = UUID().uuidString
        guard !names.contains("storage.key") else { throw Failure.older }
        if names.contains(".tempkeyEncrypted.v2") {
            AppEncryptionParameters.setDeviceKeyProvider({ _, _ in .missing() }, owner: false)
            guard [.ok, .wrongPasscode].contains(AppEncryptionParameters(path: folder.path).status()) else { return name }
        }
        try Data(name.utf8).write(to: nameFile(in: folder), options: .atomic)
        return name
    }

    private static func deviceKey(_ account: String, secrets: PlatformSecrets, create: Bool) -> DatabaseDeviceKey {
        do {
            if let key = try secrets.read(service: service, account: account) { return key.count == 32 ? .available(key) : .damaged() }
            guard create else { return .missing() }
            var generator = SystemRandomNumberGenerator()
            let key = Data((0 ..< 32).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
            try secrets.add(key, service: service, account: account)
            return try secrets.read(service: service, account: account) == key ? .available(key) : .unavailable()
        } catch {
            return .unavailable()
        }
    }
}
