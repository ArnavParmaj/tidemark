// Spike 5: Full Disk Access probe. Tries to read TCC-protected locations and reports errno per path.
// EPERM/EACCES = blocked by TCC (not granted). ENOENT = path absent (tells us nothing). OK = readable (granted).
import Foundation

let home = NSHomeDirectory()
let probes = [
    "/Library/Application Support/com.apple.TCC/TCC.db",
    home + "/Library/Application Support/com.apple.TCC/TCC.db",
    home + "/Library/Safari/Bookmarks.plist",
    home + "/Library/Safari",
    home + "/Library/Mail",
    home + "/Library/Messages",
    home + "/Library/Containers/com.apple.Safari",
    home + "/Library/Cookies",
    home + "/Library/HomeKit",
    "/Library/Preferences/com.apple.TimeMachine.plist",
]
var granted = 0, blocked = 0
var report = ""
@MainActor func out(_ l: String) { print(l); report += l + "\n" }
for p in probes {
    var isDir: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: p, isDirectory: &isDir)
    let fd = isDir.boolValue ? open(p, O_RDONLY | O_DIRECTORY) : open(p, O_RDONLY)
    var result: String
    if fd >= 0 {
        // Directories: opening may succeed but listing is what TCC guards.
        if isDir.boolValue, (try? FileManager.default.contentsOfDirectory(atPath: p)) == nil {
            result = "BLOCKED(list: \(String(cString: strerror(errno))))"; blocked += 1
        } else { result = "OK"; granted += 1 }
        close(fd)
    } else {
        let e = errno
        result = (e == EPERM || e == EACCES) ? "BLOCKED(\(String(cString: strerror(e))))" : "N/A(\(String(cString: strerror(e))))"
        if e == EPERM || e == EACCES { blocked += 1 }
    }
    out("\(exists ? "exists " : "missing") \(result.padding(toLength: 40, withPad: " ", startingAt: 0)) \(p.replacingOccurrences(of: home, with: "~"))")
}
out("verdict: granted=\(granted) blocked=\(blocked) -> FDA \(blocked == 0 && granted > 0 ? "GRANTED" : granted > 0 && blocked > 0 ? "MIXED" : "NOT GRANTED")")
try? report.write(toFile: "/private/tmp/claude-501/s/815633760569/scratchpad/fdaprobe-result.txt", atomically: true, encoding: .utf8)
exit(0)
