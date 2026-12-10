import SwiftUI
import SwiftData
import UserNotifications

@main
struct eAIPPadApp: App {
    @UIApplicationDelegateAdaptor(AirportDownloadAppDelegate.self) private var downloadDelegate
    // SwiftData 模型容器
    let modelContainer: ModelContainer

    init() {
        do {
            // 配置 SwiftData 模型容器
            modelContainer = try ModelContainer(for:
                PinnedChart.self,
                ChartAnnotation.self,
                AIRACVersion.self,
                UserSettings.self,
                LocalChart.self,
                Airport.self
            )
            AirportOfflineDownloads.shared.configure(modelContainer: modelContainer)
            LoggerService.shared.log(type: .info, module: "App", message: "APP initialized successfully")
        } catch {
            LoggerService.shared.log(type: .error, module: "App", message: "Failed to initialize SwiftData container: \(error)")
            fatalError("无法初始化 SwiftData 容器: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .modelContainer(modelContainer)
                .tint(.primaryBlue) // 全局蓝色主题
        }
    }
}

private final class AirportDownloadAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == AirportOfflineDownloads.sessionIdentifier else {
            completionHandler()
            return
        }
        AirportOfflineDownloads.shared.reconnect(completion: completionHandler)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
