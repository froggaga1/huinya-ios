import SwiftUI

@main
struct HuinyaApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                #if targetEnvironment(simulator)
                .onAppear { model.selfTestIfAsked() }
                #endif
        }
    }
}
