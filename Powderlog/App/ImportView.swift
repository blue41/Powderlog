import SwiftUI
import UniformTypeIdentifiers

/// Bringing history in from another tracker: Apple Health in one tap, or files and folders exported from the other app.
struct ImportView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var pickFolder = false
    @State private var fileResult: String?
    @State private var healthResult: String?

    var body: some View {
        let busy = model.importProgress != nil || model.healthProgress != nil
        NavigationStack {
            Form {
                Section {
                    Text("Days already in your logbook are skipped, so you can use both ways below, and repeat either, without getting anything twice. A Slopes file for a day that is already here still passes on its runs and lifts.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section {
                    step("1", "If the other app saved your days to Apple Health with their routes, this brings them all in at once.")
                    Button {
                        Task { healthResult = await model.importFromHealth(all: true) }
                    } label: { Label("Import from Apple Health", systemImage: "heart.fill") }
                        .disabled(busy || !model.health.available)
                        .accessibilityIdentifier("importFromHealth")
                    if let p = model.healthProgress { ProgressView(value: Double(p.done), total: Double(max(1, p.total))) { Text("Reading workout \(min(p.done + 1, p.total)) of \(p.total)").font(.footnote) } }
                    if let healthResult, !healthResult.isEmpty { Text(healthResult).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("healthImportResult") }
                } header: { Text("Fastest: Apple Health") } footer: {
                    Text("Runs and lifts are worked out again from each route, so counts can differ a little from the other app's.")
                }

                Section {
                    step("1", "In Slopes, open a day in the Logbook, tap ··· and choose Export As.")
                    step("2", "Pick Slopes File to keep the runs and lifts exactly as Slopes counted them, or GPX File → Raw GPS Data or All Day.")
                    step("3", "Save to Files. Putting every day in one folder lets you import them all in one go.")
                    Button { pickFolder = true; picking = true } label: { Label("Choose a folder…", systemImage: "folder") }
                        .disabled(busy).accessibilityIdentifier("importFolder")
                    Button { pickFolder = false; picking = true } label: { Label("Choose files…", systemImage: "doc.on.doc") }
                        .disabled(busy).accessibilityIdentifier("importFiles")
                    if let p = model.importProgress { ProgressView(value: Double(p.done), total: Double(max(1, p.total))) { Text("Reading file \(min(p.done + 1, p.total)) of \(p.total)").font(.footnote) } }
                    if let fileResult { Text(fileResult).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("fileImportResult") }
                } header: { Text("From files") } footer: {
                    Text("Reads Slopes backup files, GPX, KML, and zip archives of any of them. Other trackers and watches work the same way through GPX. Routes and waypoints in a file go to your Library.")
                }
            }
            .navigationTitle("Import").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .fileImporter(isPresented: $picking, allowedContentTypes: pickFolder ? [.folder] : FileImport.fileTypes, allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): Task { fileResult = await model.importFiles(urls).text }
                case .failure(let error): fileResult = error.localizedDescription
                }
            }
        }
    }

    private func step(_ n: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(n).font(.caption.weight(.bold)).frame(width: 20, height: 20).background(Theme.accent.opacity(0.15), in: Circle()).foregroundStyle(Theme.accent)
            Text(text).font(.subheadline)
        }
    }
}
