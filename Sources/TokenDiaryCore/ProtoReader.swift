import Foundation

/// 只读的 protobuf 线格式解析。Antigravity 没有公开格式，按字段号取需要的几项。
struct ProtoMessage {
    enum Value { case number(UInt64), bytes(Range<Int>) }
    private let storage: [UInt8]
    private(set) var fields: [(number: Int, value: Value)] = []

    init(_ data: Data) { self.init([UInt8](data), 0..<data.count) }

    private init(_ storage: [UInt8], _ range: Range<Int>) {
        self.storage = storage
        var at = range.lowerBound
        func varint() -> UInt64? {
            var value: UInt64 = 0, shift: UInt64 = 0
            while at < range.upperBound, shift < 64 {
                let byte = storage[at]
                at += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        // 遇到不认识或残缺的内容就停下，保留前面已读到的字段。
        while at < range.upperBound {
            guard let key = varint(), key >> 3 > 0, key >> 3 < 1 << 29 else { return }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return }
                fields.append((number, .number(value)))
            case 2:
                guard let length = varint(), length <= UInt64(range.upperBound - at) else { return }
                fields.append((number, .bytes(at..<at + Int(length))))
                at += Int(length)
            case 1: at += 8
            case 5: at += 4
            default: return
            }
        }
    }

    func number(_ field: Int) -> Int? {
        for case (field, .number(let value)) in fields { return Int(clamping: value) }
        return nil
    }

    func message(_ field: Int) -> ProtoMessage? { messages(field).first }
    func messages(_ field: Int) -> [ProtoMessage] { ranges(field).map { ProtoMessage(storage, $0) } }
    func text(_ field: Int) -> String? {
        ranges(field).first.flatMap { String(bytes: storage[$0], encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 重复的整数字段可能逐个写，也可能打包成一段。
    func firstNumber(_ field: Int) -> Int? {
        if let value = number(field) { return value }
        guard let range = ranges(field).first else { return nil }
        return ProtoMessage([0x08] + storage[range], 0..<range.count + 1).number(1)
    }

    /// google.protobuf.Timestamp
    func date(_ field: Int) -> Date? {
        guard let stamp = message(field), let seconds = stamp.number(1), seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(stamp.number(2) ?? 0) / 1e9)
    }

    private func ranges(_ field: Int) -> [Range<Int>] {
        fields.compactMap { if $0.number == field, case .bytes(let range) = $0.value { range } else { nil } }
    }
}
