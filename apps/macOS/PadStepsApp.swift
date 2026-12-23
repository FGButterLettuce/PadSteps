import PadStepsCore
import ServiceManagement
import SwiftUI

@main
struct PadStepsDesktopApp: App {
    @StateObject private var monitor = PadMonitor()
    var body: some Scene {
        Window("PadSteps", id: "main") { MainView(monitor: monitor, google: monitor.google) }
            .defaultSize(width: 380, height: 560)
            .windowResizability(.contentMinSize)
        MenuBarExtra("PadSteps", systemImage: monitor.state.recorder.active == nil ? "figure.walk" : "figure.walk.motion") {
            MenuContent(monitor: monitor)
        }
    }
}

struct MenuContent: View {
    @ObservedObject var monitor: PadMonitor
    @Environment(\.openWindow) private var openWindow
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    var body: some View {
        Text(monitor.state.recorder.active.map { "Walking: \($0.steps.formatted()) steps" } ?? monitor.padStatus)
        Divider()
        Button("Open PadSteps") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: { on in
            try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            opensAtLogin = SMAppService.mainApp.status == .enabled
            if on, !opensAtLogin { SMAppService.openSystemSettingsLoginItems() }
        }))
        Button("Quit") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}

struct MainView: View {
    @ObservedObject var monitor: PadMonitor
    @ObservedObject var google: GoogleConnection

    var body: some View {
        List {
            Section { hero.listRowSeparator(.hidden) }
            if let problem = monitor.problem ?? google.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if !google.connected {
                Button(google.signingIn ? "Finish signing in in your browser…" : "Connect Google Health") {
                    Task { await google.signIn() }
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(google.signingIn)
                .frame(maxWidth: .infinity)
            }
            if !monitor.walks.isEmpty {
                Section("Walks") { ForEach(monitor.walks) { WalkRow(walk: $0) } }
            }
        }
        .frame(minWidth: 320, minHeight: 360)
        .toolbar {
            Button { Task { await monitor.sync(force: true) } } label: { Label("Sync", systemImage: "arrow.clockwise") }
                .disabled(monitor.syncing || !google.connected)
        }
    }

    private var hero: some View {
        VStack(spacing: 6) {
            if let walk = monitor.state.recorder.active {
                Text(walk.steps, format: .number).font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
                Text("steps · \(walk.minutes)").foregroundStyle(.secondary)
            } else {
                Text(monitor.stepsToday, format: .number).font(.system(size: 64, weight: .bold, design: .rounded)).monospacedDigit()
                Text("pad steps today").foregroundStyle(.secondary)
            }
            Label(monitor.padStatus, systemImage: monitor.linked ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                .foregroundStyle(monitor.linked ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary)).font(.callout).padding(.top, 4)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
    }
}

private struct WalkRow: View {
    let walk: Walk
    /// Walks over 30 days old are no longer checked, so they never show as waiting.
    private var waiting: Bool { walk.status == .pending && walk.isRecent(at: Date()) }
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(walk.steps.formatted()) steps").font(.headline).monospacedDigit()
                Text("\(walk.start.friendly) · \(walk.minutes)")
                    .font(.callout).foregroundStyle(.secondary)
                // Only walks that are still waiting need explaining.
                if waiting, !walk.detail.isEmpty {
                    Text(walk.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if walk.status == .saved {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Saved")
            } else if waiting {
                Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("Waiting")
            }
        }
        .padding(.vertical, 4)
    }
}

private extension Walk {
    var minutes: String { "\(max(1, Int((Double(seconds) / 60).rounded()))) min" }
}
