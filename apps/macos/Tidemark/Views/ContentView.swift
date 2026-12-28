import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("onboarded") private var onboarded = false
    @State private var escMonitor: Any?

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: Theme.sidebarWidth, ideal: Theme.sidebarWidth, max: 280)
        } detail: {
            Group {
            if model.section == .cleanup {
                CleanupView()
            } else if model.section == .history {
                HistoryView()
            } else if model.section == .files {
                FilesView()
            } else if model.section == .apps {
                AppsView()
            } else if model.section == .memory {
                MemoryView()
            } else {
            HStack(spacing: 0) {
                ZStack {
                    if model.focus == nil && model.phase != .scanning {
                        EmptyState()
                    } else {
                        RingChart()
                        ChartFoot()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                Ledger()
            }
            }
            }
            .background(Theme.paper)
            .toolbar {
                ToolbarItem(placement: .navigation) { if onboarded && model.section == .map { Breadcrumbs() } }
                ToolbarItem(placement: .primaryAction) {
                    if onboarded && model.section == .map {
                    Picker("View", selection: $model.chartTreemap) {
                        Text("Sunburst").tag(false)
                        Text("Treemap").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.phase == .scanning || model.focus == nil)
                    .help("Show the disk as rings or as nested blocks")
                    }
                }
            }
            .overlay(alignment: .top) { if model.phase == .scanning { ScanProgressLine() } }
        }
        .sheet(isPresented: Binding(get: { model.cleanup.reviewing }, set: { model.cleanup.reviewing = $0 })) { ReviewSheet() }
        .navigationTitle("")
        .frame(minWidth: 1000, minHeight: 640)
        .accessibilityHidden(!onboarded)
        .overlay {
            if !onboarded {
                Onboarding { onboarded = true }
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: onboarded)
        .tint(Theme.accent)
        .onAppear(perform: watchEscape)
    }

    /// Esc zooms out from anywhere in the window. `onKeyPress` only fires when the view has focus.
    private func watchEscape() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [model] e in
            guard e.keyCode == 53, e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  MainWindow.matches(e.window), e.window?.attachedSheet == nil, NSApp.keyWindow?.isSheet != true,
                  model.section == .map, model.focusChain.count > 1 else { return e }
            model.zoomOut()
            return nil
        }
    }
}

struct Breadcrumbs: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            if model.focusChain.isEmpty {
                Text(model.phase == .scanning ? "Scanning…" : "Tidemark").font(Theme.sans(13, .semibold))
            }
            ForEach(Array(model.focusChain.enumerated()), id: \.element.id) { i, n in
                if i > 0 { Text("/").foregroundStyle(Theme.ink3.opacity(0.6)).font(Theme.sans(12)) }
                let last = i == model.focusChain.count - 1
                Button { model.zoomOut(to: i) } label: {
                    Text(i == 0 && model.isWholeDisk ? "Macintosh HD" : n.name)
                        .font(Theme.sans(13, last ? .semibold : .regular))
                        .foregroundStyle(last ? Theme.ink : Theme.ink3)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(last)
            }
        }
        .padding(.horizontal, 6)
    }
}

struct ChartFoot: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 14) {
                if model.phase == .scanning {
                    Text(model.stats.path).font(Theme.mono(11)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity)
                } else {
                    hint("Click", "zoom in"); hint("Esc", "zoom out"); hint("Right-click", "actions")
                    Spacer()
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 16)
        }
        .allowsHitTesting(false)
    }

    private func hint(_ key: String, _ what: String) -> some View {
        HStack(spacing: 5) {
            Text(key).font(Theme.mono(10.5)).foregroundStyle(Theme.ink2)
                .padding(.horizontal, 5).padding(.vertical, 1)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
            Text(what).font(Theme.sans(11)).foregroundStyle(Theme.ink3)
        }
    }
}

struct ScanProgressLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var x: CGFloat = -0.3
    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, Theme.accent, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: g.size.width * 0.3)
                .offset(x: g.size.width * x)
        }
        .frame(height: 2).clipped()
        .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: false)) { x = 1 } } }
        .accessibilityHidden(true)
    }
}

struct EmptyState: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nothing scanned yet.").font(Theme.sans(28, .semibold)).tracking(-1)
            Text("Scan this Mac to see what fills it, or pick a single folder or drive.")
                .font(Theme.sans(14)).foregroundStyle(Theme.ink2)
            HStack(spacing: 10) {
                Button("Scan This Mac") { model.startScan(.disk) }.buttonStyle(InkButton())
                Button("Choose Folder…") { model.pickFolder() }.buttonStyle(PlainPill())
            }
            .padding(.top, 6)
            if case .failed(let message) = model.phase {
                Text("The last scan failed: \(message)").font(Theme.sans(12)).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
    }
}

/// Primary button: ink fill, presses down on click.
struct InkButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.sans(13.5, .semibold))
            .padding(.horizontal, 18).frame(height: 36)
            .foregroundStyle(Theme.paper)
            .background(Theme.ink, in: .rect(cornerRadius: 9))
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct PlainPill: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.sans(13.5, .semibold))
            .padding(.horizontal, 18).frame(height: 36)
            .foregroundStyle(Theme.ink)
            .background(Theme.paper, in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}
