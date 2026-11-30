import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var message: String?
    @State private var confirmClear = false
    @State private var exportURL: URL?

    var body: some View {
        @Bindable var settings = model.settings
        @Bindable var ent = model.entitlements
        NavigationStack {
            Form {
                Section("You") {
                    TextField("Name", text: $settings.name)
                    Picker("Default sport", selection: $settings.sport) { ForEach(Sport.allCases) { Text($0.label).tag($0) } }
                    Picker("Units", selection: $settings.units) { ForEach(UnitSystem.allCases) { Text($0.label).tag($0) } }
                    let health = settings.useHealthProfile ? settings.healthProfile : nil
                    if health?.weightKg == nil {
                        Stepper(value: $settings.weightKg, in: 30...160, step: 1) {
                            LabeledContent("Weight", value: settings.units == .metric ? "\(Int(settings.weightKg)) kg" : "\(Int(settings.weightKg * 2.20462)) lb")
                        }
                    }
                    if health?.age == nil {
                        Stepper(value: $settings.manualAge, in: 0...100, step: 1) {
                            LabeledContent("Age", value: settings.manualAge > 0 ? "\(settings.manualAge)" : "Not set")
                        }
                    }
                    if health?.sex == nil {
                        Picker("Sex", selection: $settings.manualSex) {
                            Text("Not set").tag(BodyProfile.Sex?.none)
                            Text("Female").tag(BodyProfile.Sex?.some(.female))
                            Text("Male").tag(BodyProfile.Sex?.some(.male))
                            Text("Other").tag(BodyProfile.Sex?.some(.other))
                        }
                    }
                }
                Section {
                    NavigationLink {
                        HealthView()
                    } label: {
                        LabeledContent {
                            Text(model.health.access == .allowed ? "Connected" : model.health.access == .unavailable ? "Unavailable" : "Set up")
                        } label: { Label("Apple Health", systemImage: "heart.fill").foregroundStyle(.pink) }
                    }
                    .accessibilityIdentifier("openHealth")
                    if model.watch.supported {
                        LabeledContent {
                            Text(model.watch.summary)
                        } label: { Label("Apple Watch", systemImage: "applewatch") }
                        .accessibilityIdentifier("watchStatus")
                    }
                } footer: {
                    Text("Weight, age and sex are used for energy and heart-rate zones. Whatever Apple Health shares replaces the fields above. With Powderlog on your Apple Watch, the watch measures heart rate and energy while your iPhone records, and can start, pause and finish a day from your wrist.")
                }
                Section {
                    Toggle("Demo mode", isOn: $settings.demoMode)
                } header: { Text("Recording") } footer: {
                    Text("Demo mode plays back a simulated day instead of using GPS, so you can try recording anywhere.")
                }
                Section {
                    LabeledContent("Current plan", value: model.entitlements.tier.label)
                    Button("See plans") { dismiss(); model.paywall = .replay3D }
                    #if DEBUG
                        Picker("Unlock for testing", selection: $ent.testingOverride) { ForEach(Tier.allCases, id: \.self) { Text($0.label).tag($0) } }
                    #endif
                } header: { Text("Subscription") } footer: {
                    #if DEBUG
                        Text("The testing unlock exists because store products are not set up yet. It is compiled out of release builds.")
                    #endif
                }
                Section {
                    Button("Import from Slopes, Health or files…") { importing = true }
                    Button {
                        Task { await model.seedSampleSeason(); message = "Sample season loaded." }
                    } label: { HStack { Text("Load sample season"); if model.seeding { Spacer(); ProgressView() } } }
                        .disabled(model.seeding)
                    Button("Remove sample days", role: .destructive) { model.deleteDays(model.log.recordings.filter { $0.source == "sample" || $0.source == "demo" }) }
                    Button("Delete all days", role: .destructive) { confirmClear = true }
                } header: { Text("Data") } footer: {
                    Text("Bring in your history from Slopes backup files, Apple Health, or GPX from other trackers and watches. Days already here are skipped.")
                }
                if let message { Section { Text(message).font(.footnote) } }
                Section("About") {
                    LabeledContent("Days stored", value: "\(model.log.recordings.count)")
                    Text("Trail and lift data © OpenStreetMap contributors. Elevation and weather from Open-Meteo. Your recordings stay on this device and, if you connect it, in Apple Health.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $importing) { ImportView() }
            .confirmationDialog("Delete every day in your logbook? Workouts Powderlog saved to Apple Health are removed too.", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) { model.deleteDays(model.log.recordings) }
            }
        }
    }
}
