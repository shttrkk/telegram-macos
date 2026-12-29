import ColorPalette
import Foundation
import LoomCore
import PlatformServices
import LoomUI

public struct InputEmojiFrame {
    public let key: String
    public let mode: String
    public let tint: String?
    public let placeholder: Bool
    public let dimensions: CGSize?
    public let registration: FrameSourceRegistration?

    public init(key: String, mode: String, tint: String? = nil, placeholder: Bool = false,
                dimensions: CGSize? = nil, registration: FrameSourceRegistration? = nil) {
        (self.key, self.mode, self.tint, self.placeholder, self.dimensions, self.registration) = (key, mode, tint, placeholder, dimensions, registration)
    }
}

final class EditableEditorNativeMount: LoomHostedControl, LoomHostFramedControl {}

final class EditableEmojiOverlay {
    private struct Entry {
        let fileId: Int64
        let hasFile: Bool
        let color: PlatformColor?
        let theme: InputViewTheme
        let emoji: InputEmojiFrame
        var frame: CGRect
        var mediaFrame: CGRect
    }

    var emojiFrameProvider: ((TextInputTextCustomEmojiAttribute, CGSize, InputViewTheme) -> InputEmojiFrame?)?

    let documentView: LoomView
    private let presentation: EditableInputEmojiPresentation
    private var entries: [String: Entry] = [:]
    private var entryOrder: [String] = []
    private var opacities: [Float] = []
    private var lastViewport: CGRect = .zero
    private var lastEmojis: [Value] = []

    var emojiFrames: [(key: String, frame: CGRect, mediaFrame: CGRect, mode: String)] {
        entryOrder.compactMap { key in
            entries[key].map { ($0.emoji.key, $0.frame, $0.mediaFrame, $0.emoji.mode) }
        }
    }

    var emojiFileIds: [Int64] {
        entryOrder.compactMap { entries[$0]?.fileId }
    }

    func setOpacities(_ values: [Float]) {
        guard opacities != values else { return }
        opacities = values
        pushEmojis()
    }

    init(editorMount: LoomHostFramedControl) {
        let document = EditableInputEmojiPresentation.document ?? Document(nodes: [Node(kind: .spacer)])
        documentView = LoomView(document: document, trust: .app, rendersInitially: false)
        documentView.acceptsFocus = false
        documentView.passesThroughUnpainted = true
        documentView.backgroundToken = "clear"
        documentView.contentLayer.zPosition = 1
        documentView.clipsEditor(true)
        presentation = EditableInputEmojiPresentation(view: documentView)
        documentView.media = { element, _ in
            element.style.image == "editableTextKit" ? editorMount : nil
        }
    }

    func invalidate() {
        entries.removeAll()
        entryOrder.removeAll()
        lastEmojis.removeAll()
    }

    func place(at frame: CGRect, curve: LoomCurve? = nil) {
        guard lastViewport != frame else { return }
        lastViewport = frame
        documentView.set("textViewport", .list([.double(frame.minX), .double(frame.minY),
                                                .double(frame.width), .double(frame.height)]))
        documentView.updateNow()
    }

    func update(emojiRects: [(CGRect, TextInputTextCustomEmojiAttribute)], theme: InputViewTheme) {
        let placements = emojiRects.isEmpty ? [] : presentation.placements(emojiRects)
        var nextEntries: [String: Entry] = [:]
        var nextOrder: [String] = []

        for placement in placements {
            let attribute = emojiRects[placement.sourceIndex].1
            let hasFile = attribute.file != nil
            let entry: Entry
            if var existing = entries[placement.key], existing.fileId == attribute.fileId,
               existing.hasFile == hasFile, existing.color == attribute.color, existing.theme == theme {
                existing.frame = placement.frame
                existing.mediaFrame = Self.fittedFrame(dimensions: existing.emoji.dimensions, in: placement.frame, mediaSize: placement.mediaSize)
                entry = existing
            } else if let created = emojiFrameProvider?(attribute, placement.mediaSize, theme) {
                let fitted = Self.fittedFrame(dimensions: created.dimensions, in: placement.frame, mediaSize: placement.mediaSize)
                entry = Entry(fileId: attribute.fileId, hasFile: hasFile, color: attribute.color, theme: theme, emoji: created, frame: placement.frame, mediaFrame: fitted)
            } else {
                continue
            }
            nextEntries[placement.key] = entry
            nextOrder.append(placement.key)
        }

        let oldEntries = entries
        entries = nextEntries
        entryOrder = nextOrder
        pushEmojis()
        withExtendedLifetime(oldEntries) {}
    }

    private func pushEmojis() {
        var nextValues: [Value] = []
        nextValues.reserveCapacity(entryOrder.count)
        for (index, key) in entryOrder.enumerated() {
            guard let entry = entries[key] else { continue }
            var fields: [String: Value] = [
                "id": .string(key), "k": .string(entry.emoji.key), "m": .string(entry.emoji.mode),
                "x": .double(entry.mediaFrame.minX), "y": .double(entry.mediaFrame.minY),
                "w": .double(entry.mediaFrame.width), "h": .double(entry.mediaFrame.height),
            ]
            if let tint = entry.emoji.tint { fields["c"] = .string(tint) }
            if entry.emoji.placeholder { fields["p"] = .bool(true) }
            if index < opacities.count, opacities[index] != 1 { fields["o"] = .double(Double(opacities[index])) }
            nextValues.append(.record(fields))
        }
        guard lastEmojis != nextValues else { return }
        lastEmojis = nextValues
        documentView.set("emojis", .list(nextValues))
        documentView.updateNow()
    }

    private static func fittedFrame(dimensions: CGSize?, in rect: CGRect, mediaSize: CGSize) -> CGRect {
        let target: CGSize = if let dims = dimensions, dims.width > 0, dims.height > 0 {
            dims.aspectFitted(mediaSize)
        } else {
            CGSize(width: min(mediaSize.width, mediaSize.height), height: min(mediaSize.width, mediaSize.height))
        }
        return CGRect(x: rect.minX + ((rect.width - target.width) / 2).rounded(),
                      y: rect.minY + ((rect.height - target.height) / 2).rounded(),
                      width: target.width, height: target.height)
    }
}
