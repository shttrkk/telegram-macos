import ChatUI
import FeatureScreensUI
import InputDataUI
import LoomUI
import PlatformServices
import Postbox
import TelegramCore
@testable import TelegramStart
import ThemeTestSupport
import XCTest

final class StartBotLinkTests: OfflineAccountsTestCase {
    private static var start: TelegramStart!

    private let usual = Platform.current, previousBackend = LoomPictureBackends.current
    private var starts: [String] { requests.with { $0.filter { $0.contains("messages.startBot") } } }

    override func setUp() {
        Platform.install(Platform.headless())
        LoomPictureBackends.current = BlankInkBackend()
    }

    override func tearDown() {
        Platform.install(usual)
        LoomPictureBackends.current = previousBackend
        try? FileManager.default.removeItem(at: folder)
    }

    private func addBot(_ name: String, _ number: Int64, to transaction: Transaction) {
        let id = PeerId(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(number)), now = Int32(Date().timeIntervalSince1970)
        let bot = TelegramUser(id: id, accessHash: .personal(1), firstName: name, lastName: nil, username: name, phone: nil, photo: [], botInfo: BotUserInfo(flags: [], inlinePlaceholder: nil), restrictionInfo: nil, flags: [], emojiStatus: nil, usernames: [], storiesHidden: nil, nameColor: nil, backgroundEmojiId: nil, profileColor: nil, profileBackgroundEmojiId: nil, subscriberCount: nil, verificationIconFileId: nil)
        transaction.updatePeersInternal([bot]) { $1 }
        transaction.putItemCacheEntry(id: ItemCacheEntryId(collectionId: Namespaces.CachedItemCollection.resolvedByNamePeers, key: CachedResolvedByNamePeer.key(name: name)), entry: CodableEntry(CachedResolvedByNamePeer(peerId: id, timestamp: now))!)
        _ = transaction.addMessages((1 ... 2).map {
            StoreMessage(id: MessageId(peerId: id, namespace: Namespaces.Message.Cloud, id: $0), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: now - 60 + $0, flags: [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: id, text: "message \($0)", attributes: [], media: [])
        }, location: .UpperHistoryBlock)
        transaction.closeHistoryRange(peerId: id, threadId: nil, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... Int32.max)
    }

    private func startBehindAPasscode(_ link: String) throws -> StartApp {
        _ = try StartFolder(folder) { _ in }
        try updateDatabasePasscode(rootPath: folder.path, current: nil, code: "1234")
        let start = try TelegramStart(folder: folder, size: TelegramStart.size, links: [link]) { _ in }
        Self.start = start
        Self.loggers.append(.shared)
        let passcode = try XCTUnwrap((LoomModals.controllers(in: start.window).first as? LoomScreenModal)?.screen.loomView).secretField("coldStartLock.passcode")
        XCTAssertTrue(wait { passcode.onSubmit != nil })
        passcode.onSubmit?("1234")
        XCTAssertTrue(wait { start.app != nil })
        return try XCTUnwrap(start.app)
    }

    func testALinkThatWaitedForThePasscodeStartsTheBotOnlyAfterTheButton() throws {
        let app = try startBehindAPasscode("tg://resolve?domain=first_bot&start=waited")
        shared = app.shared
        shared.openAccounts(with: offlineHost())
        app.start()
        let account = try XCTUnwrap(value(shared.openAccounts.signIns) { $0 != nil } ?? nil).account
        _ = value(account.postbox.transaction { [self] transaction in
            addBot("first_bot", 101, to: transaction)
            addBot("second_bot", 102, to: transaction)
        })
        try signIn(1)

        var chat: ChatController<StartContext>? { ChatController<StartContext>.binding(app.main?.pages.controller) }
        XCTAssertTrue(wait { chat?.chatInteraction.presentation.historyCount ?? 0 > 1 })
        let interaction = try XCTUnwrap(chat).chatInteraction
        guard case let .botStart(_, press) = interaction.presentation.state else { return XCTFail("the chat has no button, sent \(starts)") }
        XCTAssertEqual(starts, [])
        press(interaction)
        XCTAssertTrue(wait { starts.count == 1 })

        DispatchQueue.global().async { [folder] in _ = try? StartLinks.hold(folder, links: ["tg://resolve?domain=second_bot&start=usual"], openLinks: { _ in }, warn: { _ in }) }
        XCTAssertTrue(wait { starts.count > 1 })
        XCTAssertEqual(starts.map { $0.contains("waited") }, [true, false])
    }
}
