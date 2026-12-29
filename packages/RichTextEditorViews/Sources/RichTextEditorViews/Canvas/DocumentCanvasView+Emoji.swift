import Colors; import Foundation; import LoomCore; import LoomUI; import PlatformServices
import RichTextEditorCore

@available(macOS 12, *)
extension DocumentCanvasSession {
    func syncEmojiViews() {
        if emojiFrames.isEmpty && !root.containsTextLayout(where: { $0.hasAttachments }) {
            return
        }
        let textColor = editorAppearance.defaultForeground
        let colorHex = textColor.loomSRGBHex(uppercase: false)
        if emojiTextColor != colorHex {
            emojiTextColor = colorHex
            emojiFrames = [:]
        }
        var nextFrames: [String: EditorEmojiFrame] = [:]
        var records: [Value] = []
        root.forEachVisibleTextLayout { layout, _, _, origin in
            guard layout.hasAttachments else { return }
            for item in layout.emojiAttachments() where !layout.isSpoilerHidden(at: item.location) {
                guard let frame = emojiFrames[item.instanceID] ?? emojiFrameProvider?(item.id, textColor) else { continue }
                nextFrames[item.instanceID] = frame
                let box = item.rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -item.renderBoost / 2, dy: -item.renderBoost / 2)
                let fitted: CGRect
                if let dims = frame.aspectSize, dims.width > 0, dims.height > 0 {
                    let scale = min(box.width / dims.width, box.height / dims.height)
                    let w = dims.width * scale, h = dims.height * scale
                    fitted = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
                } else {
                    let side = min(box.width, box.height)
                    fitted = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
                }
                var fields: [String: Value] = [
                    "id": .string(item.instanceID), "k": .string(frame.key), "m": .string(frame.mode),
                    "x": .double(Double(fitted.minX)), "y": .double(Double(fitted.minY)),
                    "w": .double(Double(fitted.width)), "h": .double(Double(fitted.height)),
                ]
                if let tint = frame.tint { fields["c"] = .string(tint) }
                if frame.placeholder { fields["p"] = .bool(true) }
                records.append(.record(fields))
            }
        }
        emojiFrames = nextFrames
        let value = Value.list(records)
        guard value != placedEmojis else { return }
        placedEmojis = value
        guard !records.isEmpty || _emojiOverlay != nil else { return }
        let overlay = emojiOverlay
        if overlay.frame != bounds { overlay.frame = bounds }
        overlay.runtime.set("emojis", value)
        overlay.updateNow()
    }
}
