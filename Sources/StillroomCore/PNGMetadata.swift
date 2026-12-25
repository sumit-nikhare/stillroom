import Foundation

public enum PNGMetadata {
    public struct NotAPNG: Error {}

    /// Everything needed to draw the image. Text, EXIF, timestamps and unknown chunks are left out.
    private static let kept: Set<String> = [
        "IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "sBIT", "pHYs", "bKGD",
    ]
    private static let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// Adds a readable text entry. Only used when the user turns off "Strip metadata on export".
    public static func adding(_ text: String, keyword: String = "parameters", to png: Data) throws -> Data {
        let clean = try stripped(png)
        // Keyword, no compression, no language, then UTF-8 text.
        let body = Data("iTXt".utf8) + Data(keyword.utf8) + Data([0, 0, 0, 0, 0]) + Data(text.utf8)
        func bytes(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        let headerEnd = 8 + 25 // signature and IHDR
        return clean.prefix(headerEnd) + bytes(UInt32(body.count - 4)) + body + bytes(crc32(body)) + clean.dropFirst(headerEnd)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 }
        }
    }

    /// Removes metadata without touching the pixels or recompressing them.
    public static func stripped(_ png: Data) throws -> Data {
        let png = Data(png) // start indices at zero
        guard png.starts(with: signature) else { throw NotAPNG() }
        var output = signature
        var position = signature.count
        while position + 12 <= png.count {
            let length = png[position..<position + 4].reduce(0) { $0 << 8 | Int($1) }
            let end = position + 12 + length
            guard end <= png.count else { throw NotAPNG() }
            let type = String(decoding: png[position + 4..<position + 8], as: UTF8.self)
            if kept.contains(type) { output.append(png[position..<end]) }
            // Anything after IEND is not part of the image.
            if type == "IEND" { return output }
            position = end
        }
        throw NotAPNG()
    }
}
