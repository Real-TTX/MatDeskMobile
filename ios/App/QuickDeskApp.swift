import DeskHost
import SwiftUI
import UserNotifications

@main
struct QuickDeskApp: App {
    @StateObject private var model = AppModel()
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .onOpenURL { url in model.open(url) }
                .onAppear { model.askForNotifications() }
        }
        .onChange(of: scenePhase) { _, phase in
            // only .background stops the app's host (.inactive is also the system's broadcast sheet over the app)
            if phase == .active { model.scene(active: true) } else if phase == .background { model.scene(active: false) }
        }
    }
}

/// Shows a notification of the extension (a question) also while the app is in front - the app shows the question itself then.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        []
    }
}
