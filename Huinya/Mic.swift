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
    private var playback: ScreenSound?
    private var playbackNode: AVAudioSourceNode?
    private var observers: [NSObjectProtocol] = []
    private var lastStart = Date.distantPast
    private var watchdog: Timer?
    private var interrupted = false    // a phone call has the microphone
    private var revivals = 0           // restarts in a row that didn't help
    private(set) var restarts = 0

    // audio queue
    private var encoder: OpaquePointer?
    private var pending: [Float] = []
    private var limiter: UnsafeMutableRawPointer?
    private var past: [[Float]] = []   // the last 60 ms before the gate opened
    private var hang = 0
    private var seq: UInt16 = 0
    private var shownDb: Float = -90
    private var meterTick = 0

    private(set) var running = false

    /// The build machine's simulator has no microphone and hangs when asked for one: test the rest without it.
    private let inputDisabled: Bool = {
        #if targetEnvironment(simulator)
        return UserDefaults.standard.bool(forKey: "nomic")
        #else
        return false
        #endif
    }()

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
            if limiter == nil { limiter = huinya_limiter_create() }
            pending.removeAll()
            past.removeAll()
            hang = 0
            shownDb = -90
        }
        guard encoder != nil else { throw MicError.noEncoder }

        try startEngine()
        running = true
        observe()
    }

    func stop() {
        guard running else { return }
        running = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        watchdog?.invalidate()
        watchdog = nil
        interrupted = false
        revivals = 0
        teardownEngine()
        if !inputDisabled && engine.inputNode.isVoiceProcessingEnabled {
            try? engine.inputNode.setVoiceProcessingEnabled(false)
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        queue.sync {
            huinya_encoder_destroy(encoder)
            encoder = nil
            huinya_limiter_destroy(limiter)
            limiter = nil
            pending.removeAll()
        }
        DispatchQueue.main.async { self.onMeter?(-90, false) }
    }

    /// Plays the sound of a friend's screen next to the microphone, nil = stop. The mic pauses for a moment.
    func setPlayback(_ sound: ScreenSound?) {
        guard sound !== playback else { return }
        playback = sound
        restartEngine()
    }

    var playbackRunning: Bool { running && playbackNode != nil && engine.isRunning }
    /// For the simulator test: pieces of sound the microphone has given so far, and how the engine was started.
    private(set) var micBuffers = 0
    private(set) var startedAs = "-"
    var engineRunning: Bool { engine.isRunning }

    // MARK: - engine

    /// Voice processing is picky on some routes, and so may be playback; the plain mic must always work.
    private func startEngine() throws {
        var tries = [(voiceProcessing, playback != nil)]
        if voiceProcessing { tries.append((false, playback != nil)) }
        if playback != nil {
            tries.append((voiceProcessing, false))
            if voiceProcessing { tries.append((false, false)) }
        }
        var lastError: Error = MicError.noInput
        for (vp, play) in tries {
            do {
                try startEngine(voiceProcessing: vp, playback: play)
                startedAs = "vp=\(vp),play=\(play)"
                return
            } catch {
                lastError = error
                teardownEngine()
            }
        }
        throw lastError
    }

    private func startEngine(voiceProcessing vp: Bool, playback play: Bool) throws {
        // Switching it rebuilds the audio unit and the system stops the engine a moment later: only when it really changes.
        if !inputDisabled && engine.inputNode.isVoiceProcessingEnabled != vp {
            try engine.inputNode.setVoiceProcessingEnabled(vp)
        }
        if play, let node = playback?.makeNode() {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: ScreenSound.format)
            playbackNode = node
        }
        if inputDisabled {
            if play {
                engine.prepare()
                try engine.start()
            }
            return
        }
        let input = engine.inputNode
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
        if !inputDisabled { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        if let node = playbackNode {
            engine.disconnectNodeOutput(node)
            engine.detach(node)
            playbackNode = nil
        }
        converter = nil
    }

    private func restartEngine(orStop: Bool = true) {
        guard running else { return }
        restarts += 1
        teardownEngine()
        do {
            try? AVAudioSession.sharedInstance().setActive(true)
            try startEngine()
        } catch {
            guard orStop else { return } // the watchdog tries again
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
            self.interrupted = type == .began
            if type == .ended { self.restartEngine() }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                        queue: .main) { [weak self] _ in
            self?.restartEngine()
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                        queue: .main) { [weak self] _ in
            // Starting the engine itself can post this; the watchdog looks whether it survived.
            guard let self = self, Date().timeIntervalSince(self.lastStart) > 1 else { return }
            self.restartEngine()
        })
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.revive() }
    }

    /// The system can stop the engine without an error. The voice must come back by itself.
    private func revive() {
        guard running, !interrupted, Date().timeIntervalSince(lastStart) > 0.4 else { return }
        if engine.isRunning {
            if Date().timeIntervalSince(lastStart) > 3 { revivals = 0 }
            return
        }
        if inputDisabled && playback == nil { return }
        guard revivals < 8 else { return }
        revivals += 1
        if revivals > 3 { playback = nil } // a friend's voice matters more than the sound of the screen
        restartEngine(orStop: revivals == 8)
    }

    // MARK: - processing

    /// Audio thread: whatever the hardware gives → 48 kHz mono.
    private func convert(_ buffer: AVAudioPCMBuffer) {
        micBuffers += 1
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
        frame.withUnsafeMutableBufferPointer { p in
            huinya_limiter_process(limiter, p.baseAddress, Int32(frameSize), s.gain)
        }
        var sum: Double = 0
        for v in frame { sum += Double(v) * Double(v) }
        let db = Float(10 * log10(sum / Double(frameSize) + 1e-10))
        shownDb = db > shownDb ? db : max(db, shownDb - 1.5)

        // Once open, the gate closes 6 dB lower, so quiet ends of words don't make it flutter.
        let threshold: Float = hang > 0 ? s.gateDb - 6 : s.gateDb
        let open = !s.muted && (s.pushToTalk ? s.keyDown : db > threshold)
        if s.muted {
            past.removeAll()
            hang = min(hang, 1) // muted means now: one faded frame and silence
        }
        if open {
            if hang == 0 {
                // don't cut off the start of the word
                for (n, old) in past.suffix(s.pushToTalk ? 1 : 3).enumerated() {
                    encodeAndSend(n == 0 ? faded(old, fadeIn: true) : old)
                }
            }
            hang = s.pushToTalk ? 8 : 25
        }
        if hang > 0 {
            hang -= 1
            encodeAndSend(hang == 0 ? faded(frame, fadeIn: false) : frame)
        }
        let onAir = hang > 0
        if onAir || s.muted {
            past.removeAll()
        } else {
            past.append(frame)
            if past.count > 3 { past.removeFirst() }
        }

        meterTick += 1
        if meterTick % 2 == 0 {
            let level = shownDb
            DispatchQueue.main.async { self.onMeter?(level, onAir) }
        }
    }

    private func faded(_ pcm: [Float], fadeIn: Bool) -> [Float] {
        var out = pcm
        let step = 1 / Float(pcm.count)
        for i in 0..<out.count { out[i] *= fadeIn ? Float(i) * step : 1 - Float(i) * step }
        return out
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
