import Foundation
import XCTest

class FolderTestCase: XCTestCase {
    #if os(Windows)
    private static let program = "Telegram.exe"
    #else
    private static let program = "Telegram"
    #endif

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("telegram-" + UUID().uuidString)
    var root: URL { folder.appendingPathComponent("root") }

    override func setUpWithError() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func program(_ arguments: [String], environment: [String: String] = [:]) -> Process {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent(Self.program)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["HOME": folder.path, "XDG_CONFIG_HOME": folder.path, "XDG_DATA_HOME": folder.path]) { $1 }.merging(environment) { $1 }
        return process
    }

    func run(_ arguments: [String], root: Bool = true, environment: [String: String] = [:]) throws -> (status: Int32, elements: [[String: Any]], log: String) {
        let tree = folder.appendingPathComponent("tree.json"), output = Pipe()
        let process = program((root ? ["--root", self.root.path] : []) + arguments + ["--shot", folder.appendingPathComponent("shot.png").path, "--tree", tree.path], environment: environment)
        process.standardError = output
        try? FileManager.default.removeItem(at: tree)
        try process.run()
        let log = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let saved = try? JSONSerialization.jsonObject(with: Data(contentsOf: tree)) as? [[String: Any]]
        return (process.terminationStatus, saved ?? [], log)
    }

    func texts(_ elements: [[String: Any]]) -> Set<String> { Set(elements.compactMap { $0["text"] as? String }) }
}
