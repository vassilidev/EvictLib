import SwiftUI
import Photos
import UserNotifications

@main
struct EvictLibApp: App {
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var library = Library.shared
    @AppStorage("onboarded") private var onboarded = false
    @Environment(\.scenePhase) private var phase

    init() {
        UserDefaults.standard.register(defaults: Reminders.defaults)
        Self.clearTemporaryFiles()
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared     // before launch ends: cold starts too
    }

    /// Videos left half-written when the app was killed during a cleanup.
    private static func clearTemporaryFiles() {
        let launch = Date.now
        Task.detached(priority: .utility) {
            let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey]
            let files = (try? FileManager.default.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: Array(keys))) ?? []
            for f in files where (try? f.resourceValues(forKeys: keys).addedToDirectoryDate).map({ $0 < launch }) == true {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if !onboarded {
                    OnboardingView {
                        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                        withAnimation { onboarded = true }
                    }
                } else {
                    switch status {
                    case .authorized, .limited:
                        RootView().environment(library)
                    case .notDetermined:
                        ProgressView().task { status = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
                    default:    // .denied, .restricted
                        ContentUnavailableView {
                            Label("Photo Access Needed", systemImage: "photo.badge.exclamationmark")
                        } description: {
                            Text("EvictLib needs your photos to find what takes up space. Everything stays on this iPhone.\nSettings › EvictLib › Photos.")
                        } actions: {
                            Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                        }
                    }
                }
            }
            .onChange(of: status) { old, new in
                // Same view for limited and full access, so a change of scope needs its own rescan.
                if old == .limited || new == .limited { Task { await library.scan() } }
            }
            .onChange(of: phase, initial: true) {
                switch phase {
                case .active:
                    status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                    Reminders.visitStarted()
                    library.connectionReturned()
                    Task { await DailyReminder.reschedule() }
                case .background:
                    library.persist()
                    Task { await Reminders.visitEnded(pitch: library.reminderPitch) }
                default:
                    library.persist()
                }
            }
        }
        .backgroundTask(.appRefresh(Reminders.refreshID)) { await Reminders.checkNewItems() }
    }
}
