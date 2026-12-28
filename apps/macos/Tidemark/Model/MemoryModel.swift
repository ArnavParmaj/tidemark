import AppKit
import Darwin
import Observation

/// What is using memory right now: booted simulators, Docker, Ollama, apps with their helpers and
/// other programs. Each row says what it is and has at most one safe way to stop it.
@MainActor @Observable
final class MemoryModel {
    struct Proc: Sendable {
        let pid: pid_t
        let parent: pid_t
        /// The process macOS holds responsible for this one: an app, for its helpers.
        let responsible: pid_t
        let path: String
        let bytes: UInt64
        /// The device's ID, on a simulator's first process (`launchd_sim`) only.
        var simulator: String? = nil
    }

    struct AppInfo: Sendable {
        let name: String
        let path: String
        /// Has a Dock icon, unlike menu bar apps and background agents.
        let regular: Bool
    }

    enum Kind: Hashable, Sendable { case simulator(String), docker, ollama, app(pid_t), system, other }

    struct Row: Identifiable, Sendable {
        let id: String
        let kind: Kind
        var name: String
        let path: String
        var bytes: UInt64
        var count: Int
    }

    /// A stop the user has to confirm.
    struct Stop: Identifiable {
        let id: String
        let kind: Kind
        let name: String
        /// Held from the click on, so a reused process ID can never hit another app.
        let app: NSRunningApplication?
        let models: [String]
        let force: Bool
    }

    var rows: [Row] = []
    var loaded = false
    /// Ollama's loaded models.
    var models: [String] = []
    var confirming: Stop?
    /// Rows being stopped.
    var stopping: Set<String> = []
    /// Apps still running after a quit request and the wait: only these can be force quit.
    var stubborn: [String: NSRunningApplication] = [:]
    var errors: [String: String] = [:]

    /// Smaller rows are left out, unless they are a simulator, Docker or Ollama.
    nonisolated static let smallest: UInt64 = 100 << 20
    let quitWait: Duration

    init(quitWait: Duration = .seconds(10)) { self.quitWait = quitWait }

    /// The biggest rows, plus any the user is stopping or has to hear about.
    func top(_ n: Int) -> [Row] {
        rows.enumerated().filter { i, r in
            i < n || stopping.contains(r.id) || stubborn[r.id] != nil || errors[r.id] != nil
        }.map(\.element)
    }

    // MARK: Reading

    func refresh() async {
        var apps: [pid_t: AppInfo] = [:]
        for a in NSWorkspace.shared.runningApplications {
            guard let path = a.bundleURL?.path else { continue }
            apps[a.processIdentifier] = AppInfo(name: a.localizedName ?? (path as NSString).lastPathComponent, path: path,
                                                regular: a.activationPolicy == .regular)
        }
        let (found, loadedModels) = await Task.detached { [apps] in
            var rows = MemoryModel.rows(MemoryModel.processes(), apps: apps, own: getpid())
            for i in rows.indices {
                if case .simulator(let id) = rows[i].kind, let name = MemoryModel.simulatorName(id) { rows[i].name = name }
            }
            // The `ollama` command starts Ollama when it isn't running, so ask only if it is.
            let list = rows.contains { $0.kind == .ollama }
                ? runCommand(command: ["ollama", "ps"], home: NSHomeDirectory()) : nil
            return (rows, list.map { $0.ok ? MemoryModel.loadedModels($0.output) : [] } ?? [])
        }.value
        rows = found
        models = loadedModels
        loaded = true
        stubborn = stubborn.filter { !$0.value.isTerminated }
        errors = errors.filter { e in found.contains { $0.id == e.key } }
    }

    /// The user's own processes. macOS does not let an app read other users' or its own core ones.
    nonisolated static func processes() -> [Proc] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return pids.prefix(max(0, n)).compactMap { pid in
            var usage = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard ok == 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return nil }
            var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
            guard length > 0 else { return nil }
            let path = String(decoding: buffer.prefix(length), as: UTF8.self)
            return Proc(pid: pid, parent: pid_t(info.pbi_ppid), responsible: responsible?(pid) ?? pid, path: path,
                        bytes: usage.ri_phys_footprint,
                        simulator: path.hasSuffix("/launchd_sim") ? simulatorID(pid) : nil)
        }
    }

    /// How Activity Monitor ties helpers, and a virtual machine, to their app.
    /// shortcut: private function; if a future macOS drops it, helpers show up as rows of their own.
    nonisolated private static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(f, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    /// The device ID in `launchd_sim …/CoreSimulator/Devices/<ID>/data/…`.
    nonisolated private static func simulatorID(_ pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let args = String(decoding: buffer.prefix(size), as: UTF8.self)
        return args.firstMatch(of: /\/CoreSimulator\/Devices\/([0-9A-F-]{36})\//).map { String($0.1) }
    }

    /// "iPhone 17e (iOS 26.4)", from the device's own settings file.
    nonisolated private static func simulatorName(_ id: String) -> String? {
        let file = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Devices/\(id)/device.plist"
        guard let d = NSDictionary(contentsOfFile: file), let name = d["name"] as? String else { return nil }
        // com.apple.CoreSimulator.SimRuntime.iOS-26-4
        let parts = (d["runtime"] as? String)?.split(separator: ".").last?.split(separator: "-") ?? []
        guard let os = parts.first else { return name }
        return "\(name) (\(os) \(parts.dropFirst().joined(separator: ".")))"
    }

    /// The first column of `ollama ps`, under its heading.
    nonisolated static func loadedModels(_ output: String) -> [String] {
        let lines = output.split(separator: "\n")
        guard let head = lines.firstIndex(where: { $0.hasPrefix("NAME") }) else { return [] }
        return lines[(head + 1)...].compactMap { $0.split(separator: " ").first.map(String.init) }
    }

    /// Adds processes up into rows, biggest first, and decides what each row is. Only simulators,
    /// Docker, Ollama and apps the user opened can be stopped; anything unsure is `.other`.
    nonisolated static func rows(_ procs: [Proc], apps: [pid_t: AppInfo], own: pid_t) -> [Row] {
        let byPID = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })

        func simulator(_ p: Proc) -> String? {
            var at: Proc? = p
            for _ in 0..<16 { // parents are few; the limit guards against a loop in a changing list
                guard let q = at else { return nil }
                if let id = q.simulator { return id }
                at = byPID[q.parent]
            }
            return nil
        }

        // Some apps (Google Drive) register a child process with macOS, and some helpers are on
        // their own: a program inside a running app's bundle belongs to that app.
        let userApps = apps.filter { isUserApp($0.value) }.sorted { $0.key < $1.key }
        func app(_ pid: pid_t, _ path: String) -> (key: pid_t, value: AppInfo)? {
            if let a = apps[pid] { return isUserApp(a) ? (pid, a) : nil }
            return userApps.first { path.hasPrefix($0.value.path + "/") }
        }

        var out: [String: Row] = [:]
        for p in procs where p.pid != own && p.responsible != own {
            let owner = byPID[p.responsible]?.path ?? p.path
            let row: Row
            func make(_ id: String, _ kind: Kind, _ name: String, _ path: String) -> Row {
                Row(id: id, kind: kind, name: name, path: path, bytes: 0, count: 0)
            }
            if let id = simulator(p) {
                row = make("sim:" + id, .simulator(id), "Simulator", "")
            } else if [p.path, owner].contains(where: { $0.contains("/Docker.app/") }) {
                row = make("docker", .docker, "Docker", "")
            } else if [p.path, owner].contains(where: { $0.contains("/Ollama.app/") || $0.hasSuffix("/ollama") }) {
                row = make("ollama", .ollama, "Ollama", "")
            } else if let (pid, app) = app(p.responsible, owner) {
                row = make("app:\(pid)", .app(pid), app.name, app.path)
            } else {
                let path = apps[p.responsible]?.path ?? owner
                let system = ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
                row = make("path:" + path, system ? .system : .other,
                           apps[p.responsible]?.name ?? (path as NSString).lastPathComponent, path)
            }
            out[row.id, default: row].bytes += p.bytes
            out[row.id]!.count += 1
        }
        return out.values.filter { r in
            switch r.kind {
            case .simulator, .docker, .ollama: true
            default: r.bytes >= smallest
            }
        }
        .sorted { ($0.bytes, $1.id) > ($1.bytes, $0.id) }
    }

    /// An app someone opened. Finder, Siri and the like count as macOS: quitting them helps nobody.
    /// Safari is regular but lives in a system volume, so its folder alone can't decide.
    nonisolated private static func isUserApp(_ a: AppInfo) -> Bool {
        guard a.path.hasSuffix(".app"), !a.path.contains("/System/Library/") else { return false }
        return a.regular || !(a.path.hasPrefix("/System/") || a.path.contains(".app/"))
    }

    // MARK: Stopping

    /// Asks first. `force` works only for an app that ignored a quit request.
    func ask(_ row: Row, force: Bool = false) {
        guard row.kind != .system, row.kind != .other else { return }
        var app: NSRunningApplication?
        if case .app(let pid) = row.kind {
            app = force ? stubborn[row.id] : NSRunningApplication(processIdentifier: pid)
            guard app != nil else { return }
        }
        confirming = Stop(id: row.id, kind: row.kind, name: row.name, app: app, models: models, force: force)
    }

    func stop(_ s: Stop) async {
        stopping.insert(s.id)
        errors[s.id] = nil
        defer { stopping.remove(s.id) }
        switch s.kind {
        case .simulator(let id): await run([["xcrun", "simctl", "shutdown", id]], for: s.id)
        case .docker: await run([["docker", "desktop", "stop"]], for: s.id)
        case .ollama: await run(s.models.map { ["ollama", "stop", $0] }, for: s.id)
        case .app: if let app = s.app { await quit(app, id: s.id, name: s.name, force: s.force) }
        case .system, .other: return
        }
        await refresh()
    }

    private func run(_ commands: [[String]], for id: String) async {
        for command in commands {
            let r = await Task.detached { runCommand(command: command, home: NSHomeDirectory()) }.value
            if !r.ok { errors[id] = r.output.isEmpty ? "It could not be stopped." : r.output }
        }
    }

    private func quit(_ app: NSRunningApplication, id: String, name: String, force: Bool) async {
        if force { guard stubborn[id] != nil else { return } }
        let sent = force ? app.forceTerminate() : app.terminate()
        let end = ContinuousClock.now + quitWait
        while sent, !app.isTerminated, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(200)) }
        if app.isTerminated {
            stubborn[id] = nil
        } else if force || !sent {
            errors[id] = "macOS did not let Tidemark quit \(name)."
        } else {
            stubborn[id] = app
        }
    }
}
