#if targetEnvironment(simulator)
import Foundation

/// Used by .github/workflows/screen-test.yml only, not in the real app: connects by itself and writes down what it got.
extension AppModel {
    func selfTestIfAsked() {
        guard UserDefaults.standard.bool(forKey: "selftest") else { return }
        connect()
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("selftest.txt")
        var log = ""
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            log += "active=\(self.active) net=\(self.netState) shared=\(self.shared != nil) open=\(self.screenOpen) ready=\(self.screenReady)"
                + " frames=\(self.screen.frames) failures=\(self.screen.failures) sound=\(self.screen.sound.packets)"
                + " played=\(self.screen.sound.peak.pointee) playback=\(self.playbackRunning) mic=\(self.micReport) toast=\(self.toast ?? "-")\n"
            self.screen.sound.peak.pointee = 0
            try? log.write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
#endif
