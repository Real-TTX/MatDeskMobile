import Compression
import Foundation

/// The picture format "tiles" (Matgate `Mat.Remote.Contracts/Desk/ScreenTiles.cs`): a rectangle as 4 bytes a pixel (blue, green, red, unused), row after row
/// without gaps, in zlib (RFC 1950). Compression's COMPRESSION_ZLIB writes raw DEFLATE (RFC 1951); the two bytes in front and the Adler-32 behind make it zlib.
public enum ScreenTiles {
    public static let format = "bgrx-zlib"
    public static let op = "screen.tiles"

    /// The rectangle (x, y, width, height) of a BGRX picture whose rows are `stride` bytes apart, packed.
    public static func pack(_ pixels: UnsafeRawBufferPointer, stride: Int, x: Int, y: Int, width: Int, height: Int) -> Data {
        var rows = Data(capacity: width * height * 4)
        let row = width * 4
        for line in 0..<height {
            let start = (y + line) * stride + x * 4
            rows.append(pixels.baseAddress!.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: row)
        }
        return zlib(rows)
    }

    public static func zlib(_ input: Data) -> Data {
        var output = Data([0x78, 0x01])
        output.append(deflate(input))
        var adler = adler32(input).bigEndian
        withUnsafeBytes(of: &adler) { output.append(contentsOf: $0) }
        return output
    }

    /// The rows of a packed tile (tests and the self-check): zlib in, `width * height * 4` bytes out; nil when it does not hold exactly that.
    public static func unpack(_ packed: Data, width: Int, height: Int) -> Data? {
        guard packed.count > 6, packed[packed.startIndex] & 0x0F == 8 else { return nil }
        let body = packed.subdata(in: (packed.startIndex + 2)..<(packed.endIndex - 4))
        let expected = width * height * 4
        var out = Data(count: expected + 1)
        let written = out.withUnsafeMutableBytes { target in
            body.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, expected + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, body.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { return nil }
        out.count = expected
        let tail = [UInt8](packed.suffix(4))
        let sum = UInt32(tail[0]) << 24 | UInt32(tail[1]) << 16 | UInt32(tail[2]) << 8 | UInt32(tail[3])
        return sum == adler32(out) ? out : nil
    }

    static func deflate(_ input: Data) -> Data {
        if input.isEmpty { return Data([0x03, 0x00]) }
        // A bound that raw DEFLATE never exceeds for these inputs (stored blocks: 5 bytes per 64 KB) plus room.
        let capacity = input.count + input.count / 1000 + 1024
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { target in
            input.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          source.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        out.count = written
        return out
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        data.withUnsafeBytes { buffer in
            var index = 0
            let bytes = buffer.bindMemory(to: UInt8.self)
            while index < bytes.count {
                let end = min(index + 5552, bytes.count)
                while index < end {
                    a &+= UInt32(bytes[index])
                    b &+= a
                    index += 1
                }
                a %= 65521
                b %= 65521
            }
        }
        return b << 16 | a
    }
}
