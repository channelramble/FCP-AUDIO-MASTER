import Foundation

/// A property-list value that keeps keyed-archiver UID references intact.
/// Foundation's own property-list API cannot create UID objects, and Final Cut's
/// clipboard format is a keyed archive, so the helper reads and writes it directly.
indirect enum Plist: Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case real(Double)
    case date(Double)
    case data(Data)
    case string(String)
    case uid(Int)
    case array([Plist])
    case set([Plist])
    case dict([String: Plist])

    var string: String? { if case .string(let v) = self { return v }; return nil }
    var int: Int64? { if case .int(let v) = self { return v }; return nil }
    var data: Data? { if case .data(let v) = self { return v }; return nil }
    var uid: Int? { if case .uid(let v) = self { return v }; return nil }
    var dict: [String: Plist]? { if case .dict(let v) = self { return v }; return nil }
    var bool: Bool? { if case .bool(let v) = self { return v }; return nil }
    var number: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .real(let v): return v
        default: return nil
        }
    }
    var list: [Plist]? {
        switch self {
        case .array(let v), .set(let v): return v
        default: return nil
        }
    }
}

struct PlistError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum BinaryPlist {
    // MARK: Reading

    static func read(_ data: Data) throws -> Plist {
        let bytes = [UInt8](data)
        guard bytes.count >= 40, Array(bytes[0..<6]) == Array("bplist".utf8) else {
            throw PlistError("Not a binary property list.")
        }
        let trailer = bytes.count - 32
        let offsetSize = Int(bytes[trailer + 6])
        let refSize = Int(bytes[trailer + 7])
        func be(_ at: Int, _ size: Int) throws -> Int {
            guard size > 0, size <= 8, at >= 0, at + size <= bytes.count else { throw PlistError("Property list is truncated.") }
            var value: UInt64 = 0
            for i in 0..<size { value = value << 8 | UInt64(bytes[at + i]) }
            guard value <= UInt64(Int.max) else { throw PlistError("Property list value is out of range.") }
            return Int(value)
        }
        let count = try be(trailer + 8, 8)
        let top = try be(trailer + 16, 8)
        let table = try be(trailer + 24, 8)
        guard count > 0, top < count, offsetSize > 0, refSize > 0, table + count * offsetSize <= trailer else {
            throw PlistError("Property list trailer is invalid.")
        }

        var cache = [Int: Plist]()
        var active = Set<Int>()

        func object(_ index: Int) throws -> Plist {
            if let done = cache[index] { return done }
            guard index >= 0, index < count else { throw PlistError("Property list reference is out of range.") }
            guard active.insert(index).inserted else { throw PlistError("Property list contains a cycle.") }
            defer { active.remove(index) }
            var at = try be(table + index * offsetSize, offsetSize)
            guard at < trailer else { throw PlistError("Property list offset is out of range.") }
            let marker = bytes[at]
            let kind = marker >> 4
            var info = Int(marker & 0x0F)
            at += 1

            func length() throws {
                guard info == 0x0F else { return }
                guard at < trailer, bytes[at] >> 4 == 0x1 else { throw PlistError("Property list length is invalid.") }
                let size = 1 << Int(bytes[at] & 0x0F)
                info = try be(at + 1, size)
                at += 1 + size
            }
            func need(_ size: Int) throws {
                guard size >= 0, at + size <= trailer else { throw PlistError("Property list is truncated.") }
            }

            let value: Plist
            switch kind {
            case 0x0:
                switch info {
                case 0x8: value = .bool(false)
                case 0x9: value = .bool(true)
                default: value = .null
                }
            case 0x1:
                let size = 1 << info
                try need(size)
                if size <= 8 {
                    var raw: UInt64 = 0
                    for i in 0..<size { raw = raw << 8 | UInt64(bytes[at + i]) }
                    value = .int(size == 8 ? Int64(bitPattern: raw) : Int64(raw))
                } else {
                    var raw: UInt64 = 0
                    for i in (size - 8)..<size { raw = raw << 8 | UInt64(bytes[at + i]) }
                    value = .int(Int64(bitPattern: raw))
                }
            case 0x2:
                let size = 1 << info
                try need(size)
                var raw: UInt64 = 0
                for i in 0..<size { raw = raw << 8 | UInt64(bytes[at + i]) }
                value = .real(size == 4 ? Double(Float(bitPattern: UInt32(raw))) : Double(bitPattern: raw))
            case 0x3:
                try need(8)
                var raw: UInt64 = 0
                for i in 0..<8 { raw = raw << 8 | UInt64(bytes[at + i]) }
                value = .date(Double(bitPattern: raw))
            case 0x4:
                try length(); try need(info)
                value = .data(Data(bytes[at..<(at + info)]))
            case 0x5:
                try length(); try need(info)
                value = .string(String(decoding: bytes[at..<(at + info)], as: UTF8.self))
            case 0x6:
                try length(); try need(info * 2)
                var units = [UInt16](); units.reserveCapacity(info)
                for i in 0..<info { units.append(UInt16(bytes[at + i * 2]) << 8 | UInt16(bytes[at + i * 2 + 1])) }
                value = .string(String(decoding: units, as: UTF16.self))
            case 0x7:
                try length(); try need(info)
                value = .string(String(decoding: bytes[at..<(at + info)], as: UTF8.self))
            case 0x8:
                value = .uid(try be(at, info + 1))
            case 0xA, 0xC:
                try length(); try need(info * refSize)
                var items = [Plist](); items.reserveCapacity(info)
                for i in 0..<info { items.append(try object(try be(at + i * refSize, refSize))) }
                value = kind == 0xA ? .array(items) : .set(items)
            case 0xD:
                try length(); try need(info * refSize * 2)
                var items = [String: Plist](minimumCapacity: info)
                for i in 0..<info {
                    guard case .string(let key) = try object(try be(at + i * refSize, refSize)) else {
                        throw PlistError("Property list dictionary key is not a string.")
                    }
                    items[key] = try object(try be(at + (info + i) * refSize, refSize))
                }
                value = .dict(items)
            default:
                throw PlistError("Property list contains an unknown object type.")
            }
            cache[index] = value
            return value
        }
        return try object(top)
    }

    // MARK: Writing

    static func write(_ root: Plist) -> Data {
        // Flatten depth-first. Scalars are not shared, which keeps the writer simple.
        var objects = [[UInt8]]()

        func int(_ value: UInt64, _ size: Int) -> [UInt8] {
            (0..<size).map { UInt8(truncatingIfNeeded: value >> UInt64((size - 1 - $0) * 8)) }
        }
        func intObject(_ value: Int64) -> [UInt8] {
            if value < 0 { return [0x13] + int(UInt64(bitPattern: value), 8) }
            if value <= 0xFF { return [0x10] + int(UInt64(value), 1) }
            if value <= 0xFFFF { return [0x11] + int(UInt64(value), 2) }
            if value <= 0xFFFF_FFFF { return [0x12] + int(UInt64(value), 4) }
            return [0x13] + int(UInt64(value), 8)
        }
        func header(_ kind: UInt8, _ count: Int) -> [UInt8] {
            count < 15 ? [kind << 4 | UInt8(count)] : [kind << 4 | 0x0F] + intObject(Int64(count))
        }

        // First pass assigns indexes so containers can refer to children.
        indirect enum Node { case leaf([UInt8]); case list(UInt8, [Int]); case map([Int], [Int]) }
        var nodes = [Node]()
        func add(_ value: Plist) -> Int {
            let index = nodes.count
            nodes.append(.leaf([]))
            switch value {
            case .null: nodes[index] = .leaf([0x00])
            case .bool(let v): nodes[index] = .leaf([v ? 0x09 : 0x08])
            case .int(let v): nodes[index] = .leaf(intObject(v))
            case .real(let v): nodes[index] = .leaf([0x23] + int(v.bitPattern, 8))
            case .date(let v): nodes[index] = .leaf([0x33] + int(v.bitPattern, 8))
            case .data(let v): nodes[index] = .leaf(header(0x4, v.count) + [UInt8](v))
            case .string(let v):
                if v.utf8.allSatisfy({ $0 < 0x80 }) {
                    nodes[index] = .leaf(header(0x5, v.utf8.count) + [UInt8](v.utf8))
                } else {
                    let units = Array(v.utf16)
                    nodes[index] = .leaf(header(0x6, units.count) + units.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
                }
            case .uid(let v):
                let size = v <= 0xFF ? 1 : v <= 0xFFFF ? 2 : 4
                nodes[index] = .leaf([0x80 | UInt8(size - 1)] + int(UInt64(v), size))
            case .array(let v): nodes[index] = .list(0xA, v.map(add))
            case .set(let v): nodes[index] = .list(0xC, v.map(add))
            case .dict(let v):
                let keys = v.keys.sorted()
                let keyRefs = keys.map { add(.string($0)) }
                let valueRefs = keys.map { add(v[$0]!) }
                nodes[index] = .map(keyRefs, valueRefs)
            }
            return index
        }
        _ = add(root)

        let refSize = nodes.count <= 0xFF ? 1 : nodes.count <= 0xFFFF ? 2 : 4
        for node in nodes {
            switch node {
            case .leaf(let bytes): objects.append(bytes)
            case .list(let kind, let refs):
                objects.append(header(kind, refs.count) + refs.flatMap { int(UInt64($0), refSize) })
            case .map(let keys, let values):
                objects.append(header(0xD, keys.count) + (keys + values).flatMap { int(UInt64($0), refSize) })
            }
        }

        var out = [UInt8]("bplist00".utf8)
        var offsets = [Int]()
        for object in objects { offsets.append(out.count); out += object }
        let table = out.count
        let offsetSize = table <= 0xFF ? 1 : table <= 0xFFFF ? 2 : table <= 0xFFFF_FFFF ? 4 : 8
        for offset in offsets { out += int(UInt64(offset), offsetSize) }
        out += [0, 0, 0, 0, 0, 0, UInt8(offsetSize), UInt8(refSize)]
        out += int(UInt64(objects.count), 8) + int(0, 8) + int(UInt64(table), 8)
        return Data(out)
    }
}
