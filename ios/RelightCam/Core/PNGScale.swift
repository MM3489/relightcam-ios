import Foundation

/// Writes the real size into a PNG, which other programs show as DPI: a pHYs chunk with the pixels per metre.
enum PNGScale {
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Without a known scale, or when `png` is something else, the file stays as it is.
    static func add(to png: Data, mmPerPixel: Double?) -> Data {
        let src = [UInt8](png), head = 33   // signature and IHDR
        guard let mm = mmPerPixel, mm > 0.0001, src.count > head, Array(src[0..<8]) == signature else { return png }
        func number(_ i: Int) -> Int {
            let high = Int(src[i]) << 24 | Int(src[i + 1]) << 16
            return high | Int(src[i + 2]) << 8 | Int(src[i + 3])
        }
        let perMetre = bytes(UInt32((1000 / mm).rounded()))
        var out = Data(src[0..<head])
        out.append(contentsOf: chunk("pHYs", perMetre + perMetre + [1]))   // 1: per metre
        let old = Array("pHYs".utf8)
        var i = head
        while i + 12 <= src.count {   // the rest, without an older size
            let end = i + number(i) + 12
            guard end <= src.count else { return png }
            if Array(src[(i + 4)..<(i + 8)]) != old { out.append(contentsOf: src[i..<end]) }
            i = end
        }
        return out
    }

    private static func bytes(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)]
    }

    private static func chunk(_ type: String, _ data: [UInt8]) -> [UInt8] {
        let body = Array(type.utf8) + data
        return bytes(UInt32(data.count)) + body + bytes(crc(body))
    }

    private static func crc(_ data: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c & 1) == 1 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        }
        return ~c
    }
}
