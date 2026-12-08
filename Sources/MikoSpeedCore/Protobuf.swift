import Foundation

package enum ProtobufError: Error, Equatable {
    case truncated
    case overlongVarint
    case fieldNumberZero
    case unsupportedWireType(UInt8)
}

package enum ProtobufWire: UInt8 {
    case varint = 0
    case fixed64 = 1
    case lengthDelimited = 2
    case fixed32 = 5
}

package struct ProtobufField {
    package let number: UInt64
    package let wire: ProtobufWire
    package let varint: UInt64
    package let payload: UnsafeRawBufferPointer
}

struct ProtobufReader {
    private let bytes: UnsafeRawBufferPointer
    private var position = 0

    init(_ bytes: UnsafeRawBufferPointer) {
        self.bytes = bytes
    }

    mutating func next() throws(ProtobufError) -> ProtobufField? {
        guard position < bytes.count else { return nil }
        let key = try Self.varint(bytes, at: &position)
        let number = key >> 3
        guard number != 0 else { throw .fieldNumberZero }
        let rawWire = UInt8(key & 7)
        guard let wire = ProtobufWire(rawValue: rawWire) else { throw .unsupportedWireType(rawWire) }

        var varint: UInt64 = 0
        var payload = UnsafeRawBufferPointer(start: nil, count: 0)
        switch wire {
        case .varint:
            varint = try Self.varint(bytes, at: &position)
        case .fixed64, .fixed32:
            let size = wire == .fixed64 ? 8 : 4
            guard size <= bytes.count - position else { throw .truncated }
            position += size
        case .lengthDelimited:
            let size = try Self.varint(bytes, at: &position)
            guard size <= UInt64(bytes.count - position) else { throw .truncated }
            payload = UnsafeRawBufferPointer(rebasing: bytes[position..<(position + Int(size))])
            position += Int(size)
        }
        return ProtobufField(number: number, wire: wire, varint: varint, payload: payload)
    }

    static func varint(_ bytes: UnsafeRawBufferPointer, at position: inout Int) throws(ProtobufError) -> UInt64 {
        var result: UInt64 = 0
        for group in 0..<10 {
            guard position < bytes.count else { throw .truncated }
            let byte = bytes[position]
            position += 1
            result |= UInt64(byte & 0x7F) << (7 * group)
            if byte & 0x80 == 0 { return result }
        }
        throw .overlongVarint
    }
}

package struct ProtobufMessage {
    private let bytes: UnsafeRawBufferPointer

    package init(_ bytes: UnsafeRawBufferPointer) throws(ProtobufError) {
        var reader = ProtobufReader(bytes)
        while try reader.next() != nil {}
        self.bytes = bytes
    }

    package struct Fields: Sequence, IteratorProtocol {
        fileprivate var reader: ProtobufReader
        package mutating func next() -> ProtobufField? { try? reader.next() }
    }

    package var fields: Fields { Fields(reader: ProtobufReader(bytes)) }

    package func last(_ number: UInt64, wire: ProtobufWire) -> ProtobufField? {
        var found: ProtobufField?
        for field in fields where field.number == number && field.wire == wire {
            found = field
        }
        return found
    }

    package func uint(_ number: UInt64) -> UInt64 {
        last(number, wire: .varint)?.varint ?? 0
    }

    package func int(_ number: UInt64) -> Int64 {
        Int64(bitPattern: uint(number))
    }

    package func string(_ number: UInt64) -> String {
        guard let field = last(number, wire: .lengthDelimited) else { return "" }
        return String(decoding: field.payload, as: UTF8.self)
    }

    package func message(_ number: UInt64) throws(ProtobufError) -> ProtobufMessage? {
        guard let field = last(number, wire: .lengthDelimited) else { return nil }
        return try ProtobufMessage(field.payload)
    }

    package func repeatedUInt(_ number: UInt64) throws(ProtobufError) -> [UInt64] {
        var values: [UInt64] = []
        for field in fields where field.number == number {
            switch field.wire {
            case .varint:
                values.append(field.varint)
            case .lengthDelimited:
                var position = 0
                while position < field.payload.count {
                    values.append(try ProtobufReader.varint(field.payload, at: &position))
                }
            case .fixed64, .fixed32:
                break
            }
        }
        return values
    }

    /// `google.protobuf.Timestamp` -> Unix milliseconds.
    package func timestampMs(_ number: UInt64) throws(ProtobufError) -> Int64? {
        guard let stamp = try message(number) else { return nil }
        let seconds = stamp.int(1)
        let nanos = stamp.int(2)
        guard seconds > 0 else { return nil }
        let (whole, overflow) = seconds.multipliedReportingOverflow(by: 1000)
        let (total, carry) = whole.addingReportingOverflow((0...999_999_999).contains(nanos) ? nanos / 1_000_000 : 0)
        return overflow || carry ? nil : total
    }
}
