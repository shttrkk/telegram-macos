import Foundation
import LoomCore
import LoomNavigation
import LoomUI
import PlatformServices
import XCTest
import RichTextEditorCore
import struct RichTextEditorCore.Document
@testable import RichTextEditorViews

@available(macOS 12, *)
final class EmojiTests: AppKitTestCase {
    func testEmojiLayoutReusesFramesTracksTypingAndSkipsNoopUpdates() throws {
        let view = DocumentCanvasSession()
        var attributes = CharacterAttributes()
        attributes.emoji = EmojiRef(id: "123", instanceID: "first", altText: "👋")
        var created = 0
        view.emojiFrameProvider = { id, _ in
            created += 1
            return EditorEmojiFrame(key: "k_\(id)", mode: "loop", tint: "#112233")
        }
        view.setParagraphs([ParagraphBlock(id: BlockID("p"), runs: [TextRun(text: "\u{FFFC}", attributes: attributes)])], width: 320)
        view.frame = NSMakeRect(0, 0, 320, 120)
        view.layoutSubtreeIfNeeded()
        let firstElement = try XCTUnwrap(view.emojiOverlay.element(id: "first"))
        let initial = view.emojiOverlay.rect(of: firstElement)
        XCTAssertEqual(firstElement.style.image, "frames:k_123:loop")
        let changeCount = view.emojiOverlay.runtime.changeCount
        view.syncEmojiViews()
        XCTAssertEqual(view.emojiOverlay.runtime.changeCount, changeCount)
        view.setCaret(global: view.boxes[0].textStart)
        view.commitText("Hello ")
        view.layoutSubtreeIfNeeded()
        let shifted = try XCTUnwrap(view.emojiOverlay.element(id: "first"))
        XCTAssertGreaterThan(view.emojiOverlay.rect(of: shifted).minX, initial.minX)
        XCTAssertEqual(created, 1)
    }

    func testEmojiOverlayPassesThroughHitsAndKeepsSelectionAndDeletesCleanly() throws {
        let frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        let direct = RichTextEditorView(frame: frame)
        let plain = RichTextEditorView(frame: frame)
        var released = 0
        direct.canvas.emojiFrameProvider = { id, _ in
            let reg = FrameSourceRegistration(key: "k_\(id)") { released += 1 }
            return EditorEmojiFrame(registration: reg, mode: "loop")
        }
        var attributes = CharacterAttributes()
        attributes.emoji = EmojiRef(id: "123", instanceID: "emoji", altText: "👋")
        let paragraph = ParagraphBlock(id: BlockID("p"), runs: [TextRun(text: "Hello "), TextRun(text: "\u{FFFC}", attributes: attributes)])
        for editor in [direct, plain] {
            editor.document = Document(blocks: [.paragraph(paragraph)])
            editor.view.layoutSubtreeIfNeeded()
            editor.selectAll()
        }

        let emojiElement = try XCTUnwrap(direct.canvas.emojiOverlay.element(id: "emoji"))
        XCTAssertFalse(direct.canvas.emojiOverlay.rect(of: emojiElement).isEmpty)
        XCTAssertEqual(emojiElement.style.image, "frames:k_123:loop")
        XCTAssertTrue(direct.canvas.emojiOverlay.passesThroughUnpainted)
        XCTAssertEqual(direct.canvas.view.accessibilitySelectedText(), plain.canvas.view.accessibilitySelectedText())
        XCTAssertEqual(direct.canvas.view.accessibilitySelectedTextRange(), plain.canvas.view.accessibilitySelectedTextRange())
        XCTAssertEqual(released, 0)
        direct.canvas.commitText("Hello")
        direct.view.layoutSubtreeIfNeeded()
        XCTAssertNil(direct.canvas.emojiOverlay.element(id: "emoji"))
        XCTAssertEqual(released, 1)
    }

    func testEmojiInsideHiddenSpoilerIsOmittedUntilRevealed() throws {
        let view = DocumentCanvasSession()
        view.emojiFrameProvider = { id, _ in EditorEmojiFrame(key: "k_\(id)", mode: "loop") }
        var spoilerEmoji = CharacterAttributes()
        spoilerEmoji.spoiler = true
        spoilerEmoji.emoji = EmojiRef(id: "42", instanceID: "hidden-e", altText: "🔥")
        view.setParagraphs([ParagraphBlock(id: BlockID("p"), runs: [TextRun(text: "\u{FFFC}", attributes: spoilerEmoji)])], width: 320)
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 120)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.emojiFrames.isEmpty)
        view.setCaret(global: view.boxes[0].textStart)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.emojiFrames.count, 1)
        XCTAssertNotNil(view.emojiOverlay.element(id: "hidden-e"))
    }

    func testForwardMapProducesAttachment() {
        let mapper = AttributedStringMapper()
        var ca = CharacterAttributes()
        ca.emoji = EmojiRef(id: "e1", instanceID: "i1", altText: "😀")
        let dict = mapper.attributes(for: ca, style: .body)
        XCTAssertEqual(EmojiTextAttachment.attribute(dict[.attachment])?.ref.id, "e1")
    }

    func testReadBackRecoversRef() {
        let mapper = AttributedStringMapper()
        let dict: [NSAttributedString.Key: Any] = [
            .attachment: EmojiTextAttachment(ref: EmojiRef(id: "e1", instanceID: "i1"), scale: 1.0).attribute
        ]
        XCTAssertEqual(mapper.characterAttributes(from: dict).emoji?.id, "e1")
    }

    func testInsertEmojiPlacesSingleObjectReplacementChar() {
        let view = RichTextEditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        view.document = Document(blocks: [.paragraph(ParagraphBlock(id: .generate(), runs: [TextRun(text: "hi")]))])
        view.view.layoutSubtreeIfNeeded()
        view.makeEditorFirstResponder()
        view.canvas.emojiFrameProvider = { id, _ in EditorEmojiFrame(key: "k_\(id)", mode: "loop") }
        view.selectAll()
        view.canvas.insertEmoji(id: "e1", altText: "😀")
        guard case let .paragraph(p) = view.document.blocks[0] else { return XCTFail("expected paragraph") }
        let emojiRuns = p.runs.filter { $0.attributes.emoji != nil }
        XCTAssertEqual(emojiRuns.count, 1)
        XCTAssertEqual(emojiRuns.first?.text, "\u{FFFC}")
    }

    func testCopyAndPasteCustomEmojiRendersBothEmojiViewsIndependently() throws {
        let editor = RichTextEditorView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        editor.canvas.emojiFrameProvider = { id, _ in EditorEmojiFrame(key: "k_\(id)", mode: "loop") }
        var attrs = CharacterAttributes()
        attrs.emoji = EmojiRef(id: "heart-id", instanceID: "orig-inst", altText: "❤️")
        let p = ParagraphBlock(id: BlockID("p1"), runs: [
            TextRun(text: "Hi "),
            TextRun(text: "\u{FFFC}", attributes: attrs)
        ])
        editor.document = Document(blocks: [.paragraph(p)])
        editor.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(editor.canvas.emojiFrames.count, 1)

        editor.selectAll()
        let copied = editor.canvas.selectedFragment()
        let endPos = editor.canvas.boxes[0].textStart + editor.canvas.boxes[0].textLength
        editor.canvas.setCaret(global: endPos)
        editor.canvas.insertFragment(copied)
        editor.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(editor.canvas.emojiFrames.count, 2)
        let frames = editor.canvas.emojiFrames.keys.compactMap { editor.canvas.emojiOverlay.element(id: $0) }.map { editor.canvas.emojiOverlay.rect(of: $0) }
        XCTAssertEqual(frames.count, 2)
        guard frames.count == 2 else { return }
        XCTAssertNotEqual(frames[0].minX, frames[1].minX)
    }
}
