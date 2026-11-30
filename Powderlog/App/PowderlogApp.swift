import SwiftUI

@main
struct PowderlogApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.accent)
                .task {
                    await model.entitlements.load()
                    // `-seedSample YES` on the command line fills an empty logbook, for demos and UI checks.
                    if UserDefaults.standard.bool(forKey: "seedSample"), !model.log.recordings.contains(where: { $0.source == "sample" }) { await model.seedSampleSeason() }
                    if let t = UserDefaults.standard.string(forKey: "startTab").flatMap(Int.init) { model.tab = t }
                    // `-importFile <path>` imports a file or a folder of files at launch, for scripted checks.
                    #if DEBUG
                        // `-deleteDay <uuid>` deletes one day, and its workout in Health, for scripted clean-up.
                        if let id = UserDefaults.standard.string(forKey: "deleteDay").flatMap(UUID.init(uuidString:)), let rec = model.day(id) { model.deleteDays([rec]) }
                        // `-healthSelfTest run|cleanup` exercises the Apple Health round trip and writes a report.
                        if let mode = UserDefaults.standard.string(forKey: "healthSelfTest") { await HealthSelfTest(model: model).run(mode) }
                    #endif
                    // `-openDay <title>` opens the first day whose name starts with the text, for scripted checks.
                    if let name = UserDefaults.standard.string(forKey: "openDay"), let rec = model.log.recordings.first(where: { $0.displayName.hasPrefix(name) }) {
                        model.tab = 0
                        model.justFinished = rec
                    }
                    if let path = UserDefaults.standard.string(forKey: "importFile") {
                        model.importMessage = await model.importFiles([URL(fileURLWithPath: path)]).text
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            RecordView().tabItem { Label("Record", systemImage: "record.circle") }.tag(0)
            LogbookView().tabItem { Label("Logbook", systemImage: "book.closed") }.tag(1)
            ResortsView().tabItem { Label("Resorts", systemImage: "mountain.2") }.tag(2)
            ExploreView().tabItem { Label("Explore", systemImage: "map") }.tag(3)
            FriendsView().tabItem { Label("Friends", systemImage: "person.2") }.tag(4)
        }
        .sheet(item: $model.paywall) { PaywallView(feature: $0) }
        // Coming to the front is when a watch has usually just synced: refresh the profile and pick up new workouts.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { Task { await model.healthForeground() } }
        }
        // Files opened from the Files app, Mail or AirDrop arrive here.
        .onOpenURL { url in
            Task { model.importMessage = await model.importFiles([url]).text }
        }
        .alert("Import", isPresented: Binding(get: { model.importMessage != nil }, set: { if !$0 { model.importMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.importMessage ?? "") }
    }
}
