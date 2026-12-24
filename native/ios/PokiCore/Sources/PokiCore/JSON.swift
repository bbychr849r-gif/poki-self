import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// A JSON value: what MCP messages, relay frames and WebDriverAgent answers are made of.
public enum JSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    public subscript(key: String) -> JSON? {
        if case .object(let object) = self { return object[key] }
        return nil
    }
    public subscript(index: Int) -> JSON? {
        if case .array(let array) = self, array.indices.contains(index) { return array[index] }
        return nil
    }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var double: Double? {
        switch self {
        case .number(let n): return n
        case .string(let s): return Double(s)
        default: return nil
        }
    }
    public var int: Int? { double.flatMap { Int(exactly: $0.rounded(.towardZero)) } }
    public var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .number(let n): return n != 0
        case .string(let s): return s == "1" || s == "true"
        default: return nil
        }
    }
    public var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSON]? { if case .object(let o) = self { return o }; return nil }
    public var isNull: Bool { self == .null }

    /// A string, number or bool as text; nil for the rest.
    public var text: String? {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(arrayLiteral elements: JSON...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    public init(nilLiteral: ()) { self = .null }
}

extension JSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let b = try? container.decode(Bool.self) { self = .bool(b) }
        else if let n = try? container.decode(Double.self) { self = .number(n) }
        else if let s = try? container.decode(String.self) { self = .string(s) }
        else if let a = try? container.decode([JSON].self) { self = .array(a) }
        else { self = .object(try container.decode([String: JSON].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .number(let n):
            if n == n.rounded() && abs(n) < 1e15 { try container.encode(Int64(n)) } else { try container.encode(n) }
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

extension JSON {
    public static func parse(_ data: Data) throws -> JSON {
        let raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try fromFoundation(raw)
    }

    public static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

    private static func fromFoundation(_ value: Any) throws -> JSON {
        if value is NSNull { return .null }
        if let s = value as? String { return .string(s) }
        #if canImport(CoreFoundation)
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        }
        #else
        if let b = value as? Bool { return .bool(b) }
        if let i = value as? Int { return .number(Double(i)) }
        if let i = value as? Int64 { return .number(Double(i)) }
        if let d = value as? Double { return .number(d) }
        if let n = value as? NSNumber { return .number(n.doubleValue) }
        #endif
        if let arr = value as? [Any] {
            var out: [JSON] = []
            out.reserveCapacity(arr.count)
            for item in arr { out.append(try fromFoundation(item)) }
            return .array(out)
        }
        if let dict = value as? [String: Any] {
            var out: [String: JSON] = Dictionary(minimumCapacity: dict.count)
            for (k, v) in dict { out[k] = try fromFoundation(v) }
            return .object(out)
        }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unsupported JSON value"))
    }

    public func data() -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(128)
        if !writeUTF8(into: &bytes) {
            return Data("null".utf8)
        }
        return Data(bytes)
    }

    public func serialized() -> String { String(decoding: data(), as: UTF8.self) }

    @discardableResult
    private func writeUTF8(into out: inout [UInt8]) -> Bool {
        switch self {
        case .null:
            out.append(contentsOf: [0x6E, 0x75, 0x6C, 0x6C]) // null
            return true
        case .bool(let b):
            if b {
                out.append(contentsOf: [0x74, 0x72, 0x75, 0x65]) // true
            } else {
                out.append(contentsOf: [0x66, 0x61, 0x6C, 0x73, 0x65]) // false
            }
            return true
        case .number(let n):
            guard n.isFinite else { return false }
            if n == n.rounded() && abs(n) < 1e15 {
                out.append(contentsOf: String(Int64(n)).utf8)
            } else {
                out.append(contentsOf: String(n).utf8)
            }
            return true
        case .string(let s):
            Self.writeEscapedString(s, into: &out)
            return true
        case .array(let arr):
            out.append(0x5B) // [
            for (idx, item) in arr.enumerated() {
                if idx > 0 { out.append(0x2C) } // ,
                guard item.writeUTF8(into: &out) else { return false }
            }
            out.append(0x5D) // ]
            return true
        case .object(let obj):
            out.append(0x7B) // {
            let keys = obj.keys.sorted()
            for (idx, k) in keys.enumerated() {
                if idx > 0 { out.append(0x2C) } // ,
                Self.writeEscapedString(k, into: &out)
                out.append(0x3A) // :
                guard obj[k]!.writeUTF8(into: &out) else { return false }
            }
            out.append(0x7D) // }
            return true
        }
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    private static func writeEscapedString(_ s: String, into out: inout [UInt8]) {
        out.append(0x22) // "
        let utf8 = s.utf8
        let count = utf8.count
        if count > 0 {
            out.reserveCapacity(out.count + count + 1)
            let fast = s.utf8.withContiguousStorageIfAvailable { buf -> Bool in
                var chunkStart = 0
                let n = buf.count
                for i in 0..<n {
                    let b = buf[i]
                    if b >= 0x20 && b != 0x22 && b != 0x5C { continue }
                    if i > chunkStart {
                        out.append(contentsOf: buf[chunkStart..<i])
                    }
                    Self.appendEscapedByte(b, into: &out)
                    chunkStart = i + 1
                }
                if chunkStart < n {
                    out.append(contentsOf: buf[chunkStart..<n])
                }
                return true
            }
            if fast != true {
                for b in utf8 {
                    if b >= 0x20 && b != 0x22 && b != 0x5C {
                        out.append(b)
                    } else {
                        Self.appendEscapedByte(b, into: &out)
                    }
                }
            }
        }
        out.append(0x22) // "
    }

    @inline(__always)
    private static func appendEscapedByte(_ b: UInt8, into out: inout [UInt8]) {
        switch b {
        case 0x22: out.append(contentsOf: [0x5C, 0x22]) // \"
        case 0x5C: out.append(contentsOf: [0x5C, 0x5C]) // \\
        case 0x08: out.append(contentsOf: [0x5C, 0x62]) // \b
        case 0x0C: out.append(contentsOf: [0x5C, 0x66]) // \f
        case 0x0A: out.append(contentsOf: [0x5C, 0x6E]) // \n
        case 0x0D: out.append(contentsOf: [0x5C, 0x72]) // \r
        case 0x09: out.append(contentsOf: [0x5C, 0x74]) // \t
        default:
            out.append(contentsOf: [0x5C, 0x75, 0x30, 0x30, hexDigits[Int(b >> 4)], hexDigits[Int(b & 0x0F)]])
        }
    }
}
