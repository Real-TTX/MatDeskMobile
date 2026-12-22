import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import VideoToolbox

/// Turns the screen's picture (ReplayKit: NV12 in the device's natural orientation, the orientation as an attachment) upright and into the size the viewer gets,
/// NV12 for the video or BGRA for tiles. VideoToolbox does both on the GPU; the buffers come from pools, so the 50 MB of the extension are not touched per picture.
public final class FrameConverter {
    private var rotation: VTPixelRotationSession?
    private var transfer: VTPixelTransferSession?
    private var pools: [String: CVPixelBufferPool] = [:]

    public init() {}

    deinit { reset() }

    /// The size of the picture once it is upright.
    public static func upright(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> PixelSize {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        switch orientation {
        case .left, .right, .leftMirrored, .rightMirrored: return PixelSize(width: height, height: width)
        default: return PixelSize(width: width, height: height)
        }
    }

    /// The picture upright, scaled to `size`, in `format` (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange or kCVPixelFormatType_32BGRA); nil when VideoToolbox fails.
    /// The next picture then gets new sessions and buffers: what failed once would fail again.
    public func convert(_ source: CVPixelBuffer, orientation: CGImagePropertyOrientation, to size: PixelSize, format: OSType) -> CVPixelBuffer? {
        if let made = converted(source, orientation: orientation, to: size, format: format) { return made }
        reset()
        return nil
    }

    private func reset() {
        if let rotation { VTPixelRotationSessionInvalidate(rotation) }
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        rotation = nil
        transfer = nil
        pools = [:]
    }

    private func converted(_ source: CVPixelBuffer, orientation: CGImagePropertyOrientation, to size: PixelSize, format: OSType) -> CVPixelBuffer? {
        var picture = source
        if let turn = FrameConverter.rotation(for: orientation) {
            if rotation == nil {
                VTPixelRotationSessionCreate(nil, &rotation)
            }
            let upright = FrameConverter.upright(source, orientation: orientation)
            guard let rotation, let target = buffer(upright, CVPixelBufferGetPixelFormatType(source)) else { return nil }
            VTSessionSetProperty(rotation, key: kVTPixelRotationPropertyKey_Rotation, value: turn)
            guard VTPixelRotationSessionRotateImage(rotation, source, target) == noErr else { return nil }
            picture = target
        }
        if transfer == nil {
            VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
            if let transfer { VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_ScalingMode, value: kVTScalingMode_Normal) }
        }
        guard let transfer, let target = buffer(size, format) else { return nil }
        return VTPixelTransferSessionTransferImage(transfer, from: picture, to: target) == noErr ? target : nil
    }

    static func rotation(for orientation: CGImagePropertyOrientation) -> CFString? {
        switch orientation {
        // ReplayKit names the way the picture has to be turned to stand upright
        case .left: return kVTRotation_CW90
        case .right: return kVTRotation_CCW90
        case .down: return kVTRotation_180
        default: return nil
        }
    }

    private func buffer(_ size: PixelSize, _ format: OSType) -> CVPixelBuffer? {
        let key = "\(size.width)x\(size.height)-\(format)"
        if pools[key] == nil {
            if pools.count > 4 { pools.removeAll() }
            let attributes: [String: Any] = [
                kCVPixelBufferWidthKey as String: size.width,
                kCVPixelBufferHeightKey as String: size.height,
                kCVPixelBufferPixelFormatTypeKey as String: format,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey as String: 2] as CFDictionary, attributes as CFDictionary, &pool)
            pools[key] = pool
        }
        guard let pool = pools[key] else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }
}

/// What became of a picture that was given to the encoder.
public enum EncodedPicture: Sendable {
    /// An Annex B access unit; `key` when it is a key picture.
    case picture(Data, key: Bool)
    /// Left out, because the pictures before took the rate: the encoder goes on with the next one.
    case dropped
    /// The encoder is broken. VideoToolbox does not heal by itself (kVTInvalidSessionErr, kVTVideoEncoderMalfunctionErr): it takes a new one.
    case failed
}

/// Makes the video of a screen session (H264Encoder; the tests give the host one that fails).
public protocol VideoEncoder: AnyObject {
    var size: PixelSize { get }
    /// `done` is called once, on any thread. It must not let the encoder go: that waits for the pictures under way (H264Encoder.deinit).
    func encode(_ buffer: CVPixelBuffer, key: Bool, done: @escaping (EncodedPicture) -> Void)
}

/// H.264 with VideoToolbox as the viewers expect it (DeskApi.PictureH264): Constrained Baseline, no B-frames, real time, a key picture only when asked, SPS and PPS
/// in front of every key picture, Annex B.
public final class H264Encoder: VideoEncoder {
    public let size: PixelSize
    private var session: VTCompressionSession?
    private var frame: Int64 = 0

    public init?(size: PixelSize, bitrate: Int, framesPerSecond: Double) {
        self.size = size
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(size.width), height: Int32(size.height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let created else { return nil }
        session = created
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: kCFBooleanTrue!,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: kCFBooleanFalse!,
            kVTCompressionPropertyKey_AverageBitRate: bitrate,
            kVTCompressionPropertyKey_ExpectedFrameRate: framesPerSecond,
            // a key picture only when the viewer asks (screen.key) or the size changes - and one every minute at the latest
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Int(framesPerSecond * 60),
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 60,
        ]
        for (key, value) in properties {
            VTSessionSetProperty(created, key: key, value: value as CFTypeRef)
        }
        // a burst after a still screen must not exceed what the line takes: at most 1.5 × the rate within a second
        let limits = [bitrate * 3 / 2 / 8, 1] as CFArray
        VTSessionSetProperty(created, key: kVTCompressionPropertyKey_DataRateLimits, value: limits)
        VTCompressionSessionPrepareToEncodeFrames(created)
    }

    deinit {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
    }

    /// Encodes one picture (NV12 in `size`).
    public func encode(_ buffer: CVPixelBuffer, key: Bool, done: @escaping (EncodedPicture) -> Void) {
        guard let session else { done(.failed); return }
        frame += 1
        let time = CMTime(value: frame, timescale: 30)
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time, duration: .invalid,
                                                     frameProperties: options, infoFlagsOut: nil) { status, flags, sample in
            guard status == noErr else { done(.failed); return }
            guard !flags.contains(.frameDropped), let sample else { done(.dropped); return }
            guard let unit = H264Encoder.annexB(sample) else { done(.failed); return }
            done(.picture(unit.data, key: unit.key))
        }
        // then there is no answer for this picture
        if status != noErr { done(.failed) }
    }

    static func annexB(_ sample: CMSampleBuffer) -> (data: Data, key: Bool)? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var key = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first, let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            key = !notSync
        }
        var length = 0
        var pointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == noErr, let pointer else { return nil }
        let avcc = Data(bytes: pointer, count: length)
        var sets: [Data] = []
        var lengthSize: Int32 = 4
        if key, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                                                               parameterSetCountOut: &count, nalUnitHeaderLengthOut: &lengthSize)
            for index in 0..<count {
                var set: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &set, parameterSetSizeOut: &size,
                                                                      parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let set {
                    sets.append(Data(bytes: set, count: size))
                }
            }
        }
        return (AnnexB.from(avcc: avcc, lengthSize: Int(lengthSize), parameterSets: sets), key)
    }
}

/// Tiles (DeskApi.PictureTiles) for a viewer without an H.264 decoder: the picture in strips of 64 rows, only the strips that changed since the last picture
/// (all of them for a key picture), each BGRX in zlib.
public final class TileEncoder {
    public static let stripRows = 64
    private var previous: Data?
    private var previousSize: PixelSize?

    public init() {}

    /// The strips of a BGRA picture that changed (all with `key`).
    public func tiles(_ buffer: CVPixelBuffer, key: Bool) -> (tiles: [(x: Int, y: Int, width: Int, height: Int, packed: Data)], key: Bool) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return ([], key) }
        let size = PixelSize(width: width, height: height)
        let whole = key || previousSize != size || previous == nil
        let pixels = UnsafeRawBufferPointer(start: base, count: stride * height)
        var current = Data(count: width * height * 4)
        var out: [(x: Int, y: Int, width: Int, height: Int, packed: Data)] = []
        current.withUnsafeMutableBytes { target in
            for row in 0..<height {
                memcpy(target.baseAddress!.advanced(by: row * width * 4), base.advanced(by: row * stride), width * 4)
            }
            var y = 0
            while y < height {
                let rows = min(TileEncoder.stripRows, height - y)
                let start = y * width * 4, count = rows * width * 4
                let changed = whole || previous!.withUnsafeBytes { old in memcmp(old.baseAddress!.advanced(by: start), target.baseAddress!.advanced(by: start), count) != 0 }
                if changed {
                    out.append((0, y, width, rows, ScreenTiles.pack(pixels, stride: stride, x: 0, y: y, width: width, height: rows)))
                }
                y += rows
            }
        }
        previous = current
        previousSize = size
        return (out, whole)
    }
}
