import AppWiring
import ChatListUI
@testable import InputDataUI
import LoomCore
import LoomUI
import NetworkPrimitives
import TelegramApi
import TelegramContext
@testable import TelegramCore
import TelegramMedia
@testable import TelegramStart
import ThemeTestSupport
import XCTest

final class FirstChatsTests: OfflineAccountsTestCase {
    private let window = PortableWindow(size: CGSize(width: 900, height: 640))

    private static func user(_ id: Int64, _ name: String) -> Api.User {
        .user(.init(flags: 3, flags2: 0, id: id, accessHash: 1, firstName: name, lastName: nil, username: nil, phone: nil, photo: nil, status: nil, botInfoVersion: nil, restrictionReason: nil,
                    botInlinePlaceholder: nil, langCode: nil, emojiStatus: nil, usernames: nil, storiesMaxId: nil, color: nil, profileColor: nil, botActiveUsers: nil, botVerificationIcon: nil,
                    sendPaidMessagesStars: nil, linkedCommunityId: nil))
    }

    private static func message(_ id: Int32, from user: Int64, _ text: String) -> Api.Message {
        .message(.init(flags: 0, flags2: 0, id: id, fromId: nil, fromBoostsApplied: nil, fromRank: nil, peerId: .peerUser(.init(userId: user)), savedPeerId: nil, fwdFrom: nil, viaBotId: nil,
                       viaBusinessBotId: nil, guestchatViaFrom: nil, replyTo: nil, date: Int32(Date().timeIntervalSince1970) - 60, message: text, transcriptionTimestamps: nil, media: nil, replyMarkup: nil,
                       entities: nil, views: nil, forwards: nil, replies: nil, editDate: nil, postAuthor: nil, groupedId: nil, reactions: nil, restrictionReason: nil, ttlPeriod: nil,
                       quickReplyShortcutId: nil, effect: nil, factcheck: nil, reportDeliveryUntilDate: nil, paidMessageStars: nil, suggestedPost: nil, scheduleRepeatPeriod: nil,
                       summaryFromLanguage: nil, richMessage: nil))
    }

    private static func dialog(_ user: Int64, top: Int32) -> Api.Dialog {
        let settings = Api.PeerNotifySettings.peerNotifySettings(.init(flags: 0, showPreviews: nil, silent: nil, muteUntil: nil, iosSound: nil, androidSound: nil, otherSound: nil, storiesMuted: nil,
                                                                       storiesHideSender: nil, storiesIosSound: nil, storiesAndroidSound: nil, storiesOtherSound: nil))
        return .dialog(.init(flags: 0, peer: .peerUser(.init(userId: user)), topMessage: top, readInboxMaxId: top, readOutboxMaxId: top, unreadCount: 0, unreadMentionsCount: 0, unreadReactionsCount: 0,
                             unreadPollVotesCount: 0, notifySettings: settings, pts: nil, draft: nil, folderId: nil, ttlPeriod: nil))
    }

    private func texts(_ view: LoomHostView) -> [String] {
        var texts: [String] = []
        if let view = view as? LoomView {
            view.updateNow()
            view.runtime.root.forEachDescendant { if $0.kind == .text, !$0.style.text.isEmpty { texts.append($0.style.text) } }
        }
        return texts + view.subviews.flatMap(self.texts)
    }

    func testTheChatsAppearAfterASignInInThisRun() throws { try signIn(archive: nil) }

    func testTheChatsAppearWhenTheServerCannotListTheArchive() throws { try signIn(archive: MTRpcError(errorCode: 500, errorDescription: "RPC_CALL_FAIL")) }

    private func signIn(archive: MTRpcError?) throws {
        let state = Api.updates.State.state(.init(pts: 10, qts: 0, date: Int32(Date().timeIntervalSince1970), seq: 1, unreadCount: 0)), users = [Self.user(1, "Person"), Self.user(2, "Alice")]
        let archived = Api.Dialog.dialogFolder(.init(flags: 0, folder: .folder(.init(flags: 0, id: 1, title: "Archive", photo: nil)), peer: .peerUser(.init(userId: 2)), topMessage: 0,
                                                   unreadMutedPeersCount: 0, unreadUnmutedPeersCount: 0, unreadMutedMessagesCount: 0, unreadUnmutedMessagesCount: 0))
        server.answer = { name in
            if name.contains("messages.getDialogs"), name.contains("folderId: 1") { return archive }
            if name.contains("updates.getState") { return state }
            if name.contains("messages.getPinnedDialogs") { return Api.messages.PeerDialogs.peerDialogs(.init(flags: 0, topics: nil, dialogs: archive == nil ? [] : [archived], messages: [], chats: [], users: [], state: state)) }
            if name.contains("messages.getDialogFilters") { return Api.messages.DialogFilters.dialogFilters(.init(flags: 0, filters: [])) }
            guard name.contains("messages.getDialogs") else { return nil }
            return Api.messages.Dialogs.dialogs(.init(flags: 0, topics: nil, dialogs: [Self.dialog(2, top: 5)], messages: [Self.message(5, from: 2, "Hello from the server")], chats: [], users: users))
        }
        let pictures = LoomPictureBackends.current, missing = LoomScreenConfiguration.missingLibrary
        defer { (LoomPictureBackends.current, LoomScreenConfiguration.missingLibrary) = (pictures, missing) }
        LoomPictureBackends.current = BlankInkBackend()
        LoomScreenConfiguration.missingLibrary = { _ in }
        StartTheme.install()
        let opened = try StartFolder(folder, warn: { _ in })
        shared = StartAccounts.open(opened, encryption: try XCTUnwrap(opened.encryption), usesTestServers: true)
        Self.loggers.append(.shared)
        shared.openAccounts(with: .offline(at: folder.path, manager: shared.accountManager, server: server,
                                            encryption: try XCTUnwrap(opened.encryption), supplementary: false))
        let presence = AccountPresence(shared.openAccounts)
        defer { _ = presence }
        shared.openAccounts.start()

        try signIn(1)
        let account = try XCTUnwrap(shared.openAccounts.state?.primary)
        let libraries = StartLibraries(shared, window: window), environment = LoomUIEnvironment { libraries.context() }
        AppHooks.install { nil }
        InputDataUIHooks.install(mainWindow: { [window] in window }, loomEnvironment: { _ in environment })
        installChatListActions()
        installLinks(AppLinks(window: { [window] in window }))
        StartChat.install(StartChatWindows.make())
        let context = StartContext(account, shared: shared, window: window, environment: environment), main = MainWindow(context, window: window, first: nil)
        defer {
            main.close()
            context.cleanup()
        }
        window.makeKeyAndOrderFront(nil)

        let appears = XCTNSPredicateExpectation(predicate: NSPredicate { [unowned self] _, _ in texts(window.root).contains("Alice") }, object: nil)
        let result = XCTWaiter().wait(for: [appears], timeout: 30), stored = value(account.postbox.transaction { $0.chatListGetAllPeerIds().map(\.id) })
        if archive != nil { XCTAssertTrue(server.asked.contains { $0.contains("folderId: 1") }) }
        XCTAssertEqual(result, .completed, "asked \(server.asked), stored \(String(describing: stored)), shows \(texts(window.root))")
    }
}
