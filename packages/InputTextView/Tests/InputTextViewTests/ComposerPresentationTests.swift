import Colors
import Foundation
import LoomCore
import LoomUI
import PlatformServices
import TelegramCore
@testable import ChatInputText
@testable import InputView
import XCTest
@testable import InputTextView

final class ComposerPresentationTests: InputEditorTestCase {
    func testDirectSessionMountKeepsTheNativeDelegateAndFormattingUndo() throws {
        let editor = InputEditingSession(size: NSSize(width: 300, height: 80))
        XCTAssertNil(editor.scrollView.superview)
        XCTAssertIdentical(editor.view.delegate, editor)
        let nativeEditor = editor.inputView
        let draft = ChatTextInputState(inputText: "a😀b", selectionRange: 1 ..< 3, attributes: [.bold(1 ..< 3)])
        editor.set(draft, startsHistory: true)

        let surface = try XCTUnwrap(editor.makeLoomSurface())
        XCTAssertIdentical(editor.scrollView.superview, surface)
        XCTAssertIdentical(editor.inputView, nativeEditor)
        XCTAssertEqual(editor.selectedRange, NSRange(draft.selectionRange))
        editor.inputApplyTransform(.clear)
        XCTAssertTrue(editor.inputTextState.attributes.isEmpty)
        nativeEditor.history.undo()
        XCTAssertEqual(editor.interactions.presentation, draft.textInputState())

        let moved = InputEditingSession(size: surface.bounds.size)
        let firstSurface = try XCTUnwrap(moved.makeLoomSurface())
        XCTAssertIdentical(moved.scrollView.superview, firstSurface)
        moved.set(draft)
        XCTAssertEqual(moved.inputTextState, editor.inputTextState)

        let secondSurface = try XCTUnwrap(moved.makeLoomSurface())
        XCTAssertIdentical(moved.scrollView.superview, secondSurface)
        XCTAssertIdentical(moved.view.delegate, moved)
        XCTAssertEqual(moved.inputTextState, draft.textInputState())
    }

    func testEveryStepIsTakenBackAndRepeatedWithItsSelectionAndPublishedOnce() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80)), window = EditorWindow(size: CGSize(width: 320, height: 120))
        editor.interactions.processEnter = { _ in false }
        window.add(try XCTUnwrap(editor.makeLoomSurface()))
        let objects = ChatTextInputState(inputText: "😀 link name", selectionRange: 12 ..< 12, attributes: [
            .animated(0 ..< 2, "7", 7, nil, nil), .url(3 ..< 7, "https://example.org"), .uid(8 ..< 12, 7)
        ])
        func format(_ reason: InputViewTransformReason) -> () throws -> Void { { editor.inputApplyTransform(reason) } }
        let steps: [(selection: Range<Int>?, edit: () throws -> Void)] = [
            (nil, { editor.typeText("• abcd") }), (4 ..< 6, format(.attribute(.bold))), (6 ..< 6, { editor.insertText(objects.textInputState()) }),
            (nil, { editor.typeText(" more") }), (nil, { try window.pressShiftReturn(in: try XCTUnwrap(editor.responder as? LoomView)) }),
            (nil, { editor.typeText("next") }), (2 ..< 4, format(.attribute(.spoiler))), (4 ..< 8, format(.attribute(.quote))),
            (0 ..< 3, format(.attribute(.code))), (4 ..< 9, format(.clear)), (1 ..< 2, { editor.typeText("") })
        ]
        var states = [Updated_ChatTextInputState](), updates = [Updated_ChatTextInputState]()
        for step in steps {
            if let selection = step.selection { editor.select(NSRange(selection)) }
            states.append(editor.inputTextState)
            try step.edit()
            XCTAssertNotEqual(editor.inputTextState, states.last)
        }
        states.append(editor.inputTextState)
        editor.interactions.inputDidUpdate = { updates.append($0) }
        for (states, move) in [(states.dropLast().reversed(), editor.inputView.history.undo), (Array(states.dropFirst()), editor.inputView.history.redo)] {
            updates = []
            for state in states {
                move()
                XCTAssertEqual(editor.inputTextState, state)
                XCTAssertEqual(editor.interactions.presentation, state)
            }
            XCTAssertEqual(updates, states)
        }
        editor.set(ChatTextInputState())
        XCTAssertFalse(editor.inputView.history.canUndo)
    }

    func testGroupedUndoPublishesOnlyTheRestoredDraftAndSelection() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80))
        let draft = ChatTextInputState(inputText: "a😀b", selectionRange: 1 ..< 3, attributes: [.bold(1 ..< 3)])
        editor.set(draft, startsHistory: true)
        let undo = editor.inputView.history
        undo.group {
            editor.inputApplyTransform(.clear)
            editor.insertText(Updated_ChatTextInputState(string: "other"))
        }
        let replacement = editor.inputTextState
        var updates = [Updated_ChatTextInputState]()
        editor.interactions.inputDidUpdate = { updates.append($0) }

        undo.undo()
        XCTAssertEqual(updates, [draft.textInputState()])
        XCTAssertEqual(editor.interactions.presentation, editor.inputTextState)
        XCTAssertEqual(editor.selectedRange, NSRange(draft.selectionRange))
        undo.redo()
        XCTAssertEqual(updates, [draft.textInputState(), replacement])
        XCTAssertEqual(editor.interactions.presentation, editor.inputTextState)
        XCTAssertEqual(editor.selectedRange, NSRange(replacement.selectionRange))
    }

    func testNewlineReplacesSelectedListTextAndUndoRestoresIt() throws {
        for prefix in ["• keep ", "3. keep "] {
            let editor = InputEditingSession(size: NSMakeSize(300, 80))
            editor.interactions.processEnter = { _ in false }
            let selected = "remove😀"
            let text = prefix + selected + "tail"
            let range = prefix.utf16.count ..< (prefix + selected).utf16.count
            editor.set(ChatTextInputState(inputText: text, selectionRange: range, attributes: [.bold(0 ..< 1)]), startsHistory: true)
            let window = EditorWindow(size: CGSize(width: 320, height: 120))
            window.add(try XCTUnwrap(editor.makeLoomSurface()))
            try window.pressShiftReturn(in: try XCTUnwrap(editor.responder as? LoomView))

            XCTAssertEqual(editor.string(), prefix + "\ntail")
            XCTAssertEqual(editor.selectedRange, NSMakeRange(prefix.utf16.count + 1, 0))
            XCTAssertEqual(editor.interactions.presentation.string, editor.string())
            XCTAssertEqual(chatTextAttributes(from: editor.inputView.attributedString()), [.bold(0 ..< 1)])
            editor.inputView.history.undo()
            XCTAssertEqual(editor.string(), text)
            XCTAssertEqual(editor.selectedRange, NSRange(range))
        }
    }

    func testNativeEditPublishesFormattedTextAndSelectionToAnotherComposer() throws {
        let interactions = TextView_Interactions()
        let editor = InputEditingSession(size: NSMakeSize(300, 80), interactions: interactions)
        let other = InputEditingSession(size: NSMakeSize(300, 80), interactions: interactions)
        let draft = ChatTextInputState(inputText: "link hide", selectionRange: 0 ..< 0, attributes: [
            .url(0 ..< 4, "https://example.org"), .spoiler(5 ..< 9)
        ])
        let storage = try XCTUnwrap(editor.inputView.textStorage)
        storage.setAttributedString(chatInputStateText(draft.inputText, attributes: draft.attributes))
        editor.inputView.setSelectedRange(NSRange(location: 1, length: 2))
        var updates = [Updated_ChatTextInputState]()
        interactions.inputDidUpdate = { updates.append($0) }
        editor.chatInputTextViewDidUpdateText()
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(interactions.presentation.selectionRange, 1 ..< 3)
        XCTAssertEqual(interactions.presentation.attributes, draft.attributes)
        for view in [editor, other] {
            XCTAssertEqual(view.inputView.string, draft.inputText)
            XCTAssertEqual(view.inputView.selectedRange(), NSRange(location: 1, length: 2))
            XCTAssertEqual(PlatformColor.attribute(view.inputView.attributedString().attribute(.foregroundColor, at: 5, effectiveRange: nil)), .clear)
        }
        editor.inputView.setSelectedRange(NSRange(location: 7, length: 0))
        editor.chatInputTextViewDidChangeSelection(dueToEditing: false)
        XCTAssertEqual(interactions.presentation.selectionRange, 7 ..< 7)
        XCTAssertEqual(editor.inputView.selectedRange(), NSRange(location: 7, length: 0))
        XCTAssertEqual(other.inputView.selectedRange(), NSRange(location: 7, length: 0))
        XCTAssertEqual(updates.count, 4)
    }

    func testSelectionCommandsMoveTheNativeCaretWithoutReplacingTheDraft() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80))
        let draft = ChatTextInputState(inputText: "a😀b", selectionRange: 1 ..< 3, attributes: [.bold(1 ..< 3)])
        editor.set(draft, startsHistory: true)
        let storage = try XCTUnwrap(editor.inputView.textStorage)

        editor.selectAll()
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 4))
        editor.setToEnd()
        XCTAssertEqual(editor.selectedRange, NSRange(location: 4, length: 0))
        editor.set(draft)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 2))
        XCTAssertEqual(storage.string, draft.inputText)
        XCTAssertEqual(chatTextAttributes(from: storage), draft.attributes)
        XCTAssertFalse(editor.inputView.history.canUndo)
    }

    func testSelectionUpdatesCheckLiveFormattingAndPublishTheAppliedRange() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80))
        let draft = ChatTextInputState(inputText: "link hide", selectionRange: 4 ..< 4, attributes: [
            .url(0 ..< 4, "https://example.org"), .spoiler(5 ..< 9)
        ])
        editor.set(draft, startsHistory: true)
        let storage = try XCTUnwrap(editor.inputView.textStorage)
        var selections = [NSRange]()
        editor.interactions.inputDidUpdate = { [weak editor] _ in
            if let editor { selections.append(editor.selectedRange) }
        }
        storage.addAttribute(.foregroundColor, value: PlatformColor(0xff0000).ink, range: NSRange(location: 5, length: 4))
        editor.selectAll()
        XCTAssertEqual(PlatformColor.attribute(storage.attribute(.foregroundColor, at: 5, effectiveRange: nil)), .clear)
        XCTAssertFalse(editor.inputView.history.canUndo)
        storage.setAttributedString(NSAttributedString(string: draft.inputText))
        editor.setToEnd()
        XCTAssertEqual(chatTextAttributes(from: storage), draft.attributes)
        XCTAssertEqual(selections, [NSRange(location: 0, length: 9), NSRange(location: 9, length: 0)])
        XCTAssertTrue(editor.inputView.history.canUndo)
    }

    func testNestedReplacementAndLaterExternalChangesReachTheEditor() {
        let interactions = TextView_Interactions()
        let editor = InputEditingSession(size: NSMakeSize(300, 80), interactions: interactions)
        var updates = [String]()
        interactions.inputDidUpdate = { [weak interactions] state in
            updates.append(state.string)
            if state.string == "typed" {
                interactions?.update { _ in
                    Updated_ChatTextInputState(string: "replacement", selectionRange: 2 ..< 6)
                }
            }
        }
        editor.inputView.insertText("typed", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(updates, ["typed", "replacement"])
        XCTAssertEqual(editor.inputView.string, "replacement")
        XCTAssertEqual(editor.inputView.selectedRange(), NSRange(location: 2, length: 4))
        editor.set(ChatTextInputState(inputText: "next", selectionRange: 4 ..< 4, attributes: [.bold(0 ..< 4)]))
        XCTAssertEqual(editor.inputView.string, "next")
        XCTAssertEqual(chatTextAttributes(from: editor.inputView.attributedString()), [.bold(0 ..< 4)])
        XCTAssertEqual(updates, ["typed", "replacement", "next"])
        editor.inputView.history.undo()
        editor.inputView.history.undo()
        XCTAssertEqual(editor.inputView.string, "replacement")
    }

    func testAttachingToAnExistingDraftRestoresContentAndCaretWithoutEditing() {
        let first = InputEditingSession(size: NSMakeSize(300, 80))
        let draft = ChatTextInputState(inputText: "a😀b", selectionRange: 1 ..< 3, attributes: [.bold(1 ..< 3)])
        first.set(draft)
        var updates = 0
        first.interactions.inputDidUpdate = { _ in updates += 1 }
        let editor = InputEditingSession(size: NSMakeSize(300, 80), interactions: first.interactions)
        editor.set(draft)
        XCTAssertEqual(editor.string(), draft.inputText)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 2))
        XCTAssertEqual(chatTextAttributes(from: editor.inputView.attributedString()), draft.attributes)
        XCTAssertFalse(editor.inputView.history.canUndo)

        var moved = draft.textInputState()
        moved.selectionRange = 4 ..< 4
        let second = TextView_Interactions(presentation: moved)
        second.inputDidUpdate = { _ in updates += 1 }
        editor.interactions = second
        XCTAssertEqual(editor.selectedRange, NSRange(location: 4, length: 0))
        XCTAssertEqual(updates, 0)
        first.set(ChatTextInputState(inputText: "elsewhere", selectionRange: 0 ..< 0, attributes: []))
        XCTAssertEqual(editor.string(), draft.inputText)
        XCTAssertEqual(updates, 1)
        editor.interactions = TextView_Interactions()
        XCTAssertTrue(editor.isEmpty)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 0))
        XCTAssertFalse(editor.inputView.history.canUndo)
    }

    func testDraftReadsKeepOverlappingFormattingAcrossNativeStyleAndSelectionChanges() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80))
        let storage = try XCTUnwrap(editor.inputView.textStorage)
        let text = String(repeating: "😀 Cafe\u{301} ", count: 40)
        let end = text.utf16.count
        let draft = ChatTextInputState(inputText: text, selectionRange: 0 ..< 0, attributes: [
            .bold(0 ..< end), .italic(3 ..< end - 1), .spoiler(end - 9 ..< end - 7)
        ])
        storage.setAttributedString(chatInputStateText(draft.inputText, attributes: draft.attributes))
        editor.inputView.setSelectedRange(NSRange(location: end - 9, length: 2))
        let first = editor.inputTextState
        storage.setAttributes([.foregroundColor: PlatformColor(0xff0000).ink], range: NSRange(location: 0, length: end))
        editor.inputView.setSelectedRange(NSRange(location: end, length: 0))
        let second = editor.inputTextState
        XCTAssertEqual(first.selectionRange, end - 9 ..< end - 7)
        XCTAssertEqual(first.attributes, draft.textInputState().attributes)
        XCTAssertEqual(second.selectionRange, end ..< end)
        XCTAssertEqual(second, Updated_ChatTextInputState(string: text))
    }

    func testDraftReadsSeeNativeEditsBeforePublicationAndReturnIndependentSnapshots() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80))
        let storage = try XCTUnwrap(editor.inputView.textStorage)
        XCTAssertTrue(editor.isEmpty)
        let draft = ChatTextInputState(inputText: "e\u{301}😀\ntail", selectionRange: 2 ..< 4, attributes: [
            .animated(2 ..< 4, "😀", 123, nil, nil), .spoiler(5 ..< 9)
        ])
        storage.setAttributedString(chatInputStateText(draft.inputText, attributes: draft.attributes))
        storage.addAttribute(.foregroundColor, value: PlatformColor(0xff0000).ink, range: NSRange(location: 0, length: 2))
        editor.inputView.setSelectedRange(NSRange(location: 2, length: 2))
        XCTAssertTrue(editor.interactions.presentation.string.isEmpty)
        let text = editor.string()
        let state = editor.inputTextState
        XCTAssertFalse(editor.isEmpty)
        XCTAssertEqual(state.selectionRange, draft.selectionRange)
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        XCTAssertTrue(editor.isEmpty)
        XCTAssertEqual(editor.string(), "")
        XCTAssertEqual(Array(text.utf16), Array(draft.inputText.utf16))
        XCTAssertEqual(state.string, draft.inputText)
        XCTAssertEqual(state.attributes, draft.textInputState().attributes)
    }

    func testUpdatePlayPolicyAndEmojiDimmingRefreshesFrameOverlay() throws {
        let editor = InputEditingSession(size: NSMakeSize(300, 80))
        editor.view.emojiFrameProvider = { [weak editor] attribute, _, _ in
            let mode = editor?.interactions.emojiPlayPolicy == .onceEnd ? "once:end=last" : "loop"
            return InputEmojiFrame(key: "k\(attribute.fileId)", mode: mode)
        }
        let draft = ChatTextInputState(inputText: "😀😀", selectionRange: 0 ..< 0, attributes: [
            .animated(0 ..< 2, "😀", 71, nil, nil), .animated(2 ..< 4, "😀", 72, nil, nil)
        ])
        editor.set(draft)
        XCTAssertEqual(editor.view.emojiFileIds, [71, 72])
        XCTAssertEqual(editor.view.emojiFrames.map(\.mode), ["loop", "loop"])

        editor.updatePlayPolicy(.onceEnd)
        XCTAssertEqual(editor.interactions.emojiPlayPolicy, .onceEnd)
        XCTAssertEqual(editor.view.emojiFrames.map(\.mode), ["once:end=last", "once:end=last"])

        editor.view.setEmojiOpacities([1, 0.3])
        XCTAssertEqual(editor.view.containerView.element(id: "71:0")?.style.opacity, 1)
        XCTAssertEqual(editor.view.containerView.element(id: "72:0")?.style.opacity ?? 0, 0.3, accuracy: 0.01)
    }

    func testSwapSuggestionsBuildRowsRegistersFramesTintFitAndLiteMode() throws {
        final class StubSource: FrameSourceProviding {
            var descriptors: [FrameSourceDescriptor] = []
            var released = 0
            func register(_ d: FrameSourceDescriptor, load: @escaping FrameSourceLoader) -> FrameSourceRegistration? {
                descriptors.append(d)
                return FrameSourceRegistration(key: "fs_\(d.contentId.replacingOccurrences(of: "/", with: "_"))") { self.released += 1 }
            }
            func resolve(_ prefix: String, _ resolver: @escaping (String) -> FrameSourceResolved?) {}
            func open(_ key: String) {}
            func frames(_ r: UInt64, key: String, first: Int, count: Int, step: Int, width: Int32, height: Int32) {}
            func close(_ key: String) {}
            func park(_ key: String) {}
            func attach(_ sink: FrameSourceSink?) {}
            func detach(_ sink: FrameSourceSink) {}
        }
        let stub = StubSource()
        let tint = PlatformColor(red: 0, green: 0.5, blue: 1, alpha: 1)
        func makeFile(_ id: Int64, mime: String, attrs: [TelegramMediaFileAttribute]) -> TelegramMediaFile {
            TelegramMediaFile(fileId: EngineMedia.Id(namespace: 0, id: id), partialReference: nil, resource: LocalFileMediaResource(fileId: id), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: mime, size: nil, attributes: attrs, alternativeRepresentations: [])
        }
        let tgs = makeFile(1, mime: "application/x-tgsticker", attrs: [.FileName(fileName: "e.tgs"), .CustomEmoji(isPremium: false, isSingleColor: true, alt: "😀", packReference: nil)])
        let webm = makeFile(2, mime: "video/webm", attrs: [.FileName(fileName: "s.webm"), .Video(duration: 1, size: PixelDimensions(width: 100, height: 50), flags: [], preloadSize: nil, coverTime: nil, videoCodec: nil), .Sticker(displayText: "🎬", packReference: nil, maskData: nil)])
        let webp = makeFile(3, mime: "image/webp", attrs: [.FileName(fileName: "s.webp"), .ImageSize(size: PixelDimensions(width: 60, height: 100)), .Sticker(displayText: "🖼", packReference: nil, maskData: nil)])
        let built = InputSwapSuggestionsPanel.buildRows([tgs, webm, webp, tgs], engine: nil, textColor: tint, still: false, source: stub)
        XCTAssertEqual(built.rows.count, 4)
        XCTAssertEqual(stub.descriptors.map(\.kind), [.lottie, .videoWebm, .stillImage, .lottie])
        let recs: [LoomRecord] = built.rows.compactMap {
            if case let .record(r) = $0 { return r }
            return nil
        }
        XCTAssertEqual(recs.compactMap { $0["id"]?.asString }, ["1", "2", "3", "1.1"])
        XCTAssertEqual(recs.compactMap { $0["m"]?.asString }, ["loop", "loop", "still", "loop"])
        XCTAssertEqual(recs[0]["k"], recs[3]["k"])
        XCTAssertEqual(try XCTUnwrap(recs[0]["c"]?.asString), tint.loomSRGBHex(uppercase: false))
        XCTAssertNil(recs[1]["c"])
        XCTAssertEqual(recs[1]["w"]?.asDouble, 30)
        XCTAssertEqual(recs[1]["h"]?.asDouble, 15)
        XCTAssertEqual(recs[2]["w"]?.asDouble, 18)
        XCTAssertEqual(recs[2]["h"]?.asDouble, 30)
        let lite = InputSwapSuggestionsPanel.buildRows([tgs, webm], engine: nil, textColor: tint, still: true, source: stub)
        let liteModes: [String] = lite.rows.compactMap {
            if case let .record(r) = $0 { return r["m"]?.asString }
            return nil
        }
        XCTAssertEqual(liteModes, ["still", "still"])
    }
}
