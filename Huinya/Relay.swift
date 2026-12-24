import Foundation
import Network

/// Same states as the desktop client.
enum NetState: Equatable {
    case idle        // not connected, user didn't ask
    case connecting  // trying
    case online      // in a room
    case waiting     // something went wrong, retrying by itself
    case failed      // gave up (wrong key etc.), message says why
}

struct Member: Identifiable, Equatable {
    let id: UInt16
    let role: Int
    let name: String

    var isReceiver: Bool { role == 0 }
}

struct ConnectParams {
    var host: String
    var port: UInt16
    var key: String
    var name: String
    var room: String
}

enum Address {
    /// "host", "host:port" or "[v6]:port". Port defaults to 25565 like Minecraft.
    static func parse(_ raw: String) -> (host: String, port: UInt16)? {
        let text = raw.filter { !$0.isWhitespace }
        guard !text.isEmpty else { return nil }
        var host = text
        var port = 25565
        if text.hasPrefix("[") {
            guard let end = text.firstIndex(of: "]") else { return nil }
            host = String(text[text.index(after: text.startIndex)..<end])
            let rest = text[text.index(after: end)...]
            if rest.hasPrefix(":") { port = Int(rest.dropFirst()) ?? 0 }
        } else if let colon = text.lastIndex(of: ":"), text.firstIndex(of: ":") == colon {
            host = String(text[..<colon])
            port = Int(text[text.index(after: colon)...]) ?? 0
        }
        guard !host.isEmpty, port > 0, port < 65536 else { return nil }
        return (host, UInt16(port))
    }
}

/// Wire format (see relay/Proto.java): "HUY1", then [u16 length][u8 type][payload], big endian.
/// Strings are [u8 byte length][UTF-8].
private enum Wire {
    static let magic: [UInt8] = Array("HUY1".utf8)
    static let version: UInt8 = 1
    static let roleSpeaker: UInt8 = 1

    static let cHello: UInt8 = 0x01
    static let cAudio: UInt8 = 0x02
    static let cPing: UInt8 = 0x03
    static let cWatch: UInt8 = 0x06

    static let sWelcome: UInt8 = 0x81
    static let sError: UInt8 = 0x82
    static let sMembers: UInt8 = 0x83
    static let sPong: UInt8 = 0x85
    static let sScreen: UInt8 = 0x86

    static func frame(_ type: UInt8, _ payload: [UInt8]) -> Data {
        let len = payload.count + 1
        var out = [UInt8]()
        out.reserveCapacity(len + 2)
        out.append(UInt8((len >> 8) & 0xFF))
        out.append(UInt8(len & 0xFF))
        out.append(type)
        out.append(contentsOf: payload)
        return Data(out)
    }

    static func putString(_ out: inout [UInt8], _ s: String) {
        // Cut on a character boundary so the relay never sees half a letter.
        var bytes = [UInt8]()
        for ch in s {
            let b = Array(String(ch).utf8)
            if bytes.count + b.count > 255 { break }
            bytes.append(contentsOf: b)
        }
        out.append(UInt8(bytes.count))
        out.append(contentsOf: bytes)
    }
}

private struct Reader {
    let bytes: [UInt8]
    var pos = 0
    var ok = true

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    mutating func u8() -> Int {
        guard pos < bytes.count else { ok = false; return 0 }
        defer { pos += 1 }
        return Int(bytes[pos])
    }

    mutating func u16() -> Int { (u8() << 8) | u8() }

    mutating func u64() -> UInt64 {
        var v: UInt64 = 0
        for _ in 0..<8 { v = (v << 8) | UInt64(u8()) }
        return v
    }

    mutating func str() -> String {
        let n = u8()
        guard ok, pos + n <= bytes.count else { ok = false; return "" }
        defer { pos += n }
        return String(decoding: bytes[pos..<(pos + n)], as: UTF8.self)
    }
}

/// Connection to the relay mod (same address and port as the Minecraft server). Reconnects by itself and keeps the
/// room code. All callbacks arrive on the main queue.
final class RelayClient {
    var onState: ((NetState, String) -> Void)?
    var onMembers: (([Member]) -> Void)?
    var onRtt: ((Int) -> Void)?
    var onRoom: ((String) -> Void)?
    /// A friend's screen: sender, kind, data. The one callback that stays on the network queue.
    var onScreen: ((UInt16, Int, ArraySlice<UInt8>) -> Void)?

    private let queue = DispatchQueue(label: "huinya.net")
    private var params: ConnectParams?
    private var running = false
    private var generation = 0
    private var conn: NWConnection?
    private var ready = false
    private var state: NetState = .idle
    private var room = ""
    private var buffer = [UInt8]()
    private var timer: DispatchSourceTimer?
    private var lastData = DispatchTime.now()

    private static let notResponding = "Сервер не отвечает. Он запущен? Адрес и порт верные?"
    private static let lost = "Связь пропала, переподключаюсь..."

    func start(_ p: ConnectParams) {
        queue.async {
            self.running = false
            self.closeConnection()
            self.params = p
            self.room = p.room
            self.running = true
            self.generation += 1
            self.state = .idle
            self.connect(self.generation)
        }
    }

    func stop() {
        queue.async {
            self.running = false
            self.generation += 1
            self.closeConnection()
            self.setState(.idle, "")
        }
    }

    /// Audio thread → relay. Dropped silently when not in a room.
    func sendAudio(seq: UInt16, packet: Data) {
        queue.async {
            guard self.state == .online, let c = self.conn, packet.count > 0, packet.count <= 1500 else { return }
            var payload = [UInt8(seq >> 8), UInt8(seq & 0xFF)]
            payload.append(contentsOf: packet)
            c.send(content: Wire.frame(Wire.cAudio, payload), completion: .idempotent)
        }
    }

    /// ScreenPlayer.Watch: start or stop watching the shared screen, or ask for a whole picture.
    func sendWatch(_ action: UInt8) {
        queue.async {
            guard self.state == .online, let c = self.conn else { return }
            c.send(content: Wire.frame(Wire.cWatch, [action]), completion: .idempotent)
        }
    }

    // MARK: - queue only

    private func setState(_ s: NetState, _ message: String) {
        state = s
        DispatchQueue.main.async { self.onState?(s, message) }
    }

    private func emitRtt(_ v: Int) {
        DispatchQueue.main.async { self.onRtt?(v) }
    }

    private func closeConnection() {
        timer?.cancel()
        timer = nil
        if let c = conn {
            c.stateUpdateHandler = nil
            c.cancel()
        }
        conn = nil
        ready = false
        buffer.removeAll()
        emitRtt(-1)
    }

    private func connect(_ gen: Int) {
        guard running, gen == generation, let p = params, conn == nil else { return }
        if state != .waiting { setState(.connecting, "") }

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let parameters = NWParameters(tls: nil, tcp: tcp)
        guard let port = NWEndpoint.Port(rawValue: p.port) else {
            running = false
            setState(.failed, "Неверный порт")
            return
        }
        let c = NWConnection(host: NWEndpoint.Host(p.host), port: port, using: parameters)
        conn = c
        c.stateUpdateHandler = { [weak self] st in
            guard let self = self, c === self.conn else { return }
            switch st {
            case .ready:
                self.onReady(c)
            case .waiting(let error), .failed(let error):
                self.fail(c, self.describe(error, host: p.host))
            default:
                break
            }
        }
        c.start(queue: queue)

        queue.asyncAfter(deadline: .now() + 7) { [weak self] in
            guard let self = self, c === self.conn, !self.ready else { return }
            self.fail(c, RelayClient.notResponding)
        }
    }

    private func describe(_ error: NWError, host: String) -> String {
        if ready { return RelayClient.lost }
        if case .dns = error { return "Не нашёл сервер по адресу \(host)" }
        return RelayClient.notResponding
    }

    private func onReady(_ c: NWConnection) {
        guard let p = params else { return }
        ready = true
        lastData = .now()

        var hello: [UInt8] = [Wire.version]
        Wire.putString(&hello, p.key)
        Wire.putString(&hello, p.name)
        hello.append(Wire.roleSpeaker)
        Wire.putString(&hello, room)
        var out = Data(Wire.magic)
        out.append(Wire.frame(Wire.cHello, hello))
        c.send(content: out, completion: .idempotent)

        receive(c)

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self = self, c === self.conn else { return }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - self.lastData.uptimeNanoseconds) / 1e9
            if elapsed > 10 {
                self.fail(c, RelayClient.lost, retryAfter: 2)
                return
            }
            let ms = RelayClient.nowMs()
            var ping = [UInt8]()
            for i in 0..<8 { ping.append(UInt8((ms >> UInt64(56 - 8 * i)) & 0xFF)) }
            c.send(content: Wire.frame(Wire.cPing, ping), completion: .idempotent)
        }
        timer = t
        t.resume()
    }

    private static func nowMs() -> UInt64 { DispatchTime.now().uptimeNanoseconds / 1_000_000 }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, c === self.conn else { return }
            if let data = data, !data.isEmpty {
                self.lastData = .now()
                self.buffer.append(contentsOf: data)
                if !self.parse(c) { return }
            }
            if isComplete || error != nil {
                self.fail(c, RelayClient.lost, retryAfter: 2)
                return
            }
            self.receive(c)
        }
    }

    /// Returns false when the connection was closed while handling a message.
    private func parse(_ c: NWConnection) -> Bool {
        var off = 0
        while buffer.count - off >= 2 {
            let len = (Int(buffer[off]) << 8) | Int(buffer[off + 1])
            if buffer.count - off - 2 < len { break }
            if len >= 1 {
                let type = buffer[off + 2]
                let payload = Array(buffer[(off + 3)..<(off + 2 + len)])
                if !handle(c, type, payload) { return false }
            }
            off += 2 + len
        }
        if off > 0 { buffer.removeFirst(off) }
        return true
    }

    private func handle(_ c: NWConnection, _ type: UInt8, _ payload: [UInt8]) -> Bool {
        var r = Reader(payload)
        switch type {
        case Wire.sWelcome:
            let newRoom = r.str()
            _ = r.u16()
            guard r.ok else { return true }
            room = newRoom
            setState(.online, "")
            DispatchQueue.main.async { self.onRoom?(newRoom) }
        case Wire.sError:
            let kind = r.u8()
            let message = r.str()
            if kind == 0 {
                running = false
                closeConnection()
                setState(.failed, message)
            } else {
                let gen = generation
                closeConnection()
                setState(.waiting, message)
                queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.connect(gen) }
            }
            return false
        case Wire.sMembers:
            let count = r.u8()
            var members = [Member]()
            for _ in 0..<count {
                let id = UInt16(r.u16())
                let role = r.u8()
                let name = r.str()
                guard r.ok else { break }
                members.append(Member(id: id, role: role, name: name))
            }
            DispatchQueue.main.async { self.onMembers?(members) }
        case Wire.sScreen:
            guard payload.count >= 3 else { break }
            onScreen?(UInt16(payload[0]) << 8 | UInt16(payload[1]), Int(payload[2]), payload[3...])
        case Wire.sPong:
            let sent = r.u64()
            if r.ok {
                let now = RelayClient.nowMs()
                emitRtt(now >= sent ? Int(now - sent) : -1)
            }
        default:
            break
        }
        return true
    }

    private func fail(_ c: NWConnection, _ message: String, retryAfter: Double = 3) {
        guard c === conn, running else { return }
        let gen = generation
        closeConnection()
        setState(.waiting, message)
        queue.asyncAfter(deadline: .now() + retryAfter) { [weak self] in self?.connect(gen) }
    }
}
