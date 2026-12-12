import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import VideoToolbox

/// Lock-protected single-slot mailbox: the decoder thread overwrites the slot, the render loop takes the
/// newest frame. Stale frames are dropped by design (lowest latency).
final class FrameMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: PixelBufferBox?
    private(set) var framesReceived: UInt64 = 0

    func store(_ box: PixelBufferBox) {
        lock.lock()
        latest = box
        framesReceived &+= 1
        lock.unlock()
    }

    func take() -> PixelBufferBox? {
        lock.lock()
        defer { lock.unlock() }
        let value = latest
        latest = nil
        return value
    }

    func reset() {
        lock.lock()
        latest = nil
        lock.unlock()
    }
}

/// Hardware H.265/HEVC decoder (VideoToolbox) for Annex-B access units.
/// All methods must be called from a single serial queue.
final class HEVCDecoder: @unchecked Sendable {
    private var session: VTDecompressionSession?
    private var formatDescription: CMVideoFormatDescription?
    private var vps: Data?
    private var sps: Data?
    private var pps: Data?
    private let mailbox: FrameMailbox
    private let onError: @Sendable (String) -> Void
    private let onNeedKeyframe: @Sendable () -> Void
    private var waitingForKeyframe = true

    init(mailbox: FrameMailbox,
         onError: @escaping @Sendable (String) -> Void,
         onNeedKeyframe: @escaping @Sendable () -> Void) {
        self.mailbox = mailbox
        self.onError = onError
        self.onNeedKeyframe = onNeedKeyframe
    }

    deinit { invalidate() }

    func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        formatDescription = nil
    }

    // MARK: Decode

    func decode(accessUnit: Data, ptsMicroseconds: Int64) {
        var vcl: [Data] = []
        var newVPS: Data?, newSPS: Data?, newPPS: Data?
        var containsIRAP = false

        for nal in Self.splitAnnexB(accessUnit) where !nal.isEmpty {
            let type = Int((nal[nal.startIndex] >> 1) & 0x3F)
            switch type {
            case 32: newVPS = nal
            case 33: newSPS = nal
            case 34: newPPS = nal
            case 0...31:
                if (16...21).contains(type) { containsIRAP = true }
                vcl.append(nal)
            default: break // AUD, SEI, etc.
            }
        }

        var parameterSetsChanged = false
        if let v = newVPS, v != vps { vps = v; parameterSetsChanged = true }
        if let s = newSPS, s != sps { sps = s; parameterSetsChanged = true }
        if let p = newPPS, p != pps { pps = p; parameterSetsChanged = true }

        if parameterSetsChanged || formatDescription == nil {
            guard rebuildSession() else { return }
        }
        guard !vcl.isEmpty, let session, let formatDescription else { return }

        if waitingForKeyframe {
            if containsIRAP { waitingForKeyframe = false } else { onNeedKeyframe(); return }
        }

        // Annex-B → AVCC (4-byte lengths).
        var avcc = Data()
        avcc.reserveCapacity(vcl.reduce(0) { $0 + $1.count + 4 })
        for nal in vcl {
            var len = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
            avcc.append(nal)
        }

        guard let sample = makeSampleBuffer(avcc, format: formatDescription, pts: ptsMicroseconds) else {
            onError("Could not create sample buffer")
            return
        }

        let mailbox = self.mailbox
        var infoFlags = VTDecodeInfoFlags()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [._EnableAsynchronousDecompression, ._1xRealTimePlayback],
            infoFlagsOut: &infoFlags,
            outputHandler: { status, _, imageBuffer, _, _ in
                guard status == noErr, let imageBuffer else { return }
                mailbox.store(PixelBufferBox(buffer: imageBuffer))
            })
        if status == kVTInvalidSessionErr || status == kVTVideoDecoderMalfunctionErr {
            invalidate()
            waitingForKeyframe = true
            onNeedKeyframe()
        } else if status != noErr {
            onError("Decode failed (\(status))")
            waitingForKeyframe = true
            onNeedKeyframe()
        }
    }

    // MARK: Session creation

    private func rebuildSession() -> Bool {
        guard let vps, let sps, let pps else { return false }
        invalidate()

        var format: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBytes { vpsRaw in
            sps.withUnsafeBytes { spsRaw in
                pps.withUnsafeBytes { ppsRaw in
                    guard let vpsBase = vpsRaw.bindMemory(to: UInt8.self).baseAddress,
                          let spsBase = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                          let ppsBase = ppsRaw.bindMemory(to: UInt8.self).baseAddress else { return kCMFormatDescriptionBridgeError_InvalidParameter }
                    let pointers: [UnsafePointer<UInt8>] = [vpsBase, spsBase, ppsBase]
                    let sizes: [Int] = [vps.count, sps.count, pps.count]
                    return pointers.withUnsafeBufferPointer { ptrs in
                        sizes.withUnsafeBufferPointer { szs in
                            CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                                allocator: kCFAllocatorDefault,
                                parameterSetCount: 3,
                                parameterSetPointers: ptrs.baseAddress!,
                                parameterSetSizes: szs.baseAddress!,
                                nalUnitHeaderLength: 4,
                                extensions: nil,
                                formatDescriptionOut: &format)
                        }
                    }
                }
            }
        }
        guard status == noErr, let format else {
            onError("HEVC format description failed (\(status))")
            return false
        }
        formatDescription = format

        let decoderSpec: [CFString: Any] = [
            kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true,
            kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true
        ]
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()
        ]
        var newSession: VTDecompressionSession?
        let createStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: decoderSpec as CFDictionary,
            imageBufferAttributes: attributes as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &newSession)
        guard createStatus == noErr, let newSession else {
            onError("Hardware HEVC decoder unavailable (\(createStatus))")
            return false
        }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = newSession
        waitingForKeyframe = true
        return true
    }

    private func makeSampleBuffer(_ data: Data, format: CMVideoFormatDescription, pts: Int64) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        let length = data.count
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: length, flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr, let block else { return nil }
        let copyStatus = data.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: CMTime(value: pts, timescale: 1_000_000),
                                        decodeTimeStamp: .invalid)
        var size = length
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        return status == noErr ? sample : nil
    }

    // MARK: Annex-B

    static func splitAnnexB(_ data: Data) -> [Data] {
        var nals: [Data] = []
        let bytes = [UInt8](data)
        let n = bytes.count
        var i = 0
        var start = -1
        while i + 2 < n {
            if bytes[i] == 0, bytes[i + 1] == 0, bytes[i + 2] == 1 {
                if start >= 0 {
                    var end = i
                    while end > start, bytes[end - 1] == 0 { end -= 1 }   // trailing zero (4-byte start code)
                    if end > start { nals.append(Data(bytes[start..<end])) }
                }
                start = i + 3
                i += 3
            } else {
                i += 1
            }
        }
        if start >= 0, start < n { nals.append(Data(bytes[start..<n])) }
        return nals
    }
}
