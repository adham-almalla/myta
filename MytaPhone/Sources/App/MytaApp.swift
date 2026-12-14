import SwiftUI

@main
struct MytaApp: App {
    @UIApplicationDelegateAdaptor(MytaAppDelegate.self) private var appDelegate
    @StateObject private var model = MytaModel.shared

    /// The simulator has no glasses: it shows the main screen anyway, to look at the design.
    #if targetEnvironment(simulator)
    static let simulatorDemo = true
    #else
    static let simulatorDemo = false
    #endif

    init() {
        // Settings and other system bars in the same face.
        let nav = UINavigationBar.appearance()
        if let title = UIFont(name: "BricolageMyta-SemiBold", size: 17) { nav.titleTextAttributes = [.font: title] }
        if let large = UIFont(name: "BricolageMyta-Bold", size: 32) { nav.largeTitleTextAttributes = [.font: large] }
        if let button = UIFont(name: "BricolageMyta-Medium", size: 17) {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font: button], for: .normal)
        }
        // Notes that couldn't reach the bot go out as soon as the phone is online.
        Task { await Outbox.shared.watch(); await Outbox.shared.flush() }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if model.showWelcome && !Self.simulatorDemo {
                    WelcomeView()
                } else {
                    MainView()
                }
            }
            .font(.myta(17))
            .environmentObject(model)
            .onOpenURL { url in
                model.restore(from: url)
            }
        }
    }
}
