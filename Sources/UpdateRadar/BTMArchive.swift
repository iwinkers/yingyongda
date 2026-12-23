import Foundation

/// 登录项与扩展数据库（BackgroundItems-v*.btm）是标准 bplist00（NSKeyedArchiver 归档）。
/// 这里实现一个够用的二进制 plist 读写：读出来改数组，再原样写回。
/// 关键点：只删除 records 数组里的引用，$objects 顺序不动，所以所有 UID 索引依然有效。
enum BTMValue {
    case null
    case bool(Bool)
    case int(Int64)
    case real(Double)
    case date(Date)
    case data(Data)
    case string(String)
    case uid(UInt64)
    case array([BTMValue])
    case dict([(String, BTMValue)])
}

enum BTMArchiveError: Error, LocalizedError {
    case badHeader
    case badTrailer
    case badObject

    var errorDescription: String? {
        switch self {
        case .badHeader: return "不是有效的 bplist 文件"
        case .badTrailer: return "bplist 尾部信息损坏"
        case .badObject: return "bplist 对象损坏"
        }
    }
}

// MARK: - 读

struct BTMReader {
    private let bytes: [UInt8]
    private let offsetIntSize: Int
    private let objectRefSize: Int
    private let numObjects: Int
    private let topObject: Int
    private let offsets: [Int]

    init(data: Data) throws {
        bytes = [UInt8](data)
        guard bytes.count >= 40, bytes[0] == 0x62, bytes[1] == 0x70, bytes[2] == 0x6C,
              bytes[3] == 0x69, bytes[4] == 0x73, bytes[5] == 0x74, bytes[6] == 0x30, bytes[7] == 0x30
        else { throw BTMArchiveError.badHeader }

        let t = bytes.count - 32
        offsetIntSize = Int(bytes[t + 6])
        objectRefSize = Int(bytes[t + 7])
        numObjects = Int(Self.uint(bytes, t + 8, 8))
        topObject = Int(Self.uint(bytes, t + 16, 8))
        let tableStart = Int(Self.uint(bytes, t + 24, 8))
        guard offsetIntSize > 0, objectRefSize > 0, numObjects > 0,
              tableStart > 8, tableStart < t else { throw BTMArchiveError.badTrailer }

        var list: [Int] = []
        list.reserveCapacity(numObjects)
        for i in 0..<numObjects {
            let p = tableStart + i * offsetIntSize
            guard p + offsetIntSize <= bytes.count else { throw BTMArchiveError.badTrailer }
            list.append(Int(Self.uint(bytes, p, offsetIntSize)))
        }
        offsets = list
    }

    func top() throws -> BTMValue {
        try value(at: topObject)
    }

    private static func uint(_ b: [UInt8], _ at: Int, _ size: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<size {
            v = (v << 8) | UInt64(b[at + i])
        }
        return v
    }

    private func length(at start: Int, info: Int) throws -> (count: Int, body: Int) {
        if info != 0xF { return (info, start + 1) }
        guard start + 2 < bytes.count else { throw BTMArchiveError.badObject }
        let marker = bytes[start + 1]
        guard marker >> 4 == 0x1 else { throw BTMArchiveError.badObject }
        let size = 1 << Int(marker & 0x0F)
        guard start + 2 + size <= bytes.count else { throw BTMArchiveError.badObject }
        return (Int(Self.uint(bytes, start + 2, size)), start + 2 + size)
    }

    private func value(at index: Int) throws -> BTMValue {
        guard index >= 0, index < offsets.count else { throw BTMArchiveError.badObject }
        let start = offsets[index]
        guard start < bytes.count else { throw BTMArchiveError.badObject }
        let marker = bytes[start]
        let type = marker >> 4
        let info = Int(marker & 0x0F)

        switch type {
        case 0x0:
            switch info {
            case 0x0: return .null
            case 0x8: return .bool(false)
            case 0x9: return .bool(true)
            default: return .null
            }

        case 0x1:
            let size = 1 << info
            guard start + 1 + size <= bytes.count else { throw BTMArchiveError.badObject }
            let raw = Self.uint(bytes, start + 1, size)
            if size == 8 { return .int(Int64(bitPattern: raw)) }
            return .int(Int64(raw))

        case 0x2:
            let size = 1 << info
            guard start + 1 + size <= bytes.count else { throw BTMArchiveError.badObject }
            if size == 8 {
                let raw = Self.uint(bytes, start + 1, 8)
                return .real(Double(bitPattern: raw))
            }
            if size == 4 {
                let raw = UInt32(Self.uint(bytes, start + 1, 4))
                return .real(Double(Float(bitPattern: raw)))
            }
            return .real(0)

        case 0x3:
            guard start + 9 <= bytes.count else { throw BTMArchiveError.badObject }
            let raw = Self.uint(bytes, start + 1, 8)
            return .date(Date(timeIntervalSinceReferenceDate: Double(bitPattern: raw)))

        case 0x4:
            let (count, body) = try length(at: start, info: info)
            guard body + count <= bytes.count else { throw BTMArchiveError.badObject }
            return .data(Data(bytes[body..<(body + count)]))

        case 0x5:
            let (count, body) = try length(at: start, info: info)
            guard body + count <= bytes.count else { throw BTMArchiveError.badObject }
            return .string(String(decoding: bytes[body..<(body + count)], as: UTF8.self))

        case 0x6:
            let (count, body) = try length(at: start, info: info)
            let byteCount = count * 2
            guard body + byteCount <= bytes.count else { throw BTMArchiveError.badObject }
            var units: [UInt16] = []
            units.reserveCapacity(count)
            for i in 0..<count {
                let hi = UInt16(bytes[body + i * 2])
                let lo = UInt16(bytes[body + i * 2 + 1])
                units.append((hi << 8) | lo)
            }
            return .string(String(decoding: units, as: UTF16.self))

        case 0x8:
            let size = info + 1
            guard start + 1 + size <= bytes.count else { throw BTMArchiveError.badObject }
            return .uid(Self.uint(bytes, start + 1, size))

        case 0xA:
            let (count, body) = try length(at: start, info: info)
            guard body + count * objectRefSize <= bytes.count else { throw BTMArchiveError.badObject }
            var items: [BTMValue] = []
            items.reserveCapacity(count)
            for i in 0..<count {
                let ref = Int(Self.uint(bytes, body + i * objectRefSize, objectRefSize))
                items.append(try value(at: ref))
            }
            return .array(items)

        case 0xD:
            let (count, body) = try length(at: start, info: info)
            guard body + count * 2 * objectRefSize <= bytes.count else { throw BTMArchiveError.badObject }
            var pairs: [(String, BTMValue)] = []
            pairs.reserveCapacity(count)
            for i in 0..<count {
                let keyRef = Int(Self.uint(bytes, body + i * objectRefSize, objectRefSize))
                let valRef = Int(Self.uint(bytes, body + (count + i) * objectRefSize, objectRefSize))
                guard case .string(let key) = try value(at: keyRef) else { throw BTMArchiveError.badObject }
                pairs.append((key, try value(at: valRef)))
            }
            return .dict(pairs)

        default:
            return .null
        }
    }
}

// MARK: - 写

struct BTMWriter {
    private var objects: [BTMValue] = []
    private var children: [[Int]] = []

    mutating func build(from value: BTMValue) -> Int {
        add(value)
    }

    private mutating func add(_ value: BTMValue) -> Int {
        let index = objects.count
        objects.append(value)
        children.append([])

        switch value {
        case .array(let items):
            var refs: [Int] = []
            refs.reserveCapacity(items.count)
            for item in items { refs.append(add(item)) }
            children[index] = refs
        case .dict(let pairs):
            var refs: [Int] = []
            refs.reserveCapacity(pairs.count * 2)
            for (key, val) in pairs {
                refs.append(add(.string(key)))
                refs.append(add(val))
            }
            children[index] = refs
        default:
            break
        }
        return index
    }

    private static func byteCount(for value: Int) -> Int {
        if value <= 0xFF { return 1 }
        if value <= 0xFFFF { return 2 }
        if value <= 0xFFFF_FFFF { return 4 }
        return 8
    }

    private static func uintBytes(_ value: UInt64, size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size)
        var v = value
        var i = size - 1
        while i >= 0 {
            out[i] = UInt8(v & 0xFF)
            v >>= 8
            i -= 1
        }
        return out
    }

    private static func marker(_ type: UInt8, _ count: Int) -> [UInt8] {
        if count < 15 { return [type << 4 | UInt8(count)] }
        var out: [UInt8] = [type << 4 | 0x0F]
        out.append(contentsOf: intObject(Int64(count)))
        return out
    }

    private static func intObject(_ value: Int64) -> [UInt8] {
        if value < 0 {
            return [0x13] + uintBytes(UInt64(bitPattern: value), size: 8)
        }
        let v = UInt64(value)
        if v <= 0xFF { return [0x10] + uintBytes(v, size: 1) }
        if v <= 0xFFFF { return [0x11] + uintBytes(v, size: 2) }
        if v <= 0xFFFF_FFFF { return [0x12] + uintBytes(v, size: 4) }
        return [0x13] + uintBytes(v, size: 8)
    }

    private func encode(_ value: BTMValue, refs: [Int], refSize: Int) -> [UInt8] {
        switch value {
        case .null:
            return [0x00]
        case .bool(let flag):
            return [flag ? 0x09 : 0x08]
        case .int(let number):
            return Self.intObject(number)
        case .real(let number):
            return [0x23] + Self.uintBytes(Double(number).bitPattern, size: 8)
        case .date(let date):
            return [0x33] + Self.uintBytes(Double(date.timeIntervalSinceReferenceDate).bitPattern, size: 8)
        case .data(let data):
            var out = Self.marker(0x4, data.count)
            out.append(contentsOf: [UInt8](data))
            return out
        case .string(let text):
            if text.allSatisfy({ $0.isASCII }) {
                var out = Self.marker(0x5, text.utf8.count)
                out.append(contentsOf: [UInt8](text.utf8))
                return out
            }
            let units = Array(text.utf16)
            var out = Self.marker(0x6, units.count)
            for unit in units {
                out.append(UInt8(unit >> 8))
                out.append(UInt8(unit & 0xFF))
            }
            return out
        case .uid(let number):
            let size = Self.byteCount(for: Int(number))
            return [0x80 | UInt8(size - 1)] + Self.uintBytes(number, size: size)
        case .array:
            var out = Self.marker(0xA, refs.count)
            for ref in refs { out.append(contentsOf: Self.uintBytes(UInt64(ref), size: refSize)) }
            return out
        case .dict:
            // bplist 的 dict 是「先全部 key，再全部 value」，不能交替写
            let half = refs.count / 2
            var out = Self.marker(0xD, half)
            for i in 0..<half { out.append(contentsOf: Self.uintBytes(UInt64(refs[i * 2]), size: refSize)) }
            for i in 0..<half { out.append(contentsOf: Self.uintBytes(UInt64(refs[i * 2 + 1]), size: refSize)) }
            return out
        }
    }

    func serialize(top: Int) -> Data {
        let refSize = Self.byteCount(for: objects.count)
        var body: [UInt8] = []
        var offsets: [Int] = []
        offsets.reserveCapacity(objects.count)
        for (i, value) in objects.enumerated() {
            offsets.append(body.count + 8)   // bplist 里偏移是相对文件开头的（含 8 字节头）
            body.append(contentsOf: encode(value, refs: children[i], refSize: refSize))
        }
        let tableStart = body.count + 8
        let offsetSize = Self.byteCount(for: tableStart)

        var out = [UInt8]("bplist00".utf8)
        out.append(contentsOf: body)
        for offset in offsets {
            out.append(contentsOf: Self.uintBytes(UInt64(offset), size: offsetSize))
        }
        out.append(contentsOf: [UInt8](repeating: 0, count: 6))
        out.append(UInt8(offsetSize))
        out.append(UInt8(refSize))
        out.append(contentsOf: Self.uintBytes(UInt64(objects.count), size: 8))
        out.append(contentsOf: Self.uintBytes(UInt64(top), size: 8))
        out.append(contentsOf: Self.uintBytes(UInt64(tableStart), size: 8))
        return Data(out)
    }
}