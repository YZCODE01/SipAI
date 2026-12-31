import Foundation

extension CodexSessionScanner {
    /// The `sessions/` folder a rollout lies in, where it is not in the one
    /// given: another account keeps its rollouts in a folder of its own
    /// (`~/.codex-2/sessions`, `AgentHome`), and a fork's parent is in the
    /// same account's folder as the fork. The folder given stands for a
    /// rollout inside it — a harness's throwaway store included.
    nonisolated static func sessionsRoot(of url: URL, given root: URL) -> URL {
        let path = url.standardizedFileURL.path
        if path.hasPrefix(root.standardizedFileURL.path + "/") { return root }
        // Climbed by a URL made from the path: one a directory listing hands
        // back climbs past "/" (its parents run "/", "/..", "/../..").
        var folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        var steps = 0
        while folder.path.count > 1, steps < 64 {
            if folder.lastPathComponent == "sessions" { return folder }
            folder = folder.deletingLastPathComponent()
            steps += 1
        }
        return root
    }

    /// Whether an account's `sessions/` folder is there to walk.
    nonisolated static func isFolder(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
