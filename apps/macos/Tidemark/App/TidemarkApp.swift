import CoreText
import SwiftUI

@main
struct TidemarkApp: App {
    @State private var model = AppModel()
    @AppStorage(FreeSpace.indicatorKey) private var menuBar = false

    init() {
        // Bundled fonts (Space Grotesk, Geist Mono; SIL Open Font License).
        if let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") {
            CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
        }
    }

    var body: some Scene {
        WindowGroup(id: MainWindow.id) {
            ContentView()
                .environment(model)
                .onAppear {
                    _ = Updates.controller // starts the daily check, if this build has a key
                    Updates.warnIfTranslocated()
                }
        }
        .defaultSize(width: 1240, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updates.check() }.disabled(Updates.controller == nil)
            }
            CommandGroup(after: .newItem) {
                Button("Scan This Mac") { model.startScan(.disk) }.keyboardShortcut("r")
                Button("Scan a Folder…") { model.pickFolder() }.keyboardShortcut("o")
            }
            CommandGroup(after: .sidebar) {
                Divider()
                Button("Sunburst") { model.chartTreemap = false }.keyboardShortcut("1")
                Button("Treemap") { model.chartTreemap = true }.keyboardShortcut("2")
                Button("Zoom Out") { model.zoomOut() }.keyboardShortcut(.upArrow, modifiers: .command)
            }
        }

        Settings {
            SettingsView(space: model.freeSpace)
        }

        MenuBarExtra(isInserted: $menuBar) {
            MenuBarView().environment(model)
        } label: {
            MenuBarLabel(space: model.freeSpace)
        }
        .menuBarExtraStyle(.window)
    }
}

struct SettingsView: View {
    let space: FreeSpace
    @AppStorage(FreeSpace.indicatorKey) private var menuBar = false
    @AppStorage(FreeSpace.remindKey) private var remind = false
    @AppStorage(FreeSpace.limitKey) private var limit = FreeSpace.defaultLimit
    @AppStorage(Feedback.key) private var feedback = true
    @AppStorage(Feedback.hapticKey) private var haptics = Feedback.hapticStrength
    @AppStorage("onboarded") private var onboarded = true

    var body: some View {
        Form {
            Toggle("Sounds", isOn: $feedback)
            Text("A sound when a scan finishes.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Trackpad haptics", selection: $haptics) {
                Text("Off").tag(0)
                Text("Light").tag(1)
                Text("Medium").tag(2)
                Text("Strong").tag(3)
            }
            .onChange(of: haptics) { _, s in Feedback.tick(strength: s) } // feel it while choosing
            Text("A tick when you move across the chart's main segments or zoom. Felt only on a Force Touch trackpad.")
                .font(.caption).foregroundStyle(.secondary)
            Section {
                Toggle("Show free space in the menu bar", isOn: $menuBar)
                    .onChange(of: menuBar) { Task { await space.refresh() } }
                Toggle("Remind me when space runs low", isOn: $remind)
                    .onChange(of: remind) {
                        if !remind { UserDefaults.standard.removeObject(forKey: FreeSpace.remindedKey) } // on again starts afresh
                        Task {
                            if remind { await space.requestPermission() }
                            await space.refresh()
                        }
                    }
                if remind {
                    Picker("When less is free than", selection: $limit) {
                        ForEach([10, 20, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                    }
                    .onChange(of: limit) { Task { await space.refresh() } }
                    if space.blocked {
                        Text("macOS is not letting Tidemark show notifications. Allow them in System Settings, under Notifications.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Text("Both work while Tidemark is open, also with its window closed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .task { if remind { await space.requestPermission() } }
            Button("Show Welcome Again") { onboarded = false }
        }
        .formStyle(.grouped)
        .frame(width: 380)
    }
}

/// App icon concept A, "Tide line": glass tile, layered water, one bright tide mark.
struct AppIconView: View {
    var body: some View {
        GeometryReader { g in
            let s = g.size.width / 100
            ZStack {
                tile.fill(LinearGradient(colors: [Color(hex: 0xF4F1EC), Color(hex: 0xD9E4E2)], startPoint: .top, endPoint: .bottom))
                ZStack {
                    wave(52, 7, s).fill(LinearGradient(colors: [Color(hex: 0x2BB39F), Color(hex: 0x0D5F63)], startPoint: .top, endPoint: .bottom))
                    wave(68, 6, s).fill(LinearGradient(colors: [Color(hex: 0x146F78), Color(hex: 0x0B3640)], startPoint: .top, endPoint: .bottom))
                    crest(s).stroke(Color(hex: 0xFFFDF8), style: StrokeStyle(lineWidth: 2.6 * s, lineCap: .round))
                    Rectangle().fill(.white.opacity(0.3)).frame(height: 36 * s).frame(maxHeight: .infinity, alignment: .top)
                }
                .clipShape(tile)
                tile.stroke(.white.opacity(0.8), lineWidth: max(0.5, s))
            }
            .frame(width: g.size.width, height: g.size.width)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private var tile: RoundedRectangle { RoundedRectangle(cornerRadius: 22.5, style: .continuous) }

    private func wave(_ y: Double, _ amp: Double, _ s: Double) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: y * s))
        p.addCurve(to: CGPoint(x: 36 * s, y: y * s), control1: CGPoint(x: 12 * s, y: (y - amp) * s), control2: CGPoint(x: 24 * s, y: (y - amp) * s))
        p.addCurve(to: CGPoint(x: 72 * s, y: y * s), control1: CGPoint(x: 48 * s, y: (y + amp) * s), control2: CGPoint(x: 60 * s, y: (y + amp) * s))
        p.addCurve(to: CGPoint(x: 100 * s, y: (y - 3) * s), control1: CGPoint(x: 84 * s, y: (y - amp) * s), control2: CGPoint(x: 92 * s, y: (y - amp) * s))
        p.addLine(to: CGPoint(x: 100 * s, y: 100 * s))
        p.addLine(to: CGPoint(x: 0, y: 100 * s))
        p.closeSubpath()
        return p
    }

    private func crest(_ s: Double) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: 52 * s))
        p.addCurve(to: CGPoint(x: 36 * s, y: 52 * s), control1: CGPoint(x: 12 * s, y: 45 * s), control2: CGPoint(x: 24 * s, y: 45 * s))
        p.addCurve(to: CGPoint(x: 72 * s, y: 52 * s), control1: CGPoint(x: 48 * s, y: 59 * s), control2: CGPoint(x: 60 * s, y: 59 * s))
        p.addCurve(to: CGPoint(x: 100 * s, y: 49 * s), control1: CGPoint(x: 84 * s, y: 45 * s), control2: CGPoint(x: 92 * s, y: 45 * s))
        return p
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}
