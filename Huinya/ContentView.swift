import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    Header().appearIn(0)
                    TalkOrb().padding(.top, 6).appearIn(0.05)
                    LevelMeter().appearIn(0.1)
                    ConnectButton().appearIn(0.15)
                    StatusBanner()
                    if model.active && model.netState == .online {
                        MembersCard().transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if model.active && model.shared != nil {
                        ScreenCard().transition(.move(edge: .top).combined(with: .opacity))
                    }
                    InviteCard().appearIn(0.2)
                    MicCard().appearIn(0.25)
                    Footer().appearIn(0.3)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
                .animation(Theme.spring, value: model.active)
                .animation(Theme.spring, value: model.netState)
                .animation(Theme.spring, value: model.message)
            }
            .scrollDismissesKeyboard(.interactively)
            ToastView()
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $model.screenOpen) { ScreenView().environmentObject(model) }
        .onChange(of: scenePhase) { model.scenePhaseChanged($0) }
        .alert("Нет доступа к микрофону", isPresented: $model.micDenied) {
            Button("Открыть настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Разреши микрофон: Настройки → Хуйня → Микрофон.")
        }
        .onOpenURL { url in model.applyInvite(url.absoluteString) }
    }
}

// MARK: - background

private struct Backdrop: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.accent.opacity(model.onAir ? 0.16 : (model.active ? 0.07 : 0.035)), .clear],
                           center: .init(x: 0.5, y: 0.22), startRadius: 10, endRadius: 420)
                .animation(.easeInOut(duration: 0.5), value: model.onAir)
                .animation(.easeInOut(duration: 0.8), value: model.active)
        }
        .ignoresSafeArea()
    }
}

// MARK: - header

private struct Header: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ХУЙНЯ")
                    .font(.system(size: 30, weight: .black, design: .rounded))
                    .foregroundColor(Theme.text)
                Text("твой голос — в микрофон друга")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.muted)
            }
            Spacer()
            StatusPill()
        }
    }
}

private struct StatusPill: View {
    @EnvironmentObject var model: AppModel

    private var text: String {
        switch model.netState {
        case .idle: return "не подключён"
        case .connecting: return "подключаюсь"
        case .online: return model.rtt >= 0 ? "\(model.rtt) мс" : "в комнате"
        case .waiting: return "жду сервер"
        case .failed: return "ошибка"
        }
    }

    private var color: Color {
        switch model.netState {
        case .idle: return Theme.muted
        case .connecting, .waiting: return Theme.warn
        case .online: return Theme.accent
        case .failed: return Theme.danger
        }
    }

    private var pulsing: Bool { model.netState == .connecting || model.netState == .waiting }

    var body: some View {
        HStack(spacing: 7) {
            PulseDot(color: color, pulsing: pulsing)
            Text(text)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(Theme.text)
                .monospacedDigit()
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
        .animation(Theme.spring, value: text)
    }
}

private struct PulseDot: View {
    let color: Color
    let pulsing: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !pulsing)) { ctx in
            let phase = pulsing ? ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 : 1
            ZStack {
                Circle()
                    .fill(color.opacity(0.5))
                    .frame(width: 8, height: 8)
                    .scaleEffect(1 + phase * 1.6)
                    .opacity(pulsing ? 1 - phase : 0)
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .shadow(color: color.opacity(0.8), radius: 4)
            }
        }
        .frame(width: 14, height: 14)
    }
}

// MARK: - orb

private struct TalkOrb: View {
    @EnvironmentObject var model: AppModel
    @State private var pressed = false

    private var level: Double { min(max((Double(model.levelDb) + 65) / 55, 0), 1) }

    private var hot: Bool { model.onAir && !model.muted }

    private var icon: String {
        if !model.active { return "power" }
        if model.muted { return "mic.slash.fill" }
        return "mic.fill"
    }

    private var hint: String {
        if !model.active { return "Нажми, чтобы подключиться" }
        if model.netState != .online { return "Подключаюсь к серверу…" }
        if model.muted { return "Микрофон выключен — нажми, чтобы включить" }
        if model.pushToTalk { return model.talkHeld ? "Говори!" : "Держи кружок и говори" }
        return model.onAir ? "Тебя слышно" : "Просто говори — включится само"
    }

    var body: some View {
        VStack(spacing: 14) {
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !model.active)) { ctx in
                orb(time: ctx.date.timeIntervalSinceReferenceDate)
            }
            .frame(width: 230, height: 230)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in press() }
                    .onEnded { _ in release() }
            )
            .accessibilityLabel(Text(hint))
            .accessibilityAddTraits(.isButton)

            Text(hint)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(hot ? Theme.accent : Theme.muted)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: hint)
                .frame(height: 22)
        }
    }

    @ViewBuilder
    private func orb(time t: Double) -> some View {
        let breathe = model.active ? sin(t * 2.2) * 0.012 : 0
        ZStack {
            // ripples while on air
            ForEach(0..<3, id: \.self) { i in
                let phase = (t * 0.7 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                Circle()
                    .stroke(Theme.accent.opacity(hot ? (1 - phase) * 0.5 : 0), lineWidth: 2)
                    .frame(width: 170, height: 170)
                    .scaleEffect(1 + phase * 0.5)
            }
            // glow that follows the voice
            Circle()
                .fill(Theme.accent.opacity(model.active && !model.muted ? 0.10 + level * 0.30 : 0))
                .frame(width: 170, height: 170)
                .blur(radius: 26)
                .scaleEffect(0.95 + level * 0.3)
                .animation(.easeOut(duration: 0.12), value: level)
            // the button itself
            Circle()
                .fill(
                    LinearGradient(colors: hot
                                   ? [Color(hex: 0xD8FF6E), Theme.accent]
                                   : [Color(hex: 0x22252E), Color(hex: 0x16181F)],
                                   startPoint: .top, endPoint: .bottom)
                )
                .frame(width: 170, height: 170)
                .overlay(
                    Circle().stroke(hot ? Color.white.opacity(0.35) : Theme.border, lineWidth: 1.5)
                )
                .overlay(
                    Circle()
                        .trim(from: 0, to: model.active && !model.muted ? 0.02 + level * 0.98 : 0)
                        .stroke(hot ? Theme.accentInk.opacity(0.35) : Theme.accent.opacity(0.85),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(8)
                        .animation(.easeOut(duration: 0.1), value: level)
                )
                .shadow(color: hot ? Theme.accent.opacity(0.45) : .black.opacity(0.5), radius: hot ? 30 : 18, y: 8)
            Image(systemName: icon)
                .font(.system(size: 54, weight: .semibold))
                .foregroundColor(hot ? Theme.accentInk : (model.muted ? Theme.danger : Theme.text))
                .scaleEffect(hot ? 1.06 : 1)
        }
        .scaleEffect((pressed ? 0.93 : 1) + breathe)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: pressed)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: hot)
        .animation(.easeInOut(duration: 0.25), value: model.muted)
    }

    private var holdToTalk: Bool { model.active && model.pushToTalk && !model.muted }

    private func press() {
        guard !pressed else { return }
        pressed = true
        if holdToTalk {
            model.talkHeld = true
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        }
    }

    private func release() {
        pressed = false
        if model.talkHeld {
            model.talkHeld = false
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            return
        }
        if !model.active {
            model.connect()
        } else {
            model.muted.toggle()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

// MARK: - meter

private struct LevelMeter: View {
    @EnvironmentObject var model: AppModel

    private func pos(_ db: Float) -> CGFloat { CGFloat(min(max((db + 70) / 60, 0), 1)) }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.field)
                Capsule()
                    .fill(LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.accent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(10, w * (model.active ? pos(model.levelDb) : 0)))
                    .opacity(model.active && !model.muted ? 1 : 0.25)
                    .animation(.linear(duration: 0.08), value: model.levelDb)
                if !model.pushToTalk {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Theme.text)
                        .frame(width: 3, height: 18)
                        .offset(x: w * pos(model.gateDb) - 1.5)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .animation(Theme.spring, value: model.gateDb)
                        .transition(.opacity)
                }
            }
        }
        .frame(height: 10)
        .padding(.horizontal, 24)
        .animation(Theme.spring, value: model.pushToTalk)
    }
}

// MARK: - connect

private struct ConnectButton: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Button(action: { model.toggleConnection() }) {
            HStack(spacing: 10) {
                Image(systemName: model.active ? "xmark" : "bolt.fill")
                    .font(.system(size: 16, weight: .bold))
                Text(model.active ? "Отключиться" : "Подключиться")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
            }
            .foregroundColor(model.active ? Theme.danger : Theme.accentInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                Capsule().fill(model.active ? Theme.card : Theme.accent)
            )
            .overlay(
                Capsule().stroke(model.active ? Theme.danger.opacity(0.4) : Color.clear, lineWidth: 1)
            )
            .shadow(color: model.active ? .clear : Theme.accent.opacity(0.35), radius: 16, y: 6)
        }
        .buttonStyle(PressStyle())
    }
}

private struct StatusBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.message.isEmpty {
            let fatal = model.netState == .failed
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: fatal ? "exclamationmark.octagon.fill" : "arrow.triangle.2.circlepath")
                    .foregroundColor(fatal ? Theme.danger : Theme.warn)
                    .font(.system(size: 16, weight: .semibold))
                Text(model.message)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill((fatal ? Theme.danger : Theme.warn).opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke((fatal ? Theme.danger : Theme.warn).opacity(0.3), lineWidth: 1)
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - members

private struct MembersCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("В комнате", icon: "person.2.fill") {
            if model.members.isEmpty {
                Text("Пока никого")
                    .font(.system(size: 15))
                    .foregroundColor(Theme.muted)
            } else {
                VStack(spacing: 10) {
                    ForEach(model.members) { m in
                        MemberRow(member: m)
                            .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                    removal: .opacity))
                    }
                }
                .animation(Theme.spring, value: model.members)
            }
            if model.receiverNames.isEmpty {
                Text("Друг с ПК ещё не зашёл — голос никуда не идёт.")
                    .font(.system(size: 13))
                    .foregroundColor(Theme.warn)
            }
        }
    }
}

private struct MemberRow: View {
    let member: Member

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(member.isReceiver ? Theme.accent.opacity(0.15) : Theme.field)
                Text(String(member.name.prefix(1)).uppercased())
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(member.isReceiver ? Theme.accent : Theme.text)
            }
            .frame(width: 36, height: 36)
            Text(member.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.text)
                .lineLimit(1)
            Spacer()
            Label(member.isReceiver ? "принимает" : "говорит",
                  systemImage: member.isReceiver ? "headphones" : "mic.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(member.isReceiver ? Theme.accent : Theme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Theme.field))
        }
    }
}

// MARK: - invite

private struct InviteCard: View {
    @EnvironmentObject var model: AppModel
    @State private var manual = false

    var body: some View {
        Card("Приглашение", icon: "link") {
            if model.hasInvite {
                VStack(spacing: 8) {
                    InfoRow(label: "Сервер", value: model.address, mono: false)
                    InfoRow(label: "Комната", value: model.room, mono: true, accent: true)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                Text("Друг на ПК жмёт «Скопировать приглашение» и кидает тебе. Скопируй его и нажми кнопку ниже.")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: paste) {
                HStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard.fill")
                    Text("Вставить приглашение")
                }
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(model.hasInvite ? Theme.text : Theme.accentInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Capsule().fill(model.hasInvite ? Theme.field : Theme.accent))
            }
            .buttonStyle(PressStyle())

            FieldBox(label: "Твой ник", text: $model.name, placeholder: "iPhone")
                .disabled(model.active)
                .opacity(model.active ? 0.5 : 1)

            Button(action: { withAnimation(Theme.spring) { manual.toggle() } }) {
                HStack {
                    Text("Ввести вручную")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .rotationEffect(.degrees(manual ? 180 : 0))
                }
                .foregroundColor(Theme.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if manual {
                VStack(spacing: 12) {
                    FieldBox(label: "Адрес сервера (как в Майнкрафте)", text: $model.address, placeholder: "play.example.net")
                    FieldBox(label: "Ключ", text: $model.key, placeholder: "из /huinya", mono: true)
                    FieldBox(label: "Код комнаты", text: $model.room, placeholder: "ABCD", mono: true, uppercase: true)
                }
                .disabled(model.active)
                .opacity(model.active ? 0.5 : 1)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(Theme.spring, value: model.hasInvite)
    }

    private func paste() {
        let text = UIPasteboard.general.string ?? ""
        model.applyInvite(text)
    }
}

private struct InfoRow: View {
    let label: String
    let value: String
    var mono = false
    var accent = false

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(Theme.muted)
            Spacer()
            Text(value)
                .font(mono ? .system(size: 16, weight: .bold, design: .monospaced) : .system(size: 15, weight: .semibold))
                .foregroundColor(accent ? Theme.accent : Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.field))
    }
}

// MARK: - mic settings

private struct MicCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Микрофон", icon: "waveform") {
            ModePicker(pushToTalk: $model.pushToTalk)

            SliderRow(title: "Громкость", value: "\(Int((model.gain * 100).rounded()))%") {
                Slider(value: $model.gain, in: 0...4, step: 0.05)
            }

            if !model.pushToTalk {
                SliderRow(title: "Порог шумодава", value: "\(Int(model.gateDb.rounded())) дБ") {
                    Slider(value: $model.gateDb, in: -70...(-10), step: 1)
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                Text("Ловит шум, когда молчишь — двигай вправо. Обрезает слова — влево. Белая черта на полоске громкости — это порог.")
                    .font(.system(size: 12))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }

            Toggle(isOn: $model.voiceProcessing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Шумодав iPhone")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.text)
                    Text("Убирает эхо и фон, выравнивает громкость")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                }
            }
            .tint(Theme.accent)
        }
        .animation(Theme.spring, value: model.pushToTalk)
    }
}

private struct ModePicker: View {
    @Binding var pushToTalk: Bool
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 4) {
            segment("Голосом", icon: "waveform", selected: !pushToTalk) { pushToTalk = false }
            segment("По кнопке", icon: "hand.tap.fill", selected: pushToTalk) { pushToTalk = true }
        }
        .padding(4)
        .background(Capsule().fill(Theme.field))
    }

    private func segment(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: {
            guard !selected else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { action() }
        }) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 14, weight: .bold, design: .rounded))
            .foregroundColor(selected ? Theme.accentInk : Theme.muted)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background {
                if selected {
                    Capsule().fill(Theme.accent).matchedGeometryEffect(id: "mode", in: ns)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct SliderRow<S: View>: View {
    let title: String
    let value: String
    let slider: S

    init(title: String, value: String, @ViewBuilder slider: () -> S) {
        self.title = title
        self.value = value
        self.slider = slider()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.text)
                Spacer()
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundColor(Theme.accent)
                    .monospacedDigit()
            }
            slider.tint(Theme.accent)
        }
    }
}

// MARK: - footer & toast

private struct Footer: View {
    var body: some View {
        Text("Можно свернуть приложение — голос идёт и в фоне.\nОранжевая точка вверху экрана = микрофон работает.")
            .font(.system(size: 12))
            .foregroundColor(Theme.muted.opacity(0.8))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
    }
}

private struct ToastView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack {
            Spacer()
            if let toast = model.toast {
                Text(toast)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.text)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color(hex: 0x262A35)))
                    .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast)
            }
        }
        .allowsHitTesting(false)
    }
}
