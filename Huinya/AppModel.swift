import AVFoundation
import SwiftUI
import UIKit

final class AppModel: ObservableObject {
    private let defaults = UserDefaults.standard
    private let relay = RelayClient()
    private let mic = MicPipeline()
    let screen = ScreenPlayer()

    // Remembered between launches.
    @Published var address: String { didSet { defaults.set(address, forKey: "address") } }
    @Published var key: String { didSet { defaults.set(key, forKey: "key") } }
    @Published var room: String { didSet { defaults.set(room, forKey: "room") } }
    @Published var name: String { didSet { defaults.set(name, forKey: "name") } }
    @Published var pushToTalk: Bool { didSet { defaults.set(pushToTalk, forKey: "ptt"); pushSettings() } }
    @Published var gain: Float { didSet { defaults.set(gain, forKey: "gain"); pushSettings() } }
    @Published var gateDb: Float { didSet { defaults.set(gateDb, forKey: "gate"); pushSettings() } }
    @Published var voiceProcessing: Bool {
        didSet {
            defaults.set(voiceProcessing, forKey: "vp")
            if active { restartMic() }
        }
    }

    /// A friend's screen opens by itself as soon as they share it.
    @Published var screenAuto: Bool { didSet { defaults.set(screenAuto, forKey: "screenAuto") } }
    @Published var screenVolume: Float {
        didSet {
            defaults.set(screenVolume, forKey: "screenVolume")
            screen.sound.volume = screenVolume
        }
    }

    // Live.
    @Published private(set) var shared: ScreenPlayer.Info?
    @Published var screenOpen = false { didSet { if screenOpen != oldValue { screenOpenChanged() } } }
    @Published private(set) var screenReady = false
    @Published var muted = false { didSet { pushSettings() } }
    @Published var talkHeld = false { didSet { pushSettings() } }
    @Published private(set) var active = false
    @Published private(set) var netState: NetState = .idle
    @Published private(set) var message = ""
    @Published private(set) var members: [Member] = []
    @Published private(set) var rtt = -1
    @Published private(set) var levelDb: Float = -90
    @Published private(set) var onAir = false
    @Published var toast: String?
    @Published var micDenied = false

    private var toastWork: DispatchWorkItem?
    private var screenDismissed = false
    private var reconnectWork: DispatchWorkItem?

    init() {
        address = defaults.string(forKey: "address") ?? ""
        key = defaults.string(forKey: "key") ?? ""
        room = defaults.string(forKey: "room") ?? ""
        name = defaults.string(forKey: "name") ?? ""
        pushToTalk = defaults.bool(forKey: "ptt")
        gain = defaults.object(forKey: "gain") as? Float ?? 1
        gateDb = defaults.object(forKey: "gate") as? Float ?? -45
        voiceProcessing = defaults.object(forKey: "vp") as? Bool ?? true
        screenAuto = defaults.object(forKey: "screenAuto") as? Bool ?? true
        screenVolume = defaults.object(forKey: "screenVolume") as? Float ?? 1

        relay.onState = { [weak self] state, message in
            guard let self = self else { return }
            self.netState = state
            self.message = message
            if state == .failed { self.stopAll(keepMessage: true) }
            if state != .online { self.members = [] }
            if state == .online { self.screenAfterReconnect() }
        }
        relay.onScreen = { [weak self] from, kind, data in self?.screen.handle(from: from, kind: kind, data: data) }
        screen.watch = { [weak self] action in self?.relay.sendWatch(action) }
        screen.sound.volume = screenVolume
        screen.onSharing = { [weak self] info in self?.sharingChanged(info) }
        screen.onFirstFrame = { [weak self] in withAnimation(.easeOut(duration: 0.3)) { self?.screenReady = true } }
        relay.onMembers = { [weak self] in self?.members = $0 }
        relay.onRtt = { [weak self] in self?.rtt = $0 }
        relay.onRoom = { [weak self] code in
            guard let self = self, !code.isEmpty, self.room != code else { return }
            self.room = code
        }
        mic.send = { [weak self] seq, packet in self?.relay.sendAudio(seq: seq, packet: packet) }
        mic.onMeter = { [weak self] level, onAir in
            guard let self = self else { return }
            self.levelDb = level
            if self.onAir != onAir { self.onAir = onAir }
        }
        mic.onStopped = { [weak self] why in
            self?.stopAll(keepMessage: false)
            self?.showToast(why)
        }
        pushSettings()
    }

    var playbackRunning: Bool { mic.playbackRunning }
    var micReport: String { "\(mic.micBuffers) \(mic.startedAs) running=\(mic.engineRunning) restarts=\(mic.restarts)" }

    var hasInvite: Bool { !address.trimmed.isEmpty && !key.trimmed.isEmpty && !room.trimmed.isEmpty }

    var receiverNames: [String] { members.filter { $0.isReceiver }.map { $0.name } }

    // MARK: - friend's screen

    var sharerName: String {
        guard let shared = shared else { return "" }
        return members.first { $0.id == shared.from }?.name ?? "Друг"
    }

    private func sharingChanged(_ info: ScreenPlayer.Info?) {
        reconnectWork?.cancel()
        let isNew = shared == nil
        withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) { shared = info }
        guard info != nil else {
            screenDismissed = false
            screenOpen = false
            return
        }
        if isNew && active && screenAuto && !screenDismissed && !screenOpen { screenOpen = true }
    }

    /// Back in the room: if the screen is still shared, the relay says so at once.
    private func screenAfterReconnect() {
        guard shared != nil else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sharingChanged(nil) }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func closeScreen() {
        screenDismissed = true
        screenOpen = false
    }

    private func screenOpenChanged() {
        UIApplication.shared.isIdleTimerDisabled = screenOpen
        if screenOpen {
            screenReady = false
            screen.start()
            mic.setPlayback(screen.sound)
        } else {
            screen.stop()
            mic.setPlayback(nil)
        }
    }

    /// Nobody sees the picture in the background: don't spend mobile data on it. The voice keeps going.
    func scenePhaseChanged(_ phase: ScenePhase) {
        guard screenOpen else { return }
        if phase == .background {
            screen.stop()
        } else if phase == .active, !screen.isPlaying {
            screenReady = false
            screen.start()
        }
    }

    // MARK: - actions

    func toggleConnection() {
        active ? disconnect() : connect()
    }

    func connect() {
        guard let target = Address.parse(address) else {
            showToast("Впиши адрес сервера или вставь приглашение")
            return
        }
        guard !key.trimmed.isEmpty else { showToast("Нужен ключ — он есть в приглашении"); return }
        guard !room.trimmed.isEmpty else { showToast("Нужен код комнаты — вставь приглашение"); return }

        requestMic { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                self.micDenied = true
                return
            }
            do {
                try self.mic.start(voiceProcessing: self.voiceProcessing)
            } catch {
                self.showToast("Не получилось включить микрофон")
                return
            }
            self.message = ""
            self.active = true
            let nick = self.name.trimmed.isEmpty ? "iPhone" : self.name.trimmed
            self.relay.start(ConnectParams(host: target.host, port: target.port, key: self.key.trimmed,
                                           name: nick, room: self.room.trimmed.uppercased()))
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    func disconnect() {
        stopAll(keepMessage: false)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func stopAll(keepMessage: Bool) {
        screenOpen = false
        shared = nil
        screenDismissed = false
        reconnectWork?.cancel()
        if !keepMessage { relay.stop() }
        mic.stop()
        active = false
        talkHeld = false
        onAir = false
        levelDb = -90
        rtt = -1
        members = []
        if !keepMessage {
            netState = .idle
            message = ""
        }
    }

    private func restartMic() {
        do {
            try mic.start(voiceProcessing: voiceProcessing)
        } catch {
            disconnect()
            showToast("Не получилось включить микрофон")
        }
    }

    /// Accepts "huinya:host/key/ROOM" (what the desktop app copies) or just a room code.
    func applyInvite(_ raw: String) {
        var text = raw.trimmed
        if let range = text.range(of: "huinya:", options: [.caseInsensitive]) {
            text = String(text[range.upperBound...])
            if let end = text.firstIndex(where: { $0.isWhitespace }) { text = String(text[..<end]) }
            while text.hasPrefix("/") { text.removeFirst() }
            if let last = text.lastIndex(of: "/"), last != text.startIndex {
                let head = text[..<last]
                if let prev = head.lastIndex(of: "/") {
                    let newAddress = String(text[..<prev])
                    let newKey = String(text[text.index(after: prev)..<last])
                    let newRoom = String(text[text.index(after: last)...]).uppercased()
                    if !newAddress.isEmpty && !newKey.isEmpty && !newRoom.isEmpty {
                        let wasActive = active
                        if wasActive { disconnect() }
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
                            address = newAddress
                            key = newKey
                            room = newRoom
                        }
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        showToast(wasActive ? "Новое приглашение — подключайся заново" : "Приглашение вставлено — жми «Подключиться»")
                        return
                    }
                }
            }
        } else if !text.isEmpty, text.count <= 20, !text.contains(" "), !text.contains("/") {
            room = text.uppercased()
            showToast("Код комнаты вставлен")
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        showToast("Это не приглашение. Попроси друга нажать «Скопировать приглашение»")
    }

    func showToast(_ text: String) {
        toastWork?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { toast = text }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeInOut(duration: 0.3)) { self?.toast = nil }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    private func pushSettings() {
        var s = mic.settings
        s.gain = gain
        s.gateDb = gateDb
        s.pushToTalk = pushToTalk
        s.keyDown = talkHeld
        s.muted = muted
        mic.settings = s
    }

    private func requestMic(_ done: @escaping (Bool) -> Void) {
        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission { granted in
                DispatchQueue.main.async { done(granted) }
            }
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                DispatchQueue.main.async { done(granted) }
            }
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
