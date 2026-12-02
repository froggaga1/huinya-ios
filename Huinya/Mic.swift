import AVFoundation
import Foundation

struct TalkSettings {
    var gain: Float = 1
    var gateDb: Float = -45
    var pushToTalk = false
    var keyDown = false
    var muted = false
}

enum MicError: Error {
    case noInput
    case noEncoder
}

/// Microphone → 48 kHz mono → noise gate / push-to-talk → opus → `send`. Same logic as Speaker::Worker on desktop.
final class MicPipeline {
    /// Called on the audio queue.
    var send: ((UInt16, Data) -> Void)?
    /// Level in dB and whether we're on air. Main queue, ~25 times a second.
    var onMeter: ((Float, Bool) -> Void)?
    /// The system took the mic away for good (e.g. another app). Main queue.
    var onStopped: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "huinya.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var settingsStore = TalkSettings()

    private let frameSize = 960
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1,
                                          interleaved: false)!
    private var converter: AVAudioConverter?
    private var voiceProcessing = false
    private var observers: [NSObjectProtocol] = []
    private var lastStart = Date.distantPast

    // audio queue
    private var encoder: OpaquePointer?
    private var pending: [Float] = []
    private var prev: [Float] = []
    private var hang = 0
    private var seq: UInt16 = 0
    private var shownDb: Float = -90
    private var meterTick = 0

    private(set) var running = false

    var settings: TalkSettings {
        get { lock.lock(); defer { lock.unlock() }; return settingsStore }
        set { lock.lock(); settingsStore = newValue; lock.unlock() }
    }

    func start(voiceProcessing vp: Bool) throws {
        if running { stop() }
        voiceProcessing = vp

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: vp ? .voiceChat : .default,
                                options: [.allowBluetooth, .defaultToSpeaker, .mixWithOthers])
        try? session.setPreferredSampleRate(48000)
        try? session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)

        queue.sync {
            if encoder == nil { encoder = huinya_encoder_create() }
            pending.removeAll()
            prev.removeAll()
            hang = 0
            shownDb = -90
        }
        guard encoder != nil else { throw MicError.noEncoder }

        do {
            try startEngine(voiceProcessing: vp)
        } catch {
            // Voice processing is picky on some routes; plain mic always works.
            guard vp else { throw error }
            teardownEngine()
            try startEngine(voiceProcessing: false)
        }
        running = true
        observe()
    }

    func stop() {
        guard running else { return }
        running = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        teardownEngine()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        queue.sync {
            huinya_encoder_destroy(encoder)
            encoder = nil
            pending.removeAll()
        }
        DispatchQueue.main.async { self.onMeter?(-90, false) }
    }

    // MARK: - engine

    private func startEngine(voiceProcessing vp: Bool) throws {
        let input = engine.inputNode
        if vp { try input.setVoiceProcessingEnabled(true) }
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0,
              let conv = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw MicError.noInput
        }
        conv.downmix = true
        converter = conv
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.convert(buffer)
        }
        engine.prepare()
        try engine.start()
        lastStart = Date()
    }

    private func teardownEngine() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if engine.inputNode.isVoiceProcessingEnabled {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
        converter = nil
    }

    private func restartEngine() {
        guard running else { return }
        teardownEngine()
        do {
            try? AVAudioSession.sharedInstance().setActive(true)
            do {
                try startEngine(voiceProcessing: voiceProcessing)
            } catch {
                teardownEngine()
                try startEngine(voiceProcessing: false)
            }
        } catch {
            stop()
            DispatchQueue.main.async { self.onStopped?("Микрофон занят другим приложением") }
        }
    }

    private func observe() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session,
                                        queue: .main) { [weak self] note in
            guard let self = self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .ended { self.restartEngine() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                        queue: .main) { [weak self] _ in
            self?.restartEngine()
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                        queue: .main) { [weak self] _ in
            // Starting the engine itself can post this; only react to real route changes.
            guard let self = self, Date().timeIntervalSince(self.lastStart) > 1 else { return }
            self.restartEngine()
        })
    }

    // MARK: - processing

    /// Audio thread: whatever the hardware gives → 48 kHz mono.
    private func convert(_ buffer: AVAudioPCMBuffer) {
        guard let conv = converter, buffer.frameLength > 0 else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        let status = conv.convert(to: out, error: &error) { _, inputStatus in
            if fed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, out.frameLength > 0, let channel = out.floatChannelData else { return }
        let samples = Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
        queue.async { [weak self] in self?.append(samples) }
    }

    private func append(_ samples: [Float]) {
        guard encoder != nil else { return }
        pending.append(contentsOf: samples)
        while pending.count >= frameSize {
            let frame = Array(pending[0..<frameSize])
            pending.removeFirst(frameSize)
            process(frame)
        }
        // Never let a hiccup pile up delay.
        if pending.count > frameSize * 10 { pending.removeAll() }
    }

    private func process(_ input: [Float]) {
        let s = settings
        var frame = input
        var sum: Double = 0
        for i in 0..<frameSize {
            let v = max(-1, min(1, frame[i] * s.gain))
            frame[i] = v
            sum += Double(v) * Double(v)
        }
        let db = Float(10 * log10(sum / Double(frameSize) + 1e-10))
        shownDb = db > shownDb ? db : max(db, shownDb - 1.5)

        let open = !s.muted && (s.pushToTalk ? s.keyDown : db > s.gateDb)
        if open {
            if hang == 0 && !prev.isEmpty { encodeAndSend(prev) } // don't cut off the first syllable
            hang = s.pushToTalk ? 5 : 15
        }
        if hang > 0 {
            encodeAndSend(frame)
            hang -= 1
        }
        let onAir = hang > 0
        prev = frame

        meterTick += 1
        if meterTick % 2 == 0 {
            let level = shownDb
            DispatchQueue.main.async { self.onMeter?(level, onAir) }
        }
    }

    private func encodeAndSend(_ pcm: [Float]) {
        guard let enc = encoder else { return }
        var packet = [UInt8](repeating: 0, count: 1500)
        let len = pcm.withUnsafeBufferPointer { inPtr in
            packet.withUnsafeMutableBufferPointer { outPtr in
                huinya_encode(enc, inPtr.baseAddress, outPtr.baseAddress, 1500)
            }
        }
        if len > 0 { send?(seq, Data(packet[0..<Int(len)])) }
        seq &+= 1
    }
}
