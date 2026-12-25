import AppKit
import Testing
@testable import Tidemark

/// What the Memory screen lists and, above all, what it lets the user stop.
@MainActor
struct MemoryTests {
    typealias Proc = MemoryModel.Proc
    typealias AppInfo = MemoryModel.AppInfo
    let big: UInt64 = 200 << 20

    func proc(_ pid: pid_t, _ path: String, parent: pid_t = 1, responsible: pid_t? = nil, sim: String? = nil) -> Proc {
        Proc(pid: pid, parent: parent, responsible: responsible ?? pid, path: path, bytes: big, simulator: sim)
    }

    func kind(_ path: String, _ app: AppInfo?) -> MemoryModel.Kind? {
        MemoryModel.rows([proc(10, path)], apps: app.map { [10: $0] } ?? [:], own: 1).first?.kind
    }

    @Test func helpersCountTowardsTheirApp() {
        let rows = MemoryModel.rows(
            [proc(10, "/Applications/Web.app/Contents/MacOS/Web"), proc(11, "/x/helper", responsible: 10), proc(12, "/opt/node", responsible: 10)],
            apps: [10: AppInfo(name: "Web", path: "/Applications/Web.app", regular: true)], own: 1)
        #expect(rows.map(\.kind) == [.app(10)])
        #expect(rows.first?.bytes == 3 * big && rows.first?.count == 3)
    }

    /// Google Drive: macOS knows the child as the app, not the process that started it.
    @Test func programsInsideAnAppCountTowardsIt() {
        let rows = MemoryModel.rows(
            [proc(10, "/Applications/Drive.app/Contents/MacOS/Drive"), proc(11, "/Applications/Drive.app/Contents/MacOS/Drive", responsible: 10),
             proc(12, "/Applications/Drive.app.old/tool")],
            apps: [11: AppInfo(name: "Drive", path: "/Applications/Drive.app", regular: false)], own: 1)
        #expect(rows.map(\.kind) == [.app(11), .other] && rows.first?.count == 2)
    }

    @Test func eachSimulatorIsItsOwnRow() {
        let rows = MemoryModel.rows(
            [proc(20, "/x/launchd_sim", responsible: 5, sim: "A"), proc(21, "/x/SpringBoard", parent: 20, responsible: 5),
             proc(22, "/x/News", parent: 21, responsible: 5), proc(30, "/x/launchd_sim", responsible: 5, sim: "B")],
            apps: [:], own: 1)
        #expect(rows.map(\.kind) == [.simulator("A"), .simulator("B")])
        #expect(rows.first?.count == 3)
    }

    @Test func dockersVirtualMachineCountsAsDocker() {
        let rows = MemoryModel.rows(
            [proc(10, "/Applications/Docker.app/Contents/MacOS/com.docker.backend"),
             proc(11, "/System/Library/Frameworks/Virtualization.framework/x/com.apple.Virtualization.VirtualMachine", responsible: 10)],
            apps: [10: AppInfo(name: "Docker Desktop", path: "/Applications/Docker.app", regular: true)], own: 1)
        #expect(rows.map(\.kind) == [.docker] && rows.first?.count == 2)
    }

    @Test func onlyAppsTheUserOpenedCanQuit() {
        func app(_ path: String, regular: Bool = true) -> AppInfo { AppInfo(name: "X", path: path, regular: regular) }
        // Quit is offered.
        #expect(kind("/a", app("/Applications/X.app")) == .app(10))
        #expect(kind("/a", app("/Applications/MenuBar.app", regular: false)) == .app(10))
        #expect(kind("/a", app("/System/Applications/Mail.app")) == .app(10))
        #expect(kind("/a", app("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app")) == .app(10))
        // Never offered: macOS itself, background agents, helpers and command line programs.
        #expect(kind("/a", app("/System/Library/CoreServices/Finder.app")) == .system)
        #expect(kind("/a", app("/System/Applications/Siri.app", regular: false)) == .system)
        #expect(kind("/a", app("/Applications/X.app/Contents/Helper.app", regular: false)) == .other)
        #expect(kind("/a", app("/x/Service.xpc", regular: false)) == .other)
        #expect(kind("/System/Library/x/agent", nil) == .system)
        #expect(kind("/usr/libexec/agent", nil) == .system)
        #expect(kind("/opt/homebrew/bin/node", nil) == .other)
    }

    @Test func leavesOutItselfAndSmallPrograms() {
        let small = Proc(pid: 12, parent: 1, responsible: 12, path: "/x/small", bytes: 1 << 20)
        #expect(MemoryModel.rows([proc(10, "/x/me"), proc(11, "/x/mine", responsible: 10), small], apps: [:], own: 10).isEmpty)
    }

    @Test func readsOllamasLoadedModels() {
        let out = "NAME               ID    SIZE    PROCESSOR\nllama3.2:latest    a8    3.5 GB  100% GPU\nqwen3:8b    b1    6 GB  100% GPU"
        #expect(MemoryModel.loadedModels(out) == ["llama3.2:latest", "qwen3:8b"])
        #expect(MemoryModel.loadedModels("Error: could not connect").isEmpty)
    }

    /// Real processes: this test's own shows up with a real size.
    @Test func readsRealProcesses() throws {
        let me = try #require(MemoryModel.processes().first { $0.pid == getpid() })
        #expect(me.bytes > 1 << 20 && me.path.hasSuffix("/Tidemark"))
    }

    @Test func forceQuitNeedsAnIgnoredQuitFirst() {
        let m = MemoryModel()
        let row = MemoryModel.Row(id: "app:\(getpid())", kind: .app(getpid()), name: "X", path: "/x", bytes: 1, count: 1)
        m.ask(row, force: true)
        #expect(m.confirming == nil)
        m.ask(MemoryModel.Row(id: "path:/x", kind: .other, name: "X", path: "/x", bytes: 1, count: 1))
        #expect(m.confirming == nil)
    }
}
