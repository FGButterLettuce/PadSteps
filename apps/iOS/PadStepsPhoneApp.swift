import PadStepsCore
import SwiftUI

@main
struct PadStepsPhoneApp: App {
    @StateObject private var sync = StepSync()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup { MainView(sync: sync) }
            .onChange(of: phase) { _, phase in if phase == .active { Task { await sync.sync() } } }
    }
}

struct MainView: View {
    @ObservedObject var sync: StepSync

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Text(sync.today, format: .number).font(.system(size: 72, weight: .bold, design: .rounded)).monospacedDigit()
                        .minimumScaleFactor(0.5).lineLimit(1)
                    Text("pad steps today").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(Color.clear)

            Section {
                if let problem = sync.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Button { Task { await sync.sync() } } label: {
                    Text(sync.syncing ? "Syncing…" : "Sync now").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(sync.syncing)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } footer: {
                Text(sync.entries.first.map { "Latest walk from your Mac: \($0.end.formatted(.relative(presentation: .named)))" }
                     ?? "No walks yet. Open PadSteps on your Mac, using the same iCloud account.")
                    .frame(maxWidth: .infinity).padding(.top, 8)
            }

            if !sync.entries.isEmpty {
                Section("Walks") { ForEach(sync.entries) { WalkRow(entry: $0, synced: sync.synced) } }
            }
        }
    }
}

private struct WalkRow: View {
    let entry: StepFeed.Entry
    let synced: Bool
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.padSteps.formatted()) steps").font(.headline).monospacedDigit()
                Text(entry.start.friendly)
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if synced { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("In Apple Health") }
        }
    }
}
