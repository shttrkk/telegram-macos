import Foundation
import ImageDecodeValidation
import PlatformServices
import TelegramRust

public struct ImageDecodeReply {
    public var width: Int
    public var height: Int
    public var count = 1
    public var orientation = 1
    public var type: String?
    public var properties: [String: Any] = [:]
    public var pixelWidth = 0
    public var pixelHeight = 0
    public var rowBytes = 0
    public var opaque = false
    public var colorSpace: Data?
    public var namedColorSpace: Int?
    public var sourceBitsPerComponent: Int?
    public var pixels: Data?
    var attachments = ImageDecodeAttachments()

    public init(width: Int, height: Int, count: Int = 1, orientation: Int = 1, type: String? = nil, properties: [String: Any] = [:]) {
        self.width = width
        self.height = height
        self.count = count
        self.orientation = min(8, max(1, orientation))
        self.type = type
        self.properties = properties
    }

    public static func described(type: String?, width: Int, height: Int, count: Int = 1, orientation: Int = 1) -> Self {
        let orientation = min(8, max(1, orientation))
        return Self(width: width, height: height, count: count, orientation: orientation, type: type,
                    properties: ["PixelWidth": NSNumber(value: width), "PixelHeight": NSNumber(value: height), "Orientation": NSNumber(value: orientation)])
    }

    public func withPixels(_ pixels: Data, width: Int, height: Int, rowBytes: Int? = nil, opaque: Bool = false, preserveSourceColorSpace: Bool = false) -> Self {
        var reply = self
        (reply.pixelWidth, reply.pixelHeight, reply.rowBytes) = (width, height, rowBytes ?? width * 4)
        reply.pixels = pixels
        reply.opaque = opaque
        reply.namedColorSpace = preserveSourceColorSpace ? ImageDecodeNamedColorSpace.sRGB.rawValue : nil
        return reply
    }

    public static func swapRedAndBlue(_ pixels: Data) -> Data {
        var bytes = [UInt8](pixels)
        for index in stride(from: 0, to: bytes.count - bytes.count % 4, by: 4) { bytes.swapAt(index, index + 2) }
        return Data(bytes)
    }

    public init?(_ message: IsolatedMessage) {
        guard let (head, attachments) = ImageDecodeAttachments.read(message) else { return nil }
        let raw = Array(head), base = head.startIndex
        var header = TelegramImageWireReplyHeader()
        guard telegram_image_wire_decode_reply(0, raw, raw.count, &header, MemoryLayout<TelegramImageWireReplyHeader>.size) == TELEGRAM_RUST_DONE else { return nil }
        (width, height, count, orientation) = (Int(header.width), Int(header.height), Int(header.count), Int(header.orientation))
        (pixelWidth, pixelHeight, rowBytes, opaque) = (Int(header.pixel_width), Int(header.pixel_height), Int(header.row_bytes), header.opaque != 0)
        if header.has_type != 0 { type = String(decoding: raw[Int(header.type_offset) ..< Int(header.type_offset + header.type_length)], as: UTF8.self) }
        if header.has_color_space != 0 { colorSpace = head.subdata(in: base + Int(header.color_space_offset) ..< base + Int(header.color_space_offset + header.color_space_length)) }
        if header.has_named_color_space != 0 { namedColorSpace = Int(header.named_color_space) }
        if header.has_source_bits_per_component != 0 { sourceBitsPerComponent = Int(header.source_bits_per_component) }
        var cursor = Int(header.properties_offset)
        properties = readValidatedProperty(raw, at: &cursor) as? [String: Any] ?? [:]
        self.attachments = attachments
    }

    var pixelCount: Int? { pixels?.count ?? attachments.count }
    func copyPixels() -> Data? { pixels ?? attachments.copyPixels() }

    public var message: IsolatedMessage {
        var input: [UInt8] = [], head = Data()
        input.reserveCapacity(128 + (colorSpace?.count ?? 0))
        for value in [width, height, count, orientation, pixelWidth, pixelHeight, rowBytes] { input.putLE(Int64(value)) }
        input.append(contentsOf: [opaque, type != nil, colorSpace != nil, namedColorSpace != nil, sourceBitsPerComponent != nil].map { $0 ? 1 : 0 })
        if let type { input.putSized(type.utf8) }
        if let colorSpace { input.putSized(colorSpace) }
        for value in [namedColorSpace, sourceBitsPerComponent].compactMap({ $0 }) { input.putLE(Int64(value)) }
        packProperty(properties, into: &input)
        guard head.appendWire(input.count, { telegram_image_wire_encode_reply(0, input, input.count, &$0, $0.count) }) else { return IsolatedMessage(Data()) }
        return attachments.message(head: head, pixels: pixels)
    }

    func answers(_ request: ImageDecodeRequest) -> Bool {
        if let type = request.options.format.pluginImageType {
            guard self.type == type, count == 1, max(width, height) <= ImageDecodeLimits.maximumPluginImageSide else { return false }
        }
        return ImageDecodeLayout(self, options: request.options, profile: request.profile, expectsPixels: request.options.expectsPixels) != nil
    }
}

private extension NSNumber {
    #if canImport(CoreGraphics)
    var isBoolean: Bool { CFGetTypeID(self) == CFBooleanGetTypeID() }
    var isFloatingPoint: Bool { CFNumberIsFloatType(self) }
    #else
    private var encoding: String { String(cString: objCType) }
    var isBoolean: Bool { ["c", "B"].contains(encoding) }
    var isFloatingPoint: Bool { ["f", "d"].contains(encoding) }
    #endif
}

private func packProperty(_ value: Any, into out: inout [UInt8]) {
    switch value {
    case let string as String: out.putSized(string.utf8, tag: 3)
    case let number as NSNumber where number.isBoolean: out.append(contentsOf: [0, number.boolValue ? 1 : 0])
    case let number as NSNumber where number.isFloatingPoint || number.doubleValue >= 0x1p63: out.putLE(number.doubleValue.bitPattern, tag: 2)
    case let number as NSNumber: out.putLE(number.int64Value, tag: 1)
    case let fields as [String: Any]:
        out.putLE(UInt32(fields.count), tag: 4)
        for (key, item) in fields {
            out.putSized(key.utf8)
            packProperty(item, into: &out)
        }
    default:
        let items = value as? [Any] ?? []
        out.putLE(UInt32(items.count), tag: 5)
        for item in items { packProperty(item, into: &out) }
    }
}

private func readValidatedProperty(_ raw: [UInt8], at cursor: inout Int) -> Any {
    func word(_ bytes: Int) -> UInt64 {
        cursor += bytes
        return raw[cursor - bytes ..< cursor].reduce(0) { $0 << 8 | UInt64($1) }
    }
    func string() -> String {
        let count = Int(word(4))
        cursor += count
        return String(decoding: raw[cursor - count ..< cursor], as: UTF8.self)
    }
    switch word(1) {
    case 0: return NSNumber(value: word(1) == 1)
    case 1: return NSNumber(value: Int64(bitPattern: word(8)))
    case 2: return NSNumber(value: Double(bitPattern: word(8)))
    case 3: return string()
    case 4: return Dictionary(uniqueKeysWithValues: (0 ..< Int(word(4))).map { _ in (string(), readValidatedProperty(raw, at: &cursor)) })
    default: return (0 ..< Int(word(4))).map { _ in readValidatedProperty(raw, at: &cursor) }
    }
}

extension IsolatedWriter {
    mutating func put(property value: Any) {
        var input: [UInt8] = [], out = Data()
        packProperty(value, into: &input)
        if out.appendWire(input.count, { telegram_image_wire_encode_reply(1, input, input.count, &$0, $0.count) }) { append(out) }
    }
}

extension Data {
    mutating func appendWire(_ count: Int, _ fill: (inout [UInt8]) -> UInt32) -> Bool {
        var out = [UInt8](repeating: 0, count: count)
        guard fill(&out) == TELEGRAM_RUST_DONE else { return false }
        append(contentsOf: out)
        return true
    }
}

private extension Array where Element == UInt8 {
    mutating func putLE<Word: FixedWidthInteger>(_ value: Word, tag: UInt8? = nil) {
        if let tag { append(tag) }
        for index in 0 ..< MemoryLayout<Word>.size { append(UInt8(truncatingIfNeeded: value.littleEndian >> (index * 8))) }
    }
    mutating func putSized<Bytes: Collection>(_ bytes: Bytes, tag: UInt8? = nil) where Bytes.Element == UInt8 {
        putLE(UInt32(bytes.count), tag: tag)
        append(contentsOf: bytes)
    }
}
