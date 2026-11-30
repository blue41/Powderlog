import HealthKit
import SwiftUI
import WatchKit

@main
struct PowderlogWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchAppDelegate.self) private var delegate
    @State private var model = WatchModel.shared

    var body: some Scene {
        WindowGroup {
            WatchRootView()
                .environment(model)
                .tint(WatchTheme.accent)
        }
    }
}

final class WatchAppDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        WatchModel.shared.activate()
        #if DEBUG
            // `-watchAction start|pause|resume|finish|discard` presses that button a few seconds after launch, for scripted checks.
            if let action = UserDefaults.standard.string(forKey: "watchAction").flatMap(WatchCommand.Action.init(rawValue:)) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { WatchModel.shared.send(action) }
            }
        #endif
    }

    /// The phone started recording and asked this watch to run a workout alongside it.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) { WatchModel.shared.startFromPhone(workoutConfiguration) }

    func handleActiveWorkoutRecovery() { WatchModel.shared.recoverWorkout() }
}
