import Foundation

/// A size in pixels.
public struct PixelSize: Equatable, Sendable, Codable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// One screen session as the host keeps it (Mat.Agent `Screen/ScreenPlugin.cs`, reduced to one monitor, no input): what the viewer asked for in screen.open/config,
/// the sequence of pictures and the acknowledgements (at most three without an answer; after three seconds without one the host starts again with a key picture),
/// and the frames that say so. The pictures themselves are made by the caller (`H264Encoder`, `TileEncoder`).
public final class ScreenStream: @unchecked Sendable {
    public static let unanswered = 3
    public static let ackPatience: TimeInterval = 3
    /// The longest side of the video: 1920 keeps an iPhone's picture sharp and the encoder in its level.
    public static let longestVideoSide = 1920
    /// The longest side of tiles: they are uncompressed but for zlib.
    public static let longestTileSide = 1280

    public let session: String
    private let lock = NSLock()
    private let clock: @Sendable () -> Date
    public private(set) var picture: String
    public private(set) var quality: String
    public private(set) var maxWidth: Int
    private var sent: Int64 = 0
    private var acked: Int64 = 0
    private var lastAnswer: Date
    private var lastPicture: Date = .distantPast
    private var wantsKey = true
    private var announced: (screen: PixelSize, video: PixelSize, picture: String)?
    public private(set) var closed = false

    /// The picture "tiles" only where the encoder of the host cannot make H.264 is not this host's case: H.264 is always there; tiles are made when the viewer asks.
    public init(open frame: AgentFrame, clock: @escaping @Sendable () -> Date = { Date() }) {
        session = frame.text("session") ?? ""
        picture = frame.text("picture") == "tiles" ? "tiles" : "h264"
        quality = frame.text("quality") ?? "auto"
        maxWidth = min(7680, max(640, frame.int("maxWidth", 2560)))
        self.clock = clock
        lastAnswer = clock()
    }

    /// The answer to screen.open (forwarded as screen.ready): one monitor, the phone's screen; no input, no sound, no files.
    public func ready(screen: PixelSize, name: String) -> [String: Any] {
        [
            "session": session, "monitor": 0, "width": screen.width, "height": screen.height,
            "monitors": [ScreenStream.monitor(screen, name: name)],
            "microphone": "off", "gamepad": "off", "input": "blocked", "audio": false, "clipFiles": false, "clipImage": false,
        ]
    }

    /// What the session allows besides the picture: nothing (DeskSessionFeatures).
    public var features: AgentFrame {
        .event("screen.desk.features", ["session": session, "clipboard": false, "files": false, "audio": false, "maxFileBytes": 0, "maxFiles": 0, "usb": false, "lan": false])
    }

    static func monitor(_ screen: PixelSize, name: String) -> [String: Any] {
        ["index": 0, "name": name, "width": screen.width, "height": screen.height, "primary": true, "left": 0, "top": 0]
    }

    /// Pictures a second for the quality (the phone's encoder and the extension's 50 MB set the top).
    public var framesPerSecond: Double {
        if picture == "tiles" { return 4 }
        switch quality {
        case "low": return 10
        case "medium": return 20
        default: return 30
        }
    }

    /// Bits a second for a picture of this size (about what Mat.Agent takes per 1080p, a little less: a phone's screen changes less).
    public func bitrate(for video: PixelSize) -> Int {
        let perFullHD: Double
        switch quality {
        case "low": perFullHD = 1_000_000
        case "medium": perFullHD = 2_500_000
        default: perFullHD = 5_000_000
        }
        return max(300_000, Int(perFullHD * Double(video.width * video.height) / (1920 * 1080)))
    }

    /// The size the picture is made in: even, the longest side at most longestVideoSide (tiles: longestTileSide), the width at most the viewer's maxWidth, half for "low".
    public func videoSize(for screen: PixelSize) -> PixelSize {
        let longest = Double(max(screen.width, screen.height))
        var scale = min(1, Double(picture == "tiles" ? ScreenStream.longestTileSide : ScreenStream.longestVideoSide) / longest)
        scale = min(scale, Double(maxWidth) / Double(screen.width))
        if quality == "low" { scale = min(scale, 0.5) }
        let width = max(2, Int(Double(screen.width) * scale) & ~1)
        let height = max(2, Int(Double(screen.height) * scale) & ~1)
        return PixelSize(width: width, height: height)
    }

    /// Whether a picture may go now: the session is open, the rate allows it, and fewer than three wait for an answer (after three seconds without one, it starts
    /// again with a key picture). `key` says the picture must be a key picture.
    public func mayTake() -> (take: Bool, key: Bool) {
        lock.withLock {
            guard !closed else { return (false, false) }
            let now = clock()
            if now.timeIntervalSince(lastPicture) < 1 / framesPerSecond - 0.002 { return (false, false) }
            if sent - acked >= Int64(ScreenStream.unanswered) {
                guard now.timeIntervalSince(lastAnswer) >= ScreenStream.ackPatience else { return (false, false) }
                acked = sent
                lastAnswer = now
                wantsKey = true
            }
            lastPicture = now
            return (true, wantsKey)
        }
    }

    /// A key picture is still owed to the viewer (the stream is new, the viewer asked, or a picture was lost).
    public var owesKey: Bool { lock.withLock { !closed && wantsKey } }

    /// The frames before a picture of this size: screen.monitor when the size or the kind of picture is new (the viewer makes its decoder anew; a key picture must follow).
    public func announce(screen: PixelSize, video: PixelSize, name: String) -> AgentFrame? {
        lock.withLock {
            if let announced, announced.screen == screen, announced.video == video, announced.picture == picture { return nil }
            announced = (screen, video, picture)
            wantsKey = true
            return .event("screen.monitor", [
                "session": session, "monitor": 0, "width": screen.width, "height": screen.height,
                "monitorWidth": screen.width, "monitorHeight": screen.height, "monitorName": name, "monitorLeft": 0, "monitorTop": 0,
                "primary": true, "monitors": [ScreenStream.monitor(screen, name: name)], "window": "",
                "videoWidth": video.width, "videoHeight": video.height, "picture": picture,
                "modes": [String](), "saved": "\(screen.width)x\(screen.height)", "resolution": "native", "resolutionHeld": "", "selfView": false,
            ])
        }
    }

    /// A video picture: Annex B, one access unit; `key` when it holds an IDR (with SPS and PPS before it).
    public func video(_ annexB: Data, key: Bool, size: PixelSize) -> AgentFrame {
        lock.withLock {
            sent += 1
            if key { wantsKey = false }
            return .event("screen.video", ["session": session, "seq": sent, "key": key, "width": size.width, "height": size.height], payload: annexB)
        }
    }

    /// The tiles of one picture, all with the same number (the viewer answers the highest it showed).
    public func tiles(_ tiles: [(x: Int, y: Int, width: Int, height: Int, packed: Data)], key: Bool, size: PixelSize) -> [AgentFrame] {
        lock.withLock {
            sent += 1
            if key { wantsKey = false }
            return tiles.map { tile in
                .event(ScreenTiles.op, [
                    "session": session, "seq": sent, "key": key, "format": ScreenTiles.format,
                    "x": tile.x, "y": tile.y, "width": tile.width, "height": tile.height, "screenWidth": size.width, "screenHeight": size.height,
                ], payload: tile.packed)
            }
        }
    }

    /// A picture that could not be made after all (the encoder dropped it): the number goes back, the next one is a key picture.
    public func dropped() {
        lock.withLock { wantsKey = true }
    }

    /// screen.ack, screen.key, screen.config of the viewer. Returns true when the picture has to be made anew (another kind or size).
    @discardableResult
    public func handle(_ frame: AgentFrame) -> Bool {
        lock.withLock {
            switch frame.op {
            case "screen.ack":
                let seq = Int64(frame.int("seq"))
                if seq > acked && seq <= sent { acked = seq; lastAnswer = clock() }
                return false
            case "screen.key":
                wantsKey = true
                return false
            case "screen.config":
                var renew = false
                if let picture = frame.text("picture"), picture == "tiles" || picture == "h264", picture != self.picture { self.picture = picture; renew = true }
                if let quality = frame.text("quality"), quality != self.quality { self.quality = quality; renew = true }
                if frame.data?["maxWidth"] != nil { let width = min(7680, max(640, frame.int("maxWidth", maxWidth))); renew = renew || width != maxWidth; maxWidth = width }
                if renew { wantsKey = true }
                return renew
            case "screen.close":
                closed = true
                return false
            default:
                return false
            }
        }
    }

    /// The host ends the session itself (the person tapped "Beenden"): the viewer closes, the server then says screen.close and desk.bye.
    public func ended(_ reason: String = "closed") -> AgentFrame {
        lock.withLock { closed = true }
        return .event("screen.ended", ["session": session, "reason": reason])
    }
}

/// H.264 in AVCC (length-prefixed NAL units, as VideoToolbox writes it) to Annex B, with the parameter sets in front of a key picture (the browser takes the codec
/// from the SPS of the key picture).
public enum AnnexB {
    static let startCode: [UInt8] = [0, 0, 0, 1]

    public static func from(avcc: Data, lengthSize: Int = 4, parameterSets: [Data] = []) -> Data {
        var out = Data(capacity: avcc.count + 64)
        for set in parameterSets {
            out.append(contentsOf: startCode)
            out.append(set)
        }
        var index = avcc.startIndex
        while index + lengthSize <= avcc.endIndex {
            var length = 0
            for offset in 0..<lengthSize { length = length << 8 | Int(avcc[index + offset]) }
            index += lengthSize
            guard length > 0, index + length <= avcc.endIndex else { break }
            out.append(contentsOf: startCode)
            out.append(avcc[index..<(index + length)])
            index += length
        }
        return out
    }

    /// The types of the NAL units of an Annex B stream (tests, and whether a picture holds an IDR).
    public static func unitTypes(_ annexB: Data) -> [Int] {
        var types: [Int] = []
        let bytes = [UInt8](annexB)
        var index = 0
        while index + 3 < bytes.count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                if index + 3 < bytes.count { types.append(Int(bytes[index + 3] & 0x1F)) }
                index += 3
            } else {
                index += 1
            }
        }
        return types
    }
}
