import AVFoundation
import SwiftUI
import UIKit

/// The card on the main page while a friend is showing their screen.
struct ScreenCard: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Card("Экран друга", icon: "display") {
            Text("\(model.sharerName) показывает экран")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Theme.text)
            Button(action: { model.screenOpen = true }) {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                    Text("Смотреть")
                }
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundColor(Theme.accentInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Capsule().fill(Theme.accent))
            }
            .buttonStyle(PressStyle())
            Toggle(isOn: $model.screenAuto) {
                Text("Открывать сразу на весь экран")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.text)
            }
            .tint(Theme.accent)
        }
    }
}

/// The friend's screen on the whole phone. The app itself is portrait-only, so the picture is turned on its side here:
/// it works with the rotation lock on as well.
struct ScreenView: View {
    @EnvironmentObject var model: AppModel
    @State private var controls = true
    @State private var flipped = false
    @State private var hideWork: DispatchWorkItem?

    var body: some View {
        GeometryReader { geo in
            let portraitVideo = (model.shared?.height ?? 0) > (model.shared?.width ?? 1)
            let wide = portraitVideo ? geo.size : CGSize(width: geo.size.height, height: geo.size.width)
            ZStack {
                LayerView(layer: model.screen.layer)
                if !model.screenReady { waiting }
                if controls { overlay.transition(.opacity) }
            }
            .frame(width: wide.width, height: wide.height)
            .contentShape(Rectangle())
            .onTapGesture { controls ? hide() : show() }
            .rotationEffect(.degrees((portraitVideo ? 0 : 90) + (flipped ? 180 : 0)))
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .background(Color.black)
        .ignoresSafeArea()
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear(perform: show)
        .onDisappear { hideWork?.cancel() }
    }

    private var waiting: some View {
        VStack(spacing: 14) {
            ProgressView().tint(Theme.accent).scaleEffect(1.3)
            Text("Жду картинку…")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Theme.muted)
        }
    }

    private var overlay: some View {
        VStack {
            HStack(spacing: 12) {
                Text(model.sharerName)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
                round("rotate.right") {
                    withAnimation(Theme.spring) { flipped.toggle() }
                    show()
                }
                round("xmark") { model.closeScreen() }
            }
            Spacer()
            HStack(spacing: 12) {
                Image(systemName: model.screenVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundColor(.white)
                    .frame(width: 26)
                Slider(value: $model.screenVolume, in: 0...2) { editing in if !editing { show() } }
                    .tint(Theme.accent)
                    .frame(maxWidth: 260)
                Spacer()
                Text(model.pushToTalk ? "Микрофон: по кнопке" : (model.muted ? "Микрофон выключен" : "Тебя слышно, говори"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 64) // clear of the camera cut-out on either side
        .padding(.vertical, 22)
        .background(
            LinearGradient(colors: [.black.opacity(0.65), .clear, .clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }

    private func round(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.18)))
        }
        .buttonStyle(PressStyle())
    }

    private func show() {
        hideWork?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { controls = true }
        let work = DispatchWorkItem { hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        withAnimation(.easeIn(duration: 0.3)) { controls = false }
    }
}

private struct LayerView: UIViewRepresentable {
    let layer: CALayer

    final class Host: UIView {
        var content: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.content = layer
        view.layer.addSublayer(layer)
        return view
    }

    func updateUIView(_ view: Host, context: Context) {}
}
