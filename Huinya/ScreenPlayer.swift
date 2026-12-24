import AVFoundation
import CoreMedia
import Foundation

/// Plays a friend's shared screen: H.264 (Annex B, in pieces) goes to the system's display layer, opus to the mixer.
/// Messages arrive on the network queue, everything else happens on the main queue.
final class ScreenPlayer {
    enum Kind {
        static let stop = 0, start = 1, audio = 2, video = 3
    }

    enum Watch {
        static let stop: UInt8 = 0, start: UInt8 = 1, key: UInt8 = 2
    }

    struct Info: Equatable {
        var from: UInt16
        var width: Int
        var height: Int
    }

    /// WATCH_* for the relay. Any queue.
    var watch: ((UInt8) -> Void)?
    /// Someone started (info) or stopped (nil) showing the screen. Main queue.
    var onSharing: ((Info?) -> Void)?
    /// The first picture after `start()` is on the screen. Main queue.
    var onFirstFrame: (() -> Void)?

    let layer = AVSampleBufferDisplayLayer()
    let sound = ScreenSound()

    private let lock = NSLock()
    private var playing = false
    private(set) var frames = 0
    private(set) var failures = 0

    // network queue
    private var assembly = [UInt8]()
    private var assembling = false
    private var assemblyKey = false
    private var needKey = true
    private var sps = [UInt8]()
    private var pps = [UInt8]()
    private var format: CMVideoFormatDescription?
    private var lastAsk = DispatchTime(uptimeNanoseconds: 0)

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
    }

    var isPlaying: Bool {
        lock.lock()
        defer { lock.unlock() }
        return playing
    }

    func start() {
        lock.lock()
        playing = true
        frames = 0
        lock.unlock()
        clearPicture()
        watch?(Watch.start) // the relay answers with a key frame
    }

    func stop() {
        lock.lock()
        playing = false
        lock.unlock()
        watch?(Watch.stop)
        clearPicture()
    }

    private func clearPicture() {
        if #available(iOS 17.0, *) {
            layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        } else {
            layer.flushAndRemoveImage()
        }
    }

    // MARK: - network queue

    func handle(from: UInt16, kind: Int, data: ArraySlice<UInt8>) {
        let d = Array(data)
        switch kind {
        case Kind.start:
            let w = d.count >= 4 ? Int(d[0]) << 8 | Int(d[1]) : 1280
            let h = d.count >= 4 ? Int(d[2]) << 8 | Int(d[3]) : 720
            needKey = true
            if isPlaying { watch?(Watch.start) }
            DispatchQueue.main.async { self.onSharing?(Info(from: from, width: w, height: h)) }
        case Kind.stop:
            DispatchQueue.main.async { self.onSharing?(nil) }
        case Kind.audio:
            guard isPlaying, d.count >= 3 else { return }
            sound.push(seq: Int(d[0]) << 8 | Int(d[1]), packet: Array(d[2...]))
        case Kind.video:
            guard isPlaying, let flags = d.first else { return }
            if flags & 1 != 0 {
                assembly.removeAll(keepingCapacity: true)
                assembling = true
                assemblyKey = flags & 4 != 0
            }
            guard assembling else { return }
            assembly.append(contentsOf: d.dropFirst())
            if flags & 2 != 0 {
                assembling = false
                show(assembly, key: assemblyKey)
            }
        default:
            break
        }
    }

    private func askKey() {
        needKey = true
        let now = DispatchTime.now()
        guard now.uptimeNanoseconds - lastAsk.uptimeNanoseconds > 1_000_000_000 else { return }
        lastAsk = now
        watch?(Watch.key)
    }

    private func show(_ stream: [UInt8], key: Bool) {
        if needKey && !key { askKey(); return }
        if displayBroken() {
            failures += 1
            flushDisplay()
            if !key { askKey(); return }
        }

        var sample = Data(capacity: stream.count + 16)
        for nal in ScreenPlayer.split(stream) {
            switch stream[nal.lowerBound] & 31 {
            case 7: updateParameters(&sps, stream[nal])
            case 8: updateParameters(&pps, stream[nal])
            case 9: break // access unit delimiter
            default:
                var size = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &size) { sample.append(contentsOf: $0) }
                sample.append(contentsOf: stream[nal])
            }
        }
        if format == nil { format = makeFormat() }
        guard let format = format, !sample.isEmpty, let buffer = makeSample(sample, format) else {
            askKey()
            return
        }
        needKey = false
        enqueue(buffer)
        lock.lock()
        frames += 1
        let first = frames == 1
        lock.unlock()
        if first { DispatchQueue.main.async { self.onFirstFrame?() } }
    }

    private func updateParameters(_ current: inout [UInt8], _ new: ArraySlice<UInt8>) {
        guard !current.elementsEqual(new) else { return }
        current = Array(new)
        format = nil
    }

    /// NAL units of an Annex B stream, without their start codes.
    static func split(_ s: [UInt8]) -> [Range<Int>] {
        var out = [Range<Int>]()
        var begin = -1
        s.withUnsafeBufferPointer { p in
            var i = 0
            while i + 2 < p.count {
                if p[i + 2] > 1 {
                    i += 3
                } else if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 {
                    if begin >= 0 {
                        var end = i
                        while end > begin && p[end - 1] == 0 { end -= 1 } // the 4th byte of a long start code
                        if end > begin { out.append(begin..<end) }
                    }
                    begin = i + 3
                    i += 3
                } else {
                    i += 1
                }
            }
            if begin >= 0 && begin < p.count { out.append(begin..<p.count) }
        }
        return out
    }

    private func makeFormat() -> CMVideoFormatDescription? {
        guard !sps.isEmpty, !pps.isEmpty else { return nil }
        var result: CMVideoFormatDescription?
        sps.withUnsafeBufferPointer { s in
            pps.withUnsafeBufferPointer { p in
                let pointers = [s.baseAddress!, p.baseAddress!]
                let sizes = [s.count, p.count]
                _ = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &result)
            }
        }
        return result
    }

    private func makeSample(_ data: Data, _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block) == noErr, let block = block else { return nil }
        let copied = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = data.count
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr, let sample = sample else { return nil }
        // Live picture: show it the moment it is decoded.
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sample
    }

    // MARK: - display layer, old and new API

    private func enqueue(_ s: CMSampleBuffer) {
        if #available(iOS 17.0, *) { layer.sampleBufferRenderer.enqueue(s) } else { layer.enqueue(s) }
    }

    private func flushDisplay() {
        if #available(iOS 17.0, *) { layer.sampleBufferRenderer.flush() } else { layer.flush() }
    }

    private func displayBroken() -> Bool {
        if #available(iOS 17.0, *) {
            let r = layer.sampleBufferRenderer
            return r.status == .failed || r.requiresFlushToResumeDecoding
        }
        return layer.status == .failed || layer.requiresFlushToResumeDecoding
    }
}

/// The sound of the shared screen, mixed into the microphone's audio engine so the echo canceller knows about it.
final class ScreenSound {
    private let stereo = huinya_stereo_create()
    private let volumeStore = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private(set) var packets = 0
    /// For tests: how loud the audio thread played lately.
    let peak = UnsafeMutablePointer<Float>.allocate(capacity: 1)

    static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!

    init() {
        volumeStore.pointee = 1
        peak.pointee = 0
    }

    var volume: Float {
        get { volumeStore.pointee }
        set { volumeStore.pointee = newValue }
    }

    /// Network queue.
    func push(seq: Int, packet: [UInt8]) {
        guard let stereo = stereo else { return }
        packets += 1
        _ = packet.withUnsafeBufferPointer { huinya_stereo_push(stereo, Int32(seq), $0.baseAddress, Int32($0.count)) }
    }

    /// A fresh node for an engine. The engine must be stopped before the next one is made.
    func makeNode() -> AVAudioSourceNode? {
        guard let stereo = stereo else { return nil }
        let volume = volumeStore, peak = peak
        return AVAudioSourceNode(format: ScreenSound.format) { _, _, count, list -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count == 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            huinya_stereo_pull(stereo, left, right, Int32(count), volume.pointee)
            for i in 0..<Int(count) where abs(left[i]) > peak.pointee { peak.pointee = abs(left[i]) }
            return noErr
        }
    }
}
