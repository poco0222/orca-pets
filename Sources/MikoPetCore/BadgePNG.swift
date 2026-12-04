import Foundation

package enum BadgePNG {
    private static let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    private static let crcTable: [UInt32] = (0..<256).map { index in
        var crc = UInt32(index)
        for _ in 0..<8 {
            crc = (crc & 1 == 0) ? crc >> 1 : (crc >> 1) ^ 0xEDB8_8320
        }
        return crc
    }

    // ImageIO can return a complete-looking image for a partial IDAT or a bad chunk checksum.
    package static func hasValidChunks(_ data: Data) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard bytes.starts(with: signature) else { return false }
            func uint32(at offset: Int) -> UInt32 {
                UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }

            var offset = signature.count
            var previousType = ""
            var imageDataLength: Int?
            while bytes.count - offset >= 12 {
                let length = Int(uint32(at: offset))
                guard length <= Int32.max, length <= bytes.count - offset - 12 else { return false }
                let payload = offset + 8
                let end = payload + length
                let type = String(decoding: bytes[(offset + 4)..<payload], as: UTF8.self)
                let crc = bytes[(offset + 4)..<end].reduce(UInt32.max) { crc, byte in
                    (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xFF)]
                }
                guard ~crc == uint32(at: end), (offset == signature.count) == (type == "IHDR") else { return false }

                switch type {
                case "IHDR":
                    guard length == 13, (1...0x7FFF_FFFF).contains(uint32(at: payload)),
                          (1...0x7FFF_FFFF).contains(uint32(at: payload + 4)),
                          validBitDepth(bytes[payload + 8], forColorType: bytes[payload + 9]),
                          bytes[payload + 10] == 0, bytes[payload + 11] == 0, bytes[payload + 12] <= 1
                    else { return false }
                case "IDAT":
                    guard imageDataLength == nil || previousType == "IDAT" else { return false }
                    imageDataLength = (imageDataLength ?? 0) + length
                case "IEND":
                    return length == 0 && end + 4 == bytes.count && (imageDataLength ?? 0) > 0
                default: break
                }
                previousType = type
                offset = end + 4
            }
            return false
        }
    }

    private static func validBitDepth(_ depth: UInt8, forColorType color: UInt8) -> Bool {
        switch color {
        case 0: [1, 2, 4, 8, 16].contains(depth)
        case 2, 4, 6: depth == 8 || depth == 16
        case 3: [1, 2, 4, 8].contains(depth)
        default: false
        }
    }
}
