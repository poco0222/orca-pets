import Foundation

/// Allocation-free ISO-8601 timestamp parser returning Unix milliseconds.
/// Supports `YYYY-MM-DDTHH:MM:SS(.fffffffff)?(Z|±HH:MM|±HHMM)`.
public enum TimestampParser {
    public static func parseMs(_ string: String) -> Int64? {
        string.utf8.withContiguousStorageIfAvailable { parseMs($0) }
            ?? Array(string.utf8).withUnsafeBufferPointer { parseMs($0) }
    }

    static func parseMs(_ bytes: UnsafeBufferPointer<UInt8>) -> Int64? {
        let count = bytes.count
        guard count >= 20 else { return nil }
        guard bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-"),
              bytes[10] == UInt8(ascii: "T") || bytes[10] == UInt8(ascii: "t") || bytes[10] == UInt8(ascii: " "),
              bytes[13] == UInt8(ascii: ":"),
              bytes[16] == UInt8(ascii: ":") else { return nil }

        guard let year = digits(bytes, 0, 4),
              let month = digits(bytes, 5, 2), (1...12).contains(month),
              let day = digits(bytes, 8, 2), (1...daysInMonth(year: year, month: month)).contains(day),
              let hour = digits(bytes, 11, 2), (0...23).contains(hour),
              let minute = digits(bytes, 14, 2), (0...59).contains(minute),
              let second = digits(bytes, 17, 2), (0...60).contains(second) else { return nil }

        var idx = 19
        var millis: Int64 = 0
        if idx < count && (bytes[idx] == UInt8(ascii: ".") || bytes[idx] == UInt8(ascii: ",")) {
            idx += 1
            var fracDigits = 0
            var scale: Int64 = 100
            while idx < count {
                let c = bytes[idx]
                guard c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") else { break }
                if scale > 0 {
                    millis += Int64(c - UInt8(ascii: "0")) * scale
                    scale /= 10
                }
                fracDigits += 1
                idx += 1
            }
            guard fracDigits > 0 else { return nil }
        }

        var tzOffsetSeconds: Int64 = 0
        guard idx < count else { return nil }
        let tz = bytes[idx]
        if tz == UInt8(ascii: "Z") || tz == UInt8(ascii: "z") {
            idx += 1
            guard idx == count else { return nil }
        } else if tz == UInt8(ascii: "+") || tz == UInt8(ascii: "-") {
            let sign: Int64 = tz == UInt8(ascii: "+") ? 1 : -1
            idx += 1
            guard idx + 2 <= count, let tzH = digits(bytes, idx, 2), tzH <= 23 else { return nil }
            idx += 2
            var tzM: Int64 = 0
            if idx < count {
                if bytes[idx] == UInt8(ascii: ":") { idx += 1 }
                guard idx + 2 <= count, let m = digits(bytes, idx, 2), m <= 59 else { return nil }
                tzM = m
                idx += 2
            }
            guard idx == count else { return nil }
            tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
        } else {
            return nil
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        let clampedSecond = min(second, 59)
        let totalSeconds = days * 86_400 + hour * 3600 + minute * 60 + clampedSecond - tzOffsetSeconds
        return totalSeconds * 1000 + millis
    }

    @inline(__always)
    private static func daysInMonth(year: Int64, month: Int64) -> Int64 {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 0
        }
    }

    @inline(__always)
    private static func digits(_ bytes: UnsafeBufferPointer<UInt8>, _ start: Int, _ length: Int) -> Int64? {
        var value: Int64 = 0
        for i in start..<(start + length) {
            let c = bytes[i]
            guard c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") else { return nil }
            value = value * 10 + Int64(c - UInt8(ascii: "0"))
        }
        return value
    }

    /// Howard Hinnant's civil-from-days inverse: days since 1970-01-01.
    @inline(__always)
    private static func daysFromCivil(year: Int64, month: Int64, day: Int64) -> Int64 {
        let y = year - (month <= 2 ? 1 : 0)
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = month + (month > 2 ? -3 : 9)
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
