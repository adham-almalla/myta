import SwiftUI

@main
struct MytaApp: App {
    @StateObject private var model = MytaModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if model.showWelcome {
                    WelcomeView()
                } else {
                    MainView()
                }
            }
            .environmentObject(model)
            .onOpenURL { url in
                model.restore(from: url)
            }
        }
    }
}
