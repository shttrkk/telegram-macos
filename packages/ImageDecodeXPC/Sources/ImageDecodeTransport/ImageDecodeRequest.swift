import Foundation
#if canImport(IsolatedBulk)
import IsolatedBulk
#endif
import PlatformServices
import TelegramRust

public struct ImageDecodeRequest {
    public static let maximumEndedSessions = 16
    public static let maximumSlots = 16
    public var options: ImageDecodeOptions
    public var profile: Data?
    public var restrictsFormats: Bool
    public var session: UInt64
    public var endedSessions: [UInt64]
    public var source: Data

    public init(_ source: Data, options: ImageDecodeOptions, restrictsFormats: Bool = ImageDecodeImageIOPolicy.formatsRestricted,
                session: UInt64 = 0, endedSessions: [UInt64] = []) {
        self.source = source
        self.options = options
        profile = options.displayColorSpace?.profile
        self.restrictsFormats = restrictsFormats
        self.session = session
        self.endedSessions = endedSessions
    }

    public init?(_ message: IsolatedMessage) {
        guard let parts = IsolatedBulkMessage(message), Self.hasOnlyBytes(parts), (1 ... ImageDecodeLimits.maximumInputBytes).contains(parts.count),
              let source = Self.source(of: parts) else { return nil }
        self.init(parts, source: source)
    }

    init?(describing message: IsolatedMessage) {
        guard let parts = IsolatedBulkMessage(message) else { return nil }
        self.init(parts, source: Data())
    }

    private init?(_ parts: IsolatedBulkMessage, source: Data) {
        let raw = Array(parts.head), base = parts.head.startIndex
        var packet = TelegramImageWireRequestPacket()
        guard telegram_image_wire_decode_request(0, raw, raw.count, &packet, MemoryLayout<TelegramImageWireRequestPacket>.size) == TELEGRAM_RUST_DONE,
              let format = ImageDecodeFormat(rawValue: Int(packet.request.format)) else { return nil }
        let wire = packet.request, e = packet.ended_sessions, s = packet.slots
        var options = ImageDecodeOptions(maxPixelSize: Int(wire.max_pixel_size), frameIndex: Int(wire.frame_index),
                                         thumbnail: wire.thumbnail != 0, transform: wire.transform != 0,
                                         incremental: wire.incremental != 0, probeOnly: wire.probe_only != 0, format: format)
        (options.opaque, options.gifSession, options.webPSession) = (wire.opaque != 0, wire.gif_session != 0, wire.web_p_session != 0)
        (options.preserveSourceColorSpace, options.preserveSourceBitDepth, restrictsFormats) = (wire.preserve_source_color_space != 0, wire.preserve_source_bit_depth != 0, wire.restricts_formats != 0)
        if wire.has_size != 0 { options.size = CGSize(width: wire.width, height: wire.height) }
        if wire.has_sticker_side != 0 { options.stickerSide = wire.sticker_side }
        options.scale = wire.scale
        if wire.has_background != 0 { options.backgroundRGBA = Array([wire.background.0, wire.background.1, wire.background.2, wire.background.3].prefix(Int(wire.background_count))) }
        if wire.has_foreground != 0 { options.foregroundRGBA = Array([wire.foreground.0, wire.foreground.1, wire.foreground.2, wire.foreground.3].prefix(Int(wire.foreground_count))) }
        if wire.has_profile != 0 { profile = parts.head.subdata(in: base + Int(wire.profile_offset) ..< base + Int(wire.profile_offset + wire.profile_length)) }
        session = wire.session
        endedSessions = wire.ended_session_count == 0 ? [] : Array([e.0, e.1, e.2, e.3, e.4, e.5, e.6, e.7, e.8, e.9, e.10, e.11, e.12, e.13, e.14, e.15].prefix(Int(wire.ended_session_count)))
        if wire.slot_count > 0 {
            options.svgSlots = [s.0, s.1, s.2, s.3, s.4, s.5, s.6, s.7, s.8, s.9, s.10, s.11, s.12, s.13, s.14, s.15].prefix(Int(wire.slot_count)).compactMap { (slot: TelegramImageWireSlot) in
                ImageDecodeSVGSlot(pixels: parts.head[base + Int(slot.offset) ..< base + Int(slot.offset + slot.length)], width: Int(slot.width), height: Int(slot.height), pattern: slot.pattern != 0)
            }
            guard options.svgSlots.count == Int(wire.slot_count) else { return nil }
        }
        (self.options, self.source) = (options, source)
    }

    static func accepts(_ message: IsolatedMessage) -> Bool {
        IsolatedBulkMessage(message).map { hasOnlyBytes($0) && (1 ... ImageDecodeLimits.maximumInputBytes).contains($0.count) } ?? false
    }

    private var wireRequest: TelegramImageWireRequest {
        let bg = options.backgroundRGBA, fg = options.foregroundRGBA, bit: (Bool) -> UInt8 = { $0 ? 1 : 0 }
        let rgba: ([Double]?) -> (Double, Double, Double, Double) = { ($0?.dropFirst(0).first ?? 0, $0?.dropFirst(1).first ?? 0, $0?.dropFirst(2).first ?? 0, $0?.dropFirst(3).first ?? 0) }
        return TelegramImageWireRequest(
            max_pixel_size: Int64(options.maxPixelSize), frame_index: Int64(options.frameIndex),
            width: Double(options.size?.width ?? 0), height: Double(options.size?.height ?? 0),
            sticker_side: options.stickerSide ?? 0, scale: options.scale, background: rgba(bg), foreground: rgba(fg),
            session: session, profile_offset: 0, profile_length: UInt64(profile?.count ?? 0),
            ended_session_count: UInt64(endedSessions.count), slot_count: UInt64(options.svgSlots.count), slot_bytes: UInt64(max(0, options.slotBytes)),
            background_count: UInt32(bg?.count ?? 0), foreground_count: UInt32(fg?.count ?? 0), format: UInt8(options.format.rawValue),
            thumbnail: bit(options.thumbnail), transform: bit(options.transform), incremental: bit(options.incremental), probe_only: bit(options.probeOnly),
            opaque: bit(options.opaque), gif_session: bit(options.gifSession), web_p_session: bit(options.webPSession),
            preserve_source_color_space: bit(options.preserveSourceColorSpace), preserve_source_bit_depth: bit(options.preserveSourceBitDepth),
            restricts_formats: bit(restrictsFormats), has_size: bit(options.size != nil), has_sticker_side: bit(options.stickerSide != nil),
            has_background: bit(bg != nil), has_foreground: bit(fg != nil), has_profile: bit(profile != nil))
    }

    public var hasValidOptions: Bool {
        var wire = wireRequest, none: [UInt8] = []
        return telegram_image_wire_valid_request_options(0, &wire, MemoryLayout<TelegramImageWireRequest>.size, &none, 0) == TELEGRAM_RUST_DONE
    }

    public func validatedColorSpace() -> ImageDecodeColorSpace?? {
        guard hasValidOptions else { return nil }
        return profile.map { ImageDecodeColorSpace.cached(iccData: $0).map { .some($0) } } ?? .some(nil)
    }

    public var message: IsolatedMessage {
        var wire = wireRequest
        let bg = options.backgroundRGBA, fg = options.foregroundRGBA, wireSize = MemoryLayout<TelegramImageWireRequest>.size
        let prefix = 37 + (options.size != nil ? 16 : 0) + (options.stickerSide != nil ? 8 : 0)
        var head = Data(capacity: 96 + (profile?.count ?? 0) + endedSessions.count * 8 + options.slotBytes)
        guard head.appendWire(prefix, { telegram_image_wire_encode_request(1, &wire, wireSize, &$0, prefix) }),
              [bg, fg].allSatisfy({ c in head.appendWire(c.map { 5 + $0.count * 8 } ?? 1) { out in c.map { telegram_image_wire_encode_request(2, $0, $0.count * 8, &out, out.count) } ?? TELEGRAM_RUST_DONE } }),
              head.appendWire(profile != nil ? 5 : 1, { telegram_image_wire_encode_request(3, &wire, wireSize, &$0, $0.count) }) else { return IsolatedMessage(Data()) }
        if let profile { head.append(profile) }
        guard head.appendWire(12 + endedSessions.count * 8, { telegram_image_wire_encode_request_ended(session, endedSessions, endedSessions.count * 8, &$0, $0.count) }),
              head.appendWire(4, { telegram_image_wire_encode_request(4, &wire, wireSize, &$0, 4) }) else { return IsolatedMessage(Data()) }
        for slot in options.svgSlots {
            var wireSlot = TelegramImageWireSlot(width: Int64(slot.width), height: Int64(slot.height), offset: 0, length: UInt64(slot.pixels.count), pattern: slot.pattern ? 1 : 0)
            guard head.appendWire(13, { telegram_image_wire_encode_request(5, &wireSlot, MemoryLayout<TelegramImageWireSlot>.size, &$0, 13) }) else { return IsolatedMessage(Data()) }
            head.append(slot.pixels)
        }
        return IsolatedMessage(head: head, bulk: source)
    }
}
